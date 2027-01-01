## Opt-in bounded engine event trace. Copies scalars only, no managed allocation
## in callbacks. Sound packets are excluded because they can arrive on workers.
import std/[json, locks, strutils, atomics, times, posix]
import norx

const
  traceCapacity = 1024
  detailSize = 128

type TraceEntry = object
  frame: int64
  seq: int64
  time: float64
  typ, event: int
  sender, recipient: uint64
  detail: array[detailSize, char]
  hasPosition: bool
  x, y, z: float32

var
  traceLock: Lock
  ring: array[traceCapacity, TraceEntry]
  generation: uint64
  firstSeq, lastSeq: int64
  count: int
  recording: Atomic[bool]
  attached: bool
  traceFrame: int64
  traceId = $posix.getpid() & "-" & $epochTime().int
initLock(traceLock)

proc copyText(dst: var array[detailSize, char]; pos: var int; value: cstring) =
  if value == nil: return
  var i = 0
  while value[i] != '\0' and pos < detailSize - 1:
    dst[pos] = value[i]
    inc pos
    inc i

proc separator(dst: var array[detailSize, char]; pos: var int) =
  if pos > 0 and pos < detailSize - 1:
    dst[pos] = '>'
    inc pos

proc eventName(typ, id: int): string =
  case typ
  of ord(EVENT_TYPE_OBJECT):
    case id
    of ord(OBJECT_EVENT_CREATE): "create"
    of ord(OBJECT_EVENT_DELETE): "delete"
    of ord(OBJECT_EVENT_PREPARE): "prepare"
    of ord(OBJECT_EVENT_ENABLE): "enable"
    of ord(OBJECT_EVENT_DISABLE): "disable"
    of ord(OBJECT_EVENT_PAUSE): "pause"
    of ord(OBJECT_EVENT_UNPAUSE): "unpause"
    else: "id" & $id
  of ord(EVENT_TYPE_PHYSICS):
    case id
    of ord(PHYSICS_EVENT_CONTACT_ADD): "contactAdd"
    of ord(PHYSICS_EVENT_CONTACT_REMOVE): "contactRemove"
    else: "id" & $id
  of ord(EVENT_TYPE_ANIM):
    case id
    of ord(ANIM_EVENT_START): "start"
    of ord(ANIM_EVENT_STOP): "stop"
    of ord(ANIM_EVENT_CUT): "cut"
    of ord(ANIM_EVENT_LOOP): "loop"
    of ord(ANIM_EVENT_UPDATE): "update"
    of ord(ANIM_EVENT_CUSTOM_EVENT): "custom"
    else: "id" & $id
  of ord(EVENT_TYPE_SOUND):
    case id
    of ord(SOUND_EVENT_START): "start"
    of ord(SOUND_EVENT_STOP): "stop"
    of ord(SOUND_EVENT_ADD): "add"
    of ord(SOUND_EVENT_REMOVE): "remove"
    else: "id" & $id
  of ord(EVENT_TYPE_CONFIG):
    case id
    of ord(CONFIG_EVENT_RELOAD_START): "reloadStart"
    of ord(CONFIG_EVENT_RELOAD_STOP): "reloadStop"
    else: "id" & $id
  of ord(EVENT_TYPE_INPUT):
    case id
    of ord(INPUT_EVENT_ON): "on"
    of ord(INPUT_EVENT_OFF): "off"
    of ord(INPUT_EVENT_SELECT_SET): "selectSet"
    of ord(INPUT_EVENT_REMOVE_SET): "removeSet"
    else: "id" & $id
  of ord(EVENT_TYPE_CLOCK):
    case id
    of ord(CLOCK_EVENT_RESTART): "restart"
    of ord(CLOCK_EVENT_RESYNC): "resync"
    of ord(CLOCK_EVENT_PAUSE): "pause"
    of ord(CLOCK_EVENT_UNPAUSE): "unpause"
    else: "id" & $id
  else: "id" & $id

