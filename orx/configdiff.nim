## Compare one static section with one non-evaluating bridge snapshot.
import std/[json, os, strutils]
import ./[iniindex, live, project]

proc compareSection*(cfg: Config; section: string; reply: JsonNode; limit = 40): JsonNode =
  let disk = cfg.diskSection(section)
  let missing = not reply{"ok"}.getBool and reply{"error"}.getStr == "Unknown config section"
  if not missing:
    if not reply{"ok"}.getBool: return reply
    if reply{"section"}.getStr != section or reply{"keys"} == nil or
        reply["keys"].kind != JObject or reply{"parent"} == nil or
        reply["parent"].kind notin {JNull, JString}:
      return %*{"ok": false, "error": "Expected a matching RAWKEYS section"}
  elif disk == nil:
    return %*{"ok": false, "error": "Section absent on disk and in game: " & section,
              "problems": cfg.problems}

  let local = if disk == nil: newJObject() else: disk["keys"]
  let remote = if missing: newJObject() else: reply["keys"]
  let changes = newJArray()
  var total = 0
  let cap = clamp(limit, 1, 200)
  proc add(row: JsonNode) =
    inc total
    if changes.len < cap: changes.add row

  if disk == nil or missing:
    add %*{"kind": (if missing: "diskOnlySection" else: "liveOnlySection")}
  let parent = disk{"parent"}.getStr
  let liveParent = reply{"parent"}.getStr
  if parent != liveParent:
    let row = %*{"kind": "parent", "disk": parent, "live": liveParent}
    if disk{"parentOrigin"} != nil: row["origin"] = disk["parentOrigin"]
    add row

  proc keyChange(key, kind: string) =
    let row = %*{"key": key, "kind": kind}
    if key.toLowerAscii == "token":
      row["redacted"] = %true
    else:
      if key in local: row["disk"] = local[key]
      if key in remote: row["live"] = remote[key]
    if key in local: row["origins"] = disk["origins"][key]
    add row
  for key, value in local:
    if key notin remote: keyChange(key, "diskOnly")
    elif value != remote[key]: keyChange(key, "changed")
  for key in remote.keys:
    if key notin local: keyChange(key, "liveOnly")
  result = %*{"ok": true, "section": section, "total": total, "changes": changes,
              "truncated": total > cap, "problems": cfg.problems}

proc configDiff*(args: JsonNode): JsonNode =
  let file = discoverProject(args).ini
  let section = args{"section"}.getStr.strip
  if not fileExists(file): return %*{"ok": false, "error": "Missing INI: " & file}
  let cfg = loadConfig(file)
  let snapshot = live(%*{"view": "section", "filter": section})
  result = compareSection(cfg, section, snapshot, args{"limit"}.getInt(40))
  let token = bridgeToken()
  if token.len > 0 and ($(%token))[1..^2] in $result:
    return %*{"ok": false, "error": "Diff withheld: contained auth token"}
