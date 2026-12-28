import std/[json, os]
import ../orx/scenario
import ../orx/live

if paramCount() == 0 or paramStr(1) == "validate":
  # No complete plan should reach the bridge. These must fail before EVAL.
  let badPlans = ["[]", "[1]", "[{\"do\":\"eval\"}]",
    "[{\"do\":\"eval\",\"command\":\"X\\nY\"}]",
    "[{\"do\":\"wait\",\"ms\":-1}]", "[{\"do\":\"wait\",\"ms\":20000}]",
    "[{\"do\":\"assert\",\"name\":\"x\",\"op\":\"gt\",\"value\":\"text\"}]",
    "[{\"do\":\"assertObject\"}]", "[{\"do\":\"waitFor\",\"name\":\"x\",\"timeoutMs\":0}]",
    "[{\"do\":\"assertLogs\"}]", "[{\"do\":\"assertLogs\",\"contains\":5}]",
    "[{\"do\":\"assertObject\",\"filter\":\"x\",\"op\":\"gt\",\"value\":\"nope\"}]",
    "[{\"do\":\"assert\",\"name\":\"\",\"value\":1}]",
    "[{\"do\":\"press\",\"name\":\"bad input\"}]",
    "[{\"do\":\"press\",\"name\":\"Go\",\"value\":2}]",
    "[{\"do\":\"press\",\"name\":\"Go\",\"value\":true}]",
    "[{\"do\":\"tap\",\"name\":\"Go\",\"ms\":0}]",
    "[{\"do\":\"release\",\"name\":\"Go\"}]",
    "[{\"do\":\"press\",\"name\":\"Go\"},{\"do\":\"press\",\"name\":\"Go\"},{\"do\":\"release\",\"name\":\"Go\"},{\"do\":\"release\",\"name\":\"Go\"}]",
    "[{\"do\":\"eval\",\"command\":\"Input.SetValue Go 1\"}]",
    "[{\"do\":\"unknown\"}]"
  ]
  for raw in badPlans:
    doAssert not scenario(%*{"steps": raw.parseJson()})["ok"].getBool, raw
  let tooLong = "[{\"do\":\"wait\",\"ms\":10000},{\"do\":\"wait\",\"ms\":10000}," &
    "{\"do\":\"wait\",\"ms\":10000},{\"do\":\"wait\",\"ms\":1}]"
  doAssert not scenario(%*{"steps":tooLong.parseJson()})["ok"].getBool
  var many = newJArray()
  for _ in 0..32: many.add %*{"do": "wait", "ms": 0}
  doAssert not scenario(%*{"steps":many})["ok"].getBool
  echo "scenario validation passed"
elif paramStr(1) == "live":
  let status = live(%*{"view":"status"})
  doAssert status["ok"].getBool, $status
  doAssert paramCount() == 3
  let token = getEnv("ORX_MCP_TOKEN")
  putEnv("ORX_MCP_TOKEN", "incorrect")
  let denied = scenario(%*{"steps":[paramStr(2).parseJson()]})
  putEnv("ORX_MCP_TOKEN", token)
  doAssert not denied["ok"].getBool and denied["failedStep"].getInt == 0, $denied
  let plan = paramStr(2).parseJson()
  let result = scenario(plan)
  echo result
  doAssert result["ok"].getBool == (paramCount() < 3 or paramStr(3) != "fail"), $result
