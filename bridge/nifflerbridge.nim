## Shared embedded and loadable Nim bridge. Protocol compatible with the
## loki666/orx-mcp bridge (see LICENSE), extended with RAWKEYS and WATCHES.
import std/[json, os, strutils, tables, math]
import norx
import ./[orxtransport, orxlogs, orxtrace, orxactions, orxprofile, orxgeom]
export registerAction, unregisterAction

type Watch = proc(): JsonNode {.closure.}
var
  server: Server
  clock: ptr orxCLOCK
  frame: int64
  watches: OrderedTable[string, Watch]
  heldInputs: Table[uint64, seq[string]]
  seedValue: int64
  stepEnabled: bool
  stepDt: float32 = 1.0'f32 / 60.0'f32
  stepsRequested, stepsDone: int64

proc seed*(): int64 =
  ## Seed supplied by the launcher (NIFFLER_ORX_SEED), or 0 when unseeded.
  seedValue

proc steppingEnabled*(): bool = stepEnabled

proc advanceTime*(deltaSeconds: float32): float32 =
  ## Call from the game's update callback instead of using the real delta.
  ## Returns 0 while stepping is enabled and no step is queued, so simulation
  ## advances only in fixed increments requested through STEP.
  if not stepEnabled: return deltaSeconds
  if stepsDone >= stepsRequested: return 0.0'f32
  inc stepsDone
  stepDt

proc stepState(): JsonNode =
  %*{"enabled": stepEnabled, "dt": stepDt, "requested": stepsRequested,
     "done": stepsDone, "pending": stepsRequested - stepsDone}

proc registerWatch*(name: string; getter: Watch) =
  ## Read lazily on the game thread. Replace a name to change its getter.
  if name.len notin 1..128 or getter == nil:
    raise newException(ValueError, "Expected a named watch getter")
  watches[name] = getter

template watch*(name: string; value: untyped) =
  registerWatch(name, proc(): JsonNode = %value)

proc unwatch*(name: string) = watches.del(name)

var sampled: OrderedTable[string, JsonNode]

proc snapshot(name: string): JsonNode =
  if name notin watches: raise newException(ValueError, "Watch unavailable")
  let v = watches[name]()
  if v == nil or ($v).len > 512: raise newException(ValueError, "Invalid or oversized watch")
  v.copy

proc sampleChanges(): bool =
  for name, previous in sampled.mpairs:
    try:
      let current = snapshot(name)
      if current != previous:
        traceChange(name, previous, current)
        previous = current
    except CatchableError:
      # Stop sampling a broken getter; don't substitute a fabricated value.
      stderr.writeLine("[MCPBridge] Trace stopped: watch unavailable or oversized")
      return false
  true

proc configSection(section: string; raw: bool): JsonNode =
  if section.len == 0 or section.toLowerAscii == "mcpbridge" or
      hasSection(section.cstring).uint32 == 0: return failure("Unknown config section")
  let parent = norx.getParent(section.cstring)
  let keys = newJObject()
  result = %*{"ok": true, "section": section, "keys": keys, "parent": nil}
  if parent != nil: result["parent"] = %($parent)
  if pushSection(section.cstring) != STATUS_SUCCESS: return failure("Section unavailable")
  defer: discard popSection()
  for i in 0'u32..<getKeyCount():
    let key = getKey(i)
    let name = $key
    if raw:
      let literal = duplicateRawValue(key)
      # orxString_Delete is inline in orxString.h and calls orxMemory_Free.
      defer:
        if literal != nil: norx.free(cast[pointer](literal))
      keys[name] = %($literal)
    elif isList(key).uint32 != 0:
      let items = newJArray()
      for j in 0'i32..<getListCount(key): items.add %($getListString(key, j))
      keys[name] = items
    else: keys[name] = %($norx.getString(key))

proc guid(p: ptr orxSTRUCTURE): string = "0x" & p.u64GUID.toHex(16)

