## Static subset of ORX config. Keep provenance separate from effective values.
## Models ORX's literal features: includes (with resource storage fallback),
## explicit and default parents, section clears, block values, list
## continuation and local `@` inheritance. Constructs that require executing a
## command (conditional includes, command lines) are reported in `unsupported`
## instead of being evaluated. Verified against ORX 1.17-dev raw values.
import std/[json, os, strutils, tables]

type
  Origin = object
    file, section: string
    line: int
    append: bool
  Setting = object
    value: string
    normalized: string # ORX's restored literal (list separators without padding)
    origins: seq[Origin]
    chunks: seq[string] # one literal per assignment, including inherited appends
    quoted: bool
  Settings = OrderedTable[string, Setting]
  Config* = object
    files*, problems*, unsupported*, warnings*: seq[string]
    sections*: OrderedTable[string, OrderedTable[string, string]]
    own: Table[string, Settings]
    effective: Table[string, Settings]
    parents: Table[string, string]
    parentSites: Table[string, Origin]
    noDefault: Table[string, bool]
    invalid: Table[string, bool]
    defaultParent*: string
    rootDir: string

proc restoredLiteral(value: string; quoted: bool): string =
  ## ORX restores list delimiters without surrounding whitespace and stores a
  ## trailing empty list element (`X ##`) as a single trailing '#'.
  if quoted or value.startsWith("%") or value.startsWith("@"): return value
  if '#' notin value: return value
  var parts = value.split('#')
  for part in parts.mitems: part = part.strip
  result = parts.join("#")

proc merge(cfg: var Config; settings: var Settings; key: string; item: Setting) =
  if item.origins[0].append and key in settings:
    let existing = settings[key]
    # ORX refuses to append to block or inheritance values and keeps the old one.
    if existing.quoted or (existing.value.startsWith("@") and not existing.value.startsWith("@@")):
      if cfg.unsupported.len < 60:
        let site = item.origins[0]
        cfg.unsupported.add(site.file & ":" & $site.line &
          ": append to block or inheritance value ignored for key " & key)
      return
    settings[key].value.add(" # " & item.value)
    settings[key].normalized = restoredLiteral(settings[key].value, false)
    settings[key].origins.add item.origins
    settings[key].chunks.add item.chunks
  else:
    settings[key] = item

proc localInheritance(value: string): bool =
  value.len > 0 and value[0] == '@' and not value.startsWith("@@")

proc findInclude(cfg: Config; fromFile, name: string): string =
  ## Relative to the including file first, then the main config directory and
  ## the literal storages of [Resource] Config.
  let direct = normalizedPath(fromFile.parentDir / name)
  if fileExists(direct): return direct
  let fromRoot = normalizedPath(cfg.rootDir / name)
  if fileExists(fromRoot): return fromRoot
  if "Resource" in cfg.own and "Config" in cfg.own["Resource"]:
    for part in cfg.own["Resource"]["Config"].value.split('#'):
      let storage = part.strip()
      if storage.len == 0 or storage[0] in {'%', '@', '$'}: continue
      let base = if storage.isAbsolute: storage else: normalizedPath(cfg.rootDir / storage)
      if dirExists(base):
        let candidate = normalizedPath(base / name)
        if fileExists(candidate): return candidate

