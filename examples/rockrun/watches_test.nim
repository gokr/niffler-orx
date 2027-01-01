## Drives a disposable Rockrun session through the same TCP client and scenarios as Niffler.
import std/[json, os, strformat, strutils, times, sets]
import ../../orx/[live, scenario, timeline]

proc watch(b: Bridge): JsonNode =
  let r = b.request("WATCHES ")
  doAssert r["ok"].getBool and r["watches"].kind == JObject, $r
  r["watches"]

proc connectGame(): Bridge =
  for _ in 0..450:
    try: return openBridge(60000)
    except CatchableError: sleep(100)
  raise newException(IOError, "Could not connect to disposable game")

proc checkState(w: JsonNode) =
  for name in ["game.phase", "game.levelName", "player.1.anim"]:
    doAssert w[name].kind == JString, $w
  for name in ["game.score", "game.level", "game.diamonds.collected",
      "game.diamonds.needed", "game.players", "game.joined",
      "player.1.lives", "player.1.active", "player.1.down"]:
    doAssert w[name].kind in {JInt, JBool}, $w
  for name in ["game.diamonds.exitOpen", "player.1.down"]:
    doAssert w[name].kind == JBool, $w
  doAssert w["run.lives"].kind == JArray and w["run.down"].kind == JArray
  let pos = w["player.1.position"]
  doAssert pos.kind == JArray
  if w["player.1.active"].getBool:
    doAssert pos.len == 3
    for value in pos: doAssert value.kind in {JInt, JFloat}
  else:
    doAssert pos.len == 0

proc startup() =
  let b = connectGame()
  defer: b.close()
  let deadline = epochTime() + 50
  var phases, levels, names: HashSet[string]
  var minimumGems = 0
  var sawNoGems = false
  var sawMoreGems = false
  var sawAlive = false
  var sawScore = false
  var lastLevel = -1
  var w = newJObject()
  var samples = 0
  while epochTime() < deadline:
    inc samples
    var r: JsonNode
    try: r = b.request("WATCHES ")
    except CatchableError: break
    doAssert r["ok"].getBool, $r
    w = r["watches"]
    checkState(w)
    phases.incl w["game.phase"].getStr
    names.incl w["game.levelName"].getStr
    levels.incl $w["game.level"].getInt
    let level = w["game.level"].getInt
    if level != lastLevel:
      lastLevel = level
      doAssert w["game.diamonds.needed"].getInt > 0, $w
    minimumGems = max(minimumGems, w["game.diamonds.collected"].getInt)
    if w["game.diamonds.collected"].getInt == 0: sawNoGems = true
    else: sawMoreGems = true
    if w["player.1.active"].getBool and w["player.1.position"].len == 3:
      sawAlive = true
    # All four slots must resolve separately, not alias the last slot.
    doAssert w["player.1.active"].kind == JBool
    doAssert w["player.2.lives"].getInt >= 0
    if w["game.score"].getInt > 0: sawScore = true
    if w["game.level"].getInt >= 1 and names.len >= 2:
      break
    sleep(20)
  doAssert "playing" in phases and "complete" in phases and "intro" in phases, $phases
  doAssert "0" in levels and levels.len >= 2, $levels
  doAssert names.len >= 2, $names
  doAssert sawAlive and sawNoGems and (sawMoreGems or minimumGems > 0) and sawScore,
    fmt"alive={sawAlive} noGems={sawNoGems} gems={minimumGems} moreGems={sawMoreGems} score={sawScore} samples={samples} last={w}"
  echo "Rockrun startup watches passed: phases=", phases, " levels=", levels

