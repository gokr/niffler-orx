## Shared embedded and loadable Nim bridge. Protocol compatible with the
## loki666/orx-mcp bridge (see LICENSE), extended with RAWKEYS and WATCHES.
import std/[json, os, strutils, tables]
import norx
import ./[orxtransport, orxlogs]

type Watch = proc(): JsonNode {.closure.}
var
  server: Server
  clock: ptr orxCLOCK
  frame: int64
  watches: OrderedTable[string, Watch]

proc registerWatch*(name: string; getter: Watch) =
  ## Read lazily on the game thread. Replace a name to change its getter.
  if name.len notin 1..128 or getter == nil:
    raise newException(ValueError, "Expected a named watch getter")
  watches[name] = getter

template watch*(name: string; value: untyped) =
  registerWatch(name, proc(): JsonNode = %value)

proc unwatch*(name: string) = watches.del(name)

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

proc evaluateLine(command: string): JsonNode =
  if command.len == 0: return failure("EVAL needs a command line")
  let lower = command.toLowerAscii
  if "loadplugin" in lower or "plugin.load" in lower or "plugin.unload" in lower:
    return failure("Use the game console for plugin lifecycle commands")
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

proc handle(verb, args: string): JsonNode =
  case verb
  of "PING":
    result = %*{"ok": true, "bridge": "Nim ORX bridge 1.0", "version": $getVersionString(),
      "cwd": getCurrentDir(), "frame": frame, "time": norx.getTime(), "lastSeq": lastSeq()}
  of "LOGS":
    result = %*{"ok": true}
    result.appendLogs(if args.len == 0: 0'i64 else: parseBiggestInt(args))
  of "EVAL": result = evaluateLine(args)
  of "OBJECTS": result = objects(args)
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
  else: result = failure("Unknown bridge verb")

proc tick(info: ptr orxCLOCK_INFO; context: pointer) {.cdecl.} =
  inc frame
  try: server.poll(handle)
  except CatchableError as e: stderr.writeLine("[MCPBridge] ", e.msg)

proc stopNiffler*() =
  ## Call from the game's exit callback, before ORX tears down the clock.
  if clock != nil:
    discard unregister(clock, tick, nil)
    clock = nil
    stopLogs()
  server.close()
  watches.clear()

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