proc parse(cfg: var Config; file: string; stack: var seq[string]) =
  if file in stack or stack.len >= 32:
    cfg.problems.add("Include cycle or depth limit: " & (stack & file).join(" -> "))
    return
  if not fileExists(file):
    cfg.problems.add("Missing include: " & file)
    return
  if cfg.files.len >= 256:
    raise newException(ValueError, "Too many config includes")
  cfg.files.add file
  stack.add file
  defer: discard stack.pop()
  var section = ""
  let lines = readFile(file).splitLines()
  var i = 0
  while i < lines.len:
    let rawLine = lines[i]
    let lineNo = i + 1
    inc i
    let stripped = rawLine.strip
    let content = stripped.split(';', 1)[0].strip()
    if content.len == 0: continue

    var header = content
    var clear = false
    if header.len > 1 and header[0] == '!':
      let rest = header[1..^1].strip()
      if rest.startsWith("["):
        clear = true
        header = rest

    if not clear and header.len > 2 and header[0] == '@' and header[^1] == '@':
      let inner = header[1..^2]
      if '?' in inner:
        if cfg.unsupported.len < 60:
          cfg.unsupported.add(file & ":" & $lineNo &
            ": conditional include not evaluated: " & header)
        continue
      let name = inner.strip()
      let target = cfg.findInclude(file, name)
      if target.len == 0:
        cfg.problems.add("Missing include: " & normalizedPath(file.parentDir / name))
      else:
        cfg.parse(target, stack)
      continue

    if header.len > 2 and header[0] == '[' and header[^1] == ']':
      let parts = header[1..^2].split('@', 1)
      section = parts[0].strip()
      if clear:
        # Clearing wipes keys; an empty section that no child names as parent
        # is deleted by ORX, which also drops its parent link.
        var protected = false
        for _, parent in cfg.parents.pairs:
          if parent == section: protected = true; break
        cfg.own[section] = initOrderedTable[string, Setting]()
        cfg.sections[section] = initOrderedTable[string, string]()
        if not protected:
          cfg.parents.del(section)
          cfg.parentSites.del(section)
          cfg.noDefault.del(section)
      elif section notin cfg.own:
        cfg.own[section] = initOrderedTable[string, Setting]()
        cfg.sections[section] = initOrderedTable[string, string]()
      if parts.len == 2:
        let parent = parts[1].strip()
        if parent == "@":
          # `[Section@@]` forces no parent, including no default parent.
          cfg.parents[section] = ""
          cfg.parentSites[section] = Origin(file: file, section: section, line: lineNo)
          cfg.noDefault[section] = true
        elif parent.len > 0:
          # `[Section@]` with no name leaves an existing parent untouched in ORX.
          cfg.parents[section] = parent
          cfg.parentSites[section] = Origin(file: file, section: section, line: lineNo)
          cfg.noDefault[section] = false
      continue

    if header.len > 0 and header[0] == '%':
      if cfg.unsupported.len < 60:
        cfg.unsupported.add(file & ":" & $lineNo & ": command line not executed: " &
          header[0..min(60, header.high)])
      continue

    if section.len == 0 or '=' notin content: continue
    let eq = rawLine.find('=')
    if eq < 0: continue
    var key = rawLine[0..<eq].strip()
    let append = key.endsWith("+")
    if append: key = key[0..^2].strip()
    if key.len == 0: continue
    let rawValue = rawLine[eq+1..^1].strip(leading = true, trailing = false)
    var value = ""
    var quoted = false
    if rawValue.startsWith("\""):
      # `""text` is not a block in ORX: the first quote is dropped and the
      # second becomes part of the value. Only a single or triple quote opens
      # block mode.
      let literalQuirk = rawValue.len >= 2 and rawValue[1] == '"' and
        (rawValue.len == 2 or rawValue[2] != '"')
      if literalQuirk:
        value = rawValue[1..^1].split(';', 1)[0].strip()
      else:
        quoted = true
        var buf = newStringOfCap(64)
        var current = rawValue
        var j = 1
        var closed = false
        while true:
          while j < current.len:
            let ch = current[j]
            if ch == '"':
              if j + 1 < current.len and current[j+1] == '"':
                buf.add '"'
                j += 2
              else:
                closed = true
                inc j
                break
            else:
              buf.add ch
              inc j
          if closed: break
          if i >= lines.len:
            cfg.problems.add(file & ":" & $lineNo & ": unterminated block")
            break
          buf.add '\n'
          current = lines[i]
          inc i
          j = 0
        value = buf
    else:
      value = rawValue.split(';', 1)[0].strip()
      # ORX's line continuation is literal: a single trailing `#` keeps the
      # value open and the following line (comments skipped) is appended
      # verbatim, even if it looks like a section header or another key.
      var swallowed: seq[int]
      var guard = 0
      while value.strip.endsWith("#") and not value.strip.endsWith("##") and guard < 256:
        inc guard
        var consumed = false
        while i < lines.len:
          let nextContent = lines[i].split(';', 1)[0].strip()
          inc i
          if nextContent.len == 0: continue
          swallowed.add (i)
          value = value.strip()[0..^2].strip() & " # " & nextContent
          consumed = true
          break
        if not consumed: break
      for firstLine in swallowed:
        let text = lines[firstLine - 1].strip()
        if text.len > 0 and (text[0] in {'[', '@', '%', '!'} or ('=' in text and not text.startsWith('"'))):
          if cfg.warnings.len < 60:
            cfg.warnings.add(file & ":" & $lineNo & ": list continuation for key " & key &
              " swallowed line " & $firstLine & " (" & text[0..min(40, text.high)] &
              "); quote multi-line text or end the list with ##")
      # `X ##` keeps an empty final element; ORX stores it as a single '#'.
      if value.strip().endsWith("##"): value = value.strip()[0..^2]
    let origin = Origin(file: file, section: section, line: lineNo, append: append)
    cfg.merge(cfg.own[section], key,
      Setting(value: value, normalized: restoredLiteral(value, quoted),
              origins: @[origin], chunks: @[value], quoted: quoted))

