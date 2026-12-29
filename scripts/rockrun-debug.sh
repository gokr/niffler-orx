#!/usr/bin/env bash
# Linux: stage a disposable debug game without editing or packaging Rockrun.
set -euo pipefail
umask 077
plugin_dir=$(realpath "$(dirname "$0")/..")
cd "$plugin_dir"
game=$(realpath "${ROCKRUN_DIR:-$HOME/git/rockrun}")
norx=${NORX_DIR:-$HOME/tankfeud/norx}
port=${ORX_MCP_PORT:-4747}
mode=${1:-play}
bridge_mode=${BRIDGE_MODE:-nim}
[[ $bridge_mode == nim || $bridge_mode == c || $bridge_mode == embedded ]] || exit 2
case $mode in
  play) args=() ;;
  test) args=(--startup-test true) ;;
  test_mp) args=(--startup-test-mp true) ;;
  *) echo 'Usage: rockrun-debug.sh [play|test|test_mp]' >&2; exit 2 ;;
esac
[[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]]
mkdir -p var
out=$(realpath "$(mktemp -d var/rockrun.XXXXXX)")
echo "Debug directory: $out"
case $bridge_mode in
  nim) ORX="$norx/orx/code" bash bridge/build.sh "$out" ;;
  c) cmake -S bridge -B "$out/build" -DORX_ROOT="$norx/orx/code"
     cmake --build "$out/build" --target orxMCPBridged
     cp "$out/build/orxMCPBridged.so" "$out/" ;;
  embedded) : ;;
esac
if [[ $bridge_mode == embedded ]]; then
  cp -rL "$game/src" "$out/src"
  cp integrations/rockrun/niffler_watches.nim "$out/niffler_watches.nim"
  python3 scripts/rockrun-watches.py "$out/src" "$out/niffler_watches.nim"
  nim c -d:niffler --path:"$out/src" --path:"$out" --path:"$norx/src" --path:"$plugin_dir/bridge" \
    --nimcache:"$out/nimcache" --passL:"-L$norx/orx/code/lib/dynamic" --passL:-lorxd \
    --passL:"-Wl,-rpath,$norx/orx/code/lib/dynamic" -o:"$out/rockrun" "$out/src/rockrun.nim"
else
  (cd "$game" && nim c --nimcache:"$out/nimcache" -o:"$out/rockrun" src/rockrun.nim)
fi
cp -rL "$game/data" "$out/data"
cd "$out"
mkdir -p screenshots
ini=data/config/test.ini
[[ -f $ini ]]
token=${ORX_MCP_TOKEN:-$(openssl rand -hex 32)}
[[ $token =~ ^[a-zA-Z0-9_-]{16,255}$ ]] || { echo 'Use a 16–255 character alphanumeric token (also - or _).' >&2; exit 2; }
if [[ $bridge_mode != embedded ]]; then
  printf '\n[AudioSource]\nOnCreate = Command.LoadPlugin ./orxMCPBridge\n' >> "$ini"
fi
printf '\n[MCPBridge]\nPort = %s\nToken = %s\n' "$port" "$token" >> "$ini"
session=''
cleanup() {
  if [[ -n $session ]]; then rm -f "$session/token"; rmdir "$session"; fi
  rm -f "$ini"
}
trap cleanup EXIT
if [[ -z ${ORX_MCP_TOKEN:-} ]]; then
  runtime=${XDG_RUNTIME_DIR:?Set XDG_RUNTIME_DIR or ORX_MCP_TOKEN}
  # mkdir is exclusive: never overwrite another running game's credentials.
  mkdir "$runtime/niffler-orx-$port" || { echo 'Debug session already present' >&2; exit 1; }
  session="$runtime/niffler-orx-$port"
  printf '%s' "$token" > "$session/token"
fi
# Bound even an unattended session; cwd is also the plugin and screenshot root.
timeout --foreground -k 5 "${ROCKRUN_TIMEOUT:-300}" ./rockrun -c test.ini "${args[@]}" 2>&1 | tee game.log
