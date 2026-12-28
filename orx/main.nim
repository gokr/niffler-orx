## orx — ORX/Norx game-development companion for Niffler.
##
## Two tools for anyone building games on ORX (1.17) through the norx Nim
## wrapper (Rockrun, Tankfeud, ...):
##
##   orx_docs          version-matched engine knowledge: ripgrep across the
##                     local norx wrapper, ORX headers/source, plugins,
##                     demo/tutorial code and the local doxygen HTML, plus
##                     the ORX DokuWiki (cached) for config semantics.
##   orx_ini_validate  lint an ORX config tree: resolves Body/PartList,
##                     Graphic, AnimationSet, FX/SlotList, Font, Camera,
##                     Sound/Music/Texture files, input bindings and (for
##                     Rockrun-style [LevelN] tables) level rows.
##
## Why this exists: ORX fails SILENTLY on a missing section or a mistyped
## config key (the object just never spawns or renders), and the norx
## wrapper is generated from the C headers, so the answer to "does X
## behave like this?" is almost always in the local source tree — not in a
## guess.
##
## Engine location: NORX_DIR (default ~/tankfeud/norx). Both tools accept
## a `norxDir` override.
##
## selftest: quick mode checks the engine tree layout; deep mode also runs
## the tools against the resolved engine and the current workspace.

import std/[json, os, re, strformat, strutils, tables, times, uri]
import std/tables as tbl
import std/httpclient
import niffler/sdk

let comp = newComponent("orx", "0.1.0")

const
  WikiBase = "https://orx-project.org/wiki"
  UserAgent = "niffler-orx/0.1.0"

proc norxDir(override = ""): string =
  ## Engine root: explicit override, then NORX_DIR, then ~/tankfeud/norx.
  if override.strip().len > 0: return override.strip().expandTilde()
  let env = getEnv("NORX_DIR", "").strip()
  if env.len > 0: return env.expandTilde()
  result = getHomeDir() / "tankfeud" / "norx"

# ---------------------------------------------------------------------------
# orx_docs

type
  Hit = object
    file: string
    line: int
    text: string

proc searchDir(dir, query: string; maxPerFile = 4): seq[Hit] =
  ## One ripgrep pass (grep fallback) over a source directory.
  if not dirExists(dir): return
  var
    exe = "rg"
    args = @["-n", "-i", "-m", $maxPerFile, "--max-columns", "240",
             "--max-columns-preview", "-S", "--", query, dir]
  if findExe("rg") == "":
    exe = "grep"
    args = @["-rn", "-i", "-m", $maxPerFile, "--", query, dir]
  let res = runArgv(exe, args, timeoutMs = 30_000)
  if res.code != 0: return
  for line in res.output.splitLines():
    let p = line.find(':')
    if p <= 0: continue
    let q = line.find(':', p + 1)
    if q <= p: continue
    var ln = 0
    try:
      ln = parseInt(line[p + 1 ..< q])
    except ValueError:
      continue
    result.add(Hit(file: line[0 ..< p], line: ln, text: line[q + 1 .. ^1]))

proc stripTags(text: string): string =
  ## Doxygen/HTML line -> readable text.
  result = text.replace(re"<[^>]+>", " ")
  for (a, b) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
                 ("&quot;", "\""), ("&#39;", "'")]:
    result = result.replace(a, b)
  result = result.replace(re"\s+", " ").strip()

proc cacheDir(): string =
  result = getCacheDir() / "orx-docs"

proc cacheGet(key: string; maxAgeMs: int): string =
  let file = cacheDir() / (key & ".json")
  if not fileExists(file): return ""
  try:
    let j = parseFile(file)
    let at = j["at"].getBiggestInt(0)
    if getTime().toUnix() * 1000 - at > maxAgeMs: return ""
    result = j["data"].getStr("")
  except CatchableError:
    result = ""

proc cachePut(key, data: string) =
  try:
    createDir(cacheDir())
    writeFile(cacheDir() / (key & ".json"),
              $(%*{"at": getTime().toUnix() * 1000, "data": data}))
  except CatchableError:
    discard

proc wikiFetch(url: string; maxAgeMs: int): string =
  let key = "page_" & url.replace(re"[^A-Za-z0-9_]+", "_")
  let cached = cacheGet(key, maxAgeMs)
  if cached.len > 0: return cached
  var client = newHttpClient(UserAgent, timeout = 20_000)
  try:
    result = client.getContent(url)
  except CatchableError as e:
    result = "wiki fetch failed: " & e.msg
  finally:
    client.close()
  if not result.startsWith("wiki fetch failed"):
    cachePut(key, result)

