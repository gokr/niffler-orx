#!/usr/bin/env bash
# Linux, graphical session, debug ORX library. Run from repository root.
set -eu
root=${ORX:-${NORX_DIR:-$HOME/tankfeud/norx}/orx/code}
mkdir -p var
out=$(mktemp -d var/smoke.XXXXXX)
cmake -S bridge -B "$out" -DORX_ROOT="$root"
cmake --build "$out" --target orxMCPBridged
cc -D__orxDEBUG__ -I"$root/include" tests/game.c -o "$out/game" -L"$root/lib/dynamic" -lorxd -lm -Wl,-rpath,"$root/lib/dynamic"
nim c --hints:off -o:"$out/client" tests/smoke.nim
cd "$out"
export ORX_MCP_TOKEN=$(openssl rand -hex 16)
export ORX_MCP_PORT=$((20000 + RANDOM))
printf '[MCPBridge]\nToken = %s\nPort = %s\n' "$ORX_MCP_TOKEN" "$ORX_MCP_PORT" > game.ini
printf '%s\n' '[Display]' 'ScreenWidth = 160' 'ScreenHeight = 120' 'FullScreen = false' \
  '[Scene]' 'ChildList = Loader' '[Loader]' 'OnCreate = Command.LoadPlugin ./orxMCPBridge' \
  '[Screenshot]' 'Extension = png' '[Base]' 'Inherited = base' '[Bullet@Base]' 'Foo = %Object.Create Bullet' 'Shots = A # B' 'Power = 5' >> game.ini
./game > game.log 2>&1 & pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
sleep 1
./client
if [[ ${1:-} == --harness ]]; then bash ../../tests/harness.sh; fi
