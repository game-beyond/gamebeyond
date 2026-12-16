#!/bin/bash
# Proves the graphics features GameBeyond names, independent of any game: builds
# the probes, makes a throwaway GameBeyond in a temporary folder, imports the
# owner's D3DMetal, and runs every probe the way the runtime starts a program,
# first on D3DMetal and then on the open path (vkd3d) for comparison.
#
# usage: run.sh [--engine ARTIFACT] [--d3dmetal FOLDER] [--probes 'NAME ...']
#               [--winedebug CHANNELS] [--keep-logs FOLDER] [--open-only]
#   --engine    a GameBeyondEngine artifact folder; default: engine-fetch
#   --d3dmetal  a D3DMetal copy (holding external/ and wine/); default: the
#               newest in ~/Library/Application Support/GameBeyond/D3DMetal
#   --probes    which probes to run; default: all
#   --winedebug WINEDEBUG for the probes, to dig into a failure
#   --keep-logs copy every probe's output and error log there
#   --open-only without D3DMetal on purpose: its rows are left out, not failed
#
# Exits 1 when any probe fell short of what it is expected to reach on its
# path (see README.md), 3 when it would not run.
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
engine='' d3dmetal='' winedebug='' keep_logs='' open_only=0
probes='d3d12 raytracing dlss framegen hdr'
while [[ $# -gt 0 ]]; do
  case "$1" in
    --engine) engine="$2"; shift 2 ;;
    --d3dmetal) d3dmetal="$2"; shift 2 ;;
    --probes) probes="$2"; shift 2 ;;
    --winedebug) winedebug="$2"; shift 2 ;;
    --keep-logs) keep_logs="$2"; shift 2 ;;
    --open-only) open_only=1; shift ;;
    *) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 3 ;;
  esac
done
if [[ -z "$d3dmetal" ]]; then
  d3dmetal=$(DATA_ROOT="$HOME/Library/Application Support/GameBeyond"
    source "$repo/lib/d3dmetal.sh"
    version=$(d3dmetal_latest)
    [[ -z "$version" ]] || printf '%s\n' "$D3DMETAL_ROOT/$version")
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
# D3DMetal offers frame generation, and from 4.0 beta 4 DLSS too, only beside
# the DLLs a game with them ships; empty markers, never NVIDIA's files
: >"$drive/probes/nvngx_dlssg.dll"
: >"$drive/probes/nvngx_dlss.dll"
plist="$fixture/Environments/$environment.app/Contents/Info.plist"
[[ -z "$winedebug" ]] || plutil -replace WINEDEBUG -string "$winedebug" "$plist"

# what each probe must reach on each run; stronger verdicts rank higher
expectations="$fixture/results/expected"
: >"$expectations"

# one probe through the runtime's own launch environment; records its JSON line
# under LABEL. IMPLEMENTATION is what the probe checks answered: d3dmetal or open.
run_probe() {
  local label="$1" implementation="$2" probe="$3" expected="$4" output="$fixture/results/$1-$3" pid waited=0 line
  printf '%s %s %s\n' "$label" "$probe" "$expected" >>"$expectations"
  if [[ -n "$(foreign_wineservers)" ]]; then
    say "another Wine server started; stopping here"
    exit 3
  fi
  say "  $probe"
  (
    cd "$drive/probes" || exit 1
    export GAMEBEYOND_ROOT="$fixture" GAMEBEYOND_DATA="$fixture" GAMEBEYOND_ENV="$environment"
    # sourcing gives the runtime's functions without running a command
    # shellcheck source=/dev/null
    source "$repo/bin/gamebeyond"
    run_gamebeyond_wine "C:\\probes\\$probe.exe" --path "$implementation"
  ) </dev/null >"$output.out" 2>"$output.err" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [[ "$waited" -lt 120 ]]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    gamebeyond stop >/dev/null 2>&1
    kill "$pid" 2>/dev/null
  fi
  wait "$pid" 2>/dev/null
  line=$(tr -d '\r' <"$output.out" | grep '^{"probe"' | tail -1)
  # a line jq cannot read must not vanish from the table
  if ! jq -e 'type == "object" and (.verdict | type == "string")' <<<"$line" >/dev/null 2>&1; then
    line=$(jq -nc --arg probe "$probe" --arg line "${line:0:300}" --arg tail "$(tr -d '\r' <"$output.err" | tail -3 | tr '\n' ' ')" \
      '{probe: $probe, verdict: "failed", reason: (if $line == "" then "no result line" else "result line is not valid JSON" end), line: $line, stderr: $tail}')
  fi
  jq -c --arg label "$label" '. + {path: $label}' <<<"$line" >>"$fixture/results/all.jsonl"
}

selected() { [[ " $probes " == *" $1 "* ]]; }

# the open path offers none of the extras; D3DMetal is expected to do them all
expected_on() {
  case "$1:$2" in
    open:d3d12|d3dmetal:d3d12|d3dmetal:raytracing|d3dmetal:dlss) printf 'works\n' ;;
    # a generated frame comes out, but not the half-way scene; see README.md
    d3dmetal:framegen|d3dmetal:hdr) printf 'accepted\n' ;;
    *) printf 'not supported\n' ;;
  esac
}

run_all() {
  local implementation="$1" probe
  say "running the probes on $implementation..."
  for probe in $probes; do
    run_probe "$implementation" "$implementation" "$probe" "$(expected_on "$implementation" "$probe")"
  done
  gamebeyond stop >/dev/null 2>&1
}

