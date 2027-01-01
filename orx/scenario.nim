## Bounded assertions and actions against a running game. The harness approves
## the whole plan before this module runs. No rollback is implied.
import std/[json, os, strutils, monotimes, times, math]
import ./live

const maxSteps = 32

type Check = object
  source, name, op: string
  expected: JsonNode

proc fail(msg: string): JsonNode = %*{"ok": false, "error": msg}

proc numeric(v: JsonNode): float =
  if v.kind in {JInt, JFloat}: v.getFloat else: NaN

proc compare(actual: JsonNode; op: string; expected: JsonNode): bool =
  case op
  of "eq": actual == expected or
      (actual.kind in {JInt, JFloat} and expected.kind in {JInt, JFloat} and actual.getFloat == expected.getFloat)
  of "ne": not compare(actual, "eq", expected)
  of "gt": numeric(actual) > numeric(expected)
  of "gte": numeric(actual) >= numeric(expected)
  of "lt": numeric(actual) < numeric(expected)
  of "lte": numeric(actual) <= numeric(expected)
  else: false

proc validInputName(raw: JsonNode): bool =
  if raw == nil or raw.kind != JString: return false
  let name = raw.getStr
  if name.len notin 1..128 or not name[0].isAlphaAscii: return false
  for c in name:
    if not (c.isAlphaNumeric or c == '_'): return false
  true

proc inputValue(raw: JsonNode; value: var float): string =
  if raw == nil: value = 1; return ""
  if raw.kind notin {JInt, JFloat}: return "Input value must be a finite number in -1..1"
  value = raw.getFloat
  if classify(value) notin {fcNormal, fcZero, fcSubnormal} or value < -1 or value > 1:
    return "Input value must be a finite number in -1..1"

proc checkStep(raw: JsonNode): string =
  ## Validate the whole plan before executing its first action.
  if raw.kind != JObject: return "Each step must be an object"
  let op = raw{"do"}.getStr
  case op
  of "action":
    let name = raw{"name"}.getStr
    if name.len notin 1..96 or not name.allCharsInSet(IdentChars + {'.','-'}): return "Invalid action name"
    if raw{"params"} == nil or raw["params"].kind != JObject or ($raw["params"]).len > 8000:
      return "Expected an action params object of up to 8000 bytes"
  of "eval":
    let command = raw{"command"}
    if command == nil or command.kind != JString or command.getStr.strip.len == 0 or
        command.getStr.len > 8192 or command.getStr.find({'\r', '\n', '\0'}) >= 0:
      return "eval requires one command line"
    if raw{"allowFailure"} != nil and raw["allowFailure"].kind != JBool:
      return "allowFailure must be boolean"
    let lower = command.getStr.toLowerAscii
    for verb in ["input.setvalue", "input.resetvalue", "input.selectset",
                 "input.pushset", "input.popset", "input.clearset", "input.removeset",
                 "input.enableset", "input.load"]:
      if verb in lower:
        return "Use managed press/release/tap steps instead of mutating Input.* commands"
  of "wait":
    if raw{"ms"} == nil or raw["ms"].kind != JInt or raw["ms"].getInt notin 0..10000:
      return "wait ms must be an integer in 0..10000"
  of "waitFrames":
    if raw{"frames"} == nil or raw["frames"].kind != JInt or raw["frames"].getInt notin 1..600:
      return "waitFrames frames must be an integer in 1..600"
  of "step":
    if raw{"frames"} == nil or raw["frames"].kind != JInt or raw["frames"].getInt notin 1..600:
      return "step frames must be an integer in 1..600"
    if raw.hasKey("dt") and (raw["dt"].kind notin {JInt, JFloat} or raw["dt"].getFloat <= 0 or raw["dt"].getFloat > 0.1):
      return "step dt must be in (0, 0.1]"
  of "press", "release", "tap":
    if not validInputName(raw{"name"}): return "Input name must be alphanumeric with underscores"
    if op != "release":
      var ignored: float
      let bad = inputValue(raw{"value"}, ignored)
      if bad.len > 0: return bad
    if op == "tap" and (raw{"ms"} == nil or raw["ms"].kind != JInt or
        raw["ms"].getInt notin 1..10000): return "tap ms must be in 1..10000"
  of "waitFor", "assert", "assertObject":
    if raw{"value"} == nil or raw["value"].kind notin {JBool, JInt, JFloat, JString}:
      return "value must be a scalar"
    let opname = raw{"op"}.getStr("eq")
    if opname notin ["eq", "ne", "gt", "gte", "lt", "lte"]: return "Invalid comparison op"
    if opname notin ["eq", "ne"] and raw["value"].kind notin {JInt, JFloat}:
      return "Ordering comparisons need a numeric value"
    if op == "assertObject":
      if raw{"filter"} == nil or raw["filter"].kind != JString or raw["filter"].getStr.len > 256:
        return "assertObject requires a filter string"
    else:
      if raw{"name"} == nil or raw["name"].kind != JString or raw["name"].getStr.len == 0 or
          raw["name"].getStr.len > 128 or raw["name"].getStr.find({'\r', '\n', '\0'}) >= 0:
        return "A watch name is required"
    if op == "waitFor":
      if raw{"timeoutMs"} == nil or raw["timeoutMs"].kind != JInt or
          raw["timeoutMs"].getInt notin 1..10000: return "waitFor timeoutMs must be in 1..10000"
  of "assertLogs":
    for key in ["contains", "notContains"]:
      let v = raw{key}
      if v != nil and (v.kind != JString or v.getStr.len notin 1..512 or '\0' in v.getStr):
        return key & " must be a nonempty string"
    if raw{"contains"} == nil and raw{"notContains"} == nil:
      return "assertLogs needs contains or notContains"
  else: return "Unknown step do: " & op
  return ""

