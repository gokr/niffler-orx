## Offline profile checks. Never dispatch a tool or require a display.
import std/[os, osproc, strutils]
import niffler/sdk
import ../orx/launch

let cwd = getCurrentDir()
proc rejected(plan: JsonNode) =
  try:
    discard launchArgs(plan)
    doAssert false, $plan
  except ValueError: discard

for plan in [
    %*{"profile":"game", "cwd":cwd, "executable":"./rockrun"},
    %*{"profile":"game", "cwd":cwd, "executable":"./rockrun", "args":["-c","other.ini"]},
    %*{"profile":"game", "cwd":cwd, "executable":"./demo", "args":"bad"},
    %*{"profile":"game", "cwd":cwd, "executable":"./demo", "timeoutSec":0},
    %*{"profile":"game", "cwd":cwd, "executable":"./demo", "args":["a\nb"]},
    %*{"profile":"rockrun", "cwd":cwd, "mode":"bad"},
    %*{"profile":"rockrun", "cwd":cwd, "args":["override"]}]:
  rejected(plan)
let staged = launchArgs(%*{"profile":"rockrun", "cwd":cwd, "mode":"test_mp"})
doAssert staged["run_in_background"].getBool and staged["command"].getStr.endsWith("scripts/rockrun-debug.sh test_mp")
doAssert not launch(nil, %*{"profile":"rockrun", "cwd":cwd})["ok"].getBool
let literal = "one ' argument $(echo unexpected); two"
let plan = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"printf", "args":["%s",literal]})
let (output, code) = execCmdEx(plan["command"].getStr)
doAssert code == 0 and output.strip(leading = false, chars = {'\r', '\n'}) == literal
let timed = launchArgs(%*{"profile":"game", "cwd":cwd, "executable":"sleep", "args":["5"], "timeoutSec":1})
doAssert execCmdEx(timed["command"].getStr).exitCode == 124
echo "Launch validation, literal argv, timeout and missing-session checks passed"