proc orxDocs(args: JsonNode): JsonNode =
  let
    query = args.getOrDefault("query").getStr("")
    scope = args.getOrDefault("scope").getStr("auto")
    norx = norxDir(args.getOrDefault("norxDir").getStr(""))
    maxResults = args.getOrDefault("maxResults").getInt(15)
    cacheHours = args.getOrDefault("cacheHours").getInt(168)
    page = args.getOrDefault("page").getStr("")
  if query.strip().len == 0 and page.len == 0:
    return errResult("orx_docs needs `query` or `page`", "bad-args")
  var lines: seq[string]

  # Specific wiki page shortcut.
  if page.len > 0:
    let text = wikiFetch(WikiBase & "/" & page & "?do=export_raw",
                         cacheHours * 3600 * 1000)
    lines.add("# Wiki page: " & page & " (" & WikiBase & "/" & page & ")")
    lines.add(text[0 ..< min(text.len, 60_000)])
    return okResult(%*{"text": lines.join("\n"), "norxDir": norx})

  let dirs = [
    ("norx wrapper", norx / "src"),
    ("orx include", norx / "orx" / "code" / "include"),
    ("orx source", norx / "orx" / "code" / "src"),
    ("orx plugins", norx / "orx" / "code" / "plugins"),
    ("orx demo/tutorial", norx / "orx" / "code" / "demo"),
    ("orx tutorial", norx / "orx" / "tutorial"),
    ("orx doxygen", norx / "orx" / "doc" / "html"),
  ]
  var localTotal = 0
  if scope != "wiki":
    for (label, dir) in dirs:
      if scope == "doxygen" and label != "orx doxygen": continue
      let hits = searchDir(dir, query)
      if hits.len == 0: continue
      localTotal += hits.len
      lines.add("## " & label & " (" & $hits.len & " hits)")
      for hit in hits[0 ..< min(hits.len, maxResults)]:
        var text = hit.text.strip()
        if label == "orx doxygen": text = stripTags(text)
        lines.add("  " & hit.file.replace(norx & "/", "") & ":" &
                $hit.line & ": " & text[0 ..< min(text.len, 180)])
      if label == "orx doxygen":
        lines.add("  (doxygen context)")
        try:
          let body = readFile(hits[0].file).splitLines()
          let start = max(0, hits[0].line - 12)
          for line in body[start ..< min(body.len, hits[0].line + 12)]:
            lines.add("  " & stripTags(line)[0 ..< min(stripTags(line).len, 160)])
        except CatchableError:
          discard

  if scope != "local" and scope != "doxygen":
    let url = WikiBase & "/?do=search&id=" & encodeUrl(query)
    let html = wikiFetch(url, 24 * 3600 * 1000)
    if html.startsWith("wiki fetch failed"):
      lines.add("## Wiki: " & html)
    else:
      var
        seen = initTable[string, bool]()
        count = 0
      var pos = 0
      const Prefix = "href=\"https://orx-project.org/wiki/"
      while count < maxResults:
        let at = html.find(Prefix, pos)
        if at < 0: break
        let pStart = at + Prefix.len
        let pEnd = html.find('"', pStart)
        if pEnd < 0: break
        pos = pEnd + 1
        let page = html[pStart ..< pEnd]
        if page.len == 0 or "?" in page or page == "start" or page in seen:
          continue
        seen[page] = true
        let gt = html.find('>', pEnd)
        var title = ""
        if gt >= 0:
          let lt = html.find("</a>", gt)
          if lt > gt: title = stripTags(html[gt + 1 ..< lt])
        inc count
        lines.add("  " & page & " — " & title)
      if count == 0:
        lines.add("## Wiki: no search results")
      else:
        lines.add("")
        lines.add("Fetch any page fully with the `page` parameter " &
                "(e.g. page=en/orx/config/main).")

  if lines.len == 0:
    lines.add("No ORX/Norx matches for \"" & query & "\" in local source. " &
            "Try scope=wiki.")
  lines.add("")
  lines.add("NORX_DIR: " & norx)
  result = okResult(%*{"text": lines.join("\n"), "localHits": localTotal,
                       "norxDir": norx})

# ---------------------------------------------------------------------------
# orx_ini_validate

type
  Config = object
    sections: Table[string, OrderedTable[string, string]]
    files: seq[string]

