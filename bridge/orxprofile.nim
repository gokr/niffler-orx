## Bounded frame-time statistics. Sampling is cheap: a timestamp and one ring
## slot per ORX tick, no allocation and no extra clock callbacks.
import std/[json, monotimes, times, math, algorithm, dynlib]
import norx

const capacity = 1024

var
  samples: array[capacity, float32] # milliseconds, last completed frame intervals
  count: int
  cursor: int
  last: MonoTime
  started: bool
  totalFrames, totalNs: int64

proc profileTick*() =
  ## Call once at the start of each bridge tick, on the game thread.
  let now = getMonoTime()
  if started:
    let delta = (now - last).inNanoseconds
    if delta > 0:
      let ms = float32(delta) / 1_000_000.0
      samples[cursor] = ms
      cursor = (cursor + 1) mod capacity
      if count < capacity: inc count
      inc totalFrames
      totalNs += delta
  last = now
  started = true

proc profileReset*() =
  count = 0
  cursor = 0
  totalFrames = 0
  totalNs = 0
  last = getMonoTime()
  started = true

proc percentile(sorted: seq[float32]; p: float): float64 =
  if sorted.len == 0: return 0.0
  let idx = clamp(int(ceil(p * sorted.len.float)) - 1, 0, sorted.len - 1)
  sorted[idx].float

proc structureCount(id: orxSTRUCTURE_ID): int =
  try:
    getCount(id).int
  except CatchableError:
    -1

proc profileStatus*(reset = false, limit = 20): JsonNode =
  var values: seq[float32]
  values.setLen(count)
  for i in 0..<count:
    values[i] = samples[(cursor - count + i + capacity) mod capacity]
  if reset: profileReset()
  if values.len == 0:
    result = %*{"ok": true, "samples": 0, "frames": totalFrames, "windowMs": 0.0,
      "fps": 0.0, "p50Ms": 0.0, "p95Ms": 0.0, "p99Ms": 0.0, "maxMs": 0.0,
      "minMs": 0.0, "meanMs": 0.0, "structures": %*{
        "objects": structureCount(STRUCTURE_ID_OBJECT),
        "bodies": structureCount(STRUCTURE_ID_BODY),
        "viewports": structureCount(STRUCTURE_ID_VIEWPORT),
        "cameras": structureCount(STRUCTURE_ID_CAMERA)}}
    return
  var sorted = values
  sorted.sort()
  var sum = 0.0
  for value in values: sum += value.float
  let mean = sum / values.len.float
  result = %*{"ok": true, "samples": values.len, "frames": totalFrames,
    "windowMs": mean * values.len.float, "fps": if mean > 0: 1000.0 / mean else: 0.0,
    "p50Ms": percentile(sorted, 0.50), "p95Ms": percentile(sorted, 0.95),
    "p99Ms": percentile(sorted, 0.99), "minMs": sorted[0].float,
    "maxMs": sorted[^1].float, "meanMs": mean,
    "structures": %*{"objects": structureCount(STRUCTURE_ID_OBJECT),
      "bodies": structureCount(STRUCTURE_ID_BODY),
      "viewports": structureCount(STRUCTURE_ID_VIEWPORT),
      "cameras": structureCount(STRUCTURE_ID_CAMERA)}}
  if not reset and values.len > 0:
    # Report a short recent tail for inspection without dumping the whole ring.
    let tail = min(limit, values.len)
    result["recentMs"] = %values[max(0, values.len - tail) .. ^1]


## ORX's profiler markers and memory accounting exist only in profiler-enabled
## builds, and the release library omits some of them. Resolve them from the
## loaded process so a missing symbol degrades to null instead of failing to
## link.
type
  MarkerTimeProc = proc(id: int32): float64 {.cdecl.}
  MarkerNextProc = proc(id: int32): int32 {.cdecl.}
  MarkerNameProc = proc(id: int32): cstring {.cdecl.}
  MarkerPushProc = proc(id: int32): uint32 {.cdecl.}
  SelectFrameProc = proc(frame, thread: uint32): int32 {.cdecl.}
  ThreadCurrentProc = proc(): uint32 {.cdecl.}
  MemoryUsageProc = proc(kind: int32; count, peakCount, size, peakSize, ops: ptr uint64): int32 {.cdecl.}

proc markerApi(): tuple[ok: bool; nextId: MarkerNextProc; name: MarkerNameProc;
                       time: MarkerTimeProc; pushes: MarkerPushProc;
                       selectFrame: SelectFrameProc; current: ThreadCurrentProc] =
  let lib = loadLib()
  if lib == nil: return
  let nextId = cast[MarkerNextProc](lib.symAddr("orxProfiler_GetNextMarkerID"))
  let name = cast[MarkerNameProc](lib.symAddr("orxProfiler_GetMarkerName"))
  let time = cast[MarkerTimeProc](lib.symAddr("orxProfiler_GetMarkerTime"))
  let pushes = cast[MarkerPushProc](lib.symAddr("orxProfiler_GetMarkerPushCount"))
  let selectFrame = cast[SelectFrameProc](lib.symAddr("orxProfiler_SelectQueryFrame"))
  let current = cast[ThreadCurrentProc](lib.symAddr("orxThread_GetCurrent"))
  result = (nextId != nil and name != nil and time != nil and pushes != nil and
            selectFrame != nil and current != nil, nextId, name, time, pushes,
            selectFrame, current)

proc markerTop*(top = 12): JsonNode =
  ## Subsystem timings for the most recent profiled frame on the current thread.
  let api = markerApi()
  if not api.ok: return newJNull()
  if api.selectFrame(0, api.current()) == 0: return newJNull()
  var rows: seq[(float64, string, uint32)]
  var id: int32 = -1
  while true:
    id = api.nextId(id)
    if id < 0: break
    let t = api.time(id)
    if t > 0:
      rows.add (t, $api.name(id), api.pushes(id))
  rows.sort(proc(a, b: (float64, string, uint32)): int = cmp(b[0], a[0]))
  result = newJArray()
  for i in 0..<min(top, rows.len):
    result.add %*{"name": rows[i][1], "ms": rows[i][0] * 1000.0, "pushes": rows[i][2]}

proc memoryUsage(): JsonNode =
  let lib = loadLib()
  if lib == nil: return newJNull()
  let usage = cast[MemoryUsageProc](lib.symAddr("orxMemory_GetUsage"))
  if usage == nil: return newJNull()
  result = newJArray()
  for kind in 0..8:
    var count, peakCount, size, peakSize, ops: uint64
    if usage(int32(kind), addr count, addr peakCount, addr size, addr peakSize, addr ops) == 0:
      continue
    result.add %*{"type": kind, "count": count, "peakCount": peakCount,
                  "size": size, "peakSize": peakSize, "operations": ops}

proc profileExtra*(markers: bool; top: int): JsonNode =
  result = newJObject()
  if markers:
    let m = markerTop(clamp(top, 1, 40))
    if m != nil: result["markers"] = m
  let mem = memoryUsage()
  if mem != nil: result["memory"] = mem
