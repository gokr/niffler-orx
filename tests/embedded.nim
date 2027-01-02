## Minimal Norx game exercising embedded mode without loading a plugin.
import norx
when defined(niffler):
  import std/[json, monotimes, times]
  import ../bridge/nifflerbridge
  var level: int
  var simTime = 0.0'f32
  var frames = 0

var ticks: int
proc start(): orxSTATUS {.cdecl.} =
  if objectCreateFromConfig("Scene") == nil: return STATUS_FAILURE
  when defined(niffler):
    # Geometry/overlay fixture: a viewport with a camera and two physical objects.
    if viewportCreateFromConfig("Viewport") == nil: return STATUS_FAILURE
    discard objectCreateFromConfig("Box")
    discard objectCreateFromConfig("Circle")
  when defined(niffler):
    if initNiffler() == STATUS_FAILURE: return STATUS_FAILURE
    stopNiffler()
    if initNiffler() == STATUS_FAILURE: return STATUS_FAILURE
    watch("game.ticks", ticks)
    watch("game.level", level)
    watch("game.seed", seed())
    watch("game.simTime", simTime)
    watch("game.frames", frames)
    registerAction("level.load", %*{"level":"integer"}, proc(args: JsonNode): JsonNode =
      let target = args["level"].getInt
      if target notin 1..5: return %*{"ok":false,"error":"Invalid level"}
      level = target
      %*{"ok":true})
    # Synthetic event load confined to the disposable fixture, not a game API.
    registerAction("test.churn", %*{}, proc(args: JsonNode): JsonNode =
      let start = getMonoTime()
      for _ in 1..64:
        let obj = objectCreateFromConfig("Bullet")
        if obj == nil or objectDelete(obj) != STATUS_SUCCESS: return %*{"ok":false}
      %*{"ok":true, "ns":(getMonoTime() - start).inNanoseconds})
    watch("game.active", true)
    watch("input.go", isActive("Go").uint32 != 0)
    watch("input.goValue", getValue("Go").float)
    watch("removed", false)
    unwatch("removed")
  STATUS_SUCCESS

proc run(): orxSTATUS {.cdecl.} =
  inc ticks
  when defined(niffler):
    inc frames
    simTime += advanceTime(0.016'f32)
  STATUS_SUCCESS

proc stop() {.cdecl.} =
  when defined(niffler): stopNiffler()
execute(start, run, stop)
