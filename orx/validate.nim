import std/[json, os, strformat, strutils, tables]
import ./[project, iniindex]

proc splitList(value: string): seq[string] =
  for part in value.split('#'):
    let p = part.strip()
    if p.len > 0: result.add(p)

proc literal(value: string): bool =
  value.len > 0 and value[0] notin {'@', '$', '%'} and not value.startsWith("orx:")

proc validateProject*(args: JsonNode): JsonNode =
  let p = discoverProject(args)
  let mainIni = p.ini
  let cfg = loadConfig(mainIni)
  var errors = cfg.problems
  var warnings = cfg.warnings
  var paths: Table[string, seq[string]]
  for group in ["texture", "font", "sound", "music"]:
    paths[group] = p.assetDirs(group)
    let resource = if group == "music": "Sound" else: group.capitalizeAscii
    if "Resource" in cfg.sections and p.settings{"assets", group} == nil:
      for storage in splitList(cfg.sections["Resource"].getOrDefault(resource)):
        if literal(storage): paths[group].add absoluteFrom(p.root, storage)
  paths["texture"].add paths["font"]
  paths["music"].add paths["sound"]
  for name, kv in cfg.sections.pairs:
    if name == "Resource": continue
    if kv.hasKey("Body") and literal(kv["Body"]):
      let body = kv["Body"]
      if not cfg.sections.hasKey(body):
        errors.add(fmt"[{name}] Body={body}: missing section [{body}]")
      else:
        let parts = splitList(cfg.sections[body].getOrDefault("PartList"))
        for part in parts:
          if not cfg.sections.hasKey(part):
            errors.add(fmt"[{body}] PartList references missing section [{part}]")
          elif not cfg.sections[part].hasKey("Type"):
            errors.add(fmt"[{part}] (physics part of [{body}]) is missing a Type")
    if kv.hasKey("Graphic") and literal(kv["Graphic"]):
      let graphic = kv["Graphic"]
      if not cfg.sections.hasKey(graphic):
        errors.add(fmt"[{name}] Graphic={graphic}: missing section")
    if kv.hasKey("AnimationSet") and literal(kv["AnimationSet"]):
      let animSet = kv["AnimationSet"]
      if not cfg.sections.hasKey(animSet):
        let a = animSet
        errors.add(fmt"[{name}] AnimationSet={a}: missing section")
      else:
        let setSec = cfg.sections[animSet]
        let prefix = setSec.getOrDefault("Prefix")
        let simple = setSec.hasKey("StartAnim") or setSec.hasKey("StartAnimList")
        var animNames: seq[string]
        proc declare(name: string) =
          if literal(name) and name notin animNames: animNames.add name
        if simple:
          # ORX simple AnimSets can generate animations by name; numeric
          # values are frame counts, not section references. Linked names
          # and prefixed sections are also valid targets.
          for a in splitList(setSec.getOrDefault("StartAnimList")): declare a
          for a in splitList(setSec.getOrDefault("StartAnim")): declare a
          for key in setSec.keys:
            if key.endsWith("->"): declare key[0..^3]
          for key in setSec.keys:
            if prefix.len > 0 and cfg.sections.hasKey(prefix & key): declare(prefix & key)
        else:
          # Classic AnimSets name animation sections in AnimationList.
          for a in splitList(setSec.getOrDefault("AnimationList")):
            if not cfg.sections.hasKey(a):
              errors.add(fmt"[{animSet}] AnimationList references missing section [{a}]")
        for key, value in setSec.pairs:
          if not key.endsWith("->"): continue
          if simple and literal(key[0..^3]): declare key[0..^3]
          for part in splitList(value):
            let dest = part.strip(chars = {'.', '!', '+'})
            if simple and literal(dest) and dest notin animNames and
                not cfg.sections.hasKey(prefix & dest):
              warnings.add(fmt"[{animSet}] transition {key}={value}: target '{dest}' is not a declared animation; verify runtime names")
    if kv.hasKey("FX") and literal(kv["FX"]):
      for track in splitList(kv["FX"]):
        if not cfg.sections.hasKey(track):
          let t = track
          errors.add(fmt"[{name}] FX={t}: missing section [{t}]")
        else:
          for slot in splitList(cfg.sections[track].getOrDefault("SlotList")):
            if not cfg.sections.hasKey(slot):
              errors.add(fmt"[{track}] SlotList references missing section [{slot}]")
    if kv.hasKey("Font") and literal(kv["Font"]):
      let fontName = kv["Font"]
      if not cfg.sections.hasKey(fontName):
        errors.add(fmt"[{name}] Font={fontName}: missing section")
    if kv.hasKey("Camera") and literal(kv["Camera"]):
      let cam = kv["Camera"]
      if not cfg.sections.hasKey(cam):
        errors.add(fmt"[{name}] Camera={cam}: missing section")
    for key in ["Sound", "Music", "Texture"]:
      if key notin kv: continue
      for file in splitList(kv[key]):
        if not literal(file) or (key == "Texture" and file == "pixel"): continue
        var found = false
        for dir in paths[key.toLowerAscii]:
          let path = absoluteFrom(dir, file)
          if fileExists(path) or (key == "Texture" and '.' notin file and fileExists(path & ".png")):
            found = true
            break
        if not found:
          if key == "Texture" and file.splitFile.ext.len == 0:
            warnings.add(fmt"[{name}] Texture={file}: no local file; verify runtime texture registration")
          else: errors.add(fmt"[{name}] {key}={file}: file not found")

  var text = "ORX config lint: " & mainIni & "\n"
  text.add("files parsed: " & cfg.files.join(", ") & "\n")
  text.add("sections: " & $cfg.sections.len & "   problems: " &
           $errors.len & "\n\n")
  for e in errors: text.add("ERROR " & e & "\n")
  for warning in warnings: text.add("WARNING " & warning & "\n")
  for item in cfg.unsupported: text.add("UNSUPPORTED " & item & "\n")
  result = %*{"ok": true, "text": text, "problems": errors, "warnings": warnings,
              "unsupported": cfg.unsupported, "iniFile": mainIni,
              "root": p.root, "sections": cfg.sections.len}
