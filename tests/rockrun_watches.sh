#!/usr/bin/env bash
# Starts disposable Rockrun games with the embedded watcher; never edits Rockrun.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath "$(mktemp -d var/rockrun-watch-test.XXXX)")
nim c --hints:off -o:"$out/client" tests/rockrun_watches.nim
export BRIDGE_MODE=embedded XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:?}
modes=${*:-startup play}
for mode in $modes; do
  export ORX_MCP_PORT=$((24000 + RANDOM))
  setsid env ROCKRUN_TIMEOUT=110 bash scripts/rockrun-debug.sh "$([ "$mode" = startup ] && echo test || echo play)" >"$out/game-$mode.log" 2>&1 & game=$!
  trap 'kill -- "-$game" 2>/dev/null || true; wait "$game" || true' EXIT
  "$out/client" "$mode"
  wait "$game"
  trap - EXIT
done
