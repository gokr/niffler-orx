## orx — ORX/Norx game-development companion for Niffler.
##
## Static project/config inspection, local engine lookup and optional live debugging.
##
## Why this exists: ORX fails SILENTLY on a missing section or a mistyped
## config key (the object just never spawns or renders), and the norx
## wrapper is generated from the C headers, so the answer to "does X
## behave like this?" is almost always in the local source tree — not in a
## guess.
##
## Project paths and SDK discovery live in project.nim.
## Optional orx_live / orx_eval use a running game's orxMCPBridge.
##
## selftest: quick mode reports discovered SDKs; deep mode also validates the
## provided project (errors are returned, never executed).

import std/[json, os, re, strutils, tables, times, uri]
import std/tables as tbl
import std/httpclient
import niffler/sdk
import ./[live, visual, timeline, iniindex, bindings, dependencies, configdiff, scenario, launch, project, validate]

let comp = newComponent("orx", "0.12.0")

const
  WikiBase = "https://orx-project.org/wiki"
  UserAgent = "niffler-orx/0.12.0"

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
    engine = enginePaths(args)
    norx = engine.norx
    code = engine.code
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
    return okResult(%*{"text": lines.join("\n"), "norxDir": norx, "orxDir": code})

  var dirs: seq[(string, string)]
  if norx.len > 0: dirs.add ("norx wrapper", wrapperDir(norx))
  if code.len > 0:
    dirs.add @[("orx include", code / "include"), ("orx source", code / "src"),
      ("orx plugins", code / "plugins"), ("orx demo/tutorial", code / "demo"),
      ("orx tutorial", code.parentDir / "tutorial"),
      ("orx doxygen", code.parentDir / "doc/html")]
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
        lines.add("  " & relativePath(hit.file, dir) & ":" &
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
                       "norxDir": norx, "orxDir": code})

# ---------------------------------------------------------------------------
# Convert malformed descriptors and ambiguous discovery to tool errors.
template projectResult(body: untyped): JsonNode =
  try: body
  except CatchableError as e: errResult(e.msg, "project-error")

proc selfTest(args: JsonNode): JsonNode =
  let engine = enginePaths(args)
  result = %*{"ok": true, "norxDir": engine.norx, "orxDir": engine.code,
              "summary": "Project tools available; discovered SDKs are optional"}
  if args{"deep"}.getBool:
    let lint = projectResult(validateProject(args))
    result["lint"] = lint
    if lint{"ok"}.getBool:
      result["ok"] = %(lint["problems"].len == 0)
    elif args.hasKey("cwd") or args.hasKey("iniFile"):
      result["ok"] = %false

discard comp.tool("orx_project", %*{
  "type": "object", "description": "Discover an ORX project without executing project code. Show entry INI, asset roots, SDK locations and available launch profile names.",
  "properties": {"cwd": {"type": "string"}, "iniFile": {"type": "string"}},
  "x-harness": {"onDemand": true, "effect": "read", "workspace": {"cwdField": "cwd"}}},
  proc(c: Component, args: JsonNode): JsonNode = projectResult(describeProject(args)))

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
      "description": "Norx checkout or package directory"},
    "cwd": {"type": "string"},
    "maxResults": {"type": "integer", "description": "Max results (default 15)"},
    "cacheHours": {"type": "integer", "description": "Wiki cache lifetime in hours (default 168)"}},
  "x-harness": {"onDemand": true, "effect": "read",
    "workspace": {"cwdField": "cwd", "pathFields": ["norxDir"]},
    "hint": "ORX/Norx engine lookup: local wrapper + ORX source/doxygen + DokuWiki"}},
  proc(c: Component, toolArgs: JsonNode): JsonNode = projectResult(orxDocs(toolArgs)))

discard comp.tool("orx_ini_validate", %*{
  "type": "object",
  "description": "Lint ORX references and assets. Discover the entry INI or specify iniFile relative to cwd.",
  "properties": {"cwd": {"type": "string"}, "iniFile": {"type": "string"}},
  "x-harness": {"onDemand": true, "effect": "read", "workspace": {"cwdField": "cwd"},
    "hint": "Lint ORX section references and assets"}},
  proc(c: Component, args: JsonNode): JsonNode = projectResult(validateProject(args)))