proc findHeld(names: seq[string]; name: string): int =
  for i, existing in names:
    if existing.toLowerAscii == name.toLowerAscii: return i
  -1

proc requestSafe(b: Bridge; line: string; timeoutMs = 2000): JsonNode =
  try: b.request(line, timeoutMs)
  except CatchableError as e:
    # Never mistake a delayed reply for the next command's response.
    b.close()
    %*{"ok":false, "error":e.msg, "disconnected":true}

proc observe(b: Bridge; check: Check): JsonNode =
  if check.source == "objectCount":
    let r = b.requestSafe("OBJECTS " & check.name)
    if not r{"ok"}.getBool: return r
    return %*{"ok": true, "value": r{"count"}.getInt(0)}
  let r = b.requestSafe("WATCHES " & check.name)
  if not r{"ok"}.getBool: return r
  if r{"watches"} == nil or check.name notin r["watches"]:
    return fail("Unknown watch: " & check.name)
  %*{"ok": true, "value": r["watches"][check.name]}

proc runSteps(b: Bridge; steps: JsonNode; started: MonoTime; initialSeq: int64; held: var seq[string]; stepped: var bool): JsonNode =
  let records = newJArray()
  var stepNo = -1
  for raw in steps:
    inc stepNo
    let op = raw{"do"}.getStr
    let record = %*{"step": stepNo, "do": op}
    var problem = ""
    case op
    of "action":
      let reply = requestSafe(b, "ACTION " & raw["name"].getStr & " " & $raw["params"])
      record["name"] = raw["name"]
      record["result"] = reply
      if not reply{"ok"}.getBool: problem = reply{"error"}.getStr("Game action failed")
    of "eval":
      let reply = requestSafe(b, "EVAL " & raw["command"].getStr)
      record["result"] = reply
      if not reply{"ok"}.getBool and (reply{"disconnected"}.getBool or not raw{"allowFailure"}.getBool):
        problem = reply{"error"}.getStr("Command failed")
    of "press":
      var value: float
      discard inputValue(raw{"value"}, value)
      let reply = requestSafe(b, "INPUT " & raw["name"].getStr & " " & $value)
      record["result"] = reply
      if not reply{"ok"}.getBool: problem = reply{"error"}.getStr("Could not press input")
      else:
        let name = reply{"input"}.getStr(raw{"name"}.getStr)
        if findHeld(held, name) < 0: held.add name
    of "release":
      let reply = requestSafe(b, "INPUT " & raw["name"].getStr & " reset")
      record["result"] = reply
      if not reply{"ok"}.getBool: problem = reply{"error"}.getStr("Could not release input")
      else:
        let pos = findHeld(held, raw{"name"}.getStr)
        if pos >= 0: held.delete(pos)
    of "tap":
      var value: float
      discard inputValue(raw{"value"}, value)
      let pushed = requestSafe(b, "INPUT " & raw["name"].getStr & " " & $value)
      record["result"] = pushed
      if not pushed{"ok"}.getBool: problem = pushed{"error"}.getStr("Could not press input")
      else:
        let name = pushed{"input"}.getStr(raw{"name"}.getStr)
        if findHeld(held, name) < 0: held.add name
        sleep(raw["ms"].getInt)
        let released = requestSafe(b, "INPUT " & raw{"name"}.getStr & " reset")
        record["release"] = released
        if not released{"ok"}.getBool: problem = released{"error"}.getStr("Could not release input")
        else:
          let pos = findHeld(held, raw{"name"}.getStr)
          if pos >= 0: held.delete(pos)
    of "wait": sleep(raw["ms"].getInt)
    of "step":
      let frames = raw["frames"].getInt
      let dt = if raw.hasKey("dt"): raw["dt"].getFloat else: 0.0
      let before = requestSafe(b, "STEP status")
      if not before{"ok"}.getBool: problem = before{"error"}.getStr("Step query failed")
      else:
        var baseline = before{"steps"}
        stepped = true
        if not baseline{"enabled"}.getBool or
            (dt > 0 and abs(baseline["dt"].getFloat - dt) > 1e-6):
          # Enabling or changing dt resets the counters; re-read the baseline.
          let on = requestSafe(b, if dt > 0: "STEP on " & $dt else: "STEP on")
          if not on{"ok"}.getBool: problem = on{"error"}.getStr("Could not enable stepping")
          else: baseline = on{"steps"}
        if problem.len == 0:
          let req = requestSafe(b, "STEP request " & $frames)
          if not req{"ok"}.getBool: problem = req{"error"}.getStr("Could not request steps")
        if problem.len == 0:
          let startDone = baseline{"done"}.getBiggestInt
          # Stepping needs the game to call advanceTime() each update.
          let giveUp = getMonoTime() + initDuration(seconds = 20)
          while true:
            let now = requestSafe(b, "STEP status", 500)
            if not now{"ok"}.getBool:
              problem = now{"error"}.getStr("Step query failed")
              break
            if not now{"steps","enabled"}.getBool:
              problem = "Stepping was disabled during the step"
              break
            let done = now["steps"]["done"].getBiggestInt
            record["steps"] = %(done - startDone)
            if done >= startDone + frames:
              record["passed"] = %true
              record["dt"] = now["steps"]["dt"]
              break
            if getMonoTime() >= giveUp:
              record["passed"] = %false
              problem = "Game did not honor fixed steps; instrument its update to call advanceTime()"
              break
            sleep(10)
    of "waitFrames":
      let target = raw["frames"].getInt
      let first = requestSafe(b, "PING")
      if not first{"ok"}.getBool: problem = first{"error"}.getStr("Frame query failed")
      else:
        let start = first["frame"].getBiggestInt
        let deadline = min(start + target, start + 600)
        let giveUp = getMonoTime() + initDuration(seconds = 20)
        while true:
          let now = requestSafe(b, "PING", 500)
          if not now{"ok"}.getBool:
            problem = now{"error"}.getStr("Frame query failed")
            break
          let current = now["frame"].getBiggestInt
          record["frames"] = %(current - start)
          if current >= deadline:
            record["passed"] = %true
            break
          if getMonoTime() >= giveUp:
            record["passed"] = %false
            problem = "Timed out waiting for frames"
            break
          sleep(10)
    of "waitFor", "assert", "assertObject":
      let check = Check(source: (if op == "assertObject": "objectCount" else: "watch"),
        name: (if op == "assertObject": raw{"filter"}.getStr else: raw{"name"}.getStr),
        op: raw{"op"}.getStr("eq"), expected: raw["value"])
      let timeout = if op == "waitFor": raw["timeoutMs"].getInt else: 0
      let conditionDeadline = getMonoTime() + initDuration(milliseconds = timeout)
      while true:
        let got = observe(b, check)
        if not got{"ok"}.getBool:
          problem = got{"error"}.getStr("Observation failed")
          break
        let actual = got["value"]
        let matched = compare(actual, check.op, check.expected)
        record["source"] = %check.source
        record["name"] = %check.name
        record["actual"] = actual
        record["expected"] = check.expected
        record["op"] = %check.op
        if matched:
          if op != "waitFor": record["passed"] = %true
          break
        if op != "waitFor":
          record["passed"] = %false
          problem = "Assertion failed"
          break
        if getMonoTime() >= conditionDeadline or
            (getMonoTime() - started).inMilliseconds >= 35000:
          record["passed"] = %false
          problem = "Timed out waiting for condition"
          break
        sleep(50)
      if op == "waitFor" and problem.len == 0: record["passed"] = %true
    of "assertLogs":
      let logs = requestSafe(b, "LOGS " & $initialSeq, 5000)
      if not logs{"ok"}.getBool:
        problem = logs{"error"}.getStr("Could not read logs")
      elif logs{"logs"} == nil or logs["logs"].kind != JArray:
        problem = "Invalid log response"
      elif logs["logs"].len > 200:
        problem = "More than 200 log lines since scenario start; narrow the test"
      else:
        var has = raw{"contains"}.getStr
        var forbidden = raw{"notContains"}.getStr
        var found = has.len == 0
        var rejected = false
        for entry in logs["logs"]:
          let text = entry{"text"}.getStr
          if has.len > 0 and has in text: found = true
          if forbidden.len > 0 and forbidden in text: rejected = true
        if not found: problem = "Expected log text was not seen"
        elif rejected: problem = "Forbidden log text appeared"
        record["passed"] = %(problem.len == 0)
        record["sinceSeq"] = %initialSeq
    else: problem = "Invalid plan"
    record["ok"] = %(problem.len == 0)
    if problem.len > 0: record["error"] = %problem
    records.add record
    if problem.len > 0:
      return %*{"ok": false, "error": problem, "failedStep": stepNo, "steps": records,
                "elapsedMs": (getMonoTime() - started).inMilliseconds}
  %*{"ok": true, "steps": records, "elapsedMs": (getMonoTime() - started).inMilliseconds}

