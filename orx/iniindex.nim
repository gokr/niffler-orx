## Static subset of ORX config. Keep provenance separate from effective values.
import std/[json, os, strutils, tables]

type
  Origin = object
    file, section: string
    line: int
    append: bool
  Setting = object
    value: string
    origins: seq[Origin]
    chunks: seq[string] # one literal per assignment, including inherited appends
    quoted: bool
  Settings = OrderedTable[string, Setting]
  Config* = object
    files*, problems*: seq[string]
    sections*: OrderedTable[string, OrderedTable[string, string]]
    own: Table[string, Settings]
    effective: Table[string, Settings]
    parents: Table[string, string]
    parentSites: Table[string, Origin]
    invalid: Table[string, bool]

proc merge(settings: var Settings; key: string; item: Setting) =
  if item.origins[0].append and key in settings:
    settings[key].value.add(" # " & item.value)
    settings[key].origins.add item.origins
    settings[key].chunks.add item.chunks
  else:
    settings[key] = item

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
    let source = lines[i].strip
    inc i
    let line = source.split(';', 1)[0].strip
    if line.len == 0: continue
    if line.len > 2 and line[0] == '@' and line[^1] == '@':
      cfg.parse(normalizedPath(file.parentDir / line[1..^2]), stack)
    elif line[0] == '[' and line[^1] == ']':
      let parts = line[1..^2].split('@', 1)
      section = parts[0].strip
      if section notin cfg.own:
        cfg.own[section] = initOrderedTable[string, Setting]()
        cfg.sections[section] = initOrderedTable[string, string]()
      if parts.len == 2:
        cfg.parents[section] = parts[1].strip
        cfg.parentSites[section] = Origin(file: file, section: section, line: i)
    elif section.len > 0 and '=' in line and line[0] != '%':
      let eq = source.find('=')
      var key = source[0..<eq].strip
      let append = key.endsWith("+")
      if append: key = key[0..^2].strip
      let origin = Origin(file: file, section: section, line: i, append: append)
      var value = source[eq+1..^1].strip
      let quoted = value.startsWith('"')
      if quoted:
        value.delete(0..0)
        while true:
          let closing = value.rfind('"')
          if closing >= 0:
            value.setLen(closing)
            break
          if i >= lines.len:
            cfg.problems.add(file & ":" & $origin.line & ": unterminated block")
            break
          value.add("\n" & lines[i])
          inc i
      else:
        value = value.split(';', 1)[0].strip
      cfg.own[section].merge(key, Setting(value: value, origins: @[origin], chunks: @[value], quoted: quoted))

proc resolve(cfg: var Config; section: string; stack: var seq[string]): bool =
  if section in cfg.effective: return section notin cfg.invalid
  if section in stack or stack.len >= 64:
    cfg.problems.add("Inheritance cycle or depth limit: " & (stack & section).join(" -> "))
    return false
  stack.add section
  defer: discard stack.pop()
  let parent = cfg.parents.getOrDefault(section)
  var values: Settings
  result = true
  if parent.len > 0:
    if parent notin cfg.own:
      cfg.problems.add("[" & section & "] missing parent [" & parent & "]")
      result = false
    elif cfg.resolve(parent, stack):
      values = cfg.effective[parent]
    else: result = false
  for key, setting in cfg.own[section]: values.merge(key, setting)
  if not result: cfg.invalid[section] = true
  cfg.effective[section] = values
  for key, setting in values: cfg.sections[section][key] = setting.value

proc loadConfig*(file: string): Config =
  var stack: seq[string]
  result.parse(absolutePath(file).normalizedPath, stack)
  for section in result.own.keys:
    discard result.resolve(section, stack)

iterator assignments*(cfg: Config; section: string): tuple[key, value, owner, file: string, line: int] =
  ## Preserve the precise source of each += fragment, not just the final line.
  let parent = cfg.parents.getOrDefault(section)
  if parent.len > 0:
    let site = cfg.parentSites[section]
    yield ("@parent", parent, section, site.file, site.line)
  for key, setting in cfg.effective[section]:
    for i, site in setting.origins:
      yield (key, setting.chunks[i], site.section, site.file, site.line)

proc diskSection*(cfg: Config; section: string): JsonNode =
  ## Mirror RAWKEYS: own keys only, with inherited prefixes for local +=.
  if section notin cfg.own: return nil
  result = %*{"parent": cfg.parents.getOrDefault(section), "keys": {}, "origins": {}}
  if section in cfg.parentSites: result["parentOrigin"] = %cfg.parentSites[section]
  for key in cfg.own[section].keys:
    let item = cfg.effective[section][key]
    var literal = item.value
    # ORX restores list delimiters without surrounding whitespace. Don't
    # normalize quoted blocks (notably Rockrun level rows) or commands.
    if not item.quoted and not literal.startsWith('%') and '#' in literal:
      var parts = literal.split('#')
      for part in parts.mitems: part = part.strip
      literal = parts.join("#")
    result["keys"][key] = %literal
    result["origins"][key] = %item.origins

proc explain*(cfg: Config; section: string; key = ""): JsonNode =
  if section notin cfg.effective:
    return %*{"ok": false, "error": "Unknown section: " & section, "problems": cfg.problems}
  var chain: seq[string]
  var name = section
  while name.len > 0 and name notin chain:
    chain.add name
    name = cfg.parents.getOrDefault(name)
  let keys = newJObject()
  for k, item in cfg.effective[section]:
    if key.len > 0 and k != key: continue
    if k.toLowerAscii == "token":
      keys[k] = %*{"value": "[redacted]"}
    else:
      keys[k] = %*{"value": item.value, "origins": item.origins}
  result = %*{"ok": true, "section": section, "chain": chain, "keys": keys, "problems": cfg.problems}
  if key.len > 0 and key notin keys:
    result["ok"] = %false
    result["error"] = %("Unknown key: " & key)