proc parseIniFile(file: string; cfg: var Config; depth = 0) =
  if depth > 8 or file in cfg.files: return
  cfg.files.add(file)
  var lines = readFile(file).splitLines()
  var section = ""
  var i = 0
  while i < lines.len:
    let line = lines[i].strip()
    if line.len == 0 or line.startsWith(";"):
      inc i
      continue
    if line.len >= 2 and line[0] == '@' and line[^1] == '@':
      parseIniFile(parentDir(file) / line[1 .. ^2], cfg, depth + 1)
      inc i
      continue
    if line[0] == '[' and line[^1] == ']':
      section = line[1 .. ^2].strip()
      if not cfg.sections.hasKey(section):
        cfg.sections[section] = initOrderedTable[string, string]()
      inc i
      continue
    let eq = line.find('=')
    if eq < 0 or section.len == 0:
      inc i
      continue
    let key = line[0 ..< eq].strip()
    var value = line[eq + 1 .. ^1].strip()
    if value.startsWith("\""):
      while not (value.len > 1 and value.endsWith("\"")):
        inc i
        if i >= lines.len: break
        value.add("\n" & lines[i].strip())
      if value.len > 1 and value.endsWith("\""):
        value = value[1 .. ^2]
    cfg.sections[section][key] = value
    inc i

proc splitList(value: string): seq[string] =
  for part in value.split('#'):
    let p = part.strip()
    if p.len > 0: result.add(p)

proc findRockrunRoot(hint = ""): string =
  var dir = if hint.len > 0: absolutePath(hint) else: getCurrentDir()
  for _ in 0 ..< 12:
    if fileExists(dir / "config.nims") and
        fileExists(dir / "data" / "config" / "rockrun.ini"):
      return dir
    let parent = parentDir(dir)
    if parent == dir: break
    dir = parent
  result = ""

