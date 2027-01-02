## Only run against the disposable game started by smoke.sh.
import std/[json, os, strutils, net, algorithm]
import ../orx/[live, timeline, configdiff, scenario]

if paramCount() == 1 and paramStr(1) == "--stop":
  let reply = live(%*{"commands":["Command.Exit"]}, true)
  doAssert reply["ok"].getBool, $reply
  quit(0)

let status = live(%*{"view":"status"})
doAssert status{"ok"}.getBool, $status
echo status
doAssert ready(%*{"cwd":getCurrentDir(), "version":status["version"]})["ok"].getBool
doAssert not ready(%*{"cwd":getCurrentDir().parentDir})["ok"].getBool
doAssert not ready(%*{"launchId":"different"})["ok"].getBool
let blocked = scenario(%*{"launchId":"different", "steps":[{"do":"eval","command":"Object.Create Bullet"}]})
doAssert not blocked["ok"].getBool and not blocked.hasKey("steps")
if getEnv("BRIDGE_MODE") != "c":
  doAssert ready(%*{"launchId":"smoke-id"})["ok"].getBool
if getEnv("BRIDGE_MODE") == "embedded":
  let snapshot = live(%*{"view":"watches"})["watches"]
  doAssert snapshot["game.ticks"].getInt > 0 and snapshot["game.active"].getBool
  doAssert "removed" notin snapshot
  doAssert live(%*{"view":"actions"})["actions"]["level.load"]["level"].getStr == "integer"
  for params in [%*{}, %*{"level":"2"}, %*{"level":3,"extra":1}, %*{"level":99}]:
    let bad = scenario(%*{"steps":[{"do":"action","name":"level.load","params":params}]})
    doAssert not bad["ok"].getBool and bad["evidence"]["watches"]["game.level"].getInt == 0
  let action = scenario(%*{"launchId":"smoke-id","steps":[
    {"do":"action","name":"level.load","params":{"level":2}},
    {"do":"assert","name":"game.level","value":2}]})
  doAssert action["ok"].getBool, $action
  doAssert live(%*{"view":"watches", "filter":"game.act"})["watches"].len == 1
let token = getEnv("ORX_MCP_TOKEN")
if getEnv("BRIDGE_MODE") != "c":
  let socket = newSocket()
  socket.connect("127.0.0.1", Port(parseInt(getEnv("ORX_MCP_PORT"))), 1000)
  socket.send("PING\nAU")
  doAssert not parseJson(socket.recvLine(2000))["ok"].getBool
  socket.send("TH " & token & "\r\nPING\nEVAL Plugin.Unload ./orxMCPBridge\n")
  doAssert parseJson(socket.recvLine(2000))["ok"].getBool
  doAssert parseJson(socket.recvLine(2000))["frame"].getInt > 0
  doAssert not parseJson(socket.recvLine(2000))["ok"].getBool
  socket.close()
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
doAssert objects.len == 1 and objects[0]["position"][1].getFloat == 2.0
let capture = batch["results"][2]["result"].getStr
sleep(200)
doAssert capture.endsWith(".png") and getFileSize(capture) > 0
let logs = live(%*{"view":"logs", "since":status["lastSeq"], "limit":1})
doAssert logs["logs"].len == 1 and logs["lastSeq"].getInt > status["lastSeq"].getInt
let before = scenario(%*{"steps":[{"do":"assertObject","filter":"Bullet","op":"eq","value":1},
  {"do":"eval","command":"Screenshot.Capture"},
  {"do":"assertLogs","contains":"Screenshot captured"}]})
doAssert before["ok"].getBool, $before
if getEnv("BRIDGE_MODE") == "embedded":
  doAssert status["seed"].getInt == 1234, $status
  let before = live(%*{"view":"watches","filter":"game."})["watches"]
  let stepped = scenario(%*{"steps":[
    {"do":"step","frames":5,"dt":0.02},
    {"do":"waitFrames","frames":2}]})
  doAssert stepped["ok"].getBool, $stepped
  doAssert abs(stepped["steps"][0]["dt"].getFloat - 0.02) < 0.0001
  let after = live(%*{"view":"watches","filter":"game."})["watches"]
  doAssert after["game.simTime"].getFloat > before["game.simTime"].getFloat
  doAssert after["game.frames"].getInt > before["game.frames"].getInt
  doAssert scenario(%*{"steps":[{"do":"step","frames":30}]})["ok"].getBool
  doAssert not scenario(%*{"steps":[{"do":"step","frames":1,"dt":1.0}]})["ok"].getBool
  let liveWatch = scenario(%*{"steps":[{"do":"waitFor","name":"game.ticks","op":"gte",
    "value":100,"timeoutMs":4000},{"do":"assert","name":"game.active","value":true}]})
  doAssert liveWatch["ok"].getBool, $liveWatch
