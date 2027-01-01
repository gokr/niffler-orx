## Explicit, game-owned callbacks. Discovery never calls a handler.
import std/[json, tables, strutils]

type
  ActionHandler* = proc(args: JsonNode): JsonNode {.closure.}
  Action = object
    params: JsonNode
    handler: ActionHandler

var actions: OrderedTable[string, Action]

proc registerAction*(name: string; params: JsonNode; handler: ActionHandler) =
  ## All declared parameters are mandatory. No extra fields or coercions.
  if name.len notin 1..96 or not name.allCharsInSet(IdentChars + {'.','-'}) or
      params == nil or params.kind != JObject or handler == nil:
    raise newException(ValueError, "Invalid action registration")
  for key, typ in params:
    if key.len == 0 or typ.getStr notin ["integer", "number", "string", "boolean"]:
      raise newException(ValueError, "Invalid parameter: " & key)
  actions[name] = Action(params: params.copy, handler: handler)

proc unregisterAction*(name: string) = actions.del(name)
proc clearActions*() = actions.clear()

proc actionList*(prefix: string): JsonNode =
  result = %*{"ok": true, "actions": {}}
  for name, action in actions:
    if name.startsWith(prefix): result["actions"][name] = action.params.copy

proc invokeAction*(line: string): JsonNode =
  let fields = line.split(' ', 1)
  if fields.len != 2 or fields[0] notin actions:
    return %*{"ok": false, "error": "Unknown action; inspect ACTIONS"}
  let action = actions[fields[0]]
  let args = parseJson(fields[1])
  if args.kind != JObject or args.len != action.params.len:
    return %*{"ok": false, "error": "Expected exactly the declared parameters"}
  for key, typ in action.params:
    let v = args{key}
    let valid = v != nil and (case typ.getStr
      of "integer": v.kind == JInt
      of "number": v.kind in {JInt, JFloat}
      of "string": v.kind == JString
      of "boolean": v.kind == JBool
      else: false)
    if not valid: return %*{"ok": false, "error": "Invalid parameter: " & key}
  let reply = action.handler(args)
  if reply == nil or reply.kind != JObject or reply{"ok"} == nil or reply["ok"].kind != JBool:
    return %*{"ok": false, "error": "Expected an action result with boolean ok"}
  reply
