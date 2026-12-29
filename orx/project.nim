## Data-only discovery. Never evaluate config.nims, a nimble file or a build
## command to answer a read-only query.
import std/[algorithm, json, os, strutils]

const descriptor = ".niffler/orx.json"

type Project* = object
  root*, ini*, manifest*: string
  settings*: JsonNode

proc absoluteFrom*(root, path: string): string =
  if path.len == 0: return ""
  absolutePath(path.expandTilde, root).normalizedPath

proc directory*(args: JsonNode): string =
  let cwd = args{"cwd"}.getStr
  result = if cwd.len == 0: getCurrentDir() else: absolutePath(cwd).normalizedPath
  if not dirExists(result): raise newException(ValueError, "Missing directory: " & result)

iterator ancestors(cwd: string): string =
  var current = cwd
  while true:
    yield current
    if dirExists(current / ".git") or fileExists(current / ".git"): break
    let parent = current.parentDir
    if parent.len == 0 or parent == current: break
    current = parent

proc stringField*(obj: JsonNode; key: string; fallback = ""): string =
  if obj{key} == nil: return fallback
  let value = obj[key].getStr
  if value.strip.len == 0 or value.find({'\0','\r','\n'}) >= 0:
    raise newException(ValueError, key & " must be a nonempty single-line string")
  value

proc descriptorAt*(cwd: string): Project =
  result = Project(root: cwd, settings: newJObject())
  for dir in ancestors(cwd):
    let path = dir / descriptor
    if not fileExists(path): continue
    if getFileSize(path) > 65536: raise newException(ValueError, "Oversize " & path)
    let settings = parseFile(path)
    if settings.kind != JObject: raise newException(ValueError, "Expected JSON object: " & path)
    for key in ["assets", "profiles"]:
      if settings.hasKey(key) and settings[key].kind != JObject:
        raise newException(ValueError, key & " must be an object: " & path)
    for key in ["name", "config", "executable", "norxDir", "orxDir"]:
      discard settings.stringField(key)
    if settings.hasKey("profiles"):
      for name, profile in settings["profiles"]:
        if profile.kind != JObject: raise newException(ValueError, "Expected profile object: " & name)
    return Project(root: dir, manifest: path, settings: settings)

proc discoverProject*(args: JsonNode): Project =
  let cwd = directory(args)
  result = descriptorAt(cwd)
  let explicit = args.stringField("iniFile")
  if explicit.len > 0:
    result.ini = absoluteFrom(cwd, explicit)
    if result.manifest.len == 0 and not result.ini.isRelativeTo(cwd):
      result = descriptorAt(result.ini.parentDir)
      result.ini = absoluteFrom(cwd, explicit)
  elif result.settings.hasKey("config"):
    result.ini = absoluteFrom(result.root, result.settings["config"].getStr)
  else:
    var candidates: seq[string]
    for dir in ancestors(result.root):
      let names = [result.settings{"name"}.getStr, dir.extractFilename,
                   result.settings{"executable"}.getStr.extractFilename.changeFileExt("")]
      var preferred, executableMatches: seq[string]
      for sub in ["", "data/config", "config", "data", "bin"]:
        for path in walkFiles(dir / sub / "*.ini"):
          if not fileExists(path): continue
          candidates.add path
          let stem = path.splitFile.name
          if stem in names or fileExists(dir / (stem & ".nimble")): preferred.add path
          elif fileExists(dir / stem): executableMatches.add path
      if preferred.len == 0: preferred = executableMatches
      if preferred.len == 1 or candidates.len == 1:
        result.root = dir
        result.ini = if preferred.len == 1: preferred[0] else: candidates[0]
        break
      if candidates.len > 1:
        candidates.sort()
        raise newException(ValueError, "Ambiguous INIs; specify iniFile or " & descriptor & ": " & candidates[0..<min(8,candidates.len)].join(", "))
      if result.manifest.len > 0: break
  if result.ini.len == 0:
    raise newException(ValueError, "No entry INI under " & cwd & "; specify iniFile or " & descriptor)
  if not fileExists(result.ini): raise newException(ValueError, "Missing INI: " & result.ini)

proc assetDirs*(p: Project; group: string): seq[string] =
  let configured = p.settings{"assets", group}
  if configured != nil:
    if configured.kind != JArray or configured.len == 0:
      raise newException(ValueError, "assets." & group & " must be a nonempty list of directories")
    for path in configured:
      if path.getStr.strip.len == 0: raise newException(ValueError, "Invalid asset directory: " & group)
      result.add absoluteFrom(p.root, path.getStr)
  else:
    for sub in ["data/" & group, "assets/" & group, group, "data", "assets", ""]:
      let dir = (p.root / sub).normalizedPath
      if dirExists(dir): result.add dir
    if p.ini.parentDir notin result: result.add p.ini.parentDir

proc wrapperDir*(root: string): string =
  if root.len == 0: return ""
  if fileExists(root / "wrapper.nim"): root else: root / "src"

proc hasWrapper(root: string): bool =
  root.len > 0 and fileExists(wrapperDir(root) / "wrapper.nim")

proc enginePaths*(args: JsonNode): tuple[norx, code: string] =
  let p = descriptorAt(directory(args))
  let explicit = args.stringField("norxDir")
  let configured = p.settings.stringField("norxDir")
  if explicit.len > 0: result.norx = absoluteFrom(directory(args), explicit)
  elif configured.len > 0: result.norx = absoluteFrom(p.root, configured)
  elif getEnv("NORX_DIR").len > 0: result.norx = absolutePath(getEnv("NORX_DIR").expandTilde)
  else:
    for dir in ancestors(p.root):
      for sub in ["", "norx", "vendor/norx", "deps/norx", "lib/norx"]:
        let path = (dir / sub).normalizedPath
        if hasWrapper(path) and fileExists(path / "norx.nimble"):
          result.norx = path
          break
      if result.norx.len > 0: break
  result.code = absoluteFrom(p.root, p.settings.stringField("orxDir"))
  if result.code.len == 0 and result.norx.len > 0 and dirExists(result.norx / "orx/code/include"):
    result.code = result.norx / "orx/code"
  if result.code.len == 0: result.code = getEnv("ORX").expandTilde
  if result.code.len > 0:
    result.code = absolutePath(result.code).normalizedPath
    if dirExists(result.code / "code/include"): result.code = result.code / "code"
    let parent = result.code.parentDir.parentDir
    if result.norx.len == 0 and hasWrapper(parent): result.norx = parent
  if result.norx.len == 0:
    let home = getEnv("NIMBLE_DIR", getHomeDir() / ".nimble")
    var choices: seq[string]
    for base in [p.root / "nimbledeps", home]:
      for cache in ["pkgs2", "pkgs"]:
        for path in walkDirs(base / cache / "norx-*"):
          if hasWrapper(path): choices.add path
      if choices.len > 0: break
    # Do not silently choose an arbitrary version if several are installed.
    if choices.len == 1: result.norx = choices[0]

proc describeProject*(args: JsonNode): JsonNode =
  let p = discoverProject(args)
  let engine = enginePaths(args)
  var profiles: seq[string]
  if p.settings.hasKey("profiles"):
    for key in p.settings["profiles"].keys: profiles.add key
  result = %*{"ok": true, "root": p.root, "iniFile": p.ini, "descriptor": p.manifest,
    "name": p.settings{"name"}.getStr(p.ini.splitFile.name), "profiles": profiles,
    "norxDir": engine.norx, "orxDir": engine.code, "assets": {}}
  for group in ["texture", "font", "music", "sound"]:
    result["assets"][group] = %p.assetDirs(group)
