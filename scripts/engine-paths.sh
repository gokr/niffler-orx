# Source from the build scripts. Resolve checkout and flat Nimble layouts.
norx=${NORX_DIR:-}
if [[ -z $norx && -n ${ORX:-} && -f $ORX/../../src/wrapper.nim ]]; then
  norx=$(realpath "$ORX/../..")
fi
if [[ -z $norx ]]; then
  for candidate in . norx vendor/norx deps/norx lib/norx; do
    if [[ -f $candidate/norx.nimble && -f $candidate/src/wrapper.nim ]]; then
      norx=$(realpath "$candidate")
      break
    fi
  done
fi
if [[ -z $norx ]] && command -v nimble >/dev/null; then
  norx=$(nimble path norx 2>/dev/null | tail -1) || norx=''
fi
norx_src=$norx/src
if [[ -f $norx/wrapper.nim ]]; then norx_src=$norx; fi
root=${ORX:-$norx/orx/code}
if [[ ! -d $root/lib/dynamic ]]; then
  echo 'Set ORX to the engine code directory containing lib/dynamic.' >&2
  exit 2
fi
if [[ ${BRIDGE_MODE:-nim} != c && ! -f $norx_src/wrapper.nim ]]; then
  echo 'Set NORX_DIR to the matching Norx checkout or package.' >&2
  exit 2
fi
