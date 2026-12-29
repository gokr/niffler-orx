## Parse the generated wrapper rather than inferring Nim names from C names.
import std/[json, os, strutils]
import ./[apidetails, project]

proc apiLookup*(root, symbol: string; limit = 20; details = false; code = ""): JsonNode =
  if root.len == 0: return %*{"ok": false, "error": "No unambiguous Norx package; set NORX_DIR or norxDir"}
  let file = wrapperDir(root) / "wrapper.nim"
  if not fileExists(file): return %*{"ok": false, "error": "Missing wrapper: " & file}
  let query = symbol.strip.normalize
  if query.len == 0: return %*{"ok": false, "error": "Provide a Nim or C symbol"}
  var matches = newJArray()
  var lineNumber, start, count: int
  var name, signature: string
  for line in lines(file):
    inc lineNumber
    if line.startsWith("proc ") and '*' in line:
      start = lineNumber
      name = line[5 ..< line.find('*')].strip
      signature = line
    elif name.len > 0 and line.startsWith(' '): signature.add(" " & line.strip)
    else:
      name = ""
      continue
    if ".}" notin line: continue
    let marker = signature.find("importc:")
    if marker >= 0:
      let field = signature[marker+8..^1].strip.split('"', 2)
      if field.len == 3 and (query == name.normalize or query == field[1].normalize):
        inc count
        if matches.len < clamp(limit, 1, 100):
          matches.add %*{"nim": name, "c": field[1], "signature": signature,
                         "file": file, "line": start}
    name = ""
  result = %*{"ok": true, "total": count, "bindings": matches}
  if count == 0:
    let definition = wrapperDeclaration(file, query)
    if definition != nil: result["definition"] = definition
  elif details:
    addDetails(root, result, code)
