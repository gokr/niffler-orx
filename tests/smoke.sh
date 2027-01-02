#!/usr/bin/env bash
# Linux, graphical session, debug ORX library. Run from repository root.
set -eu
umask 077
source scripts/engine-paths.sh
mkdir -p var
out=$(mktemp -d var/smoke.XXXXXX)
export BRIDGE_MODE=${BRIDGE_MODE:-nim}
case $BRIDGE_MODE in
  nim) bash bridge/build.sh "$out" ;;
  c) cmake -S bridge -B "$out" -DORX_ROOT="$root"
     cmake --build "$out" --target orxMCPBridged ;;
  embedded) nim c -d:niffler --hints:off --path:"$norx_src" \
    --passL:"-L$root/lib/dynamic" --passL:-lorxd --passL:"-Wl,-rpath,$root/lib/dynamic" \
    -o:"$out/game" tests/embedded.nim ;;
  *) exit 2 ;;
esac
if [[ $BRIDGE_MODE != embedded ]]; then
  cc -D__orxDEBUG__ -I"$root/include" tests/game.c -o "$out/game" -L"$root/lib/dynamic" -lorxd -lm -Wl,-rpath,"$root/lib/dynamic"
fi
nim c --hints:off -o:"$out/client" tests/smoke.nim
cd "$out"
ORX_MCP_TOKEN=$(openssl rand -hex 16)
export ORX_MCP_TOKEN
export NIFFLER_ORX_LAUNCH_ID=smoke-id
export NIFFLER_ORX_SEED=1234
export ORX_MCP_PORT=$((20000 + RANDOM))
printf '[MCPBridge]\nToken = %s\nPort = %s\n' "$ORX_MCP_TOKEN" "$ORX_MCP_PORT" > game.ini
if [[ $BRIDGE_MODE != embedded ]]; then
  printf '%s\n' '[Loader]' 'OnCreate = Command.LoadPlugin ./orxMCPBridge' >> game.ini
fi
printf '%s\n' '[Display]' 'VSync = false' 'ScreenWidth = 160' 'ScreenHeight = 120' 'FullScreen = false' \
  '[Scene]' 'ChildList = Loader' '[Loader]' 'Alpha = 1' \
  '[Viewport]' 'Camera = Camera' '[Camera]' 'Position = (80, 60, -100)' 'Zoom = 1' \
  'FrustumNear = 1' 'FrustumFar = 1000' 'FrustumWidth = 160' 'FrustumHeight = 120' \
  '[Physics]' 'Gravity = (0, 0, 0)' \
  '[Box]' 'Body = BoxBody' 'Graphic = BoxGraphic' 'Size = (16, 16)' 'Position = (40, 30, 0)' '[BoxBody]' 'PartList = BoxPart' \
  '[BoxPart]' 'Type = box' 'TopLeft = (-8, -8)' 'BottomRight = (8, 8)' \
  '[BoxGraphic]' 'Texture = pixel' 'Pivot = (0.5, 0.5)' 'Size = (16.0, 16.0)' \
  '[Circle]' 'Body = CircleBody' 'Graphic = BoxGraphic' 'Size = (16, 16)' 'Position = (120, 90, 0)' '[CircleBody]' 'PartList = CirclePart' \
  '[CirclePart]' 'Type = sphere' 'Radius = 10' \
  '[Screenshot]' 'Extension = png' '[Input]' 'SetList = TestInput' '[TestInput]' 'KEY_A = Go' '[Base]' 'Inherited = base' '[Bullet@Base]' 'Foo = %Object.Create Bullet' 'Shots = A # B' 'Power = 5' >> game.ini
./game > game.log 2>&1 & pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for _ in {1..100}; do grep -q 'MCPBridge\] Listening' game.log 2>/dev/null && break; sleep .1; done
./client
if [[ ${1:-} == --harness ]]; then
  mkdir -p bin
  nim c --hints:off -d:release -d:ssl --path:"${NIF_ROOT:-$HOME/git/nifflerprod}/sdk" -o:bin/orx ../../orx/main.nim
  ORX_BIN="$PWD/bin/orx" bash ../../tests/harness.sh
fi
./client --stop
wait "$pid"
trap - EXIT
