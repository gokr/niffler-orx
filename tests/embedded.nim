## Minimal Norx game exercising embedded mode without loading a plugin.
import norx
when defined(niffler): import ../bridge/nifflerbridge

var ticks: int
proc start(): orxSTATUS {.cdecl.} =
  if objectCreateFromConfig("Scene") == nil: return STATUS_FAILURE
  when defined(niffler):
    if initNiffler() == STATUS_FAILURE: return STATUS_FAILURE
    stopNiffler()
    if initNiffler() == STATUS_FAILURE: return STATUS_FAILURE
    watch("game.ticks", ticks)
    watch("game.active", true)
    watch("input.go", isActive("Go").uint32 != 0)
    watch("input.goValue", getValue("Go").float)
    watch("removed", false)
    unwatch("removed")
  STATUS_SUCCESS

proc run(): orxSTATUS {.cdecl.} =
  inc ticks
  STATUS_SUCCESS

proc stop() {.cdecl.} =
  when defined(niffler): stopNiffler()
execute(start, run, stop)
