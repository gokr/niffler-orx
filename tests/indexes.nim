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
  let cyclic = loadConfig(main)
  doAssert cyclic.problems.len == 3, $cyclic.problems
  doAssert cyclic.warnings.len == 1 and "creates it empty" in cyclic.warnings[0]

  # ORX literal semantics verified against ORX 1.17-dev raw values.
  writeFile(dir / "semantics.ini", """[Config]
DefaultParent = Def
[Def]
Inherited = yes
[Base]
Body = Standard
Shots = A # B
[Child@Base]
Self = @
SameSection = @.Body
OtherSection = @Base.Body
LiteralAt = @@plain
Range = 1 ~ 5
Block = "line one
line two"
Quoted = ""Quoted
List = X #
  Y #
  Z
Empty = ""
[NoParent@@]
Own = 1
[Plain]
Body = Standard
PlainRef = @Base
[Cleared]
A = 1
! [Cleared]
B = 2
[Orphan@Missing]
X = 1
[Typo]
Reference = @Missing.Key
""")
  let sem = loadConfig(dir / "semantics.ini")
  doAssert sem.problems.len == 0, $sem.problems
  doAssert sem.unsupported.len == 0
  doAssert sem.warnings.len == 1 and "Missing" in sem.warnings[0]
  doAssert sem.defaultParent == "Def"
  doAssert sem.explain("Child")["chain"] == %*["Child", "Base", "Def"]
  doAssert sem.sections["Child"]["Body"] == "Standard"
  doAssert sem.sections["Child"]["Inherited"] == "yes"
  doAssert sem.explain("NoParent")["chain"] == %*["NoParent"]
  doAssert "Inherited" notin sem.sections["NoParent"]
  doAssert sem.explain("Plain")["chain"] == %*["Plain", "Def"]
  doAssert sem.sections["Cleared"]["B"] == "2" and "A" notin sem.sections["Cleared"]
  doAssert sem.sections["Child"]["Block"] == "line one\nline two"
  doAssert sem.sections["Child"]["Quoted"] == "\"Quoted"
  doAssert sem.sections["Child"]["List"] == "X # Y # Z"
  let child = sem.explain("Child")["keys"]
  doAssert child["Self"]["resolved"].getStr == "Child"
  doAssert child["SameSection"]["resolved"].getStr == "Standard"
  doAssert child["OtherSection"]["resolved"].getStr == "Standard"
  doAssert child["LiteralAt"].getStr.len == 0 and child["LiteralAt"]["value"].getStr == "@@plain"
  doAssert child["Range"]["random"].getBool
  doAssert not child.hasKey("LiteralAt") or not child["LiteralAt"].hasKey("resolved")
  doAssert sem.explain("Plain", "PlainRef")["keys"]["PlainRef"]["unresolved"].getStr.len > 0
  doAssert sem.explain("Orphan")["ok"].getBool
  doAssert sem.explain("Typo", "Reference")["keys"]["Reference"]["unresolved"].getStr.len > 0
  # Cleared empty parent loses its parent link; a child naming it protects it.
  writeFile(dir / "clears.ini", "[Base]\nB = 1\n[X@Base]\nK = 1\n![X]\nM = 2\n[Y@Base]\nK = 1\n[Kid@Y]\nZ = 1\n![Y]\nW = 3\n")
  let clears = loadConfig(dir / "clears.ini")
  doAssert clears.sections["X"]["M"] == "2" and "B" notin clears.sections["X"]
  doAssert clears.sections["Y"]["B"] == "1" and clears.sections["Kid"]["B"] == "1"
  # A list continuation that swallows a section header is warned about.
  writeFile(dir / "swallow.ini", "[L]\nA = X #\n[Next]\nB = 1\n")
  let swallow = loadConfig(dir / "swallow.ini")
  doAssert swallow.warnings.len == 1 and "swallowed" in swallow.warnings[0]
  doAssert "Next" notin swallow.sections
  # Conditional includes and command lines are reported, never executed.
  writeFile(dir / "cond.ini", "@debug?extra.ini@\n% Command.DoThing\n[Kept]\nK = 1\n")
  let cond = loadConfig(dir / "cond.ini")
  doAssert cond.problems.len == 0 and cond.unsupported.len == 2
  doAssert cond.unsupported[0].contains("conditional include")
  doAssert cond.unsupported[1].contains("command line")
  doAssert cond.sections["Kept"]["K"] == "1"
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
