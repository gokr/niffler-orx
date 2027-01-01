## Optional image processing is isolated from the game and the workspace's Python path.
import std/[times, os, strutils]
import niffler/sdk
import ./live

const helper = staticRead("images.py")

proc visual*(args: JsonNode): JsonNode =
  let cwd = args{"cwd"}.getStr
  if not cwd.isAbsolute or not dirExists(cwd): return errResult("Expected absolute game workspace cwd")
  var payload = %*{"cwd":cwd}
  var b: Bridge
  try:
    case args{"action"}.getStr
    of "capture":
      b = openBridge(6000, resolvePort(args))
      let status = b.request("PING")
      status.checkIdentity(args)
      let start = getTime()
      payload["since"] = %(start.toUnix * 1_000_000_000 + start.nanosecond.int64)
      let capture = b.withheld(b.request("EVAL Screenshot.Capture"))
      if not capture{"ok"}.getBool: return capture
      let file = capture{"result"}.getStr
      if file.len notin 1..255 or file.find({'\0','\r','\n'}) >= 0:
        return errResult("Invalid screenshot filename")
      payload["source"] = %file
      payload["requestFrame"] = status["frame"]
      if capture{"captureFrame"}.getBiggestInt(-1) >= 0:
        payload["captureFrame"] = capture["captureFrame"]
      if status.hasKey("launchId"): payload["launchId"] = status["launchId"]
      if b.withheld(payload){"source"} == nil: return errResult("Invalid capture metadata")
      b.close()
    of "compare":
      if not args.hasKey("baseline") or not args.hasKey("actual"): return errResult("Need baseline and actual")
      for key in ["baseline", "actual", "mask", "tolerance", "maxChanged"]:
        if args.hasKey(key): payload[key] = args[key]
    else: return errResult("Expected capture or compare")
    if ($payload).len > 4096: return errResult("Oversized image request")
    let run = runArgv("python3", @["-I", "-c", helper, $payload], timeoutMs = 10000)
    if run.code != 0: return errResult("Image processing failed; check Python 3 and Pillow")
    result = parseJson(run.output)
    if b != nil: result = b.withheld(result)
  except CatchableError as e: result = errResult(e.msg)
  finally:
    if b != nil: b.close()
