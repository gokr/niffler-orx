import std/[json, os, strutils, tempfiles]
import ../orx/bindings

proc fixtures() =
  createDir("var")
  let root = createTempDir("api-", "", "var")
  defer: removeDir(root)
  for folder in ["src", "orx/code/include", "orx/code/src", "samples"]:
    createDir(root / folder)
  writeFile(root / "src/wrapper.nim", """type
  enum_orxMODE_t* {.size: sizeof(cuint).} = enum
    MODE_FIRST = 0, MODE_OTHER = 1
  orxMODE* = enum_orxMODE_t
  orxCALLBACK* = proc (obj: pointer;
    ctx: pointer): void {.cdecl.}
const
  OBJECT_FLAG_TEST* = 32
proc move*(v: ptr Obj): int {.importc: "orxObject_Move".}
proc move*(v: ptr Frame): int {.importc: "orxFrame_Move".}
""")
  let header = root / "orx/code/include/test.h"
  writeFile(header, """/** Moves an object.
 * @deprecated Use something else.
 */
extern orxDLLAPI int orxFASTCALL orxObject_Move(Obj *obj);
""")
  writeFile(root / "orx/code/src/test.c", "void other() { orxObject_Move(obj); }\nint orxFASTCALL orxObject_Move(Obj *obj)\n{\n}\n")
  writeFile(root / "src/helpers.nim", "proc move*(obj: Obj) = discard\n")
  writeFile(root / "samples/demo.nim", "remove(obj)\nobj.move()\n")
  let details = apiLookup(root, "move", details = true)
  let obj = details["bindings"][0]
  doAssert obj["header"]["deprecated"].getBool and obj["header"]["line"].getInt == 4
  doAssert obj["implementation"]["line"].getInt == 2
  doAssert obj["ownership"].getStr == "unknown"
  doAssert "header" notin details["bindings"][1]
  doAssert details["relatedNim"]["examples"][0]["line"].getInt == 2
  doAssert details["relatedNim"]["helpers"].len == 1
  doAssert "header" notin apiLookup(root, "move")["bindings"][0]
  doAssert "ctx: pointer" in apiLookup(root, "orxCALLBACK")["definition"]["declaration"].getStr
  doAssert apiLookup(root, "orxMODE_OTHER")["definition"]["kind"].getStr == "enumMember"
  doAssert apiLookup(root, "orxOBJECT_FLAG_TEST")["definition"]["kind"].getStr == "flag"
  doAssert apiLookup(root, "orxMODE")["definition"]["kind"].getStr == "enum"

fixtures()
if paramCount() > 0:
  let root = paramStr(1)
  let code = getEnv("ORX")
  let data = apiLookup(root, "orxObject_SetPosition", details = true, code = code)
  let binding = data["bindings"][0]
  doAssert binding["ownership"].getStr == "unknown"
  doAssert data["relatedNim"].hasKey("helpers")
  if code.len > 0:
    doAssert "parent's reference frame" in binding["header"]["documentation"].getStr
    doAssert binding["implementation"]["file"].getStr.endsWith("orxObject.c")
    let raw = apiLookup(root, "orxConfig_DuplicateRawValue", details = true, code = code)
    doAssert "orxString_Delete" in raw["bindings"][0]["ownership"].getStr
  for symbol in ["orxEVENT_HANDLER", "orxEVENT_TYPE_PHYSICS", "VIEWPORT_KU32_FLAG_NO_DEBUG"]:
    echo apiLookup(root, symbol)["definition"]
  echo binding
