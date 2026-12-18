#!/usr/bin/env bash
# Draw tests/pe/d3d9samplers.c on Direct3D 9 layers in a scratch prefix: one
# sampler slot fed colour, depth-compare (shadow), cube and volume textures,
# each cell read back and compared with a fixed colour.
#
# usage: scripts/d3d9-sampler-probe.sh [--artifact DIR] [--bits '32 64']
#          [--layer NAME=DIR]... [--env NAME=VALUE]... [--logs DIR]
#   --artifact  engine artifact; default artifacts/gamebeyond-engine-<VERSION>
#   --layer     DIR holds i386-windows/d3d9.dll and x86_64-windows/d3d9.dll,
#               placed beside the probe; the word builtin means Wine's wined3d.
#               Default: builtin, and dxvk from the artifact
#   --env       extra environment for every run, e.g.
#               MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=0
#   --logs      keep every run's output there
#
# The prefix lives in a mktemp folder with its own wineserver and is removed
# at the end. Exit 0 every run passed, 1 one did not, 2 it could not run.

set -uo pipefail

caller=$(pwd -P)
cd "$(dirname "$0")/.." || exit 2
ROOT=$(pwd -P)
PE_BIN="$ROOT/.build/pe-bin"

die() { printf 'd3d9-sampler-probe: %s\n' "$1" >&2; exit 2; }

artifact='' bits='32 64' layers='' extra_env='' logs=''
while [ $# -gt 0 ]; do
  case "$1" in
    --artifact) shift; artifact=${1:-} ;;
    --bits) shift; bits=${1:-} ;;
    --layer) shift; layers="$layers ${1:-}" ;;
    --env) shift; extra_env="$extra_env ${1:-}" ;;
    --logs) shift; logs=${1:-}; case "$logs" in /*|"") ;; *) logs="$caller/$logs" ;; esac ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

if [ -z "$artifact" ]; then
  artifact="$ROOT/artifacts/gamebeyond-engine-$(tr -d '[:space:]' <"$ROOT/VERSION")"
fi
artifact=$(cd "$artifact" 2>/dev/null && pwd -P) || die "no such artifact: $artifact"
[ -x "$artifact/bin/wine" ] || die "$artifact has no bin/wine"
[ -n "$layers" ] || layers="builtin dxvk=$artifact/share/gamebeyond/renderers/dxvk"
for layer in $layers; do
  [ "$layer" = builtin ] && continue
  case "$layer" in *=*) ;; *) die "--layer wants NAME=DIR or builtin: $layer" ;; esac
  [ -d "${layer#*=}" ] || die "no such layer folder: ${layer#*=}"
done

work=$(mktemp -d "${TMPDIR:-/tmp}/gbe-d3d9samplers.XXXXXX") || die "mktemp failed"
prefix="$work/prefix"
results=${logs:-$work/results}
mkdir -p "$prefix" "$results" "$work/build"
cleanup() {
  ( cd / && . "$artifact/bin/engine-env.sh" && WINEPREFIX="$prefix" "$artifact/bin/wineserver" -k ) >/dev/null 2>&1
  ( cd / && . "$artifact/bin/engine-env.sh" && WINEPREFIX="$prefix" "$artifact/bin/wineserver" -w ) >/dev/null 2>&1
  case "$work" in "${TMPDIR:-/tmp}"/gbe-d3d9samplers.*) rm -rf -- "$work" ;; esac
}
trap cleanup EXIT
trap 'exit 2' INT TERM

for bitness in $bits; do
  case "$bitness" in
    32) compiler="$PE_BIN/i686-w64-mingw32-clang" ;;
    64) compiler="$PE_BIN/x86_64-w64-mingw32-clang" ;;
    *) die "--bits takes 32 and 64" ;;
  esac
  [ -x "$compiler" ] || die "llvm-mingw is missing: run ./scripts/setup-deps.sh llvm-mingw"
  "$compiler" -O2 -Wall -Wl,--no-insert-timestamp -o "$work/build/d3d9samplers$bitness.exe" \
    "$ROOT/tests/pe/d3d9samplers.c" -luser32 >"$results/build$bitness.log" 2>&1 \
    || die "the $bitness-bit probe did not build; see $results/build$bitness.log"
done

# run_engine <seconds> <log> <overrides> <command...>
run_engine() {
  local seconds=$1 log=$2 overrides=$3 pid waited=0 assignment
  shift 3
  (
    cd "$work" || exit 127
    . "$artifact/bin/engine-env.sh" || exit 127
    export WINEPREFIX="$prefix" WINEDEBUG="${WINEDEBUG:-err+all,fixme-all}"
    export WINEDLLOVERRIDES="mscoree,mshtml=${overrides:+;$overrides}"
    export DXVK_LOG_PATH=none DXVK_STATE_CACHE=0
    for assignment in $extra_env; do export "${assignment?}"; done
    exec "$@"
  ) >"$log" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$seconds" ]; then
      kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      # the launcher is gone, the Windows process may not be: stop this prefix
      ( cd / && . "$artifact/bin/engine-env.sh" && WINEPREFIX="$prefix" "$artifact/bin/wineserver" -k ) >/dev/null 2>&1
      echo "d3d9-sampler-probe: timed out after ${seconds}s" >>"$log"
      return 124
    fi
    sleep 1; waited=$((waited + 1))
  done
  wait "$pid"
}

echo "booting a scratch prefix"
run_engine 300 "$results/wineboot.log" "" "$artifact/bin/wine" wineboot --init \
  || die "wineboot failed; see $results/wineboot.log"

status=0
summary="$results/summary"
: >"$summary"
for layer in $layers; do
  name=${layer%%=*}
  for bitness in $bits; do
    arch=i386-windows; [ "$bitness" = 64 ] && arch=x86_64-windows
    run_dir="$prefix/drive_c/d3d9samplers-$name-$bitness"
    mkdir -p "$run_dir"
    cp "$work/build/d3d9samplers$bitness.exe" "$run_dir/"
    overrides=''
    if [ "$layer" != builtin ]; then
      cp "${layer#*=}/$arch/d3d9.dll" "$run_dir/" || die "$name has no $arch/d3d9.dll"
      overrides='d3d9=n,b'
    fi
    log="$results/$name-$bitness.log"
    run_engine 120 "$log" "$overrides" "$artifact/bin/wine" "$run_dir/d3d9samplers$bitness.exe"
    code=$?
    verdict=$(tr -d '\r' <"$log" | grep -E '^d3d9samplers: (pass|FAIL)' | tail -1)
    [ -n "$verdict" ] || verdict="d3d9samplers: FAIL no result (exit $code)"
    case "$verdict" in "d3d9samplers: pass "*) [ "$code" = 0 ] || status=1 ;; *) status=1 ;; esac
    printf '%-10s %s-bit  %s\n' "$name" "$bitness" "${verdict#d3d9samplers: }" | tee -a "$summary"
    tr -d '\r' <"$log" | grep -E '^d3d9samplers: FAIL ' | grep -v 'cells wrong' | sed 's/^d3d9samplers: /             /'
  done
done
[ -z "$logs" ] || echo "logs in $logs"
exit $status
