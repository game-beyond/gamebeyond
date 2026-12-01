#!/bin/bash
# Proves the graphics features GameBeyond names, independent of any game: builds
# the probes, makes a throwaway GameBeyond in a temporary folder, imports the
# owner's D3DMetal, and runs every probe the way the runtime starts a program,
# first on D3DMetal and then on the open path (vkd3d) for comparison.
#
# usage: run.sh [--engine ARTIFACT] [--d3dmetal FOLDER] [--probes 'NAME ...']
#               [--winedebug CHANNELS] [--keep-logs FOLDER]
#   --engine    a GameBeyondEngine artifact folder; default: engine-fetch
#   --d3dmetal  a D3DMetal copy (holding external/ and wine/); default: the
#               newest in ~/Library/Application Support/GameBeyond/D3DMetal
#   --probes    which probes to run; default: all
#   --winedebug WINEDEBUG for the probes, to dig into a failure
#   --keep-logs copy every probe's output and error log there
#
# Exits 1 when a probe failed, 3 when it would not run.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
engine='' d3dmetal='' winedebug='' keep_logs=''
probes='d3d12 raytracing dlss framegen hdr'
while [[ $# -gt 0 ]]; do
  case "$1" in
    --engine) engine="$2"; shift 2 ;;
    --d3dmetal) d3dmetal="$2"; shift 2 ;;
    --probes) probes="$2"; shift 2 ;;
    --winedebug) winedebug="$2"; shift 2 ;;
    --keep-logs) keep_logs="$2"; shift 2 ;;
    *) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 3 ;;
  esac
done
if [[ -z "$d3dmetal" ]]; then
  d3dmetal=$(ls -d "$HOME/Library/Application Support/GameBeyond/D3DMetal/"*/ 2>/dev/null | sort -V | tail -1)
  d3dmetal="${d3dmetal%/}"
fi

started=$(date +%s)
fixture='' fixture_real='' environment=''

say() { printf '%s\n' "$*" >&2; }

# Wine servers not started from this fixture: someone may be playing. Ours
# name the fixture in their arguments or map code from it; one seen while
# starting or exiting may show neither, so it has to look foreign twice.
own_wineserver() {
  [[ -n "$fixture" ]] || return 1
  case "$(ps -o args= -p "$1" 2>/dev/null)" in
    *"$fixture"*|*"$fixture_real"*) return 0 ;;
  esac
  lsof -w -a -p "$1" -d txt -Fn 2>/dev/null | grep -q "^n$fixture_real/"
}

foreign_wineservers() {
  local pid suspects=''
  for pid in $(pgrep -x wineserver); do
    own_wineserver "$pid" || suspects="$suspects $pid"
  done
  [[ -n "$suspects" ]] || return 0
  sleep 1
  for pid in $suspects; do
    kill -0 "$pid" 2>/dev/null && ! own_wineserver "$pid" && printf '%s\n' "$pid"
  done
}

# every process running code from inside the fixture, Windows ones included
fixture_processes() {
  [[ -n "$fixture_real" ]] || return 0
  LC_ALL=en_US.UTF-8 lsof -w -d txt -Fpn 2>/dev/null | awk -v root="$fixture_real/" '
    /^p/ { pid = substr($0, 2) }
    /^n/ && index(substr($0, 2), root) == 1 { print pid }' | sort -u
}

gamebeyond() {
  GAMEBEYOND_ROOT="$fixture" GAMEBEYOND_DATA="$fixture" GAMEBEYOND_ENV="${environment:-steam}" \
    "$repo/bin/gamebeyond" "$@"
}

cleanup() {
  local pids attempt
  [[ -n "$fixture" && -d "$fixture" ]] || return 0
  [[ -z "$keep_logs" ]] || { mkdir -p "$keep_logs" && cp "$fixture/results/"* "$keep_logs/" 2>/dev/null; }
  [[ -z "$environment" ]] || gamebeyond stop >/dev/null 2>&1
  for attempt in 1 2 3 4; do
    pids=$(fixture_processes)
    [[ -n "$pids" ]] || break
    # shellcheck disable=SC2086
    if [[ "$attempt" -lt 4 ]]; then kill $pids 2>/dev/null; else kill -9 $pids 2>/dev/null; fi
    sleep 1
  done
  /bin/rm -rf "$fixture"
}
trap cleanup EXIT
trap 'exit 3' INT TERM

if [[ -n "$(foreign_wineservers)" ]]; then
  say 'a Wine server is running; not running the probes while something else uses Wine'
  exit 3
fi
[[ -f "$d3dmetal/external/libd3dshared.dylib" ]] || say "no D3DMetal copy found; only the open path runs"

fixture=$(mktemp -d "${TMPDIR:-/tmp}/gamebeyond-probes.XXXXXX")
fixture_real=$(cd "$fixture" && pwd -P)
mkdir -p "$fixture/build" "$fixture/results"

say "building the probes..."
for probe in $probes; do
  x86_64-w64-mingw32-gcc -O2 -Wall -Wno-cast-function-type -Wno-missing-field-initializers -Wno-unused-function \
    -o "$fixture/build/$probe.exe" "$here/$probe.c" || { say "$probe did not build"; exit 3; }
done

say "making a throwaway GameBeyond in $fixture..."
if [[ -n "$engine" ]]; then
  gamebeyond engine-stage "$engine" >/dev/null || exit 3