touch "$fixture/results/started"
if [[ -f "$d3dmetal/external/libd3dshared.dylib" ]]; then
  gamebeyond d3dmetal on >/dev/null || exit 3
  gamebeyond dlss on >/dev/null || exit 3
  run_all d3dmetal
  # controls: GameBeyond's switch and the game's marker are what turn these on
  if selected dlss; then
    say "control: DLSS off"
    gamebeyond dlss off >/dev/null || exit 3
    run_probe d3dmetal-dlss-off d3dmetal dlss 'not supported'
    gamebeyond stop >/dev/null 2>&1
    gamebeyond dlss on >/dev/null || exit 3
  fi
  if selected framegen; then
    say "control: no nvngx_dlssg.dll beside the program"
    /bin/rm -f "$drive/probes/nvngx_dlssg.dll"
    run_probe d3dmetal-no-marker d3dmetal framegen 'not supported'
    gamebeyond stop >/dev/null 2>&1
    : >"$drive/probes/nvngx_dlssg.dll"
  fi
elif [[ "$open_only" != 1 ]]; then
  for probe in $probes; do
    printf 'd3dmetal %s %s\n' "$probe" "$(expected_on d3dmetal "$probe")" >>"$expectations"
    jq -nc --arg probe "$probe" '{probe: $probe, path: "d3dmetal", verdict: "not run", reason: "no D3DMetal copy"}' >>"$fixture/results/all.jsonl"
  done
fi
gamebeyond d3dmetal off >/dev/null || exit 3
run_all open

# every expected row, with what it reached; a missing row counts as failed
jq -n -r --rawfile expected "$expectations" --slurpfile rows "$fixture/results/all.jsonl" '
  def rank: {"works": 3, "accepted": 2, "reported": 1, "not supported": 0}[.] // -1;
  def detail:
    if .verdict == "failed" or .verdict == "not run" then
      [.reason, (if .stage then "at " + .stage else empty end),
       (if .hresult then "hr " + .hresult else empty end),
       (if .ngx_result then "ngx " + .ngx_result else empty end)] | map(select(.)) | join(", ")
    elif .verdict == "not supported" then .reason
    elif .probe == "d3d12" then "\(.adapter) (\(.implementation)): reported FL \(.reported_feature_level), SM \(.reported_shader_model), binding tier \(.reported_binding_tier); \(.pixels_checked) pixels of a textured triangle checked, \(.pixels_wrong) wrong"
    elif .probe == "raytracing" then "tier \(.reported_tier); acceleration structures built; \(.rays_hit) of 64 inline rays hit, \(.rays_wrong) wrong"
    elif .probe == "dlss" then "\(.render_width)x\(.render_height) -> \(.output_width)x\(.output_height); detail recovered \(.detail_recovered) (one frame bilinear \(.detail_single_frame_bilinear), wrong jitter \(.detail_recovered_with_wrong_jitter))"
    elif .probe == "framegen" then "bar \(.generated_bar_left)-\(.generated_bar_right), expected \(.expected_bar_left)-\(.expected_bar_right); error to half way \(.error_to_half_way), to blend \(.error_to_blend); motion vectors used: \(.uses_motion_vectors)"
    elif .probe == "hdr" then "display HDR \(.output_is_hdr), max \(.max_luminance) nits; HDR10 presented \(.hdr10_presented), scRGB presented \(.scrgb_presented)"
    else (.reason // "") end;
  ($rows | map({key: "\(.path) \(.probe)", value: .}) | from_entries) as $found
  | ["feature", "path", "verdict", "expected", "ok", "detail"],
    ($expected | split("\n") | map(select(length > 0) | capture("^(?<path>\\S+) (?<probe>\\S+) (?<expected>.+)$"))[]
     | . as $want
     | ($found["\(.path) \(.probe)"] // {probe: .probe, path: .path, verdict: "failed", reason: "no row recorded"}) as $row
     | [$want.probe, $want.path, $row.verdict, $want.expected,
        (if $want.expected == "not supported" then $row.verdict == "not supported"
         else ($row.verdict | rank) >= ($want.expected | rank) end | if . then "yes" else "NO" end),
        ($row | detail)])
  | @tsv' | column -t -s $'\t' | tee "$fixture/results/table"
printf '\nevidence:\n'
cat "$fixture/results/all.jsonl"
for failure in $(jq -r 'select(.verdict == "failed") | "\(.path)-\(.probe)"' "$fixture/results/all.jsonl"); do
  [[ -f "$fixture/results/$failure.err" ]] || continue
  printf '\nlast lines of %s stderr:\n' "$failure"
  tr -d '\r' <"$fixture/results/$failure.err" | grep -v '^\s*$' | tail -8
done
# Metal and D3DMetal keep compiled shaders per program in the user's cache
# folder (confstr's, which no variable moves), so say what landed there
caches=$(find "$(getconf DARWIN_USER_CACHE_DIR)" "$HOME/Library/Caches" -newer "$fixture/results/started" -type f 2>/dev/null |
  grep -i -E 'metal|d3dm|wine|gamebeyond' | sed -E 's|/[^/]*$||' | sort | uniq -c | sort -rn | head -5)
printf '\nwritten outside the fixture (shader caches):\n%s\n' "${caches:-  nothing}"
printf '\n%s s\n' "$(($(date +%s) - started))"
! grep -q ' NO ' "$fixture/results/table"