discard comp.tool("orx_explain", %*{
  "type": "object", "required": ["section"],
  "description": "Explain a section in a project's main ORX INI. Follows includes (relative, root, and [Resource] Config storages), explicit and Config.DefaultParent implicit parents, section clears, block values, list continuation, random ranges and local @ indirection. Returns literal values with file/line origins; inherited values report their resolved target. Conditional includes and command lines are listed under unsupported, never executed. Check problems, warnings and unsupported before relying on results.",
  "properties": {
    "cwd": {"type": "string"}, "iniFile": {"type": "string", "description": "Optional entry INI relative to cwd or absolute"},
    "section": {"type": "string"}, "key": {"type": "string", "description": "Optional exact key"}},
  "x-harness": {"onDemand": true, "effect": "read", "workspace": {"cwdField": "cwd"},
    "hint": "Explain ORX config inheritance and source locations"}},
  proc(c: Component, args: JsonNode): JsonNode =
    projectResult(loadConfig(discoverProject(args).ini).explain(args{"section"}.getStr, args{"key"}.getStr)))

discard comp.tool("orx_graph", %*{
  "type": "object", "required": ["section"],
  "description": "Trace effective ORX dependencies breadth-first, including physics masks, child objects, animation aliases and assets. Returns source lines; heuristic links need verification. Missing sections have defined=false.",
  "properties": {
    "cwd": {"type": "string"}, "iniFile": {"type": "string", "description": "Project entry INI"}, "section": {"type": "string"},
    "depth": {"type": "integer", "minimum": 1, "maximum": 8, "description": "Default 3"},
    "limit": {"type": "integer", "minimum": 1, "maximum": 300, "description": "Max edges (default 80)"}},
  "x-harness": {"onDemand": true, "effect": "read", "workspace": {"cwdField": "cwd"},
    "hint": "Trace ORX object, physics, animation and asset dependencies"}},
  proc(c: Component, args: JsonNode): JsonNode =
    projectResult(loadConfig(discoverProject(args).ini).graph(args{"section"}.getStr,
      args{"depth"}.getInt(3), args{"limit"}.getInt(80))))

discard comp.tool("orx_references", %*{
  "type": "object", "required": ["target"],
  "description": "Find direct effective config references to an exact ORX section (default) or literal asset name. For section lookups supply nimDir to also find likely literal Nim CreateFromConfig calls. Static subset, not proof of no usage.",
  "properties": {
    "cwd": {"type": "string"}, "iniFile": {"type": "string", "description": "Project entry INI"}, "target": {"type": "string"},
    "kind": {"type": "string", "enum": ["section", "asset"]},
    "nimDir": {"type": "string", "description": "Optional Nim source tree"},
    "limit": {"type": "integer", "minimum": 1, "maximum": 300, "description": "Max hits (default 80)"}},
  "x-harness": {"onDemand": true, "effect": "read", "workspace": {"cwdField": "cwd", "pathFields": ["nimDir"]},
    "hint": "Find ORX section and asset references, including Nim creation sites"}},
  proc(c: Component, args: JsonNode): JsonNode =
    projectResult(loadConfig(discoverProject(args).ini).references(args{"target"}.getStr,
      args{"kind"}.getStr("section"), absoluteFrom(directory(args), args{"nimDir"}.getStr),
      args{"limit"}.getInt(80))))

discard comp.tool("norx_api", %*{
  "type": "object", "required": ["symbol"],
  "description": "Look up generated Norx procs by Nim or ORX C name, callbacks, enums and flags. Use details for local C declarations, docs, implementation locations and possible Nim examples. Related Nim matches are not type-checked.",
  "properties": {"cwd": {"type": "string"}, "symbol": {"type": "string"}, "norxDir": {"type": "string"},
    "details": {"type": "boolean", "description": "Include engine sources and examples for procedures (default false)"},
    "limit": {"type": "integer", "minimum": 1, "maximum": 100}},
  "x-harness": {"onDemand": true, "effect": "read", "workspace": {"cwdField": "cwd", "pathFields": ["norxDir"]},
    "hint": "Map Norx signatures to ORX C symbols or vice versa"}},
  proc(c: Component, args: JsonNode): JsonNode =
    projectResult:
      let engine = enginePaths(args)
      apiLookup(engine.norx, args{"symbol"}.getStr, args{"limit"}.getInt(20), args{"details"}.getBool, engine.code))

discard comp.tool("orx_ready", %*{
  "type":"object", "description":"Wait for two advancing bridge frames. Require launchId from orx_launch or absolute cwd for manual games. Optionally require exact engine version.",
  "properties":{"launchId":{"type":"string"}, "cwd":{"type":"string"}, "version":{"type":"string"},
    "seed":{"type":"integer"}, "port":{"type":"integer","minimum":1,"maximum":65535},
    "timeoutMs":{"type":"integer","minimum":1,"maximum":30000}},
  "x-harness":{"onDemand":true,"effect":"read","timeoutMs":35000,"workspace":{"pathFields":["cwd"]}}},
  proc(c: Component, args: JsonNode): JsonNode = ready(args))

