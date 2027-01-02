## Local orxMCPBridge client. Never replay an EVAL after a timeout.
import std/[json, net, os, strutils, monotimes, times, algorithm]

const MaxReply = 4 * 1024 * 1024

proc checkLine(line: string) =
  if line.strip.len == 0 or line.len > 8192 or line.find({'\r', '\n', '\0'}) >= 0:
    raise newException(ValueError, "Expected one nonempty bridge line (max 8192 bytes)")

proc query(args: JsonNode): string =
  let filter = args{"filter"}.getStr.strip
  case args{"view"}.getStr
  of "status": result = "PING"
  of "objects": result = "OBJECTS " & filter
  of "watches": result = "WATCHES " & filter
  of "actions": result = "ACTIONS " & filter
  of "steps": result = "STEP status"
  of "profile": result = "PROFILE"
  of "commands": result = "COMMANDS " & filter
  of "sections": result = "SECTIONS " & filter
  of "section":
    if filter.len == 0 or filter.toLowerAscii == "mcpbridge":
      raise newException(ValueError, "Specify a game section in filter (not MCPBridge)")
    result = "RAWKEYS " & filter
  of "logs": result = "LOGS " & $max(0, args{"since"}.getInt)
  of "geometry": result = "GEOMETRY " & filter
  of "trace":
    let action = args{"action"}.getStr("status").toLowerAscii
    if action notin ["status", "on", "off", "clear", "read"]:
      raise newException(ValueError, "Unknown trace action")
    result = "TRACE " & action
    if args.hasKey("watches"):
      let names = args["watches"]
      if action != "on" or names.kind != JArray or names.len > 8:
        raise newException(ValueError, "Only trace on accepts up to eight watches")
      for name in names:
        if name.getStr.len notin 1..128: raise newException(ValueError, "Invalid trace watch name")
      result = "TRACE sample " & $names
    if action == "read":
      result.add " " & $max(0, args{"since"}.getBiggestInt)
      result.add " " & $args{"generation"}.getBiggestInt(-1)
      if args{"type"}.getStr.len > 0: result.add " " & args{"type"}.getStr.strip
    elif args{"filter"}.getStr.len > 0:
      raise newException(ValueError, "filter only applies to section; use type for trace")
  else: raise newException(ValueError, "Unknown live view")
  result = result.strip
  checkLine(result)

proc page(reply, args: JsonNode) =
  let limit = clamp(args{"limit"}.getInt(40), 1, 200)
  for field in ["objects", "commands", "sections", "logs"]:
    let rows = reply{field}
    if rows == nil or rows.kind != JArray: continue
    let start = if field == "logs": max(0, rows.len - limit)
                else: clamp(args{"offset"}.getInt, 0, rows.len)
    let stop = min(rows.len, start + limit)
    reply["total"] = %rows.len
    reply["offset"] = %start
    reply[field] = %rows.elems[start ..< stop]

proc expandGuid(command, previous: string): string =
  ## Never splice arbitrary engine output into an approved command.
  for token in command.tokenize:
    if token.token != "^": result.add token.token
    elif previous.len notin 3..18 or not previous.startsWith("0x") or
        not previous[2..^1].allCharsInSet(HexDigits):
      raise newException(ValueError, "Standalone ^ requires a preceding GUID result")
    else: result.add previous

proc resolvePort*(args: JsonNode): string =
  ## Explicit per-call port (from orx_launch), else the component's env.
  if args.hasKey("port"):
    let raw = args["port"]
    if raw.kind != JInt or raw.getInt notin 1..65535:
      raise newException(ValueError, "port must be an integer in 1..65535")
    return $raw.getInt
  getEnv("ORX_MCP_PORT", "4747")

proc bridgeToken*(port = ""): string =
  ## Optional short-lived credentials for local launchers. No tool
  ## arguments can select a file, endpoint or token.
  result = getEnv("ORX_MCP_TOKEN")
  let runtime = getEnv("XDG_RUNTIME_DIR")
  let used = if port.len > 0: port else: getEnv("ORX_MCP_PORT", "4747")
  if result.len == 0 and runtime.isAbsolute and used.allCharsInSet(Digits):
    let path = runtime / ("niffler-orx-" & used) / "token"
    if fileExists(path): result = readFile(path).strip

type Bridge* = ref object
  socket: Socket
  token: string
  deadline: MonoTime

proc close*(b: Bridge)
proc request*(b: Bridge; line: string; timeoutMs = 8000): JsonNode

