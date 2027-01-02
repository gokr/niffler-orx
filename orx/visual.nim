## Optional image processing is isolated from the game and the workspace's Python path.
import std/[times, os, strutils]
import niffler/sdk
import ./live

const helper = staticRead("images.py")

proc runHelper(payload: JsonNode): JsonNode =
  if ($payload).len > 2_000_000: return errResult("Oversized image request")
  let run = runArgv("python3", @["-I", "-c", helper, $payload], timeoutMs = 15000)
  if run.code != 0: return errResult("Image processing failed; check Python 3 and Pillow")
  parseJson(run.output)

proc visual*(args: JsonNode): JsonNode =
  let cwd = args{"cwd"}.getStr
  if not cwd.isAbsolute or not dirExists(cwd): return errResult("Expected absolute game workspace cwd")
  var payload = %*{"cwd":cwd}
  var b: Bridge
  try:
    case args{"action"}.getStr
    of "capture":
      b = openBridge(8000, resolvePort(args))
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
      let layers = args{"overlay"}
      if layers != nil:
        if layers.kind != JObject: return errResult("overlay must be an object")
        if layers{"geometry"}.getBool or layers{"bodies"}.getBool or layers{"viewports"}.getBool or
            layers{"labels"}.getBool or layers{"bounds"}.getBool or layers{"camera"}.getBool:
          let geom = b.withheld(b.request("GEOMETRY", 4000))
          if not geom{"ok"}.getBool:
            return errResult("Geometry unavailable: " & geom{"error"}.getStr("old bridge"))
          payload["geometry"] = geom
          payload["viewports"] = %layers{"viewports"}.getBool(true)
          payload["bounds"] = %layers{"bounds"}.getBool(true)
          payload["labels"] = %layers{"labels"}.getBool(false)
        else:
          payload["geometry"] = %*{"viewports": [], "objects": []}
      if b.withheld(payload){"source"} == nil: return errResult("Invalid capture metadata")
      b.close()
    of "compare":
      if not args.hasKey("baseline") or not args.hasKey("actual"): return errResult("Need baseline and actual")
      for key in ["baseline", "actual", "mask", "tolerance", "maxChanged"]:
        if args.hasKey(key): payload[key] = args[key]
    of "sheet":
      let frames = args{"frames"}
      if frames == nil or frames.kind != JArray or frames.len notin 1..64:
        return errResult("sheet needs frames: 1..64 local image names")
      payload["frames"] = frames
      if args.hasKey("columns"): payload["columns"] = args["columns"]
      payload["labels"] = %(if args.hasKey("labels"): args["labels"].getBool else: true)
    of "overlay":
      if not args.hasKey("source"): return errResult("overlay needs source image")
      payload["source"] = args["source"]
      b = openBridge(8000, resolvePort(args))
      let status = b.request("PING")
      status.checkIdentity(args)
      let geom = b.withheld(b.request("GEOMETRY", 4000))
      if not geom{"ok"}.getBool:
        return errResult("Geometry unavailable: " & geom{"error"}.getStr("old bridge"))
      payload["geometry"] = geom
      for key in ["viewports", "bounds", "labels"]:
        payload[key] = %(if args.hasKey(key): args[key].getBool else: true)
    else: return errResult("Expected capture, compare, sheet or overlay")
    result = runHelper(payload)
    if b != nil: result = b.withheld(result)
  except CatchableError as e: result = errResult(e.msg)
  finally:
    if b != nil: b.close()