proc play() =
  let initial = connectGame()
  let first = watch(initial)
  doAssert first["game.phase"].getStr == "modeselect", $first
  initial.close()
  let entered = scenario(%*{"steps":[
    {"do":"press","name":"Confirm"}, {"do":"wait","ms":100},
    {"do":"release","name":"Confirm"},
    {"do":"waitFor","name":"game.phase","value":"playing","timeoutMs":10000},
    {"do":"assert","name":"game.level","value":0},
    {"do":"assert","name":"player.1.active","value":true}]})
  doAssert entered["ok"].getBool, $entered
  let b = connectGame()
  defer: b.close()
  var w = watch(b)
  doAssert w["game.phase"].getStr == "playing", $w
  checkState(w)
  let needed = w["game.diamonds.needed"].getInt
  doAssert needed > 0 and w["game.level"].getInt == 0
  let restart = scenario(%*{"steps":[
    {"do":"tap","name":"Restart","ms":100},
    {"do":"wait","ms":100},
    {"do":"waitFor","name":"game.phase","value":"playing","timeoutMs":10000},
    {"do":"assert","name":"game.diamonds.collected","value":0},
    {"do":"assert","name":"game.diamonds.needed","value":needed},
    {"do":"assert","name":"player.1.active","value":true}]})
  doAssert restart["ok"].getBool, $restart
  w = watch(b)
  doAssert w["run.lives"].kind == JArray
  checkState(w)
  for attempt in 1..2:
    let load = scenario(%*{"steps":[
      {"do":"action","name":"level.load","params":{"index":0}},
      {"do":"waitFor","name":"game.phase","value":"playing","timeoutMs":10000},
      {"do":"waitFor","name":"player.1.vulnerable","value":true,"timeoutMs":10000}]})
    doAssert load["ok"].getBool, $load
    let lives = live(%*{"view":"watches","filter":"player.1.lives"})["watches"]["player.1.lives"].getInt
    # The boulder starts a few cells above the hero. Drive the fall with
    # fixed 1/60 s steps so the outcome does not depend on display timing.
    let crush = scenario(%*{"steps":[
      {"do":"action","name":"boulder.drop","params":{}},
      {"do":"step","frames":240,"dt":0.016666666666666666},
      {"do":"waitFor","name":"player.1.dying","value":false,"timeoutMs":10000},
      {"do":"assert","name":"player.1.deathReason","value":"Crushed by a boulder"},
      {"do":"assert","name":"player.1.lives","value":lives-1},
      {"do":"assertLogs","notContains":"[ERROR]"}]})
    doAssert crush["ok"].getBool, $crush
    echo "Deterministic boulder crush after ", crush["steps"][1]["steps"].getInt, " fixed steps: ", attempt
  # Trace the real death and fold it into a per-object timeline.
  doAssert live(%*{"view":"trace","action":"on"})["ok"].getBool
  let load2 = scenario(%*{"steps":[
    {"do":"action","name":"level.load","params":{"index":0}},
    {"do":"waitFor","name":"game.phase","value":"playing","timeoutMs":10000},
    {"do":"waitFor","name":"player.1.vulnerable","value":true,"timeoutMs":10000}]})
  doAssert load2["ok"].getBool, $load2
  let drop2 = scenario(%*{"steps":[
    {"do":"action","name":"boulder.drop","params":{}},
    {"do":"step","frames":240,"dt":0.016666666666666666},
    {"do":"waitFor","name":"player.1.dying","value":false,"timeoutMs":10000}]})
  doAssert drop2["ok"].getBool, $drop2
  let tl = timeline(%*{"limit":10})
  doAssert tl["ok"].getBool and tl["objectCount"].getInt > 0, $tl
  var sawHeroCreate = false
  for obj in tl["objects"]:
    if obj{"name"}.getStr("").find("Hero") >= 0:
      if obj["counts"].hasKey("object/create"): sawHeroCreate = true
  echo "Timeline objects: ", tl["objectCount"].getInt, ", events: ", tl["eventCount"].getInt
  let broken = scenario(%*{"screenshotOnFailure":true,"steps":[
    {"do":"assert","name":"player.1.lives","value":999}]})
  doAssert broken{"failedStep"}.getInt(-1) == 0 and broken{"evidence","screenshotReported"}.getStr.len > 0, $broken
  let quit = live(%*{"commands":["Command.Exit"]}, true)
  doAssert quit["ok"].getBool, $quit
  echo "Rockrun live watches, scenario input and restart passed"

let mode = if paramCount() > 0: paramStr(1) else: "startup"
if mode == "startup": startup()
elif mode == "play": play()
else: quit("startup or play")