discard comp.tool("orx_scenario", %*{
  "type": "object", "required": ["steps"],
  "description": "Run up to 32 approved steps against a running game: action {name, params} from orx_live actions; eval {command, allowFailure}; wait {ms}; press {name, value?}; release {name}; tap {name, value?, ms}; assert/assertObject {name or filter, op, value}; waitFor {name/filter, op, value, timeoutMs}; assertLogs {contains/notContains} since start. Input actions need the Nim bridge and are released when the scenario ends or disconnects; other state changes are not rolled back. Fails fast with evidence.",
  "properties": {"launchId":{"type":"string","description":"Require this launch before executing steps"},
    "port":{"type":"integer","minimum":1,"maximum":65535,"description":"Bridge port override (default ORX_MCP_PORT)"},
    "seed":{"type":"integer","description":"Require the game to report this seed"},
    "screenshotOnFailure":{"type":"boolean","description":"Request Screenshot.Capture after a failed step (writes a game-side file)"},
    "steps": {"type": "array", "minItems": 1, "maxItems": 32,
    "items": {"type": "object", "properties": {
      "do": {"type": "string", "enum": ["action", "eval", "wait", "waitFrames", "step", "press", "release", "tap", "assert", "assertObject", "waitFor", "assertLogs"]},
      "command": {"type": "string"}, "ms": {"type": "integer", "minimum": 0, "maximum": 10000},
      "frames": {"type": "integer", "minimum": 1, "maximum": 600, "description": "waitFrames or step count"},
      "dt": {"type": "number", "description": "Fixed step size in seconds for step (0 < dt <= 0.1)"},
      "name": {"type": "string"}, "filter": {"type": "string"},
      "op": {"type": "string", "enum": ["eq", "ne", "gt", "gte", "lt", "lte"]},
      "value": {}, "timeoutMs": {"type": "integer", "minimum": 1, "maximum": 10000},
      "params": {"type":"object"}, "allowFailure": {"type": "boolean"},
      "contains": {"type": "string"}, "notContains": {"type": "string"}},
      "required": ["do"]}}},
  "x-harness": {"onDemand": true, "approval": "always", "effect": "write", "timeoutMs": 45000,
    "hint": "Run a bounded approved scenario with live assertions and evidence"}},
  proc(c: Component, args: JsonNode): JsonNode = scenario(args))

discard comp.tool("orx_config_diff", %*{
  "type": "object", "required": ["section"],
  "description": "Compare one ORX section's own literal keys and parent on disk vs the running game (bundled RAWKEYS bridge). Own literal keys are normalized like ORX's raw values (list separators, blocks, local @ values kept literal). Reports changed, disk-only and live-only entries with disk origins. Check problems and compare parent sections separately. Does not reload or evaluate config.",
  "properties": {
    "cwd": {"type": "string"}, "iniFile": {"type": "string", "description": "Project entry INI"}, "section": {"type": "string"},
    "limit": {"type": "integer", "minimum": 1, "maximum": 200, "description": "Max differences (default 40)"}},
  "x-harness": {"onDemand": true, "effect": "read", "timeoutMs": 12000,
    "workspace": {"cwdField": "cwd"}, "hint": "Compare disk and live ORX config without evaluating commands"}},
  proc(c: Component, args: JsonNode): JsonNode = projectResult(configDiff(args)))

discard comp.tool("orx_live", %*{
  "type": "object", "required": ["view"],
  "description": "Inspect a local running ORX/Norx game with orxMCPBridge. Start with status. " &
    "Use objects for GUIDs, commands for prototypes, section for own literal keys + parent " &
    "(requires bundled RAWKEYS bridge), watches for embedded Nim state by name prefix, profile for frame-time percentiles, geometry for viewport/body/bound snapshots. Logs return newest entries; reuse lastSeq as since. Use view=trace action=read since=N generation=G [type=object|physics|anim|sound|config|input|clock|watch] to poll bounded engine events; control capture with orx_trace.",
  "properties": {
    "view": {"type": "string", "enum": ["status", "objects", "commands", "sections", "section", "logs", "watches", "actions", "steps", "trace", "profile", "geometry"]},
    "launchId":{"type":"string"}, "port":{"type":"integer","minimum":1,"maximum":65535}, "seed":{"type":"integer"}, "filter": {"type": "string", "description": "Object substring, command/action/watch/section prefix or exact section"},
    "action": {"type": "string", "enum": ["status", "read"], "description": "For trace: status or read"},
    "type": {"type": "string", "description": "For trace read: object, physics, anim, sound, config, input, clock or watch"},
    "generation": {"type": "integer", "description": "For trace read: prior generation (0 on first read); mismatch flags reset"},
    "since": {"type": "integer", "minimum": 0},
    "offset": {"type": "integer", "minimum": 0, "description": "Skip rows for objects, commands or sections"},
    "limit": {"type": "integer", "minimum": 1, "maximum": 200, "description": "Rows (default 40)"}},
  "x-harness": {"onDemand": true, "effect": "read", "timeoutMs": 12000,
    "hint": "Inspect running ORX game: status, objects, config, commands, logs and sampled events"}},
  proc(c: Component, toolArgs: JsonNode): JsonNode =
    if toolArgs{"view"}.getStr == "trace" and toolArgs{"action"}.getStr("status") notin ["status", "read"]:
      return errResult("Use orx_trace to control capture")
    live(toolArgs))