proc openBridge*(budgetMs = 8000; port = ""): Bridge =
  ## Keep one connection per logical operation. Closing triggers input release
  ## in the Nim bridge; never open a second connection to "release" inputs.
  let target = if port.len > 0: port else: getEnv("ORX_MCP_PORT", "4747")
  let number = parseInt(target)
  if number notin 1..65535: raise newException(ValueError, "Invalid ORX_MCP_PORT")
  result = Bridge(token: bridgeToken(target), deadline: getMonoTime() + initDuration(milliseconds = budgetMs))
  result.socket = newSocket()
  try:
    result.socket.connect("127.0.0.1", Port(number), min(budgetMs, 1500))
    if result.token.len > 0 and not result.request("AUTH " & result.token){"ok"}.getBool:
      raise newException(IOError, "Authentication failed; check ORX_MCP_TOKEN")
  except CatchableError:
    result.close()
    raise

proc close*(b: Bridge) =
  if b.socket != nil:
    b.socket.close()
    b.socket = nil

proc request*(b: Bridge; line: string; timeoutMs = 8000): JsonNode =
  checkLine(line)
  if b.socket == nil: raise newException(IOError, "Bridge connection closed")
  let remaining = min(timeoutMs, (b.deadline - getMonoTime()).inMilliseconds.int)
  if remaining <= 0: raise newException(IOError, "Bridge deadline exceeded")
  b.socket.send(line & "\n")
  let raw = b.socket.recvLine(timeout = remaining, maxLength = MaxReply)
  if raw.len == 0: raise newException(IOError, "Bridge disconnected")
  if raw.len >= MaxReply: raise newException(IOError, "Reply too large; narrow filter")
  result = parseJson(raw)
  if result.kind != JObject or result{"ok"} == nil or result["ok"].kind != JBool:
    raise newException(IOError, "Invalid bridge response")

proc withheld*(b: Bridge; reply: JsonNode): JsonNode =
  let token = b.token
  if token.len > 0 and ($(%token))[1..^2] in $reply:
    return %*{"ok": false, "error": "Bridge reply withheld: contained auth token"}
  reply

proc checkIdentity*(status, args: JsonNode) =
  if not status{"ok"}.getBool or status{"frame"}.getBiggestInt(-1) < 0 or
      not status{"cwd"}.getStr.isAbsolute:
    raise newException(ValueError, "Invalid bridge status")
  for field in ["launchId", "version"]:
    if args.hasKey(field) and (args[field].getStr.len == 0 or args[field] != status{field}):
      raise newException(ValueError, "Bridge " & field & " mismatch")
  if args.hasKey("seed") and args["seed"] != status{"seed"}:
    raise newException(ValueError, "Bridge seed mismatch")
  if args.hasKey("cwd") and (not args["cwd"].getStr.isAbsolute or
      args["cwd"].getStr.normalizedPath != status["cwd"].getStr.normalizedPath):
    raise newException(ValueError, "Bridge cwd mismatch")

proc ready*(args: JsonNode): JsonNode =
  let ms = args{"timeoutMs"}.getInt(5000)
  if ms notin 1..30000 or not (args.hasKey("cwd") or args.hasKey("launchId")):
    return %*{"ok":false,"error":"Supply cwd or launchId and a timeout of 1..30000ms"}
  if args.hasKey("seed") and args["seed"].kind != JInt:
    return %*{"ok":false,"error":"seed must be an integer"}
  let stop = getMonoTime() + initDuration(milliseconds = ms)
  var reason = "No connection"
  while getMonoTime() < stop:
    var b: Bridge
    try:
      b = openBridge(max(1, (stop - getMonoTime()).inMilliseconds.int), resolvePort(args))
      let first = b.request("PING", 1000)
      first.checkIdentity(args)
      let second = b.request("PING", 1000)
      second.checkIdentity(args)
      if second["frame"].getBiggestInt > first["frame"].getBiggestInt:
        return b.withheld(second)
      reason = "Frame did not advance"
    except ValueError as e: return %*{"ok":false, "error":e.msg}
    except CatchableError: reason = "Could not connect, authenticate or read PING"
    finally:
      if b != nil: b.close()
    sleep(clamp((stop - getMonoTime()).inMilliseconds.int, 0, 100))
  %*{"ok":false, "error":"Readiness timeout: " & reason}

proc sample(b: Bridge; n: int): seq[float] =
  for _ in 0..<n:
    let started = getMonoTime()
    discard b.request("PING", 1000)
    result.add (getMonoTime() - started).inNanoseconds.float / 1_000_000.0