proc typeName(typ: int): string =
  case typ
  of ord(EVENT_TYPE_OBJECT): "object"
  of ord(EVENT_TYPE_PHYSICS): "physics"
  of ord(EVENT_TYPE_ANIM): "anim"
  of ord(EVENT_TYPE_SOUND): "sound"
  of ord(EVENT_TYPE_CONFIG): "config"
  of ord(EVENT_TYPE_INPUT): "input"
  of ord(EVENT_TYPE_CLOCK): "clock"
  else: "type" & $typ

proc objectGuid(h: orxHANDLE): uint64 =
  if h == nil: return 0
  cast[ptr orxSTRUCTURE](h).u64GUID

const watchType = -2
var changes: array[traceCapacity, JsonNode] # only accessed from the game thread

proc append(entry: var TraceEntry): int {.raises: [].} =
  withLock traceLock:
    inc lastSeq
    entry.seq = lastSeq
    if count == ring.len:
      inc firstSeq
    else:
      inc count
    result = int((lastSeq - 1) mod ring.len)
    ring[result] = entry

proc traceChange*(name: string; previous, current: JsonNode) =
  var entry = TraceEntry(frame: traceFrame, time: float64(norx.getTime()), typ: watchType)
  let slot = append(entry)
  changes[slot] = %*{"name":name, "before":previous, "after":current}

proc onEvent(event: ptr orxEVENT): orxSTATUS {.cdecl, raises: [].} =
  if event == nil or not recording.load(moAcquire): return STATUS_SUCCESS
  let typ = ord(event.eType)
  if typ == ord(EVENT_TYPE_SOUND) and ord(event.eID) in
      [ord(SOUND_EVENT_PACKET), ord(SOUND_EVENT_RECORDING_PACKET)]:
    return STATUS_SUCCESS # These can be delivered on audio worker threads.
  var entry = TraceEntry(frame: traceFrame, time: float64(norx.getTime()),
                         typ: typ, event: ord(event.eID))
  var pos = 0
  case event.eType
  of EVENT_TYPE_OBJECT:
    entry.sender = objectGuid(event.hSender)
    entry.recipient = objectGuid(event.hRecipient)
    let name = getName(cast[ptr orxOBJECT](if event.hSender != nil: event.hSender else: event.hRecipient))
    copyText(entry.detail, pos, name)
  of EVENT_TYPE_PHYSICS:
    entry.sender = objectGuid(event.hSender)
    entry.recipient = objectGuid(event.hRecipient)
    copyText(entry.detail, pos, getName(cast[ptr orxOBJECT](event.hSender)))
    separator(entry.detail, pos)
    copyText(entry.detail, pos, getName(cast[ptr orxOBJECT](event.hRecipient)))
    if event.pstPayload != nil:
      let payload = cast[ptr orxPHYSICS_EVENT_PAYLOAD](event.pstPayload)
      entry.hasPosition = true
      entry.x = payload.vPosition.fX
      entry.y = payload.vPosition.fY
      entry.z = payload.vPosition.fZ
  of EVENT_TYPE_ANIM:
    entry.sender = objectGuid(event.hSender)
    entry.recipient = objectGuid(event.hRecipient)
    if event.pstPayload != nil:
      let payload = cast[ptr orxANIM_EVENT_PAYLOAD](event.pstPayload)
      copyText(entry.detail, pos, payload.zAnimName)
  of EVENT_TYPE_INPUT:
    if event.pstPayload != nil:
      let payload = cast[ptr orxINPUT_EVENT_PAYLOAD](event.pstPayload)
      copyText(entry.detail, pos, payload.zInputName)
  else: discard
  discard append(entry)
  STATUS_SUCCESS

const watchedTypes = [EVENT_TYPE_OBJECT, EVENT_TYPE_PHYSICS, EVENT_TYPE_ANIM,
  EVENT_TYPE_SOUND, EVENT_TYPE_CONFIG, EVENT_TYPE_INPUT, EVENT_TYPE_CLOCK]