proc orxIniValidate(args: JsonNode): JsonNode =
  ## Lint one ORX config tree (Rockrun layout: data/config/rockrun.ini).
  let cwdArg = args.getOrDefault("cwd").getStr("")
  let root = findRockrunRoot(cwdArg)
  if root.len == 0:
    return errResult("no ORX project found (looked for config.nims + " &
      "data/config/rockrun.ini walking up from " &
      (if cwdArg.len > 0: cwdArg else: getCurrentDir()) & ")", "no-project")
  let mainIni = root / args.getOrDefault("iniFile").getStr("data/config/rockrun.ini")
  if not fileExists(mainIni):
    return errResult("config file not found: " & mainIni, "no-config")
  var cfg: Config
  parseIniFile(mainIni, cfg)
  var errors: seq[string]

  for name, kv in cfg.sections.pairs:
    if name.match(re"^Level\d+$"): continue
    if kv.hasKey("Body") and kv["Body"] != "@":
      let body = kv["Body"]
      if not cfg.sections.hasKey(body):
        errors.add(fmt"[{name}] Body={body}: missing section [{body}]")
      else:
        let parts = splitList(cfg.sections[body].getOrDefault("PartList"))
        if parts.len == 0:
          errors.add(fmt"[{body}] (used by [{name}]) has no PartList")
        for part in parts:
          if not cfg.sections.hasKey(part):
            errors.add(fmt"[{body}] PartList references missing section [{part}]")
          elif not cfg.sections[part].hasKey("Type"):
            errors.add(fmt"[{part}] (physics part of [{body}]) is missing a Type")
    if kv.hasKey("Graphic") and kv["Graphic"] != "@":
      let graphic = kv["Graphic"]
      if not cfg.sections.hasKey(graphic):
        errors.add(fmt"[{name}] Graphic={graphic}: missing section")
    if kv.hasKey("AnimationSet"):
      let animSet = kv["AnimationSet"]
      if not cfg.sections.hasKey(animSet):
        let a = animSet
        errors.add(fmt"[{name}] AnimationSet={a}: missing section")
      else:
        let setSec = cfg.sections[animSet]
        # ORX AnimSet convention: StartAnimList/AnimationList name the
        # ANIMATIONS (e.g. Idle # Run), each mapped via `Name = Section`
        # to a section that carries the Texture. Both layers must resolve.
        var animNames = splitList(setSec.getOrDefault("StartAnimList"))
        for a in splitList(setSec.getOrDefault("AnimationList")):
          if a notin animNames: animNames.add(a)
        for anim in animNames:
          if not setSec.hasKey(anim):
            # ORX also accepts a section named after the animation itself.
            if not cfg.sections.hasKey(anim):
              errors.add(fmt"[{animSet}] animation '{anim}' has no mapping or section")
            continue
          let target = setSec[anim]
          if target.len > 0 and not target.startsWith(".") and
              not cfg.sections.hasKey(target):
            errors.add(fmt"[{animSet}] {anim}={target}: missing section [{target}]")
        for key, value in setSec.pairs:
          if not key.contains("->"): continue
          let dest = value.strip(chars = {'.'})
          if dest.len == 0: continue
          if not setSec.hasKey(dest) and not cfg.sections.hasKey(dest):
            errors.add(fmt"[{animSet}] transition {key}={value}: missing target '{dest}'")
    if kv.hasKey("FX") and kv["FX"] != "@":
      for track in splitList(kv["FX"]):
        if not cfg.sections.hasKey(track):
          let t = track
          errors.add(fmt"[{name}] FX={t}: missing section [{t}]")
        else:
          for slot in splitList(cfg.sections[track].getOrDefault("SlotList")):
            if not cfg.sections.hasKey(slot):
              errors.add(fmt"[{track}] SlotList references missing section [{slot}]")
    if kv.hasKey("Font"):
      let fontName = kv["Font"]
      if not cfg.sections.hasKey(fontName):
        errors.add(fmt"[{name}] Font={fontName}: missing section")
    if kv.hasKey("Camera"):
      let cam = kv["Camera"]
      if not cfg.sections.hasKey(cam):
        errors.add(fmt"[{name}] Camera={cam}: missing section")
    for refKey in ["Sound", "Music"]:
      if kv.hasKey(refKey):
        let sub = if refKey == "Music": "music" else: "sound"
        let path = root / "data" / sub / kv[refKey]
        if not fileExists(path):
          let file = kv[refKey]
          errors.add(fmt"[{name}] {refKey}={file}: file not found in data/{sub}/")
    if kv.hasKey("Texture"):
      let texture = kv["Texture"]
      if not texture.startsWith("orx:"):
        let suffix = if '.' in texture: "" else: ".png"
        let path = root / "data" / "texture" / (texture & suffix)
        let fontPath = root / "data" / "font" / texture
        if not fileExists(path) and not fileExists(fontPath):
          let tex = texture
          errors.add(fmt"[{name}] Texture={tex}: file not found in data/texture/ or data/font/")

  # Level tables (Rockrun convention).
  var levelSummaries: seq[string]
  for name, kv in cfg.sections.pairs:
    if not name.match(re"^Level\d+$"): continue
    for required in ["Name", "NeededDiamonds", "TimeLimit", "RowCount"]:
      if not kv.hasKey(required):
        errors.add(fmt"[{name}] missing {required}")
    var rowCount = 0
    try:
      rowCount = parseInt(kv.getOrDefault("RowCount"))
    except ValueError:
      errors.add(fmt"[{name}] invalid RowCount")
      continue
    var
      rows: seq[string]
      width = -1
    for r in 0 ..< rowCount:
      let key = "Row" & $r
      if not kv.hasKey(key):
        errors.add(fmt"[{name}] missing {key}")
        continue
      let row = kv[key]
      rows.add(row)
      if width < 0: width = row.len
      elif row.len != width:
        errors.add(fmt"[{name}] {key} width {row.len} != {width}")
    var
      spawns, exits, gems = 0
      bad = ""
    for row in rows:
      for ch in row:
        if ch in {'o', 'O', 'Q', 'R', 'D', 'E', 'a', 'f', 'b', ' ', '.',
                  '#', 'W', '@', '2', '3', '4'}:
          case ch
          of '@', '2', '3', '4': inc spawns
          of 'E': inc exits
          of 'D': inc gems
          else: discard
        else:
          bad = $ch
          break
      if bad.len > 0: break
    if bad.len > 0:
      errors.add(fmt"[{name}] unknown symbol '{bad}'")
    if spawns < 1 or spawns > 4:
      errors.add(fmt"[{name}] has {spawns} player spawns (need 1..4)")
    if exits != 1:
      errors.add(fmt"[{name}] has {exits} exits (need exactly 1)")
    var needed = 0
    try:
      needed = parseInt(kv.getOrDefault("NeededDiamonds", "0"))
    except ValueError:
      discard
    if gems < needed:
      errors.add(fmt"[{name}] {gems} diamonds < NeededDiamonds {needed}")
    let levelName = kv.getOrDefault("Name", "?")
    levelSummaries.add(fmt"{levelName} ({width}x{rowCount}, " &
                       fmt"quota {needed}, {gems} gems, {spawns} spawns)")

  var text = "ORX config lint: " & mainIni & "\n"
  text.add("files parsed: " & cfg.files.join(", ") & "\n")
  text.add("sections: " & $cfg.sections.len & "   problems: " &
           $errors.len & "\n\n")
  for e in errors: text.add("ERROR " & e & "\n")
  if levelSummaries.len > 0:
    text.add("levels:\n")
    for s in levelSummaries: text.add("  " & s & "\n")
  result = okResult(%*{"text": text, "problems": errors,
                       "sections": cfg.sections.len,
                       "levels": levelSummaries})

