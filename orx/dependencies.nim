## Static dependencies only: no execution of embedded commands or game code.
import std/[json, os, re, sets, strutils, tables]
import ./iniindex

type Edge = object
  source, key, target, kind, owner, file: string
  line: int
  heuristic: bool

const
  SectionKeys = ["@parent", "Body", "PartList", "ChildList", "Graphic", "Text",
    "Font", "Camera", "AnimationSet", "FX", "FXList", "SlotList", "SoundList",
    "ShaderList", "Spawner", "Object", "TrackList", "StartAnimList", "AnimationList"]
  AssetKeys = ["Texture", "Sound", "Music"]

iterator edges(cfg: Config; section: string): Edge =
  for key, value, owner, file, line in cfg.assignments(section):
    let animation = key in ["StartAnim", "StartAnimList", "AnimationList"] or key.endsWith("->")
    let asset = key in AssetKeys
    if not (asset or animation or key in SectionKeys): continue
    for part in value.split('#'):
      var target = part.strip
      if animation: target = target.strip(chars = {'.', '!', '+'})
      if target.len == 0 or target[0] in {'%', '@', '$'}: continue
      yield Edge(source: section, key: key, target: target, owner: owner,
        kind: (if asset: "asset" else: "section"), file: file, line: line,
        heuristic: animation or key == "Object")

iterator links(cfg: Config; section: string): Edge =
  ## Animation lists and transitions can name local aliases rather than sections.
  let values = cfg.sections[section]
  for edge in cfg.edges(section):
    if (edge.key in ["StartAnim", "StartAnimList", "AnimationList"] or edge.key.endsWith("->")) and edge.target in values:
      for key, value, owner, file, line in cfg.assignments(section):
        if key != edge.target: continue
        for part in value.split('#'):
          let target = part.strip
          if target.len == 0 or target[0] in {'%', '@', '$', '.'}: continue
          yield Edge(source: section, key: edge.key & " via " & key,
            target: target, kind: "section", owner: owner, file: file, line: line, heuristic: true)
    elif edge.heuristic and edge.key != "Object" and "Prefix" in values:
      var prefixed = edge
      prefixed.target = values["Prefix"] & edge.target
      yield prefixed
    elif section != "Resource" or edge.kind != "asset": yield edge

proc describe(edge: Edge; cfg: Config): JsonNode =
  result = %edge
  if edge.kind == "section": result["defined"] = %(edge.target in cfg.sections)

proc graph*(cfg: Config; section: string; depth = 3; limit = 80): JsonNode =
  if section notin cfg.sections:
    return %*{"ok": false, "error": "Unknown section: " & section, "problems": cfg.problems}
  let rows = newJArray()
  let physics = newJObject()
  var queue = @[(section, 0)]
  var seen = [section].toHashSet
  var cursor = 0
  var truncated = false
  while cursor < queue.len:
    let (name, distance) = queue[cursor]
    inc cursor
    for key in ["SelfFlags", "CheckMask", "Solid"]:
      if key in cfg.sections[name]:
        if name notin physics: physics[name] = newJObject()
        physics[name][key] = cfg.explain(name, key)["keys"][key]
    if distance >= clamp(depth, 1, 8): continue
    for edge in cfg.links(name):
      if rows.len >= clamp(limit, 1, 300):
        truncated = true
        break
      let row = edge.describe(cfg)
      row["depth"] = %(distance + 1)
      rows.add row
      # Inherited effective keys are already present. Traversing the parent
      # would reintroduce overridden dependencies.
      if edge.kind == "section" and edge.key != "@parent" and edge.target in cfg.sections and
          not seen.containsOrIncl(edge.target):
        queue.add (edge.target, distance + 1)
    if truncated: break
  result = %*{"ok": true, "section": section, "edges": rows, "physics": physics,
              "truncated": truncated, "problems": cfg.problems,
              "unsupported": cfg.unsupported, "warnings": cfg.warnings}

proc nimSites(root, target: string; rows: JsonNode; limit: int): bool =
  ## Heuristic: single-line calls with a literal first argument only.
  let pattern = re"""(?i)\b(\w*CreateFromConfig)\s*\(\s*"([^"\r\n]+)""""
  var files, entries: int
  var dirs = @[root]
  while dirs.len > 0:
    let dir = dirs.pop()
    for kind, path in walkDir(dir):
      inc entries
      if entries > 10000: return true
      if kind == pcDir and not path.extractFilename.startsWith('.') and
          path.extractFilename notin ["nimcache", "var", "node_modules"]:
        dirs.add path
      if kind != pcFile or not path.endsWith(".nim"): continue
      inc files
      if files > 500 or getFileSize(path) > 2_000_000: return true
      var lineNo = 0
      for line in lines(path):
        inc lineNo
        if line.strip.startsWith('#'): continue
        var start = 0
        var captures: array[2, string]
        while start < line.len:
          let bounds = line.findBounds(pattern, captures, start)
          if bounds.first < 0: break
          start = bounds.last + 1
          if captures[1] != target: continue
          if rows.len >= limit: return true
          rows.add %*{"kind": "nim", "key": captures[0], "target": target,
                      "file": path, "line": lineNo, "heuristic": true}

proc references*(cfg: Config; target: string; kind = "section"; nimDir = ""; limit = 80): JsonNode =
  if target.len == 0 or kind notin ["section", "asset"]:
    return %*{"ok": false, "error": "Specify a section or asset target"}
  if nimDir.len > 0 and not dirExists(nimDir):
    return %*{"ok": false, "error": "Missing Nim source directory: " & nimDir}
  let cap = clamp(limit, 1, 300)
  let rows = newJArray()
  var truncated = false
  for section in cfg.sections.keys:
    for edge in cfg.links(section):
      if edge.target != target or edge.kind != kind: continue
      if rows.len >= cap:
        truncated = true
        break
      rows.add edge.describe(cfg)
    if truncated: break
  if not truncated and kind == "section" and nimDir.len > 0:
    truncated = nimSites(nimDir, target, rows, cap)
  result = %*{"ok": true, "target": target, "references": rows,
              "truncated": truncated, "problems": cfg.problems,
              "unsupported": cfg.unsupported, "warnings": cfg.warnings}
