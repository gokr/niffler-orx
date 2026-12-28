## Bounded assertions against a running game. Mutating scenarios are approved
## as a whole by the harness before this module runs. No rollback is implied.
import std/[json, os, strutils, monotimes, times]
import ./live

const maxSteps = 32

type Check = object
  source, name, op: string
  expected: JsonNode

proc fail(msg: string): JsonNode = %*{"ok": false, "error": msg}

proc numeric(v: JsonNode): float =
  if v.kind in {JInt, JFloat}: v.getFloat
  else: NaN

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

proc checkStep(raw: JsonNode): string =
  ## Returns an error rather than executing a partially validated scenario.
  if raw.kind != JObject: return "Each step must be an object"
  let op = raw{"do"}.getStr
  case op
  of "eval":
    let command = raw{"command"}
    if command == nil or command.kind != JString or command.getStr.strip.len == 0 or
        command.getStr.len > 8192 or command.getStr.find({'\r', '\n', '\0'}) >= 0:
      return "eval requires one command line"
    if raw{"allowFailure"} != nil and raw["allowFailure"].kind != JBool:
      return "allowFailure must be boolean"
  of "wait":
    if raw{"ms"} == nil or raw["ms"].kind != JInt or raw["ms"].getInt notin 0..10000:
      return "wait ms must be an integer in 0..10000"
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

proc observe(check: Check): JsonNode =
  if check.source == "objectCount":
    let r = live(%*{"view": "objects", "filter": check.name})
    if not r{"ok"}.getBool: return r
    return %*{"ok": true, "value": r{"total"}.getInt(0)}
  let r = live(%*{"view": "watches", "filter": check.name})
  if not r{"ok"}.getBool: return r
  if r{"watches"} == nil or check.name notin r["watches"]:
    return fail("Unknown watch: " & check.name)
  %*{"ok": true, "value": r["watches"][check.name]}

proc runScenario(args: JsonNode): JsonNode =
  let steps = args{"steps"}
  if steps == nil or steps.kind != JArray or steps.len notin 1..maxSteps:
    return fail("Supply 1.." & $maxSteps & " steps")
  var totalWait = 0
  for raw in steps:
    let bad = checkStep(raw)
    if bad.len > 0: return fail(bad)
    if raw{"do"}.getStr == "wait": totalWait += raw["ms"].getInt
    if raw{"do"}.getStr == "waitFor": totalWait += raw["timeoutMs"].getInt
  if totalWait > 30000: return fail("Total wait budget exceeds 30000ms")

  let started = getMonoTime()
  let status = live(%*{"view": "status"})
  if not status{"ok"}.getBool: return status
  let initialSeq = status{"lastSeq"}.getBiggestInt(0)
  let records = newJArray()
  var stepNo = -1
  for raw in steps:
    inc stepNo
    let op = raw{"do"}.getStr
    let record = %*{"step": stepNo, "do": op}
    var problem = ""
    case op
    of "eval":
      let reply = live(%*{"commands": [raw["command"].getStr]}, true)
      record["result"] = reply
      if not reply{"ok"}.getBool and not raw{"allowFailure"}.getBool(false):
        problem = reply{"error"}.getStr("Command failed")
    of "wait": sleep(raw["ms"].getInt)
    of "waitFor", "assert", "assertObject":
      let check = Check(source: (if op == "assertObject": "objectCount" else: "watch"),
        name: (if op == "assertObject": raw{"filter"}.getStr else: raw{"name"}.getStr),
        op: raw{"op"}.getStr("eq"), expected: raw["value"])
      let timeout = if op == "waitFor": raw["timeoutMs"].getInt else: 0
      let conditionDeadline = getMonoTime() + initDuration(milliseconds = timeout)
      while true:
        let got = observe(check)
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
      let logs = live(%*{"view": "logs", "since": initialSeq, "limit": 200})
      if not logs{"ok"}.getBool:
        problem = logs{"error"}.getStr("Could not read logs")
      elif logs{"total"}.getInt(0) > logs{"logs"}.len:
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
  result = %*{"ok": true, "steps": records, "elapsedMs": (getMonoTime() - started).inMilliseconds}

proc scenario*(args: JsonNode): JsonNode = runScenario(args)