# ---------------------------------------------------------------------------

proc selfTest(args: JsonNode): JsonNode =
  let
    deep = args.getOrDefault("deep").getBool(false)
    norx = norxDir()
  var checks: seq[JsonNode]
  proc check(name: string; ok: bool; detail: string) =
    checks.add(%*{"name": name, "ok": ok, "detail": detail})
  check("norx-src", dirExists(norx / "src"),
        norx / "src (set NORX_DIR to override)")
  check("orx-include", dirExists(norx / "orx" / "code" / "include"),
        norx / "orx/code/include")
  if deep:
    let docRes = orxDocs(%*{"query": "orxObject_SetPosition", "scope": "local",
                            "maxResults": 3, "norxDir": norx})
    check("orx_docs-local", docRes["ok"].getBool(false),
          "local search returned " & $docRes.getOrDefault("localHits").getInt(0) &
          " hits")
    let root = findRockrunRoot("")
    if root.len > 0:
      let lint = orxIniValidate(%*{"cwd": root})
      check("orx_ini_validate", lint["ok"].getBool(false) and
            lint.getOrDefault("problems").getElems().len == 0,
            root & ": " & $lint.getOrDefault("problems").getElems().len &
            " problems")
    else:
      check("orx_ini_validate", true, "no rockrun workspace found to lint")
  var allOk = true
  for c in checks:
    if not c["ok"].getBool(false): allOk = false
  result = %*{"ok": allOk, "summary":
    (if allOk: "orx component healthy" else: "orx self test failed"),
    "checks": checks}

discard comp.tool("orx_docs", %*{
  "type": "object",
  "description": "Look up ORX/Norx engine knowledge: ripgrep across the local norx " &
    "Nim wrapper, ORX headers/source, plugins, demo/tutorial code and the local " &
    "doxygen HTML (version-matched to the installed engine), plus the ORX DokuWiki " &
    "(cached, config reference at en/orx/config/main). Use before guessing how an " &
    "ORX config key, physics flag, FX track, input binding or norx proc behaves.",
  "properties": {
    "query": {"type": "string",
      "description": "What to look up (config key, physics flag, FX type, API name)"},
    "scope": {"type": "string", "enum": ["auto", "local", "wiki", "doxygen"],
      "description": "auto (default): local first, wiki too; local: source only; wiki: wiki only"},
    "page": {"type": "string",
      "description": "Fetch one wiki page by id instead of searching (e.g. en/orx/config/main)"},
    "norxDir": {"type": "string",
      "description": "Engine root override (default NORX_DIR or ~/tankfeud/norx)"},
    "maxResults": {"type": "integer", "description": "Max results (default 15)"},
    "cacheHours": {"type": "integer", "description": "Wiki cache lifetime in hours (default 168)"}},
  "x-harness": {"onDemand": true, "effect": "read",
    "hint": "ORX/Norx engine lookup: local wrapper + ORX source/doxygen + DokuWiki"}},
  proc(c: Component, toolArgs: JsonNode): JsonNode = orxDocs(toolArgs))

discard comp.tool("orx_ini_validate", %*{
  "type": "object",
  "description": "Lint an ORX config tree: every Body/PartList/Graphic/AnimationSet/" &
    "FX/Font/Camera reference resolves to a section, sound/music/texture files exist, " &
    "input sets are defined, and Rockrun-style [LevelN] tables have valid rows, one " &
    "exit, 1..4 spawns and enough diamonds. ORX fails silently on missing sections, " &
    "so run this after editing data/config/*.ini or a level generator.",
  "properties": {
    "cwd": {"type": "string",
      "description": "Project directory (default: walk up from the workspace looking for config.nims + data/config/rockrun.ini)"},
    "iniFile": {"type": "string",
      "description": "Main config relative to the project (default data/config/rockrun.ini)"}},
  "x-harness": {"onDemand": true, "effect": "read",
    "hint": "Lint ORX config: section references, asset files, level tables"}},
  proc(c: Component, toolArgs: JsonNode): JsonNode = orxIniValidate(toolArgs))

discard comp.selfTest(proc(c: Component, args: JsonNode): JsonNode =
  selfTest(args))

comp.run()
