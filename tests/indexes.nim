import std/[json, os, strutils, tables, tempfiles]
import ../orx/[iniindex, bindings]

proc fixtures() =
  let dir = createTempDir("indexes-", "", "var")
  defer: removeDir(dir)
  let main = dir / "game.ini"
  writeFile(dir / "base.ini", "[Base]\nBody = Standard ; note\nChildList = A # B\n[Middle@Base]\nChildList += C\n")
  writeFile(main, "@base.ini@ ; include\n[Player@Middle]\nBody = Custom\nChildList += D\nRow = \" ##; \"\nValue = %Object.Create Enemy\n[Sibling@Base]\n")
  let cfg = loadConfig(main)
  doAssert cfg.problems.len == 0
  let view = cfg.explain("Player")
  doAssert view["chain"] == %*["Player", "Middle", "Base"]
  let keys = view["keys"]
  doAssert keys["ChildList"]["value"].getStr == "A # B # C # D"
  doAssert keys["ChildList"]["origins"].len == 3
  doAssert keys["Body"]["origins"][0]["line"].getInt == 3
  doAssert cfg.sections["Sibling"]["Body"] == "Standard"
  doAssert cfg.sections["Sibling"]["ChildList"] == "A # B"
  doAssert cfg.sections["Player"]["Row"] == " ##; "
  doAssert cfg.sections["Player"]["Value"] == "%Object.Create Enemy"
  doAssert not cfg.explain("Player", "Nope")["ok"].getBool
  writeFile(main, "@game.ini@\n@missing.ini@\n[A@B]\n[B@A]\n[C@Missing]\n")
  doAssert loadConfig(main).problems.len == 4
  createDir(dir / "src")
  writeFile(dir / "src/wrapper.nim", """proc setPosition*(v: ptr orxOBJECT): orxSTATUS {.cdecl,
    importc: "orxObject_SetPosition".}
proc setPosition*(v: ptr orxFRAME): orxSTATUS {.importc: "orxFrame_SetPosition".}
""")
  doAssert apiLookup(dir, "setPosition")["total"].getInt == 2
  let obj = apiLookup(dir, "orxObject_SetPosition")["bindings"]
  doAssert obj.len == 1 and obj[0]["line"].getInt == 1
  doAssert "ptr orxOBJECT" in obj[0]["signature"].getStr

createDir("var")
fixtures()
if paramCount() >= 1:
  let api = apiLookup(paramStr(1), "setPosition")
  let obj = apiLookup(paramStr(1), "orxObject_SetPosition")["bindings"]
  doAssert obj.len == 1 and obj[0] in api["bindings"]
  echo api["total"], " overloads; ", obj
if paramCount() >= 2:
  let cfg = loadConfig(paramStr(2))
  echo cfg.sections.len, " sections; ", cfg.explain("Player", "Body")
  doAssert cfg.sections["Player"]["Body"] == "PlayerBody" and "Level1" in cfg.sections