proc objects(filter: string): JsonNode =
  let rows = newJArray()
  var obj: ptr orxOBJECT
  while true:
    obj = getNext(obj, high(orxSTRINGID))
    if obj == nil: break
    let name = $getName(obj)
    if filter notin name: continue
    var pos: orxVECTOR
    discard getWorldPosition(obj, addr pos)
    let row = %*{"guid": guid(cast[ptr orxSTRUCTURE](obj)), "name": name,
      "group": $getFromID(getGroupID(obj)), "enabled": isEnabled(obj).uint32 != 0,
      "position": [pos.fX, pos.fY, pos.fZ]}
    let parent = getParent(obj)
    let owner = getOwner(obj)
    if parent != nil: row["parent"] = %guid(parent)
    if owner != nil: row["owner"] = %guid(owner)
    rows.add row
  result = %*{"ok": true, "count": rows.len, "objects": rows}

proc knownInput(name: string): string =
  ## Resolve to the action's exact case; ORX hashes names case-sensitively.
  var scan: cstring = nil
  while true:
    scan = norx.getNext(scan)
    if scan == nil: break
    if ($scan).toLowerAscii == name.toLowerAscii: return $scan

proc ownerOf(name: string): uint64 =
  ## Exclusive ownership prevents one connection releasing another's action.
  for session, names in heldInputs:
    for owned in names:
      if owned.toLowerAscii == name.toLowerAscii: return session
  0

proc releaseInput(session: uint64; name: string): bool =
  let owner = ownerOf(name)
  if owner != 0 and owner != session: return false
  result = resetValue(name.cstring) == STATUS_SUCCESS
  if session in heldInputs:
    for i in countdown(heldInputs[session].high, 0):
      if heldInputs[session][i].toLowerAscii == name.toLowerAscii:
        heldInputs[session].delete(i)

proc releaseSession(session: uint64) =
  if session notin heldInputs: return
  let names = heldInputs[session]
  heldInputs.del(session)
  for name in names:
    if resetValue(name.cstring) != STATUS_SUCCESS:
      stderr.writeLine("[MCPBridge] Failed to release input: ", name)

