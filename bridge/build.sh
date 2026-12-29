#!/usr/bin/env bash
# Build the Nim ORX plugin for a matching dynamic library. Linux only.
set -euo pipefail
# shellcheck source=scripts/engine-paths.sh
source "$(dirname "$0")/../scripts/engine-paths.sh"
out=${1:-var/bridge-nim}
case ${2:-debug} in
  debug) suffix=d ;;
  profile) suffix=p ;;
  release) suffix='' ;;
  *) echo 'Usage: bash bridge/build.sh [output-dir] [debug|profile|release]' >&2; exit 2 ;;
esac
mkdir -p "$out"
# Keep host signal handlers and avoid colliding with an executable's NimMain.
nim c --app:lib --nimMainPrefix:OrxBridge --mm:orc -d:noSignalHandler -d:release --hints:off --path:"$norx_src" \
  --passL:"-L$root/lib/dynamic" --passL:"-lorx$suffix" \
  -o:"$out/orxMCPBridge$suffix.so" "$(dirname "$0")/orxplugin.nim"
