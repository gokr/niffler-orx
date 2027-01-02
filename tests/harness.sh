#!/usr/bin/env bash
# Called from the disposable smoke game directory, with game still running.
set -euo pipefail
bin=${NIF_ROOT:-$HOME/git/nifflerprod}/var/bin
export NIF_ROOT="$PWD/harness"
mkdir -p "$NIF_ROOT/var/bin"
cp "$bin/store-sqlite" "$NIF_ROOT/var/bin/"
cp "${ORX_BIN:-../bin/orx}" "$NIF_ROOT/var/bin/orx"
export NIF_NATS_SPAWN=1 NIF_TRUST=always NIF_STORE_BACKEND=sqlite
unset NIF_NATS_URL NIF_AUTO_APPROVE NIF_AUTOSTART
printf '%s\n' 'components:' '  - name: store' '    binary: var/bin/store-sqlite' '    autostart: true' '    required: true' \
  '  - name: orx' '    binary: var/bin/orx' '    autostart: true' '    required: true' > "$NIF_ROOT/manifest.yaml"
"$bin/niffler" </dev/null > core.log 2>&1 & core=$!
trap 'kill "$core" 2>/dev/null || true; wait "$core" || true' EXIT
for _ in {1..100}; do [[ -s $NIF_ROOT/var/nats-url ]] && break; sleep .1; done
NIF_NATS_URL=$(<"$NIF_ROOT/var/nats-url")
export NIF_NATS_URL
[[ -n "$NIF_NATS_URL" ]]
cli() { timeout 15 "$bin/cli" "$@"; }
cli wait orx
project=$(jq -nc --arg cwd "$PWD" '{cwd:$cwd}')
cli call orx_ready "$project" | jq -e '.ok and .frame > 0'
cli call orx_project "$project" | jq -e --arg ini "$PWD/game.ini" '.ok and .iniFile == $ini'
cli call orx_ini_validate "$project" | jq -e '.ok and (.problems | length == 0)'
cli call orx_explain "$(jq -c '. + {section:"Bullet"}' <<<"$project")" | jq -e '.ok and .keys.Power.value == "5"'
# CLI calls have no session lease: launch must not dispatch directly to processes.
cli call orx_launch "$(jq -nc --arg cwd "$PWD" '{profile:"game",cwd:$cwd,executable:"./game"}')" \
  | jq -e '.ok == false and .code == "no-session"'
args=$(jq -nc --arg iniFile "$PWD/game.ini" '{iniFile:$iniFile,section:"Bullet"}')
cli call orx_live '{"view":"status"}' | jq -e --arg cwd "$PWD" '.ok and .cwd == $cwd and .frame > 0'
shot=$(cli call orx_visual "$(jq -c '. + {action:"capture"}' <<<"$project")")
jq -e '.ok and .viewport.width == .size[0] and .size[1] > 0' <<<"$shot" || { echo "$shot"; exit 1; }
[[ -f $(jq -r '.metadata' <<<"$shot") ]]
cli call orx_visual "$(jq -c --arg cwd "$PWD" '{action:"compare",cwd:$cwd,baseline:.image,actual:.image}' <<<"$shot")" \
  | jq -e '.ok and .passed and .changed == 0'
cli call orx_visual "$(jq -c --arg cwd "$PWD" --arg img "$(jq -r '.image' <<<"$shot")" '{action:"sheet",cwd:$cwd,frames:[$img,$img],columns:2,labels:false}' <<<"{}")" \
  | jq -e '.ok and .columns == 2 and .rows == 1' || { echo "contact sheet failed"; exit 1; }
if [[ $BRIDGE_MODE == embedded ]]; then
  jq -e '.captureFrame >= .requestFrame' <<<"$shot"
  over=$(cli call orx_visual "$(jq -c '. + {action:"capture",overlay:{viewports:true,bounds:true,labels:false}}' <<<"$project")")
  jq -e '.ok and .drawn > 0 and (.overlay.viewports == true)' <<<"$over" || { echo "$over"; exit 1; }
  cli call orx_profile '{"markers":true}' | jq -e '.ok and .samples > 0 and .p50Ms > 0 and .structures.objects >= 2 and (.extra.memory | length > 0) and (.extra.markers | length > 0)'
  cli call orx_live '{"view":"geometry"}' | jq -e '.ok and (.viewports | length >= 1) and (.objects | length >= 2)'
  cli call orx_trace '{"action":"on","watches":["game.level"]}' | jq -e '.watches == ["game.level"]'
  cli call orx_live '{"view":"actions"}' | jq -e '.actions["level.load"].level == "integer"'
  cli call orx_scenario '{"launchId":"smoke-id","steps":[{"do":"action","name":"level.load","params":{"level":3}},{"do":"assert","name":"game.level","value":3}]}' | jq -e '.ok'
  cli call orx_timeline '{}' | jq -e '.timeline | any(.change.after == 3)'
  cli call orx_trace '{"action":"off"}' | jq -e '.ok'
  cli call orx_live '{"view":"watches"}' | jq -e '.ok and .watches["game.ticks"] > 0'
  cli call orx_scenario '{"steps":[{"do":"step","frames":3,"dt":0.01}]}' | jq -e '.ok and .steps[0].passed'
fi
cli call orx_config_diff "$args" | jq -e '.ok and .total == 1 and .changes[0] == (.changes[0] + {key:"Power",disk:"5",live:"13"})'
cli call orx_explain "$args" | jq -e '.ok and .keys.Power.value == "5"'
cli call orx_graph "$args" | jq -e '.ok and .edges[0].target == "Base"'
cli call orx_references "$(jq -c '. + {target:"Base"} | del(.section)' <<<"$args")" | jq -e '.ok and .references[0].source == "Bullet"'
cli call norx_api '{"symbol":"orxObject_SetPosition"}' | jq -e '.ok and .bindings[0].nim == "setPosition"'
cli call orx_scenario '{"steps":[{"do":"assertObject","filter":"Bullet","op":"gte","value":1}]}' | jq -e '.ok'
cli call orx_scenario '{"steps":[]}' | jq -e '.ok == false'
if [[ $BRIDGE_MODE != c ]]; then
  gen=$(cli call orx_trace '{"action":"on"}' | jq -er 'select(.ok and .enabled) | .generation | numbers')
  cli call orx_scenario '{"steps":[{"do":"eval","command":"Object.Create Bullet"}]}' | jq -e '.ok'
  cli call orx_live "$(jq -nc --argjson g "$gen" '{view:"trace",action:"read",since:0,generation:$g,type:"object"}')" \
    | jq -e --argjson g "$gen" '.ok and .generation == $g and (.reset == false) and (.events | map(.event) | index("create") != null)'
  cli call orx_trace '{"action":"off"}' | jq -e '.ok and .enabled == false'
  cli call orx_timeline '{"limit":5}' | jq -e '.ok and (.objects | length >= 1)'
  cli call orx_trace '{"action":"measure","samples":4}' | jq -e '.ok and .restored == "off"'
fi
echo 'Niffler component smoke passed'
