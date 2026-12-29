import std/[json, os, strutils, tempfiles]
import ../orx/[project, validate, iniindex, dependencies, bindings]

proc fixtures() =
  createDir("var")
  let tmp = absolutePath(createTempDir("projects-", "", "var"))
  defer: removeDir(tmp)
  let root = tmp / "orbit"
  createDir(root / ".git")
  createDir(root / "src")
  createDir(root / "art")
  writeFile(root / "src/main.c", "int main(void) {return 0;}")
  writeFile(root / "art/ship.png", "fixture")
  let args = %*{"cwd": root / "src"}
  writeFile(root / "orbit.ini", """[Resource]
Texture = art
[Level1]
AnimationSet = ShipAnims
[ShipAnims]
Prefix = Ship
StartAnim = Idle
Idle-> = Idle # .Fly
[ShipIdle]
Texture = ship.png
[ShipFly]
Texture = pixel
""")
  writeFile(root / "other.ini", "[Level1]\nBody = Missing\n")
  let p = discoverProject(args)
  doAssert p.ini == root / "orbit.ini" and p.root == root
  doAssert validateProject(args)["problems"].len == 0
  doAssert loadConfig(p.ini).references("ShipFly")["references"].len == 1
  let other = %*{"cwd":root, "iniFile":"other.ini"}
  doAssert validateProject(other)["problems"].len == 1
  moveFile(p.ini, root / "demo.ini")
  try:
    discard discoverProject(args)
    doAssert false
  except ValueError as e: doAssert "Ambiguous" in e.msg
  createDir(root / ".niffler")
  let manifest = root / ".niffler/orx.json"
  writeFile(manifest, """{"name":"flight","config":"demo.ini","build":["touch","unwanted"],
    "assets":{"texture":["art"]},"profiles":{"custom":{}}}""")
  let report = describeProject(args)
  doAssert report["profiles"] == %*["custom"] and report["name"].getStr == "flight"
  doAssert report["assets"]["texture"] == %*[root / "art"]
  doAssert validateProject(args)["problems"].len == 0
  doAssert discoverProject(other).ini == root / "other.ini"
  doAssert not fileExists(root / "unwanted")
  removeFile(root / "art/ship.png")
  doAssert validateProject(args)["problems"].len == 1
  writeFile(manifest, """{"profiles":42}""")
  try:
    discard discoverProject(args)
    doAssert false
  except ValueError: discard
  removeFile(manifest)
  delEnv("NORX_DIR")
  delEnv("ORX")
  putEnv("NIMBLE_DIR", tmp / "nimble")
  doAssert enginePaths(args).norx.len == 0
  let pkg = tmp / "nimble/pkgs2/norx-1.0-x"
  createDir(pkg)
  writeFile(pkg / "wrapper.nim", "proc jump*() {.importc: \"orxJump\".}\n")
  doAssert apiLookup(enginePaths(args).norx, "jump")["total"].getInt == 1
  let dep = root / "vendor/norx"
  createDir(dep / "src")
  writeFile(dep / "src/wrapper.nim", "")
  writeFile(dep / "norx.nimble", "")
  doAssert enginePaths(args).norx == dep
  putEnv("NORX_DIR", pkg)
  doAssert enginePaths(args).norx == pkg
  echo "Generic discovery, validation, profiles and SDK lookup passed"

for dir in commandLineParams():
  let report = validateProject(%*{"cwd":dir})
  echo report["iniFile"], ": ", report["sections"], " sections; warnings: ", report["warnings"]
  doAssert report["problems"].len == 0, $report["problems"]
fixtures()
