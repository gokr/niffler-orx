## ORX can log from foreign threads. No managed allocations in the callback.
import std/[locks, json, strutils, unicode]
import norx

type Entry = object
  level: int
  text: array[1024, char]

var
  guard: Lock
  entries: array[1024, Entry]
  sequence: int64
initLock(guard)

proc capture(level: orxDEBUG_LEVEL; fn, file: cstring; line: orxU32;
             message: cstring): orxSTATUS {.cdecl, raises: [].} =
  if message == nil: return STATUS_SUCCESS
  withLock guard:
    inc sequence
    let slot = addr entries[sequence mod entries.len]
    slot.level = ord(level)
    var i, j: int
    while message[i] != '\0' and j < slot.text.high:
      if message[i] == '\e' and message[i+1] == '[':
        inc i, 2
        while message[i] != '\0' and message[i] notin Letters: inc i
        if message[i] == '\0': break
      else:
        slot.text[j] = message[i]
        inc j
      inc i
    slot.text[j] = '\0'
  STATUS_SUCCESS

proc startLogs*() =
  withLock guard: sequence = 0
  internal_orxDebug_SetLogCallback(capture)

proc stopLogs*() = internal_orxDebug_SetLogCallback(nil)

proc lastSeq*(): int64 =
  withLock guard: result = sequence

proc appendLogs*(reply: JsonNode; since: int64) =
  let logs = newJArray()
  let last = lastSeq()
  var cursor = max(since, last - entries.len)
  while cursor < last:
    inc cursor
    var entry: Entry
    withLock guard:
      if cursor <= sequence - entries.len: continue
      entry = entries[cursor mod entries.len]
    var text = $cast[cstring](addr entry.text[0])
    let invalid = validateUtf8(text)
    if invalid >= 0: text.setLen(invalid)
    text.stripLineEnd()
    logs.add %*{"seq": cursor, "level": entry.level, "text": text}
  reply["logs"] = logs
  reply["lastSeq"] = %last