discard comp.tool("orx_launch", %*{
  "type": "object", "required": ["profile", "cwd"],
  "description": "Launch a prebuilt game (profile game, explicit executable and args), or a named .niffler/orx.json profile via session-approved background bash. Optional build:true runs the profile build first. Verify status.cwd before interaction. Never put secrets in arguments.",
  "properties": {
    "profile": {"type": "string"}, "cwd": {"type": "string"},
    "build": {"type": "boolean"}, "readyMs":{"type":"integer","minimum":0,"maximum":30000,"description":"Opt in to launchId, game cwd and advancing frame check (new Nim bridge)"},
    "executable": {"type": "string"}, "args": {"type": "array", "maxItems": 64, "items": {"type": "string"}},
    "seed":{"type":"integer","minimum":0,"maximum":2147483647}, "port":{"type":"integer","minimum":1,"maximum":65535},
    "timeoutSec": {"type": "integer", "minimum": 1, "maximum": 3600}},
  "x-harness": {"onDemand": true, "effect": "write", "sessionContext": true,
    "workspace": {"cwdField": "cwd"}, "timeoutMs": 155000,
    "hint": "Launch an ORX game or named project profile via approved bash"}},
  proc(c: Component, args: JsonNode): JsonNode = launch(c, args))

discard comp.tool("orx_trace", %*{
  "type": "object", "required": ["action"],
  "description": "Control opt-in bounded ORX event capture: on, off, clear or measure. Capture copies scalar GUIDs, names, types, frame/time and contact positions into a 1024-entry ring; no pointers retained. Read events with orx_live view=trace action=read, or summarize them with orx_timeline. Reset generation after off/on or clear. `measure` resets the ring and samples bridge ping latency with capture off and on, compares them, then restores the previous capture state; the delta is a rough local estimate, not a benchmark.",
  "properties": {"action": {"type": "string", "enum": ["on", "off", "clear", "measure"]},
    "watches":{"type":"array","maxItems":8,"items":{"type":"string"},"description":"on only: exact registered names to sample each tick, emitting changes only"},
    "seed":{"type":"integer"},
    "samples": {"type": "integer", "minimum": 4, "maximum": 60, "description": "For measure: pings per state (default 12)"},
    "port": {"type": "integer", "minimum": 1, "maximum": 65535},
    "launchId": {"type": "string"}},
  "x-harness": {"onDemand": true, "effect": "write", "timeoutMs": 20000,
    "hint": "Enable, disable, clear or measure overhead of bounded ORX event capture"}},
  proc(c: Component, args: JsonNode): JsonNode =
    if args{"action"}.getStr == "measure": traceMeasure(args)
    else:
      let request = args.copy
      request["view"] = %"trace"
      live(request))

discard comp.tool("orx_timeline", %*{
  "type": "object",
  "description": "Summarize the opt-in trace ring as a compact per-object timeline: first/last frame, event counts and up to 40 events per GUID, with names taken from object events and physics contact details. Pages the whole ring. Contacts are recorded on both sides; it only orders recorded events and never infers causality. timeline interleaves up to 80 events including global watch changes; continue with nextSeq. Enable capture first with orx_trace.",
  "properties": {
    "port": {"type": "integer", "minimum": 1, "maximum": 65535},
    "launchId": {"type": "string"}, "seed": {"type": "integer"},
    "filter": {"type": "string", "description": "Substring of the object name or GUID"},
    "limit": {"type": "integer", "minimum": 1, "maximum": 30, "description": "Max objects (default 8)"},
    "since": {"type": "integer", "minimum": 0},
    "generation": {"type": "integer", "description": "Prior trace generation; mismatch flags reset"}},
  "x-harness": {"onDemand": true, "effect": "read", "timeoutMs": 15000,
    "hint": "Summarize traced ORX events into a compact per-object timeline"}},
  proc(c: Component, toolArgs: JsonNode): JsonNode = timeline(toolArgs))