proc evidence(b: Bridge; since: int64; screenshot: bool): JsonNode =
  ## Best effort after input cleanup. Don't read or follow game-provided paths.
  result = newJObject()
  for (field, command, limit) in [("logs", "LOGS " & $since, 12),
      ("watches", "WATCHES", 24), ("objects", "OBJECTS", 12)]:
    let reply = b.requestSafe(command, 700)
    let data = reply{field}
    if not reply{"ok"}.getBool or data == nil: continue
    if data.kind == JArray:
      let start = if field == "logs": max(0, data.len-limit) else: 0
      result[field] = %data.elems[start..<min(start+limit, data.len)]
    elif data.kind == JObject:
      result[field] = newJObject()
      for key, value in data:
        if result[field].len >= limit: break
        if key.len <= 128 and ($value).len <= 512: result[field][key] = value
    if field in result and ($result[field]).len > 16384:
      result[field] = %"Snapshot too large"
  if screenshot:
    let capture = b.requestSafe("EVAL Screenshot.Capture", 1000)
    if capture{"ok"}.getBool: result["screenshotReported"] = capture{"result"}
    else: result["screenshotError"] = %capture{"error"}.getStr("Capture failed")

proc runScenario(args: JsonNode): JsonNode =
  if args.hasKey("screenshotOnFailure") and args["screenshotOnFailure"].kind != JBool:
    return fail("screenshotOnFailure must be boolean")
  let steps = args{"steps"}
  if steps == nil or steps.kind != JArray or steps.len notin 1..maxSteps:
    return fail("Supply 1.." & $maxSteps & " steps")
  var totalWait = 0
  var held: seq[string]
  for raw in steps:
    let bad = checkStep(raw)
    if bad.len > 0: return fail(bad)
    let op = raw{"do"}.getStr
    if op == "wait": totalWait += raw["ms"].getInt
    if op == "tap": totalWait += raw["ms"].getInt
    if op == "waitFor": totalWait += raw["timeoutMs"].getInt
    if op in ["waitFrames", "step"]: totalWait += 300
    if op in ["press", "tap"]:
      let name = raw["name"].getStr
      if findHeld(held, name) < 0: held.add name
    if op == "release":
      let name = raw["name"].getStr
      let pos = findHeld(held, name)
      if pos < 0: return fail("Cannot release an input this scenario did not press: " & name)
      held.delete(pos)
  if totalWait > 30000: return fail("Total wait budget exceeds 30000ms")

  let started = getMonoTime()
  let port = getEnv("ORX_MCP_PORT", "4747")
  var b: Bridge
  var outcome: JsonNode
  var pressed: seq[string]
  var initialSeq: int64
  var stepped = false
  try:
    b = openBridge(35000, resolvePort(args))
    let status = b.request("PING", 2000)
    status.checkIdentity(args)
    initialSeq = status{"lastSeq"}.getBiggestInt
    outcome = runSteps(b, steps, started, initialSeq, pressed, stepped)
  except CatchableError as e:
    outcome = fail("orxMCPBridge on 127.0.0.1:" & port & ": " & e.msg)
  finally:
    if b != nil:
      # Explicit reset where possible, then close: the Nim bridge resets any
      # actions still owned by this connection even after assertion failures.
      let releases = newJArray()
      var explicitFailed = false
      for name in pressed:
        let reply = b.requestSafe("INPUT " & name & " reset")
        releases.add %*{"input": name, "result": reply}
        if not reply{"ok"}.getBool: explicitFailed = true
      if stepped:
        # Fixed stepping freezes the game's simulation; restore normal time.
        discard b.requestSafe("STEP off")
      if outcome != nil and outcome.hasKey("failedStep"):
        outcome["evidence"] = evidence(b, initialSeq, args{"screenshotOnFailure"}.getBool)
      b.close()
      if outcome != nil:
        outcome["releaseAttempts"] = releases
        if explicitFailed:
          outcome["ok"] = %false
          outcome["error"] = %("Input release reported an error: " & outcome{"error"}.getStr(""))
    if b != nil and outcome != nil: outcome = b.withheld(outcome)
  outcome

proc scenario*(args: JsonNode): JsonNode = runScenario(args)