proc median(samples: seq[float]): float =
  if samples.len == 0: return 0.0
  var sorted = samples
  sorted.sort()
  sorted[sorted.len div 2]

proc mean(samples: seq[float]): float =
  if samples.len == 0: return 0.0
  var total = 0.0
  for value in samples: total += value
  total / samples.len.float

proc traceMeasure*(args: JsonNode): JsonNode =
  ## Rough local comparison of bridge ping latency with capture off vs on.
  ## Not a benchmark: it measures the request path, not rendering or physics.
  let n = clamp(args{"samples"}.getInt(12), 4, 60)
  let port = resolvePort(args)
  var b: Bridge
  try:
    b = openBridge(20000, port)
    b.request("PING", 2000).checkIdentity(args)
    let initial = b.request("TRACE status", 2000)
    if not initial{"ok"}.getBool:
      return b.withheld(%*{"ok": false, "error": "Trace unavailable: " & initial{"error"}.getStr})
    let wasEnabled = initial{"enabled"}.getBool
    if initial{"watches"} != nil and initial["watches"].len > 0:
      return %*{"ok":false,"error":"Stop watch capture before measuring; measurement resets the ring"}
    discard b.request("TRACE off", 2000)
    let offSamples = sample(b, n)
    let offCount = b.request("TRACE status", 2000){"count"}.getInt
    discard b.request("TRACE on", 2000)
    let onSamples = sample(b, n)
    let onStatus = b.request("TRACE status", 2000)
    let captured = onStatus{"count"}.getInt
    if not wasEnabled: discard b.request("TRACE off", 2000)
    else: discard b.request("TRACE on", 2000)
    result = %*{"ok": true, "samples": n,
      "off": %*{"medianMs": median(offSamples), "meanMs": mean(offSamples), "events": offCount},
      "on": %*{"medianMs": median(onSamples), "meanMs": mean(onSamples), "events": captured},
      "medianDeltaMs": median(onSamples) - median(offSamples),
      "restored": if wasEnabled: "on" else: "off",
      "note": "Bridge ping round-trip only; events captured during the on window: " & $captured & ". Generate load (orx_eval / scenario) for a meaningful comparison."}
  except CatchableError as e:
    result = %*{"ok": false, "error": "orxMCPBridge on 127.0.0.1:" & port & ": " & e.msg}
  finally:
    if b != nil: b.close()
  if b != nil: result = b.withheld(result)

proc live*(args: JsonNode; execute = false): JsonNode =
  let port = resolvePort(args)
  var bridge: Bridge
  var results = newJArray()
  try:
    let commands = args{"commands"}
    if execute:
      if commands == nil or commands.kind != JArray or commands.len notin 1..16:
        raise newException(ValueError, "Supply 1..16 commands")
      for command in commands: checkLine(command.getStr)
    elif args{"view"}.getStr != "status":
      discard query(args) # Validate before connecting.
    bridge = openBridge(port = port)
    if args.hasKey("launchId") or args.hasKey("seed"):
      bridge.request("PING").checkIdentity(args)
    if not execute:
      result = bridge.request(query(args))
      page(result, args)
    else:
      var previous: string
      for item in commands:
        let command = expandGuid(item.getStr, previous)
        let reply = bridge.request("EVAL " & command)
        reply["command"] = %command
        page(reply, args)
        results.add reply
        if not reply["ok"].getBool: break
        previous = reply{"result"}.getStr
      let last = results[results.len - 1]
      result = %*{"ok": last["ok"], "results": results}
      if not last["ok"].getBool:
        result["error"] = %last{"error"}.getStr("Command failed")
  except CatchableError as e:
    result = %*{"ok": false, "error": "orxMCPBridge on 127.0.0.1:" & port & ": " & e.msg,
                "hint": "Check the debug game's [MCPBridge] Listening log and port."}
    if execute: result["results"] = results
  finally:
    if bridge != nil: bridge.close()
  if bridge != nil: return bridge.withheld(result)


proc profile*(args: JsonNode): JsonNode =
  ## Sample bridge-reported frame intervals; reset optionally drops the window.
  let port = resolvePort(args)
  var b: Bridge
  try:
    b = openBridge(8000, port)
    b.request("PING", 2000).checkIdentity(args)
    var line = "PROFILE"
    if args{"reset"}.getBool: line.add " reset"
    if args{"markers"}.getBool: line.add " markers"
    result = b.withheld(b.request(line, 4000))
  except CatchableError as e:
    result = %*{"ok": false, "error": "orxMCPBridge on 127.0.0.1:" & port & ": " & e.msg}
  finally:
    if b != nil: b.close()