let aborted = scenario(%*{"screenshotOnFailure":true,"steps":[
  {"do":"eval","command":"Config.SetValue Bullet Power 13"},
  {"do":"assertObject","filter":"Bullet","op":"eq","value":0},
  {"do":"eval","command":"Config.SetValue Bullet Power 14"}]})
doAssert not aborted["ok"].getBool and aborted["failedStep"].getInt == 1, $aborted
doAssert live(%*{"view":"section","filter":"Bullet"})["keys"]["Power"].getStr == "13"
doAssert aborted["evidence"]["objects"].len > 0 and aborted["evidence"]["logs"].kind == JArray
doAssert aborted["evidence"]["screenshotReported"].getStr.endsWith(".png"), $aborted

proc currentInput(): float =
  let b = openBridge()
  defer: b.close()
  let r = b.request("EVAL Input.GetValue Go")
  doAssert r["ok"].getBool, $r
  parseFloat(r["result"].getStr)
let pressPlan = %*{"steps":[
  {"do":"press","name":"Go"},{"do":"wait","ms":100},
  {"do":"eval","command":"Input.GetValue Go"}]}
let press = scenario(pressPlan)
if getEnv("BRIDGE_MODE") == "c":
  doAssert not press["ok"].getBool
else:
  doAssert press["ok"].getBool, $press
  doAssert parseFloat(press["steps"][2]["result"]["result"].getStr) == 1.0
  sleep(80) # Reset takes effect on the next engine input update.
  doAssert currentInput() == 0.0
  if getEnv("BRIDGE_MODE") == "embedded":
    let watches = live(%*{"view":"watches"})["watches"]
    doAssert not watches["input.go"].getBool
    doAssert scenario(%*{"steps":[
      {"do":"press","name":"Go"},{"do":"wait","ms":50},
      {"do":"assert","name":"input.go","value":true},
      {"do":"tap","name":"Go","ms":30},{"do":"wait","ms":80},
      {"do":"assert","name":"input.go","value":false}]})["ok"].getBool
    let failedPress = scenario(%*{"steps":[
      {"do":"press","name":"Go"},{"do":"wait","ms":50},
      {"do":"assert","name":"input.go","value":false}]})
    doAssert not failedPress["ok"].getBool
    doAssert scenario(%*{"steps":[{"do":"wait","ms":80},
      {"do":"assert","name":"input.go","value":false}]})["ok"].getBool
    let b = openBridge()
    doAssert b.request("INPUT Go 1")["ok"].getBool
    let other = openBridge()
    doAssert not other.request("INPUT go 0.5")["ok"].getBool
    doAssert not other.request("INPUT go reset")["ok"].getBool
    other.close()
    doAssert scenario(%*{"steps":[{"do":"wait","ms":50},
      {"do":"assert","name":"input.go","value":true}]})["ok"].getBool
    b.close()
    doAssert scenario(%*{"steps":[{"do":"wait","ms":100},
      {"do":"assert","name":"input.go","value":false}]})["ok"].getBool
    let explicit = scenario(%*{"steps":[{"do":"press","name":"go"},
      {"do":"wait","ms":50},{"do":"assert","name":"input.go","value":true},
      {"do":"release","name":"Go"},{"do":"wait","ms":80},
      {"do":"assert","name":"input.go","value":false}]})
    doAssert explicit["ok"].getBool, $explicit
if getEnv("BRIDGE_MODE") == "nim":
  doAssert status["seed"].getInt == 1234
  doAssert not scenario(%*{"steps":[{"do":"step","frames":2,"dt":0.02}]})["ok"].getBool
let rejected = scenario(%*{"steps":[{"do":"eval","command":"Input.SetValue Go 1"}]})
doAssert not rejected["ok"].getBool and currentInput() == 0.0
let traceStatus = live(%*{"view":"trace", "action":"status"})
if getEnv("BRIDGE_MODE") == "c":
  doAssert not traceStatus["ok"].getBool
