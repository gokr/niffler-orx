## Launch profiles are explicit argv, not commands taken from a project file.
## Use the live session proxy: bash owns sandboxing, approvals and group cleanup.
import std/[os, strutils, sysrand]
import ./live
import niffler/sdk
import ./project

proc argvList(node: JsonNode; key: string): seq[string] =
  if node == nil or node.kind != JArray or node.len > 64:
    raise newException(ValueError, key & " must be an array of up to 64 strings")
  for item in node:
    if item.kind != JString or item.getStr.len > 2048 or item.getStr.find({'\0','\r','\n'}) >= 0:
      raise newException(ValueError, key & " requires single-line strings")
    result.add item.getStr

proc launchArgs*(args: JsonNode; launchId = ""; gameDir: ptr string = nil;
                 env: var seq[(string, string)]): JsonNode =
  let cwd = args.stringField("cwd")
  if not cwd.isAbsolute or not dirExists(cwd):
    raise newException(ValueError, "Expected an existing absolute working directory")
  for key in ["env", "mode"]:
    if args.hasKey(key): raise newException(ValueError, "Unsupported launch field: " & key)
  if args.hasKey("build") and args["build"].kind != JBool:
    raise newException(ValueError, "build must be boolean")
  let profile = args.stringField("profile")
  var base, selected = newJObject()
  var root = cwd
  if profile == "game" and args.hasKey("executable"):
    selected = args
  else:
    if args.hasKey("executable") or args.hasKey("args"):
      raise newException(ValueError, "Use profile game for explicit executable and args")
    let p = descriptorAt(cwd)
    root = p.root
    base = p.settings
    selected = base{"profiles", profile}
    if selected == nil:
      raise newException(ValueError, "Unknown profile: " & profile & "; check .niffler/orx.json")
  let exe = selected.stringField("executable", base.stringField("executable"))
  if exe.len == 0: raise newException(ValueError, "Missing executable")
  let timeout = if args.hasKey("timeoutSec"): args["timeoutSec"] else: selected{"timeoutSec"}
  let seconds = timeout.getInt(300)
  if seconds notin 1..3600 or (timeout != nil and timeout.kind != JInt):
    raise newException(ValueError, "timeoutSec must be an integer in 1..3600")
  let runDir = absoluteFrom(root, selected.stringField("cwd", "."))
  if not dirExists(runDir): raise newException(ValueError, "Missing cwd: " & runDir)
  for key in ["seed", "port"]:
    if not args.hasKey(key) and not selected.hasKey(key): continue
    let node = if args.hasKey(key): args[key] else: selected[key]
    if node.kind != JInt: raise newException(ValueError, key & " must be an integer")
    let value = node.getInt
    if key == "seed":
      if value < 0 or value > high(int32): raise newException(ValueError, "seed must be in 0..2147483647")
      env.add ("NIFFLER_ORX_SEED", $value)
    else:
      if value notin 1..65535: raise newException(ValueError, "port must be in 1..65535")
      env.add ("NIFFLER_ORX_PORT", $value)
  let prefix = @["timeout", "--foreground", "-k", "5", "--", $seconds]
  if gameDir != nil: gameDir[] = runDir
  var argv = prefix
  argv.add exe
  if selected.hasKey("args"): argv.add argvList(selected["args"], "args")
  var command = ""
  if args{"build"}.getBool:
    let build = argvList(if selected.hasKey("build"): selected["build"] else: base{"build"}, "build")
    if build.len == 0 or build[0].strip.len == 0: raise newException(ValueError, "Missing build executable")
    command = quoteShellCommand(prefix & build) & " && "
  if root != runDir: command.add "cd -- " & quoteShell(runDir) & " && "
  var variables: seq[string]
  if launchId.len > 0: variables.add "NIFFLER_ORX_LAUNCH_ID=" & quoteShell(launchId)
  for (key, value) in env: variables.add key & "=" & quoteShell(value)
  if variables.len > 0: command.add variables.join(" ") & " "
  command.add quoteShellCommand(argv)
  result = %*{"cwd": root, "command": command, "run_in_background": true}

proc launch*(c: Component; args: JsonNode): JsonNode =
  let session = args{"__session", "session"}.getStr
  let lease = args{"__session", "lease"}.getStr
  if session.len == 0 or lease.len == 0:
    return errResult("orx_launch requires a live Niffler session", "no-session")
  try:
    let wait = args{"readyMs"}.getInt(0)
    if args.hasKey("readyMs") and (args["readyMs"].kind != JInt or wait notin 0..30000):
      return errResult("readyMs must be in 0..30000")
    var launchId: string
    for octet in urandom(16): launchId.add octet.toHex(2)
    var gameDir: string
    var env: seq[(string, string)]
    let payload = launchArgs(args, launchId, addr gameDir, env)
    payload["__session"] = %*{"lease": lease}
    let reply = c.requestEnvelope(sessionToolSubject(session),
      callEnvelope("bash", payload, c.name), 115_000)
    if reply.kind == ekError:
      return errResult(reply.error{"message"}.getStr("Launch refused"), reply.error{"code"}.getStr)
    if reply.kind != ekResult or reply.args{"id"}.getStr.len == 0:
      return errResult(reply.args{"error"}.getStr(reply.args{"text"}.getStr("Launch refused")))
    result = reply.args
    result["profile"] = args["profile"]
    result["cwd"] = %gameDir
    result["launchId"] = %launchId
    for (key, value) in env:
      if key == "NIFFLER_ORX_SEED": result["seed"] = %parseInt(value)
      if key == "NIFFLER_ORX_PORT": result["port"] = %parseInt(value)
    var message = result{"text"}.getStr & " launchId=" & launchId & " cwd=" & gameDir
    if wait > 0:
      var probe = %*{"launchId": launchId, "cwd": gameDir, "timeoutMs": wait}
      for key in ["port", "seed"]:
        if result.hasKey(key): probe[key] = result[key]
      let check = ready(probe)
      result["readiness"] = check
      result["ok"] = check["ok"]
      if not check["ok"].getBool: result["error"] = check["error"]
      message.add " readiness=" & $check
    else: message.add " Check orx_ready before interaction."
    result["text"] = %message
  except CatchableError as e:
    result = errResult(e.msg)
