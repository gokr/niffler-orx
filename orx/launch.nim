## Launch profiles are explicit argv, not commands taken from a project file.
## Use the live session proxy: bash owns sandboxing, approvals and group cleanup.
import std/[os, strutils]
import niffler/sdk

proc launchArgs*(args: JsonNode): JsonNode =
  let cwd = args{"cwd"}.getStr
  if not cwd.isAbsolute or not dirExists(cwd):
    raise newException(ValueError, "Expected an existing absolute working directory")
  let seconds = args{"timeoutSec"}.getInt(300)
  if seconds notin 1..3600 or (args.hasKey("timeoutSec") and args["timeoutSec"].kind != JInt):
    raise newException(ValueError, "timeoutSec must be an integer in 1..3600")
  var argv: seq[string]
  if args.hasKey("env"): raise newException(ValueError, "Launch environment overrides are not supported")
  case args{"profile"}.getStr
  of "rockrun":
    if args.hasKey("executable") or args.hasKey("args"):
      raise newException(ValueError, "Rockrun profile supplies its own executable and arguments")
    let mode = args{"mode"}.getStr("play")
    if mode notin ["play", "test", "test_mp"] or (args.hasKey("mode") and args["mode"].kind != JString):
      raise newException(ValueError, "Expected play, test or test_mp")
    if not fileExists(cwd / "scripts/rockrun-debug.sh"):
      raise newException(ValueError, "For rockrun, cwd must be the niffler-orx checkout")
    argv.add @["env", "BRIDGE_MODE=embedded", "ROCKRUN_TIMEOUT=" & $seconds,
      "bash", "scripts/rockrun-debug.sh", mode]
  of "game":
    let exe = args{"executable"}.getStr
    if exe.len == 0 or exe.len > 1024 or exe.find({'\0','\r','\n'}) >= 0 or args.hasKey("mode"):
      raise newException(ValueError, "Provide a game executable and no Rockrun mode")
    # Keep the child in the process manager's group on manual stop.
    argv = @["timeout", "--foreground", "-k", "5", "--", $seconds, exe]
    if args.hasKey("args"):
      if args["args"].kind != JArray or args["args"].len > 64:
        raise newException(ValueError, "Expected up to 64 arguments")
      for item in args["args"]:
        if item.kind != JString or item.getStr.len > 2048 or item.getStr.find({'\0','\r','\n'}) >= 0:
          raise newException(ValueError, "Expected single-line string arguments")
        argv.add item.getStr
    if exe.extractFilename == "rockrun" and (not args.hasKey("args") or args["args"].len < 2 or
        args["args"][0].getStr != "-c" or args["args"][1].getStr != "test.ini"):
      raise newException(ValueError, "Rockrun requires -c test.ini as its first arguments")
  else: raise newException(ValueError, "Expected rockrun or game profile")
  result = %*{"cwd": cwd, "command": quoteShellCommand(argv), "run_in_background": true}

proc launch*(c: Component; args: JsonNode): JsonNode =
  let session = args{"__session", "session"}.getStr
  let lease = args{"__session", "lease"}.getStr
  if session.len == 0 or lease.len == 0:
    return errResult("orx_launch requires a live Niffler session", "no-session")
  try:
    let payload = launchArgs(args)
    payload["__session"] = %*{"lease": lease}
    let reply = c.requestEnvelope(sessionToolSubject(session),
      callEnvelope("bash", payload, c.name), 115_000)
    if reply.kind == ekError:
      return errResult(reply.error{"message"}.getStr("Launch refused"), reply.error{"code"}.getStr)
    if reply.kind != ekResult or reply.args{"id"}.getStr.len == 0:
      return errResult(reply.args{"error"}.getStr(reply.args{"text"}.getStr("Launch refused")))
    result = reply.args
    result["profile"] = args["profile"]
    result["cwd"] = args["cwd"]
    result["timeoutSec"] = %args{"timeoutSec"}.getInt(300)
    result["text"] = %(result{"text"}.getStr & " Launch is not readiness. Verify orx_live status.cwd against the game directory before sending commands.")
  except CatchableError as e:
    result = errResult(e.msg)
