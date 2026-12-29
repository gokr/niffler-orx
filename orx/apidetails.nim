## Source-backed details for generated Norx bindings. No compiler invocation.
import std/[algorithm, json, os, strutils, tables]

proc sources(root, ext: string): seq[string] =
  if dirExists(root):
    for path in walkDirRec(root):
      if path.endsWith(ext): result.add path
    result.sort()

proc docAbove(lines: seq[string]; index: int): string =
  if index == 0 or not lines[index-1].strip.endsWith("*/"): return
  var first = index - 1
  while first > 0 and not lines[first].strip.startsWith("/**"):
    dec first
    if lines[first].strip.endsWith("*/"): return
  if not lines[first].strip.startsWith("/**"): return
  for i in first..<index:
    var text = lines[i].strip
    text.removePrefix("/**")
    text.removeSuffix("*/")
    text.removePrefix("*")
    if text.strip.len > 0: result.add(text.strip & "\n")
  result = result.strip

proc engineDetails(code: string; bindings: JsonNode) =
  var bySymbol = initTable[string, JsonNode]()
  for binding in bindings:
    bySymbol[binding["c"].getStr] = binding
    binding["ownership"] = %"unknown"
  for headers in [true, false]:
    let files = if headers: sources(code / "include", ".h") else: sources(code / "src", ".c")
    for file in files:
      let lines = readFile(file).splitLines()
      for i, line in lines:
        # Reject invocations, prototypes in comments, and similarly named functions.
        if "orxFASTCALL" notin line or (headers and "orxDLLAPI" notin line): continue
        let left = line.find('(')
        if left <= 0: continue
        let prefix = line[0..<left].strip
        var start = prefix.len
        while start > 0 and prefix[start-1] in IdentChars: dec start
        let symbol = prefix[start..^1]
        if symbol notin bySymbol: continue
        let binding = bySymbol[symbol]
        var signature = line.strip
        var last = i
        while ')' notin signature and last < min(i + 12, lines.high):
          inc last
          signature.add(" " & lines[last].strip)
        if headers:
          if not signature.endsWith(';') or "header" in binding: continue
          let docs = docAbove(lines, i)
          binding["header"] = %*{"file": file, "line": i+1, "declaration": signature,
                                 "documentation": docs, "deprecated": "@deprecated" in docs}
          for sentence in docs.splitLines():
            if "by the caller" in sentence or "must be freed" in sentence:
              binding["ownership"] = %sentence
        else:
          if ';' in signature: continue
          if '{' notin signature and (last == lines.high or not lines[last+1].strip.startsWith('{')): continue
          binding["implementation"] = %*{"file": file, "line": i+1}
  for binding in bindings:
    if "header" notin binding:
      binding["headerStatus"] = %(if dirExists(code / "include"): "not found" else: "headers unavailable")

proc addDetails*(root: string; response: JsonNode; code = "") =
  let bindings = response["bindings"]
  if bindings.len == 0: return
  engineDetails((if code.len > 0: code else: root / "orx/code"), bindings)
  # A textual match cannot prove receiver type. Keep examples separate from
  # the resolved C binding so even an exact C query won't imply that it can.
  let name = bindings[0]["nim"].getStr
  let helpers = newJArray()
  let examples = newJArray()
  let src = if fileExists(root / "wrapper.nim"): root else: root / "src"
  for file in sources(src, ".nim"):
    if file.extractFilename == "wrapper.nim": continue
    let lines = readFile(file).splitLines()
    for i, line in lines:
      if not line.startsWith("proc " & name & "*("): continue
      var signature = line.strip
      var last = i
      while ')' notin signature and last < min(i+8, lines.high):
        inc last
        signature.add(" " & lines[last].strip)
      helpers.add %*{"file": file, "line": i+1, "signature": signature}
      if helpers.len == 5: break
    if helpers.len == 5: break
  for file in sources(root / "samples", ".nim"):
    var lineNumber = 0
    for line in lines(file):
      inc lineNumber
      if line.strip.startsWith('#'): continue
      let pos = line.find(name & "(")
      if pos < 0 or (pos > 0 and line[pos-1] in IdentChars): continue
      examples.add %*{"file": file, "line": lineNumber, "text": line.strip}
      break
    if examples.len == 3: break
  response["relatedNim"] = %*{"name": name, "heuristic": true, "helpers": helpers, "examples": examples}

proc wrapperDeclaration*(file, query: string): JsonNode =
  ## Generated callbacks, enum type aliases, members and flags. Accept the
  ## optional C `orx` prefix on names stripped by the generator.
  let lines = readFile(file).splitLines()
  var enumType = ""
  for i, line in lines:
    let text = line.strip
    if text.endsWith("= enum"):
      enumType = text.split('*', 1)[0]
    elif enumType.len > 0 and line.startsWith("    "):
      for part in text.split(','):
        let member = part.strip.split('=', 1)[0].strip
        if member.len > 0 and query in [member.normalize, "orx" & member.normalize]:
          return %*{"kind": "enumMember", "name": member, "enum": enumType,
                    "declaration": part.strip, "file": file, "line": i+1}
    else: enumType = ""
    let marker = text.find('*')
    if marker < 1: continue
    let name = text[0..<marker]
    if query notin [name.normalize, "orx" & name.normalize]: continue
    var declaration = text
    let kind = if "= proc (" in text: "callback"
               elif "= enum" in text: "enum"
               elif "FLAG" in name: "flag"
               else: continue
    if kind == "callback":
      var last = i
      while ".}" notin declaration and last < min(lines.high, i+12):
        inc last
        declaration.add(" " & lines[last].strip)
    return %*{"kind": kind, "name": name, "declaration": declaration, "file": file, "line": i+1}
