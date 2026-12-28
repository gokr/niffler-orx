## Only run against the disposable game started by smoke.sh.
import std/[json, os, strutils]
import ../orx/[live, configdiff]

let status = live(%*{"view":"status"})
doAssert status{"ok"}.getBool, $status
echo status
let token = getEnv("ORX_MCP_TOKEN")
putEnv("ORX_MCP_TOKEN", "incorrect")
doAssert not live(%*{"view":"status"})["ok"].getBool
putEnv("ORX_MCP_TOKEN", token)
for filter in ["Scene\nEVAL Object.Create Bullet", "MCPBridge"]:
  doAssert not live(%*{"view":"section", "filter":filter})["ok"].getBool
let section = live(%*{"view":"section", "filter":"Bullet"})
doAssert section["parent"].getStr == "Base"
doAssert section["keys"]["Foo"].getStr == "%Object.Create Bullet"
doAssert live(%*{"view":"sections", "filter":"Bull"})["sections"] == %*["Bullet"]
doAssert live(%*{"view":"commands", "filter":"Object.", "limit":2})["commands"].len == 2
proc bullets(): JsonNode = live(%*{"view":"objects", "filter":"Bullet"})
doAssert bullets()["count"].getInt == 0
let args = %*{"iniFile":"game.ini", "section":"Bullet"}
let initial = configDiff(args)
doAssert initial["ok"].getBool and initial["total"].getInt == 0, $initial
let change = live(%*{"commands":["Config.SetValue Bullet Power 9"]}, true)
doAssert change["ok"].getBool, $change
let diff = configDiff(args)
doAssert diff["total"].getInt == 1, $diff
let changed = diff["changes"][0]
doAssert changed["key"].getStr == "Power" and changed["disk"].getStr == "5" and changed["live"].getStr == "9"
doAssert bullets()["count"].getInt == 0
let bad = live(%*{"commands":["Unknown.Command", "Object.Create Bullet"]}, true)
doAssert not bad["ok"].getBool and bad["results"].len == 1
let batch = live(%*{"commands":["Object.Create Bullet", "Object.SetPosition ^ (1, 2, 0)", "Screenshot.Capture"]}, true)
doAssert batch["ok"].getBool, $batch
let objects = bullets()["objects"]
doAssert objects.len == 1 and objects[0]["position"][1].getInt == 2
let capture = batch["results"][2]["result"].getStr
sleep(200)
doAssert capture.endsWith(".png") and getFileSize(capture) > 0
let logs = live(%*{"view":"logs", "since":status["lastSeq"], "limit":1})
doAssert logs["logs"].len == 1 and logs["lastSeq"].getInt > status["lastSeq"].getInt
echo "ORX bridge smoke passed"