proc detach() =
  for typ in watchedTypes:
    discard removeHandler(typ, onEvent)

proc traceEnable*(): bool =
  withLock traceLock:
    if attached:
      recording.store(true, moRelease)
      result = true
    else:
      recording.store(false, moRelease)
      var attachedNow = true
      for i, typ in watchedTypes:
        if addHandler(typ, onEvent) == STATUS_FAILURE:
          for j in 0..<i: discard removeHandler(watchedTypes[j], onEvent)
          attachedNow = false
          break
      if attachedNow:
        attached = true
        inc generation
        firstSeq = 1
        lastSeq = 0
        count = 0
        recording.store(true, moRelease)
      result = attachedNow

proc traceDisable*() =
  recording.store(false, moRelease)
  withLock traceLock:
    if attached:
      detach()
      attached = false

proc traceClear*() =
  withLock traceLock:
    inc generation
    firstSeq = 1
    lastSeq = 0
    count = 0

proc traceShutdown*() =
  traceDisable()
  traceClear()
  changes = default(typeof(changes))

proc traceStatus*(): JsonNode =
  withLock traceLock:
    result = %*{"ok": true, "enabled": attached, "generation": generation,
       "traceId": traceId, "capacity": traceCapacity, "count": count,
       "firstSeq": if count > 0: firstSeq else: 0, "lastSeq": lastSeq}

proc traceEvents*(since: int64; requestedGen: int64; typFilter: string; limit: int): JsonNode =
  var filterType = -1
  if typFilter == "watch": filterType = watchType
  elif typFilter.len > 0:
    var known = false
    for typ in watchedTypes:
      if typeName(ord(typ)) == typFilter:
        filterType = ord(typ)
        known = true
    if not known: return %*{"ok": false, "error": "Unknown trace type: " & typFilter}
  let cap = clamp(limit, 1, 500)
  withLock traceLock:
    var cursor = since
    var reset = false
    if requestedGen > 0 and uint64(requestedGen) != generation:
      cursor = 0
      reset = true
    var gap = 0'i64
    if cursor >= high(int64): return %*{"ok":false,"error":"Invalid cursor"}
    if firstSeq > cursor + 1: gap = firstSeq - cursor - 1
    let start = max(firstSeq, cursor + 1)
    var total = 0
    let rows = newJArray()
    var lastReturned = cursor
    for seq in start..lastSeq:
      if seq < firstSeq or seq > lastSeq: continue
      let entry = ring[int((seq - 1) mod ring.len)]
      if entry.seq != seq: continue
      if filterType != -1 and entry.typ != filterType: continue
      inc total
      if rows.len >= cap: continue
      let detail = block:
        var text = ""
        for i in 0..<detailSize:
          if entry.detail[i] == '\0': break
          text.add entry.detail[i]
        text
      var row = %*{"seq": entry.seq, "frame": entry.frame, "time": entry.time,
        "type": typeName(entry.typ), "event": eventName(entry.typ, entry.event)}
      if entry.typ == watchType:
        row["type"] = %"watch"
        row["event"] = %"change"
        row["change"] = changes[int((seq - 1) mod ring.len)]
      if detail.len > 0: row["detail"] = %detail
      if entry.sender != 0: row["sender"] = %("0x" & entry.sender.toHex(16))
      if entry.recipient != 0: row["recipient"] = %("0x" & entry.recipient.toHex(16))
      if entry.hasPosition:
        row["position"] = %[entry.x, entry.y, entry.z]
      rows.add row
      lastReturned = seq
    result = %*{"ok": true, "enabled": attached, "generation": generation,
      "traceId": traceId, "reset": reset, "gap": gap, "firstSeq": if count > 0: firstSeq else: 0,
      "lastSeq": lastSeq, "total": total, "returned": rows.len,
      "truncated": total > rows.len, "events": rows,
      "nextSeq": if total > rows.len: lastReturned else: lastSeq}

proc setTraceFrame*(frame: int64) = traceFrame = frame
