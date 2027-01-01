## Offline profile checks. Never dispatch a tool or require a display.
import std/[os, osproc, strutils, tempfiles]
import niffler/sdk
import ../orx/launch

let cwd = getCurrentDir()
var env: seq[(string, string)]
proc rejected(plan: JsonNode) =
  try:
    var env: seq[(string, string)]
    discard launchArgs(plan, env = env)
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
  var env: seq[(string, string)]
  let staged = launchArgs(args, "session-test", addr gameDir, env)
  doAssert gameDir == dir / "bin" and "NIFFLER_ORX_LAUNCH_ID=session-test" in staged["command"].getStr
  doAssert staged["run_in_background"].getBool and staged["cwd"].getStr == dir
  doAssert "built" notin staged["command"].getStr
  args["build"] = %true
  let compiled = launchArgs(args, env = env)
  doAssert execCmdEx(compiled["command"].getStr).output.strip == "built$(echo literal)"
  rejected(%*{"profile":"bad", "cwd":dir})
  rejected(%*{"profile":"demo", "cwd":dir, "args":[]})
profiles()
doAssert not launch(nil, %*{"profile":"missing", "cwd":cwd})["ok"].getBool
let literal = "one ' argument $(echo unexpected); two"
let plan = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"printf", "args":["%s",literal]}, env = env)
let (output, code) = execCmdEx(plan["command"].getStr)
doAssert code == 0 and output.strip(leading = false, chars = {'\r', '\n'}) == literal
let timed = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"sleep", "args":["5"], "timeoutSec":1}, env = env)
doAssert execCmdEx(timed["command"].getStr).exitCode == 124
# seed/port are passed as env, validated and never interpolated into argv.
var env2: seq[(string, string)]
let seeded = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"printf", "args":["%s","x"], "seed":42, "port":4242}, env = env2)
doAssert env2 == @[("NIFFLER_ORX_SEED", "42"), ("NIFFLER_ORX_PORT", "4242")]
doAssert "NIFFLER_ORX_SEED=42" in seeded["command"].getStr
for bad in [%*{"profile":"game","cwd":cwd,"executable":"x","seed":(-1)},
            %*{"profile":"game","cwd":cwd,"executable":"x","port":70000},
            %*{"profile":"game","cwd":cwd,"executable":"x","seed":"1"}]:
  var e3: seq[(string, string)]
  try:
    discard launchArgs(bad, env = e3)
    doAssert false, $bad
  except ValueError: discard
echo "Launch validation, literal argv, timeout and missing-session checks passed"
