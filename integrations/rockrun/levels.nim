## Standalone example validator; never invoked by generic engine tools.
import std/[os, strutils, tables, re, strformat]
import ../../orx/iniindex

proc validate(file: string) =
  let cfg = loadConfig(file)
  var errors = cfg.problems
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
    if rowCount notin 1..10000:
      errors.add(fmt"[{name}] invalid RowCount")
      continue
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
      errors.add(fmt"[{name}] invalid NeededDiamonds")
    if gems < needed:
      errors.add(fmt"[{name}] {gems} diamonds < NeededDiamonds {needed}")
    let levelName = kv.getOrDefault("Name", "?")
    levelSummaries.add(fmt"{levelName} ({width}x{rowCount}, " &
                       fmt"quota {needed}, {gems} gems, {spawns} spawns)")

  for line in levelSummaries: echo line
  if levelSummaries.len == 0: errors.add("No level tables found")
  if errors.len > 0: quit(errors.join("\n"), 1)

if paramCount() != 1: quit("Usage: levels MAIN_INI", 2)
validate(paramStr(1))
