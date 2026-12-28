import std/[json, os, tempfiles, strutils]
import ../orx/[iniindex, dependencies]

proc fixtures() =
  createDir("var")
  let dir = createTempDir("deps-", "", "var")
  defer: removeDir(dir)
  let main = dir / "game.ini"
  writeFile(dir / "base.ini", "[Base]\nChildList = A # B\nBody = Old\n")
  writeFile(main, """@base.ini@
[Hero@Base]
ChildList += C
Body = HeroBody
AnimationSet = Anim
Graphic = %Object.Create Enemy
[HeroBody]
PartList = Feet
[Feet]
SelfFlags = 0x1
CheckMask = 0x4
[A]
ChildList = Hero
[B]
Graphic = Missing
[Anim]
StartAnimList = Idle
Idle = Rest
Idle-> = .Idle
[Rest]
Texture = rest.png
[Other]
String = Hero
Body = @Other.Body
""")
  writeFile(dir / "main.nim", "# objectCreateFromConfig(\"Hero\")\nlet p = objectCreateFromConfig(\"Hero\")\n")
  let cfg = loadConfig(main)
  let view = cfg.graph("Hero", depth = 8)
  doAssert view["ok"].getBool and not view["truncated"].getBool
  doAssert view["physics"]["Feet"]["CheckMask"]["value"].getStr == "0x4"
  doAssert cfg.graph("Hero", limit = 1)["truncated"].getBool
  doAssert cfg.graph("Hero", depth = 1)["physics"].len == 0
  doAssert not cfg.graph("Missing")["ok"].getBool
  var missing, inherited, appended, texture: bool
  for edge in view["edges"]:
    case edge["target"].getStr
    of "Old", "Enemy": doAssert false
    of "Missing": missing = not edge["defined"].getBool
    of "A": inherited = edge["owner"].getStr == "Base" and edge["file"].getStr.endsWith("base.ini")
    of "C": appended = edge["line"].getInt == 3
    of "rest.png": texture = edge["depth"].getInt == 3
    else: discard
  doAssert missing and inherited and appended and texture
  doAssert cfg.references("Base")["references"][0]["key"].getStr == "@parent"
  doAssert cfg.references("rest.png", "asset")["references"].len == 1
  doAssert cfg.references("rest.png")["references"].len == 0
  doAssert cfg.references("Rest")["references"].len == 2
  doAssert cfg.references("A", limit = 1)["truncated"].getBool
  let refs = cfg.references("Hero", nimDir = dir)["references"]
  doAssert refs.len == 2 and refs[1]["heuristic"].getBool and refs[1]["line"].getInt == 2

fixtures()
if paramCount() == 1:
  let root = paramStr(1)
  let cfg = loadConfig(root / "data/config/rockrun.ini")
  let graph = cfg.graph("Player")
  doAssert "PlayerPart" in graph["physics"]
  doAssert cfg.references("idle.png", "asset")["references"].len > 0
  let sites = cfg.references("Player", nimDir = root / "src")
  doAssert sites["references"].len > 0 and not sites["truncated"].getBool
  echo graph["edges"].len, " edges; ", graph["physics"], "\n", sites