discard comp.tool("orx_visual", %*{
  "type":"object", "required":["action","cwd"],
  "description":"Capture a screenshot (optionally with physics/bounds/viewport overlays), compare two local PNG/TGA images with tolerance and mask, tile frames into a contact sheet, or redraw a saved screenshot with ORX geometry. Writes unique PNG and JSON files in cwd. Comparison reports passed separately from ok. Requires Python 3 and Pillow.",
  "properties":{
    "action":{"type":"string","enum":["capture","compare","sheet","overlay"]}, "cwd":{"type":"string"},
    "launchId":{"type":"string"}, "port":{"type":"integer","minimum":1,"maximum":65535},
    "baseline":{"type":"string"}, "actual":{"type":"string"}, "mask":{"type":"string"},
    "tolerance":{"type":"integer","minimum":0,"maximum":255,"description":"Maximum RGB channel error per pixel"},
    "maxChanged":{"type":"integer","minimum":0,"description":"Allowed pixels over tolerance (default 0)"},
    "overlay":{"type":"object","description":"capture only: {bodies, bounds, viewports, labels} booleans (default off)"},
    "source":{"type":"string","description":"overlay: local screenshot filename"},
    "viewports":{"type":"boolean", "description":"overlay: draw viewport boxes and camera marker (default true)"},
    "bounds":{"type":"boolean", "description":"overlay: draw object bounding boxes (default true)"},
    "labels":{"type":"boolean", "description":"overlay/sheet: draw names (overlay default false, sheet true)"},
    "frames":{"type":"array","maximum":64,"items":{"type":"string"},"description":"sheet: local image filenames in order"},
    "columns":{"type":"integer","minimum":1,"description":"sheet: columns (default up to 4)"}},
  "x-harness":{"onDemand":true,"approval":"always","effect":"write","timeoutMs":25000,
    "workspace":{"cwdField":"cwd"}, "writes":{"paths":["cwd"]},
    "hint":"Capture a game image, compare screenshots, build a contact sheet or overlay geometry"}},
  proc(c: Component, args: JsonNode): JsonNode = visual(args))

discard comp.tool("orx_profile", %*{
  "type":"object",
  "description":"Sample frame-time percentiles (p50/p95/p99/min/max/mean), fps, recent frame times, live structure counts, ORX memory usage per type, and optionally top ORX profiler subsystem markers (markers:true, profiler-enabled debug builds). Optional reset clears the sampling window first. Frame times come from bridge ticks on the game thread; markers come from ORX's own profiler for the last frame.",
  "properties":{
    "launchId":{"type":"string"}, "port":{"type":"integer","minimum":1,"maximum":65535},
    "reset":{"type":"boolean","description":"Clear the sampling window before reporting (default false)"},
    "markers":{"type":"boolean","description":"Also report top ORX profiler subsystem markers for the last frame (debug builds, default false)"}},
  "x-harness":{"onDemand":true,"effect":"read","timeoutMs":12000,
    "hint":"Sample frame-time percentiles and structure counts from a running game"}},
  proc(c: Component, args: JsonNode): JsonNode = profile(args))

discard comp.tool("orx_eval", %*{
  "type": "object", "required": ["commands"],
  "description": "Run ordered ORX console commands in a local debug game. Can change game state and files. " &
    "Stops on bridge error, no rollback. Standalone ^ inserts previous hex GUID only. " &
    "Example: Object.Create Bullet then Object.SetPosition ^ (0, 50, 0). Screenshot.Capture " &
    "returns a path relative to status.cwd; wait for rendering before reading it.",
  "properties": {"launchId":{"type":"string"}, "seed":{"type":"integer"}, "port":{"type":"integer","minimum":1,"maximum":65535}, "commands": {"type": "array", "minItems": 1, "maxItems": 16,
    "items": {"type": "string"}}},
  "x-harness": {"onDemand": true, "approval": "always", "effect": "write", "timeoutMs": 12000,
    "hint": "Drive a local ORX game: console commands, config changes, spawn, screenshot"}},
  proc(c: Component, toolArgs: JsonNode): JsonNode = live(toolArgs, execute = true))

discard comp.selfTest(proc(c: Component, args: JsonNode): JsonNode =
  projectResult(selfTest(args)))

comp.run()
