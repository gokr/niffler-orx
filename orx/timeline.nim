## Compact per-object timeline derived from the bridge's bounded trace ring.
## Read-only: pages the trace, groups events by GUID, and fills names from
## object events and physics contact details. It only orders the recorded
## scalars; it never claims a causal link the engine did not emit.
import std/[json, tables, strutils, algorithm]
import ./live

const
  maxPages = 8          # 8 * 200 entries covers the whole 1024-entry ring
  maxObjects = 30
  maxEventsPerObject = 40

type
  Bucket = object
    guid: string
    firstFrame, lastFrame: int64
    firstSeq: int64
    counts: OrderedTable[string, int]
    events: seq[JsonNode]
    omitted: int

proc readTrace(b: Bridge; since: int64; generation: int64): JsonNode =
  ## Page through the ring so a wrapped or large trace is not silently cut.
  var cursor = max(0'i64, since)
  var gen = generation
  let rows = newJArray()
  var reset = false
  var gap, lastSeq: int64
  var traceId: string
  for page in 0..<maxPages:
    let reply = b.request("TRACE read " & $cursor & " " & $gen)
    if not reply{"ok"}.getBool: return reply
    if page == 0:
      gen = reply["generation"].getBiggestInt
      traceId = reply["traceId"].getStr
      lastSeq = reply["lastSeq"].getBiggestInt
      reset = reply{"reset"}.getBool
      if reset: cursor = 0
      if cursor > lastSeq: return %*{"ok":false,"error":"Cursor ahead of trace"}
    elif reply["generation"].getBiggestInt != gen or reply["traceId"].getStr != traceId:
      return %*{"ok":false,"error":"Trace reset while paging; read again from zero"}
    let first = reply["firstSeq"].getBiggestInt
    gap += max(0'i64, min(lastSeq, first - 1) - cursor)
    for row in reply["events"]:
      if row["seq"].getBiggestInt <= lastSeq: rows.add row
    let next = reply["nextSeq"].getBiggestInt
    if next >= lastSeq: break
    if next <= cursor or page == maxPages-1:
      return %*{"ok":false,"error":"Incomplete trace page"}
    cursor = next
  %*{"ok": true, "traceId":traceId, "reset": reset, "gap": gap, "generation": gen,
     "lastSeq": lastSeq, "events": rows}

proc compact(event: JsonNode; other: string): JsonNode =
  result = %*{"seq": event["seq"], "frame": event["frame"],
              "type": event["type"], "event": event["event"]}
  let detail = event{"detail"}.getStr
  if detail.len > 0: result["detail"] = %detail
  if other.len > 0: result["with"] = %other
  if event.hasKey("position"): result["position"] = event["position"]

proc timeline*(args: JsonNode): JsonNode =
  let filter = args{"filter"}.getStr.strip
  let want = clamp(args{"limit"}.getInt(8), 1, maxObjects)
  var bridge: Bridge
  try:
    bridge = openBridge(13000, resolvePort(args))
    bridge.request("PING", 2000).checkIdentity(args)
    let trace = readTrace(bridge, args{"since"}.getBiggestInt, args{"generation"}.getBiggestInt)
    if not trace{"ok"}.getBool: return bridge.withheld(trace)

    var names = initTable[string, string]()
    var buckets = initOrderedTable[string, Bucket]()

    proc addEvent(guid, other: string; event: JsonNode) =
      if guid.len == 0: return
      let frame = event{"frame"}.getBiggestInt
      let seq = event{"seq"}.getBiggestInt
      if guid notin buckets:
        buckets[guid] = Bucket(guid: guid, firstFrame: frame, lastFrame: frame,
                               firstSeq: seq)
      var bucket = buckets[guid]
      bucket.lastFrame = max(bucket.lastFrame, frame)
      let key = event{"type"}.getStr & "/" & event{"event"}.getStr
      bucket.counts[key] = bucket.counts.getOrDefault(key) + 1
      if bucket.events.len < maxEventsPerObject: bucket.events.add compact(event, other)
      else: inc bucket.omitted
      buckets[guid] = bucket

    let events = trace{"events"}
    for event in events:
      let typ = event{"type"}.getStr
      let detail = event{"detail"}.getStr
      var sender = event{"sender"}.getStr
      var recipient = event{"recipient"}.getStr
      if typ == "physics":
        # Physics details are "SenderName>RecipientName".
        let bar = detail.find('>')
        if bar >= 0:
          let a = detail[0 ..< bar]
          let b = detail[bar + 1 .. ^1]
          if sender.len > 0 and a.len > 0: names[sender] = a
          if recipient.len > 0 and b.len > 0: names[recipient] = b
        # A contact involves both objects, so record it on each side.
        addEvent(sender, recipient, event)
        addEvent(recipient, sender, event)
        continue
      var guid = sender
      if typ == "object":
        if guid.len == 0: guid = recipient
        if guid.len > 0 and detail.len > 0: names[guid] = detail
      elif guid.len == 0:
        continue # config/clock events carry no object; read them via view=trace
      addEvent(guid, "", event)

    var ordered: seq[Bucket]
    for bucket in buckets.values:
      if filter.len > 0:
        let name = names.getOrDefault(bucket.guid)
        if filter notin bucket.guid and filter.toLowerAscii notin name.toLowerAscii: continue
      ordered.add bucket
    ordered.sort(proc(a, b: Bucket): int =
      result = cmp(a.firstFrame, b.firstFrame)
      if result == 0: result = cmp(a.firstSeq, b.firstSeq))
    let rows = newJArray()
    for bucket in ordered:
      if rows.len >= want: break
      var row = %*{"guid": bucket.guid, "firstFrame": bucket.firstFrame,
                   "lastFrame": bucket.lastFrame, "events": bucket.events,
                   "counts": bucket.counts}
      let name = names.getOrDefault(bucket.guid)
      if name.len > 0: row["name"] = %name
      if bucket.omitted > 0: row["omitted"] = %bucket.omitted
      rows.add row
    # Watch values are game-wide, not attributed to a GUID. Preserve engine
    # order, with a separate bounded stream for objects and sampled changes.
    let stream = newJArray()
    var matches = 0
    for event in events:
      let kind = event["type"].getStr
      if filter.len > 0 and kind != "watch":
        var selected = false
        for key in ["sender", "recipient"]:
          let id = event{key}.getStr
          if filter in id or filter.toLowerAscii in names.getOrDefault(id).toLowerAscii: selected = true
        if not selected: continue
      inc matches
      if stream.len < 80: stream.add event
    result = %*{"ok": true, "generation": trace["generation"], "traceId":trace["traceId"],
                "timeline":stream, "omitted":matches-stream.len,
                "nextSeq":if matches > stream.len: stream[stream.len-1]["seq"] else: trace["lastSeq"],
                "reset": trace["reset"], "gap": trace["gap"],
                "lastSeq": trace["lastSeq"], "eventCount": events.len,
                "objectCount": ordered.len, "objects": rows}
  except CatchableError as e:
    return %*{"ok": false, "error": "Trace read failed: " & e.msg}
  finally:
    if bridge != nil: bridge.close()
  if bridge != nil: result = bridge.withheld(result)
