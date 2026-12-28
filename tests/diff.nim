import std/[json, os, tempfiles, strutils]
import ../orx/[iniindex, configdiff]

proc check() =
  createDir("var")
  let dir = createTempDir("diff-", "", "var")
  defer: removeDir(dir)
  let file = dir / "game.ini"
  writeFile(file, "[Base]\nList = X\nInherited = true\n[Hero@Base]\nList += Y\nRow = \" # # \"\nOnlyDisk = 1\nToken = private\n")
  let cfg = loadConfig(file)
  let raw = %*{"ok":true, "section":"Hero", "parent":"Other", "keys":{
    "List":"X#Y", "Row":" # # ", "OnlyLive":"42", "Token":"secret"}}
  let diff = cfg.compareSection("Hero", raw)
  doAssert diff["total"].getInt == 4, $diff
  doAssert diff["changes"][0]["kind"].getStr == "parent"
  doAssert diff["changes"][1]["kind"].getStr == "diskOnly"
  doAssert diff["changes"][1]["origins"][0]["line"].getInt == 7
  doAssert diff["changes"][3]["kind"].getStr == "liveOnly"
  doAssert "secret" notin $diff and "private" notin $diff
  doAssert cfg.compareSection("Hero", raw, 1)["truncated"].getBool
  let absent = %*{"ok":false, "error":"Unknown config section"}
  doAssert cfg.compareSection("Hero", absent)["changes"][0]["kind"].getStr == "diskOnlySection"
  doAssert not cfg.compareSection("Ghost", absent)["ok"].getBool
  raw["section"] = %"Ghost"
  doAssert cfg.compareSection("Ghost", raw)["changes"][0]["kind"].getStr == "liveOnlySection"
  doAssert not cfg.compareSection("Hero", raw)["ok"].getBool
  let offline = %*{"ok":false, "error":"Connection refused"}
  doAssert cfg.compareSection("Hero", offline) == offline
check()