else:
  doAssert traceStatus["ok"].getBool and not traceStatus["enabled"].getBool
  let on = live(%*{"view":"trace", "action":"on"})
  doAssert on["ok"].getBool and on["enabled"].getBool
  let gen = on["generation"].getBiggestInt
  let create = live(%*{"commands":["Object.Create Bullet"]}, true)
  doAssert create["ok"].getBool
  sleep(60)
  let read = live(%*{"view":"trace", "action":"read", "since":0,
    "generation":gen, "type":"object"})
  doAssert read["ok"].getBool and read["events"].len > 0, $read
  var sawCreate = false
  for event in read["events"]:
    doAssert event["type"].getStr == "object"
    if event["event"].getStr == "create": sawCreate = true
  doAssert sawCreate, $read
  let badType = live(%*{"view":"trace", "action":"read", "since":0, "type":"nope"})
  doAssert not badType["ok"].getBool
  let cleared = live(%*{"view":"trace", "action":"clear"})
  doAssert cleared["count"].getInt == 0 and cleared["generation"].getBiggestInt > gen
  let afterReset = live(%*{"view":"trace", "action":"read", "since":5, "generation":gen})
  doAssert afterReset["reset"].getBool
  discard scenario(%*{"steps":[{"do":"tap","name":"Go","ms":30}]})
  sleep(60)
  let inputTrace = live(%*{"view":"trace", "action":"read", "since":0,
    "generation":cleared["generation"].getBiggestInt, "type":"input"})
  doAssert inputTrace["ok"].getBool and inputTrace["events"].len > 0, $inputTrace
  # Timeline: input events carry no GUID, so create an object first.
  doAssert live(%*{"commands":["Object.Create Bullet"]}, true)["ok"].getBool
  sleep(60)
  let tl = timeline(%*{"limit":5})
  doAssert tl["ok"].getBool, $tl
  var foundBullet = false
  for obj in tl["objects"]:
    if obj{"name"}.getStr == "Bullet":
      foundBullet = true
      doAssert obj["counts"]["object/create"].getInt >= 1, $obj
      doAssert obj["events"].len >= 1 and
        obj["firstFrame"].getBiggestInt <= obj["lastFrame"].getBiggestInt
  doAssert foundBullet, $tl
  # Filter by object name keeps other GUIDs out.
  let onlyBullet = timeline(%*{"limit":5, "filter":"Bullet"})
  doAssert onlyBullet["ok"].getBool and onlyBullet["objectCount"].getInt == 1, $onlyBullet
  doAssert timeline(%*{"limit":5, "filter":"NoSuchObject"})["objectCount"].getInt == 0
  var sawOn = false
  var sawOff = false
  for event in inputTrace["events"]:
    doAssert event["type"].getStr == "input"
    if event{"event"}.getStr == "on" and event{"detail"}.getStr == "Go": sawOn = true
    if event{"event"}.getStr == "off" and event{"detail"}.getStr == "Go": sawOff = true
  doAssert sawOn and sawOff, $inputTrace
  if getEnv("BRIDGE_MODE") == "embedded":
    doAssert not live(%*{"view":"trace","action":"on","watches":["missing"]})["ok"].getBool
    let b = openBridge()
    defer: b.close()
    doAssert b.request("TRACE sample [\"game.level\"]")["ok"].getBool
    let fresh = b.request("TRACE clear")
    for value in [4,4,5]:
      doAssert b.request("ACTION level.load {\"level\":" & $value & "}")["ok"].getBool
      doAssert b.request("EVAL Object.Create Bullet")["ok"].getBool
    let stream = timeline(%*{"generation":gen,"filter":"Bullet"})
    doAssert stream["reset"].getBool and stream["generation"] == fresh["generation"], $stream
    var seen, creates: int
    for row in stream["timeline"]:
      if row["type"].getStr == "watch":
        doAssert row["change"]["after"].getInt == 4 + seen and row["change"]["name"].getStr == "game.level"
        inc seen
      elif row["event"].getStr == "create":
        doAssert seen > 0
        inc creates
    doAssert seen == 2 and creates == 3, $stream
    doAssert b.request("TRACE read 0 0 watch")["events"].len == 2
    doAssert not traceMeasure(%*{})["ok"].getBool
    doAssert b.request("TRACE off")["ok"].getBool
    # Alternate off/on order to reduce drift; exclude warmup and network latency.
    var timings: array[2, seq[int64]]
    for pair in 0..9:
      for phase in 0..1:
        let state = phase xor (pair mod 2)
        let mode = ["off", "on"][state]
        doAssert b.request("TRACE " & mode)["ok"].getBool
        let before = b.request("TRACE status")["lastSeq"].getInt
        let sample = b.request("ACTION test.churn {}")
        doAssert sample["ok"].getBool, $sample
        let delta = b.request("TRACE status")["lastSeq"].getInt - before
        doAssert (if state == 0: delta == 0 else: delta >= 128), $delta
        if pair > 0: timings[state].add sample["ns"].getBiggestInt
    for series in timings.mitems: series.sort()
    echo "64 create/delete pairs, median ns off/on: ", timings[0][4], " / ", timings[1][4]
    doAssert b.request("TRACE on")["enabled"].getBool
    for _ in 1..9: doAssert b.request("ACTION test.churn {}")["ok"].getBool
    let wrapped = timeline(%*{})
    doAssert wrapped["gap"].getInt > 0 and wrapped["eventCount"].getInt == 1024, $wrapped["eventCount"]
    doAssert wrapped["nextSeq"].getInt < wrapped["lastSeq"].getInt
  if getEnv("BRIDGE_MODE") == "embedded":
    let g = live(%*{"view":"geometry"})
    doAssert g["ok"].getBool, $g
    doAssert g["viewports"].len >= 1, $g
    var sawBox, sawCircle = false
    for obj in g["objects"]:
      case obj{"name"}.getStr("")
      of "Box":
        sawBox = true
        doAssert obj["shapes"].len == 1 and obj["shapes"][0]["type"].getStr == "box"
        doAssert obj["shapes"][0]["points"].len == 4
        doAssert obj["bounds"]["screen"].hasKey(g["viewports"][0]["name"].getStr) or
          obj["bounds"]["screen"].len == g["viewports"].len
      of "Circle":
        sawCircle = true
        doAssert obj["shapes"].len == 1 and obj["shapes"][0]["type"].getStr == "sphere"
        doAssert obj["shapes"][0]["radius"].getFloat > 0
      else: discard
    doAssert sawBox and sawCircle, $g
    # Projection must track world position: the two objects sit apart.
    var centers: seq[array[3, float]]
    for obj in g["objects"]:
      if obj{"name"}.getStr("") in ["Box", "Circle"]:
        let sp = obj["bounds"]["screen"][g["viewports"][0]["name"].getStr][0]
        doAssert sp.kind == JArray and sp.len == 3, $sp
        centers.add [sp[0].getFloat, sp[1].getFloat, sp[2].getFloat]
    doAssert centers.len == 2 and abs(centers[0][0] - centers[1][0]) > 20, $centers
    let p1 = live(%*{"view":"profile"})
    doAssert p1["ok"].getBool and p1["samples"].getInt > 0, $p1
    doAssert p1["p50Ms"].getFloat > 0 and p1["p99Ms"].getFloat >= p1["p50Ms"].getFloat
    doAssert p1["structures"]["objects"].getInt >= 2 and p1["structures"]["bodies"].getInt >= 1, $p1
    sleep(60)
    let p2 = profile(%*{"reset":true, "markers":true})
    doAssert p2["ok"].getBool and p2["frames"].getInt >= 0, $p2
    # ORX's own profiler and memory accounting on the debug build.
    doAssert p2["extra"]["memory"].kind == JArray and p2["extra"]["memory"].len > 0, $p2["extra"]
    var memTotal = 0
    for row in p2["extra"]["memory"]:
      doAssert row["count"].getInt >= 0 and row["size"].getInt >= 0
      memTotal += row["size"].getInt
    doAssert memTotal > 0, $p2["extra"]["memory"]
    doAssert p2["extra"]["markers"].kind == JArray and p2["extra"]["markers"].len > 0, $p2["extra"]
    var sawRender = false
    for row in p2["extra"]["markers"]:
      doAssert row["ms"].getFloat >= 0 and row["name"].getStr.len > 0
      if row["name"].getStr in ["orxRender_RenderAll", "orxDisplay_Swap"]: sawRender = true
    doAssert sawRender, $p2["extra"]["markers"]
  # Overhead estimate runs and restores the previous capture state.
  let measure = traceMeasure(%*{"samples":6})
  doAssert measure["ok"].getBool, $measure
  doAssert measure["restored"].getStr == "on", $measure
  let off = live(%*{"view":"trace", "action":"off"})
  doAssert off["ok"].getBool and not off["enabled"].getBool
  let count = off["count"].getInt
  discard live(%*{"commands":["Object.Create Bullet"]}, true)
  sleep(40)
  let statusOff = live(%*{"view":"trace", "action":"status"})
  doAssert statusOff["count"].getInt == count and not statusOff["enabled"].getBool
echo "ORX bridge smoke passed"