proc resolve(cfg: var Config; section: string; stack: var seq[string]): bool =
  if section in cfg.effective: return section notin cfg.invalid
  if section in stack or stack.len >= 64:
    cfg.problems.add("Inheritance cycle or depth limit: " & (stack & section).join(" -> "))
    return false
  stack.add section
  defer: discard stack.pop()
  var parent = cfg.parents.getOrDefault(section)
  if parent.len == 0 and cfg.defaultParent.len > 0 and section != cfg.defaultParent and
      not cfg.noDefault.getOrDefault(section):
    parent = cfg.defaultParent
  var values: Settings
  result = true
  if parent.len > 0:
    if parent notin cfg.own:
      # ORX creates an empty section for an unknown parent instead of failing.
      if cfg.warnings.len < 60:
        cfg.warnings.add("[" & section & "] parent [" & parent &
          "] is not defined; ORX creates it empty")
      cfg.own[parent] = initOrderedTable[string, Setting]()
      cfg.sections[parent] = initOrderedTable[string, string]()
    if cfg.resolve(parent, stack):
      values = cfg.effective[parent]
    else: result = false
  for key, setting in cfg.own[section]: cfg.merge(values, key, setting)
  if not result: cfg.invalid[section] = true
  cfg.effective[section] = values
  for key, setting in values: cfg.sections[section][key] = setting.value

proc loadConfig*(file: string): Config =
  var stack: seq[string]
  let main = absolutePath(file).normalizedPath
  result.rootDir = main.parentDir
  result.parse(main, stack)
  # ORX applies Config.DefaultParent after loading the base file.
  if "Config" in result.own and "DefaultParent" in result.own["Config"]:
    let raw = result.own["Config"]["DefaultParent"].value.strip()
    if raw.len > 0 and raw[0] notin {'%', '@'}:
      result.defaultParent = raw
      if raw notin result.own:
        result.own[raw] = initOrderedTable[string, Setting]()
        result.sections[raw] = initOrderedTable[string, string]()
  var pending: seq[string]
  for section in result.own.keys: pending.add section
  var cursor = 0
  while cursor < pending.len:
    let section = pending[cursor]
    inc cursor
    discard result.resolve(section, stack)
    # Auto-created parents must be resolved too, without mutating during iteration.
    for key in result.own.keys:
      if key notin pending: pending.add key

iterator assignments*(cfg: Config; section: string): tuple[key, value, owner, file: string, line: int] =
  ## Preserve the precise source of each += fragment, not just the final line.
  let parent = cfg.parents.getOrDefault(section)
  if parent.len > 0:
    let site = cfg.parentSites[section]
    yield ("@parent", parent, section, site.file, site.line)
  for key, setting in cfg.effective[section]:
    for i, site in setting.origins:
      yield (key, setting.chunks[i], site.section, site.file, site.line)

proc parentOf*(cfg: Config; section: string): string =
  ## Explicit parent only; the implicit Config.DefaultParent is reported by explain.
  cfg.parents.getOrDefault(section)

