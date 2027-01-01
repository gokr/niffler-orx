## Offline profile checks. Never dispatch a tool or require a display.
import std/[os, osproc, strutils, tempfiles]
import niffler/sdk
import ../orx/launch

let cwd = getCurrentDir()
proc rejected(plan: JsonNode) =
  try:
    discard launchArgs(plan)
    doAssert false, $plan
  except ValueError: discard

for plan in [
    %*{"profile":"game", "cwd":cwd},
    %*{"profile":"other", "cwd":cwd, "executable":"./demo"},
    %*{"profile":"game", "cwd":cwd, "executable":"./demo", "args":"bad"},
    %*{"profile":"game", "cwd":cwd, "executable":"./demo", "timeoutSec":0},
    %*{"profile":"game", "cwd":cwd, "executable":"./demo", "args":["a\nb"]},
    %*{"profile":"missing", "cwd":cwd, "mode":"bad"},
    %*{"profile":"missing", "cwd":cwd, "args":["override"]}]:
  rejected(plan)
proc profiles() =
  let dir = absolutePath(createTempDir("profile-", "", "var"))
  defer: removeDir(dir)
  createDir(dir / ".niffler")
  createDir(dir / "bin")
  let descriptor = dir / ".niffler/orx.json"
  writeFile(descriptor, """{"build":["printf","built"],"executable":"printf","profiles":{
    "demo":{"cwd":"bin","args":["%s","$(echo literal)"]},"bad":{"args":"no"}}}""")
  let args = %*{"profile":"demo", "cwd":dir / "bin"}
  var gameDir: string
  let staged = launchArgs(args, "session-test", addr gameDir)
  doAssert gameDir == dir / "bin" and "NIFFLER_ORX_LAUNCH_ID=session-test" in staged["command"].getStr
  doAssert staged["run_in_background"].getBool and staged["cwd"].getStr == dir
  doAssert "built" notin staged["command"].getStr
  args["build"] = %true
  let compiled = launchArgs(args)
  doAssert execCmdEx(compiled["command"].getStr).output.strip == "built$(echo literal)"
  rejected(%*{"profile":"bad", "cwd":dir})
  rejected(%*{"profile":"demo", "cwd":dir, "args":[]})
profiles()
doAssert not launch(nil, %*{"profile":"missing", "cwd":cwd})["ok"].getBool
let literal = "one ' argument $(echo unexpected); two"
let plan = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"printf", "args":["%s",literal]})
let (output, code) = execCmdEx(plan["command"].getStr)
doAssert code == 0 and output.strip(leading = false, chars = {'\r', '\n'}) == literal
let timed = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"sleep", "args":["5"], "timeoutSec":1})
doAssert execCmdEx(timed["command"].getStr).exitCode == 124
echo "Launch validation, literal argv, timeout and missing-session checks passed"
