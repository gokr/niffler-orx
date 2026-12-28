## Equivalent to ORX's orxPLUGIN_DECLARE_ENTRY_POINT macro, with no C shim.
import norx
import ./nifflerbridge

proc orxPlugin_Entry_Init(count: ptr orxU32; info: ptr ptr orxPLUGIN_USER_FUNCTION_INFO): orxSTATUS {.cdecl, exportc, dynlib.} =
  count[] = 0
  info[] = nil
  initNiffler()

proc orxPlugin_Entry_Exit(): orxSTATUS {.cdecl, exportc, dynlib.} =
  stopNiffler()
  STATUS_SUCCESS

proc orxPlugin_Entry_Swap(mode: orxPLUGIN_ENTRY_MODE): orxSTATUS {.cdecl, exportc, dynlib.} =
  case mode
  of PLUGIN_ENTRY_MODE_SWAP_IN: initNiffler()
  of PLUGIN_ENTRY_MODE_SWAP_OUT: orxPlugin_Entry_Exit()
  else: STATUS_SUCCESS