proc diskSection*(cfg: Config; section: string): JsonNode =
  ## Mirror RAWKEYS: own keys only, literal values, explicit parent only.
  ## A section without an explicit parent reports null; `[S@@]` reports "".
  if section notin cfg.own: return nil
  result = %*{"parent": nil, "keys": {}, "origins": {}}
  if section in cfg.parents and cfg.parents[section].len > 0:
    result["parent"] = %cfg.parents[section]
  elif cfg.noDefault.getOrDefault(section):
    result["parent"] = %""
  if section in cfg.parentSites: result["parentOrigin"] = %cfg.parentSites[section]
  for key in cfg.own[section].keys:
    let item = cfg.effective[section][key]
    result["keys"][key] = %item.normalized
    result["origins"][key] = %item.origins

proc hasRandom(value: string): bool =
  if value.len == 0 or value[0] == '%': return false
  var i = 0
  while i < value.len:
    if value[i] == '~':
      if i + 1 < value.len and value[i+1] == '~':
        i += 2
        continue
      return true
    inc i

proc resolveValue(cfg: Config; section, key: string; depth = 0;
                  seen: seq[string] = @[]): tuple[ok: bool; value, error: string] =
  ## Resolve ORX local inheritance (`@`, `@Key`, `@Section`, `@Section.Key`,
  ## `@.Key`) against effective values. Dynamic commands are never evaluated.
  if depth > 16: return (false, "", "indirection too deep")
  if section notin cfg.effective: return (false, "", "unknown section: " & section)
  if key notin cfg.effective[section]:
    return (false, "", "unknown key: " & section & "." & key)
  let mark = section & "\x1f" & key
  if mark in seen: return (false, "", "indirection cycle at " & section & "." & key)
  let literal = cfg.effective[section][key].value
  if not localInheritance(literal): return (true, literal, "")
  if literal == "@": return (true, section, "")
  let rest = literal[1..^1]
  var targetSec, targetKey: string
  if rest.len > 0 and rest[0] == '.':
    targetSec = section
    targetKey = rest[1..^1]
  else:
    let dot = rest.find('.')
    if dot >= 0:
      targetSec = rest[0..<dot]
      targetKey = rest[dot+1..^1]
    else:
      targetSec = rest
      targetKey = key
  if targetSec.len == 0 or targetKey.len == 0:
    return (false, "", "invalid indirection: " & literal)
  resolveValue(cfg, targetSec, targetKey, depth + 1, seen & mark)

proc explain*(cfg: Config; section: string; key = ""): JsonNode =
  if section notin cfg.effective:
    return %*{"ok": false, "error": "Unknown section: " & section, "problems": cfg.problems}
  var chain: seq[string]
  var name = section
  while name.len > 0 and name notin chain:
    chain.add name
    var parent = cfg.parents.getOrDefault(name)
    if parent.len == 0 and cfg.defaultParent.len > 0 and name != cfg.defaultParent and
        not cfg.noDefault.getOrDefault(name):
      parent = cfg.defaultParent
    name = parent
  let keys = newJObject()
  for k, item in cfg.effective[section]:
    if key.len > 0 and k != key: continue
    if k.toLowerAscii == "token":
      keys[k] = %*{"value": "[redacted]"}
    else:
      var node = %*{"value": item.value, "origins": item.origins}
      if not item.quoted and hasRandom(item.value): node["random"] = %true
      if localInheritance(item.value):
        let resolved = cfg.resolveValue(section, k)
        if resolved.ok:
          if resolved.value != item.value: node["resolved"] = %resolved.value
        else:
          node["unresolved"] = %resolved.error
      keys[k] = node
  result = %*{"ok": true, "section": section, "chain": chain, "keys": keys,
              "problems": cfg.problems, "unsupported": cfg.unsupported,
              "warnings": cfg.warnings}
  if cfg.defaultParent.len > 0: result["defaultParent"] = %cfg.defaultParent
  if key.len > 0 and key notin keys:
    result["ok"] = %false
    result["error"] = %("Unknown key: " & key)