else
  gamebeyond engine-fetch >/dev/null || exit 3
fi
if [[ -f "$d3dmetal/external/libd3dshared.dylib" ]]; then
  gamebeyond d3dmetal-import "$d3dmetal" >/dev/null || exit 3
fi
environment=$(gamebeyond new-env 'Graphics Probes' | tail -1)
[[ -n "$environment" ]] || exit 3
drive=$(cd "$fixture/Environments/$environment.app/Contents/drive_c" && pwd -P)
mkdir -p "$drive/probes"
cp "$fixture/build/"*.exe "$drive/probes/"
# D3DMetal offers frame generation only beside the DLL a DLSS-G game ships; an
# empty marker, never NVIDIA's file
: >"$drive/probes/nvngx_dlssg.dll"
plist="$fixture/Environments/$environment.app/Contents/Info.plist"
[[ -z "$winedebug" ]] || plutil -replace WINEDEBUG -string "$winedebug" "$plist"

# one probe through the runtime's own launch environment; prints its JSON line
run_probe() {
  local path="$1" probe="$2" output="$fixture/results/$1-$2" pid waited=0 line
  if [[ -n "$(foreign_wineservers)" ]]; then
    say "another Wine server started; stopping here"
    exit 3
  fi
  (
    cd "$drive/probes" || exit 1
    export GAMEBEYOND_ROOT="$fixture" GAMEBEYOND_DATA="$fixture" GAMEBEYOND_ENV="$environment"
    # sourcing gives the runtime's functions without running a command
    # shellcheck source=/dev/null
    source "$repo/bin/gamebeyond"
    run_gamebeyond_wine "C:\\probes\\$probe.exe"
  ) </dev/null >"$output.out" 2>"$output.err" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [[ "$waited" -lt 90 ]]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    gamebeyond stop >/dev/null 2>&1
    kill "$pid" 2>/dev/null
  fi
  wait "$pid" 2>/dev/null
  line=$(tr -d '\r' <"$output.out" | grep '^{"probe"' | tail -1)
  if [[ -z "$line" ]]; then
    line=$(jq -nc --arg probe "$probe" --arg tail "$(tr -d '\r' <"$output.err" | tail -3 | tr '\n' ' ')" \
      '{probe: $probe, verdict: "failed", reason: "no result line", stderr: $tail}')
  fi
  printf '%s\n' "$line" | jq -c --arg path "$path" '. + {path: $path}' >>"$fixture/results/all.jsonl"
}

run_all() {
  local path="$1" probe
  say "running the probes on $path..."
  for probe in $probes; do
    say "  $probe"
    run_probe "$path" "$probe"
  done
  gamebeyond stop >/dev/null 2>&1
}

if [[ -f "$d3dmetal/external/libd3dshared.dylib" ]]; then
  gamebeyond d3dmetal on >/dev/null || exit 3
  gamebeyond dlss on >/dev/null || exit 3
  run_all d3dmetal
fi
gamebeyond d3dmetal off >/dev/null || exit 3
run_all open

# one line per feature and path: what was proved, and the numbers behind it
jq -r '
  def detail:
    if .verdict != "works" and .verdict != "not supported" then
      [.reason, (if .stage then "at " + .stage else empty end),
       (if .hresult then "hr " + .hresult else empty end),
       (if .ngx_result then "ngx " + .ngx_result else empty end)] | map(select(.)) | join(", ")
    elif .probe == "d3d12" then "\(.adapter // "?"): FL \(.feature_level), SM \(.shader_model), binding tier \(.resource_binding_tier), drawn pixel read back"
    elif .probe == "raytracing" then if .verdict == "works" then "tier \(.raytracing_tier), BLAS+TLAS built, \(.rays_hit) of 64 inline rays hit, none wrong" else "tier \(.raytracing_tier): \(.reason)" end
    elif .probe == "dlss" then if .verdict == "works" then "\(.render_width)x\(.render_height) -> \(.output_width)x\(.output_height), \(.picture_matches * 100 | floor)% of the picture matches" else .reason end
    elif .probe == "framegen" then if .verdict == "works" then "generated frame has the bar at \(.bar_generated_left) (expected \(.bar_expected), between \(.bar_previous_frame) and \(.bar_current_frame))" else .reason end
    elif .probe == "hdr" then if .verdict == "works" then "HDR10 \(if .hdr10_presented then "presented" else "refused" end), scRGB \(if .scrgb_presented then "presented" else "refused" end); display max \(.max_luminance // "?") nits, HDR \(.output_is_hdr // "?")" else .reason end
    else (.reason // "") end;
  ["feature", "path", "verdict", "detail"], (.[] | [.probe, .path, .verdict, detail]) | @tsv' \
  --slurp "$fixture/results/all.jsonl" | column -t -s $'\t'
printf '\nevidence:\n'
cat "$fixture/results/all.jsonl"
for failure in $(jq -r 'select(.verdict == "failed") | "\(.path)-\(.probe)"' "$fixture/results/all.jsonl"); do
  printf '\nlast lines of %s stderr:\n' "$failure"
  tr -d '\r' <"$fixture/results/$failure.err" | grep -v '^\s*$' | tail -8
done
printf '\n%s s\n' "$(($(date +%s) - started))"
jq -e -s 'all(.[]; .verdict != "failed")' "$fixture/results/all.jsonl" >/dev/null