proc handleInput(args: string; session: uint64): JsonNode =
  ## Only actions present in the active input set. Bindings are never exposed.
  ## Reset returns control to the keyboard/controllers; connections scope
  ## held actions, so disconnecting or stopping the bridge releases them.
  let fields = args.splitWhitespace()
  if fields.len != 2 or fields[0].len > 128: return failure("INPUT needs <name> <value|reset>")
  let name = knownInput(fields[0])
  if name.len == 0: return failure("Unknown active input: " & fields[0])
  if fields[1] == "reset":
    if not releaseInput(session, name):
      if ownerOf(name) notin [0'u64, session]:
        return failure("Input is held by another connection: " & name)
      return failure("Could not release input: " & name)
    return %*{"ok": true, "input": name, "released": true}
  var value: float
  try: value = parseFloat(fields[1])
  except ValueError: return failure("INPUT value must be a finite number in -1..1")
  if classify(value) notin {fcNormal, fcZero, fcSubnormal} or value < -1 or value > 1:
    return failure("INPUT value must be a finite number in -1..1")
  let owner = ownerOf(name)
  if owner != 0 and owner != session:
    return failure("Input is already held by another connection: " & name)
  if setPermanentValue(name.cstring, value.orxFLOAT) != STATUS_SUCCESS:
    return failure("Could not set active input: " & name)
  if session notin heldInputs: heldInputs[session] = @[]
  var recorded = false
  for existing in heldInputs[session]:
    if existing.toLowerAscii == name.toLowerAscii: recorded = true
  if not recorded: heldInputs[session].add name
  result = %*{"ok": true, "input": name, "value": value}

proc evaluateLine(command: string): JsonNode =
  if command.len == 0: return failure("EVAL needs a command line")
  let lower = command.toLowerAscii
  if "loadplugin" in lower or "plugin.load" in lower or "plugin.unload" in lower:
    return failure("Use the game console for plugin lifecycle commands")
  # Direct input commands bypass per-connection tracking. Scenario actions
  # need their eventual release to be guaranteed; use INPUT instead.
  for verb in ["input.setvalue", "input.resetvalue", "input.selectset",
               "input.pushset", "input.popset", "input.clearset", "input.removeset",
               "input.enableset", "input.load"]:
    if verb in lower:
      return failure("Use INPUT <name> <value|reset> for tracked input control")
  let before = lastSeq()
  var value: orxCOMMAND_VAR
  if evaluate(command.cstring, addr value) == nil:
    result = failure("Command failed or is unknown; see COMMANDS and logs")
  else:
    var buf: array[16384, char]
    let output = cast[cstring](addr buf[0])
    discard printVar(output, buf.len.uint32, addr value)
    result = %*{"ok": true, "result": $output}
  result.appendLogs(before)

proc handle(verb, args: string; session: uint64): JsonNode =
  case verb
  of "PING":
    result = %*{"ok": true, "bridge": "Nim ORX bridge 1.0", "version": $getVersionString(),
      "cwd": getCurrentDir(), "frame": frame, "time": norx.getTime(), "lastSeq": lastSeq()}
    let launchId = getEnv("NIFFLER_ORX_LAUNCH_ID")
    if launchId.len > 0: result["launchId"] = %launchId
    result["seed"] = %seedValue
    result["steps"] = stepState()
  of "PROFILE":
    let parts = args.splitWhitespace()
    let reset = parts.len > 0 and parts[0] == "reset"
    result = profileStatus(reset, 20)
    result["extra"] = profileExtra(args.contains("markers"), 12)
  of "GEOMETRY": result = geometrySnapshot(args, 40)
  of "ACTIONS": result = actionList(args)
  of "ACTION": result = invokeAction(args)
  of "LOGS":
    result = %*{"ok": true}
    try: result.appendLogs(if args.len == 0: 0'i64 else: parseBiggestInt(args))
    except ValueError: result = failure("LOGS since must be an integer")
  of "EVAL":
    result = evaluateLine(args)
    if args == "Screenshot.Capture": result["captureFrame"] = %frame
  of "OBJECTS": result = objects(args)
  of "INPUT": result = handleInput(args, session)
  of "KEYS", "RAWKEYS": result = configSection(args, verb == "RAWKEYS")
  of "COMMANDS":
    let commands = newJArray()
    var cmd: cstring
    while true:
      cmd = getNext(nil, cmd, nil)
      if cmd == nil: break
      if ($cmd).toLowerAscii.startsWith(args.toLowerAscii):
        let prototype = getPrototype(cmd)
        commands.add %(if prototype == nil: $cmd else: $prototype)
    result = %*{"ok": true, "commands": commands}
  of "SECTIONS":
    let sections = newJArray()
    for i in 0'u32..<getSectionCount():
      let name = $getSection(i)
      if name.toLowerAscii.startsWith(args.toLowerAscii): sections.add %name
    result = %*{"ok": true, "sections": sections}
  of "WATCHES":
    let values = newJObject()
    for name, getter in watches:
      if name.startsWith(args): values[name] = getter()
    result = %*{"ok": true, "frame": frame, "watches": values}
  of "STEP":
    let parts = args.splitWhitespace()
    let action = if parts.len > 0: parts[0].toLowerAscii else: "status"
    case action
    of "status": result = %*{"ok": true, "steps": stepState()}
    of "on":
      if parts.len > 2: result = failure("STEP on [dtSeconds]")
      else:
        var dt = stepDt
        if parts.len == 2:
          try: dt = parseFloat(parts[1]).float32
          except ValueError: dt = -1
          if dt <= 0 or dt > 0.1: return failure("dt must be in (0, 0.1]")
        stepEnabled = true
        stepDt = dt
        stepsRequested = 0
        stepsDone = 0
        result = %*{"ok": true, "steps": stepState()}
    of "off":
      stepEnabled = false
      stepsRequested = 0
      stepsDone = 0
      result = %*{"ok": true, "steps": stepState()}
    of "request":
      if not stepEnabled: result = failure("Stepping is not enabled")
      elif parts.len != 2: result = failure("STEP request <frames>")
      else:
        try:
          let n = parseBiggestInt(parts[1])
          if n notin 1..600 or stepsRequested + n > stepsDone + 600:
            return failure("frames must be 1..600 and queue at most 600 ahead")
          stepsRequested += n
          result = %*{"ok": true, "steps": stepState()}
        except ValueError: result = failure("Invalid frame count")
    else: result = failure("STEP actions: status, on, off, request")
  of "TRACE":
    let parts = args.splitWhitespace()
    let control = if parts.len > 0: parts[0].toLowerAscii else: "status"
    case control
    of "status": result = traceStatus()
    of "clear":
      traceClear()
      result = traceStatus()
    of "off":
      sampled.clear()
      traceDisable()
      result = traceStatus()
    of "on", "sample":
      var baseline: OrderedTable[string, JsonNode]
      if control == "sample":
        if not args.startsWith("sample "): return failure("Expected trace watch names")
        let names = parseJson(args[7..^1])
        if names.kind != JArray or names.len > 8: return failure("Expected up to eight watch names")
        for item in names:
          let name = item.getStr
          if name notin watches or name in baseline: return failure("Unknown or duplicate trace watch")
          baseline[name] = snapshot(name)
      if not traceEnable(): return failure("Could not attach trace event handlers")
      sampled = baseline
      result = traceStatus()
    of "read":
      if parts.len notin 2..4: result = failure("TRACE read <since> [generation] [type]")
      else:
        try:
          let since = parseBiggestInt(parts[1])
          if since < 0: raise newException(ValueError, "negative cursor")
          let generation = if parts.len >= 3: parseBiggestInt(parts[2]) else: -1
          let typ = if parts.len == 4: parts[3].toLowerAscii else: ""
          result = traceEvents(since, generation, typ, 200)
        except ValueError:
          result = failure("Invalid trace offset, generation or type")
    else: result = failure("Unknown TRACE action (status, on, off, clear, read)")
    if control != "read" and result{"ok"}.getBool:
      result["watches"] = newJArray()
      for name in sampled.keys: result["watches"].add %name
  else: result = failure("Unknown bridge verb")

proc tick(info: ptr orxCLOCK_INFO; context: pointer) {.cdecl.} =
  profileTick()
  inc frame
  setTraceFrame(frame)
  try:
    server.poll(handle, releaseSession)
    if sampled.len > 0 and not sampleChanges():
      traceDisable()
      sampled.clear()
  except CatchableError as e: stderr.writeLine("[MCPBridge] ", e.msg)

proc stopNiffler*() =
  ## Call from the game's exit callback, before ORX tears down the clock.
  if clock != nil:
    discard unregister(clock, tick, nil)
    clock = nil
    stopLogs()
  var sessions: seq[uint64]
  for session in heldInputs.keys: sessions.add session
  traceShutdown()
  try:
    for session in sessions: releaseSession(session)
  except CatchableError: discard # ORX may already be shutting down
  server.close()
  sampled.clear()
  watches.clear()
  clearActions()
  stepEnabled = false
  stepsRequested = 0
  stepsDone = 0

proc initNiffler*(): orxSTATUS =
  ## Call once from the game's init callback. Fail closed without a token.
  if clock != nil: return STATUS_SUCCESS
  var port = 4747
  var budget = 32
  var token: string
  if pushSection("MCPBridge") == STATUS_SUCCESS:
    defer: discard popSection()
    if hasValue("Port").uint32 != 0: port = getU32("Port").int
    if hasValue("Token").uint32 != 0: token = $norx.getString("Token")
    if hasValue("MaxRequestsPerFrame").uint32 != 0: budget = getU32("MaxRequestsPerFrame").int
  # Launchers may override without editing the game's INI.
  if getEnv("NIFFLER_ORX_PORT").len > 0:
    try: port = parseInt(getEnv("NIFFLER_ORX_PORT"))
    except ValueError: stderr.writeLine("[MCPBridge] Invalid NIFFLER_ORX_PORT")
  if getEnv("NIFFLER_ORX_TOKEN").len > 0: token = getEnv("NIFFLER_ORX_TOKEN")
  if getEnv("NIFFLER_ORX_SEED").len > 0:
    try: seedValue = parseBiggestInt(getEnv("NIFFLER_ORX_SEED"))
    except ValueError: stderr.writeLine("[MCPBridge] Invalid NIFFLER_ORX_SEED")
  try:
    server.start(port, token, budget)
    let core = clockGet(CLOCK_KZ_CORE)
    if core == nil or clockRegister(core, tick, nil, MODULE_ID_MAIN, CLOCK_PRIORITY_LOWEST) != STATUS_SUCCESS:
      raise newException(IOError, "Can't register on ORX core clock")
    clock = core
    frame = 0
    startLogs()
    echo "[MCPBridge] Listening on 127.0.0.1:", port, " (Nim, token required)"
    result = STATUS_SUCCESS
  except CatchableError as e:
    stopNiffler()
    stderr.writeLine("[MCPBridge] ", e.msg)
    result = STATUS_FAILURE
