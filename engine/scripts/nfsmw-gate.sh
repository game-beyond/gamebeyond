#!/usr/bin/env bash
# M5 §5.3 NFSMW crash gate.
#
#   scripts/nfsmw-gate.sh [options]
#
#     --cases LIST   comma-separated case ids (default: all)
#     --dinput8 SPEC the dinput8 load order: "n,b" (the game's ASI loader,
#                    the reference configuration) or "b" (Wine's builtin, i.e.
#                    no ASI plugin) -- default "n,b"
#     --seconds N    how long to let the game run       (default 120)
#     --launch-visible-game
#                    required acknowledgement: this opens a fullscreen Wine
#                    desktop and may show a black screen while the game starts
#     --sample       attach macOS `sample` after launch (off by default because
#                    attaching can perturb or terminate a Wine process)
#     --keep         keep the cloned prefixes
#     --list         print the cases and exit
#
# Need for Speed: Most Wanted Black Edition is a 32-bit D3D9 title, which makes
# it the sharpest test of the i386 PE + D3D9 path -- the one combination
# D3DMetal cannot serve at all, since D3DMetal ships only 64-bit d3d11/d3d12.
#
# Nothing here touches an installed game, bottle or prefix. Each case runs
# against APFS clones under .build/runtime/. The CrossOver case uses its normal
# product launcher with CX_BOTTLE_PATH redirected to the cloned bottle; raw
# wineloader + WINEPREFIX is not equivalent to GameBeyond's working launch.
#
# Each case records the exact command, full Wine log, fault address and
# backtrace, and screenshots. Live-process sampling is opt-in because attaching
# macOS `sample` has itself crashed Wine during testing. "It opened a window"
# and "it is playing" are different claims: screenshots distinguish them, and
# this script does not assert the second one for you.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
. "$ROOT/scripts/lib/pick-artifact.sh"

RED=''; GRN=''; YEL=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1"; }
warn() { printf '  %s!!%s   %s\n' "$YEL" "$OFF" "$1"; }
note() { printf '  %s..%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 2; }

SECONDS_RUN=120
# n,b loads the game's own dinput8.dll -- an ASI loader, not Microsoft's --
# which is what the reference configuration used. b keeps Wine's builtin and
# so runs the game with no ASI plugin at all; that is the control.
DINPUT8="n,b"
CASES=""
KEEP=0
LIST=0
LAUNCH_VISIBLE=0
SAMPLE_GAME=0
while [ $# -gt 0 ]; do
  case "$1" in
    --cases)   CASES=$2; shift ;;
    --dinput8) DINPUT8=$2; shift ;;
    --seconds) SECONDS_RUN=$2; shift ;;
    --keep)    KEEP=1 ;;
    --list)    LIST=1 ;;
    --launch-visible-game) LAUNCH_VISIBLE=1 ;;
    --sample)  SAMPLE_GAME=1 ;;
    -h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

CX_ROOT=/Applications/CrossOver.app/Contents/SharedSupport/CrossOver
GB_APP="$HOME/Library/Application Support/GameBeyond/Environments/nfu-mw.app"
CX_BOTTLE="$HOME/Library/Application Support/CrossOver/Bottles/GameBeyond-NFSMW-Test"
GB_PREFIX="$GB_APP/Contents/SharedSupport/prefix"

OURS_ART=$(gbe_pick_artifact "$ROOT" first) && OURS_ART=$(cd "$OURS_ART" && pwd -P)

# A case is: id | engine | source prefix | game path inside that prefix
#
# The CrossOver reference intentionally preserves the complete working launch
# contract: product launcher, named win32 XP bottle, --winver, --workdir, and a
# direct Unix path to the cloned game. A raw-engine/win64 hybrid is not a valid
# reference for the configuration the user verified in gameplay.
CASE_IDS="ref-cx-winxp32 ours-fresh-winxp32 ref-gb-win64 ours-win64"
case_engine() {
  case "$1" in
    ref-cx-*)  echo "$CX_ROOT/bin/wine" ;;
    ref-gb-*)  echo "$GB_APP/Contents/SharedSupport/wine/bin/wine" ;;
    ours-*)    echo "$OURS_ART/bin/wine" ;;
  esac
}
case_source() {
  case "$1" in
    ref-cx-winxp32) echo "$CX_BOTTLE" ;;
    ours-fresh-winxp32) echo "<fresh GameBeyond winxp32 profile>" ;;
    *)              echo "$GB_PREFIX" ;;
  esac
}
# The CrossOver bottle does not contain speed.exe. GameBeyond's working path
# gives CrossOver the Unix path to the environment's complete installation and
# its directory as --workdir. The harness mirrors that with a clone.
case_game() { echo 'C:\Program Files (x86)\Mr DJ\Need For Speed Most Wanted Black Edition\speed.exe'; }

# CrossOver launches a direct Unix path with the game directory as its working
# directory, exactly as GameBeyond's launch_crossover does. That directory is
# taken from a second prefix clone so game writes cannot reach the original.
case_needs_game_drive() {
  case "$1" in ref-cx-winxp32|ours-fresh-winxp32) return 0 ;; *) return 1 ;; esac
}
case_env() {
  case "$1" in
    ref-cx-*) export CX_BOTTLE_PATH="$RUNTIME" ;;
    ref-gb-*) export DYLD_FALLBACK_LIBRARY_PATH="$GB_APP/Contents/Frameworks:/usr/local/lib:/usr/lib" ;;
  esac
}

[ -n "$CASES" ] && CASE_IDS=$(echo "$CASES" | tr ',' ' ')

if [ "$LIST" -eq 1 ]; then
  for c in $CASE_IDS; do
    printf '  %-16s %s\n                 prefix %s\n                 game   %s\n' \
      "$c" "$(case_engine "$c")" "$(case_source "$c")" "$(case_game "$c")"
  done
  exit 0
fi

[ "$LAUNCH_VISIBLE" -eq 1 ] || die "refusing to open a fullscreen game; re-run with --launch-visible-game"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
OUT="$ROOT/.build/results/nfsmw-$RUN_ID"
RUNTIME="$ROOT/.build/runtime"
MARKER=".gbe-nfsmw-clone"
mkdir -p "$OUT" || die "cannot create $OUT"

echo "GameBeyond Engine — NFSMW crash gate"
echo "  run       $RUN_ID"
echo "  results   ${OUT#$ROOT/}"
echo "  runtime   ${SECONDS_RUN}s per case"

CLONES=""
ACTIVE_CASES=""
CLONED_PATH=""
remove_clone() {
  local p=$1
  case "$p" in "$RUNTIME"/nfsmw-*-"$RUN_ID") ;; *) return 1 ;; esac
  [ -L "$p" ] && return 1
  [ -f "$p/$MARKER" ] || return 1
  rm -rf -- "$p"
}
cleanup() {
  local entry id p
  for entry in $ACTIVE_CASES; do
    id=${entry%%|*}; p=${entry#*|}
    shutdown_case "$id" "$p"
  done
  for p in $CLONES; do
    [ "$KEEP" -eq 1 ] || remove_clone "$p"
  done
}
on_signal() {
  trap - EXIT INT TERM
  cleanup
  exit 130
}
trap cleanup EXIT
trap on_signal INT TERM

# clone_prefix <case> -> sets CLONED_PATH, or fails
clone_prefix() { clone_named "$1" "$(case_source "$1")"; }

# create_fresh_prefix <case> -> sets CLONED_PATH, or fails
create_fresh_prefix() {
  local id=$1 dst="$RUNTIME/nfsmw-$1-$RUN_ID"
  if ! "$ROOT/scripts/create-prefix.sh" "$OURS_ART" --profile winxp32 "$dst"; then
    bad "$id: clean winxp32 prefix creation failed"
    return 1
  fi
  : > "$dst/$MARKER"
  CLONES="$CLONES $dst"
  CLONED_PATH=$dst
}

# clone_named <name> <source prefix>
clone_named() {
  local id=$1 src=$2 dst
  dst="$RUNTIME/nfsmw-$id-$RUN_ID"
  [ -d "$src" ] || { bad "$id: source prefix $src does not exist"; return 1; }
  [ -f "$src/system.reg" ] || { bad "$id: $src is not a wine prefix (no system.reg)"; return 1; }
  [ -e "$dst" ] && { bad "$id: $dst already exists"; return 1; }
  # -c is an APFS clone: constant time, shares storage until written
  if ! cp -c -R "$src" "$dst" 2>/dev/null; then
    rm -rf -- "$dst"
    cp -R "$src" "$dst" || { bad "$id: clone failed"; return 1; }
  fi
  : > "$dst/$MARKER"
  CLONES="$CLONES $dst"
  CLONED_PATH=$dst
}

shutdown_case() {
  local id=$1 prefix=$2 server=""
  [ -d "$prefix" ] || return 0
  case "$id" in
    ref-cx-*) server="$CX_ROOT/bin/wineserver" ;;
    ref-gb-*) server="$GB_APP/Contents/SharedSupport/wine/bin/wineserver" ;;
    ours-*)   server="$OURS_ART/bin/wineserver" ;;
  esac
  [ -x "$server" ] || return 0
  ( case_env "$id"; WINEPREFIX="$prefix" "$server" -k ) >/dev/null 2>&1 || true
}

new_game_pid() {
  local before=$1 candidate
  for candidate in $(ps -Ao pid=,command= | awk 'tolower($0) ~ /speed\.exe/ && tolower($0) !~ /explorer/ {print $1}'); do
    case " $before " in *" $candidate "*) continue ;; esac
    printf '%s\n' "$candidate"
    return 0
  done
  return 1
}

# The engine that created a prefix leaves its own paths in it. Point the
# clone's Z: at / and C: at its own drive_c so a clone is self-contained.
fix_clone_links() {
  local p=$1
  rm -f "$p/dosdevices/c:" "$p/dosdevices/z:"
  ln -s ../drive_c "$p/dosdevices/c:"
  ln -s / "$p/dosdevices/z:"
}

# Wine's unhandled-exception report; the 2026-09-06 signature was
# speed.exe faulting at 0x0065aa27 (speed+0x25aa27).
fault_signature() {
  local log=$1
  grep -oE '(Unhandled exception: [^ ]+ .*|wine: Unhandled [^ ]+ .* at address [0-9A-Fa-fx]+)' "$log" \
    | head -3
  grep -oE '^[0-9a-f]{4}:err:seh:[a-zA-Z_]+ .*' "$log" | head -3
}

run_case() {
  local id=$1 engine prefix game base pid rc waited shot=0 before_game_pids
  local gamedir="" launch_program="" workdir="" bottle_name=""
  engine=$(case_engine "$id")
  base="$OUT/$id"

  echo
  echo "$id"
  if [ -z "$engine" ] || [ ! -x "$engine" ]; then
    bad "$id: engine $engine is missing"; return
  fi
  if [ "$id" = ours-fresh-winxp32 ]; then
    create_fresh_prefix "$id" || return
  else
    clone_prefix "$id" || return
  fi
  prefix=$CLONED_PATH
  ACTIVE_CASES="$ACTIVE_CASES $id|$prefix"
  fix_clone_links "$prefix"
  if case_needs_game_drive "$id"; then
    clone_named "$id-game" "$GB_PREFIX" || return
    gamedir=$CLONED_PATH
    launch_program="$gamedir/drive_c/Program Files (x86)/Mr DJ/Need For Speed Most Wanted Black Edition/speed.exe"
    workdir=$(dirname "$launch_program")
    bottle_name=$(basename "$prefix")
    [ -f "$launch_program" ] || { bad "$id: cloned game executable is missing"; return; }
    ok "prepared a separate cloned game directory for CrossOver"
  fi
  if [ "$id" = ours-fresh-winxp32 ]; then
    ok "created clean winxp32 profile -> ${prefix#$ROOT/}"
  else
    ok "cloned $(case_source "$id" | sed "s|$HOME|~|") -> ${prefix#$ROOT/}"
  fi

  game=$(case_game "$id")
  {
    echo "case=$id"
    echo "engine=$engine"
    echo "source-prefix=$(case_source "$id")"
    echo "clone=$prefix"
    echo "game=$game"
    [ -z "$launch_program" ] || echo "cloned-unix-game=$launch_program"
    echo "WINEDLLOVERRIDES=mscoree,mshtml=;dinput8=$DINPUT8"
    if [ "$id" = ref-cx-winxp32 ]; then
      echo "CX_BOTTLE_PATH=$RUNTIME"
      echo "argv=$engine --bottle $bottle_name --wait --dll dinput8=$DINPUT8 --winver winxp --workdir $workdir $launch_program"
    elif [ "$id" = ours-fresh-winxp32 ]; then
      echo "WINEPREFIX=$prefix (WINEARCH deliberately unset; clean #arch=win32 prefix)"
      echo "cwd=$workdir"
      echo "argv=$engine $launch_program"
    else
      echo "argv=explorer /desktop=NFSMW,1280x800 $game"
    fi
  } > "$base.cmd"

  before_game_pids=$(ps -Ao pid=,command= | awk 'tolower($0) ~ /speed\.exe/ && tolower($0) !~ /explorer/ {print $1}' | paste -sd' ' -)
  (
    cd / || exit 127
    [ "${id#ours}" != "$id" ] && { . "$OURS_ART/bin/engine-env.sh" || exit 127; }
    case_env "$id"
    export WINEDEBUG="err+all,fixme-all"
    # dinput8=n,b matches the configuration the reference reached gameplay
    # under: the game ships its own dinput8.dll ASI loader next to speed.exe.
    if [ "$id" = ref-cx-winxp32 ]; then
      unset WINEPREFIX
      exec "$engine" --bottle "$bottle_name" --wait --dll "dinput8=$DINPUT8" \
        --winver winxp --workdir "$workdir" "$launch_program"
    elif [ "$id" = ours-fresh-winxp32 ]; then
      unset WINEARCH
      export WINEPREFIX="$prefix"
      export WINEDLLOVERRIDES="mscoree,mshtml=;dinput8=$DINPUT8"
      cd "$workdir" || exit 127
      exec "$engine" "$launch_program"
    else
      export WINEPREFIX="$prefix"
      export WINEDLLOVERRIDES="mscoree,mshtml=;dinput8=$DINPUT8"
      exec "$engine" explorer /desktop=NFSMW,1280x800 "$game"
    fi
  ) >"$base.log" 2>&1 &
  pid=$!

  waited=0
  local fault_at=-1 gpid
  while kill -0 "$pid" 2>/dev/null; do
    # when the fault lands matters: "faulted at 3s" and "faulted at 80s" are
    # different failures even with the same address
    if [ "$fault_at" -lt 0 ] && grep -q 'Unhandled page fault' "$base.log" 2>/dev/null; then
      fault_at=$waited
      note "fault appeared at t=${waited}s"
    fi
    # Only an explicitly requested sample is taken, and only from a speed.exe
    # PID that did not exist before this case. This avoids sampling an unrelated
    # game process or perturbing the test by default.
    if [ "$SAMPLE_GAME" -eq 1 ] && { [ "$waited" -eq 20 ] || [ "$waited" -eq 55 ]; }; then
      gpid=$(new_game_pid "$before_game_pids")
      [ -n "$gpid" ] && sample "$gpid" 3 -mayDie -f "$base.t${waited}s.sample" >/dev/null 2>&1
    fi
    case "$waited" in
      15|45|90)
        if screencapture -x -o "$base.t${waited}s.png" 2>"$base.screencapture.err"; then
          shot=$((shot+1))
        fi ;;
    esac
    if [ "$waited" -ge "$SECONDS_RUN" ]; then
      note "reached the ${SECONDS_RUN}s limit — still running, shutting down"
      break
    fi
    sleep 1; waited=$((waited+1))
  done

  if kill -0 "$pid" 2>/dev/null; then
    rc=running
    kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null
  else
    wait "$pid"; rc=$?
  fi
  wait "$pid" 2>/dev/null

  # Shutdown is scoped to this clone only: the server is addressed by prefix,
  # nothing is matched by process name, and unrelated wine processes -- the
  # user's own -- are never signalled.
  shutdown_case "$id" "$prefix"
  sleep 2

  tr -d '\r' < "$base.log" > "$base.log.tmp" && mv "$base.log.tmp" "$base.log"

  local fault survived_s modules
  fault=$(fault_signature "$base.log")
  survived_s=$waited
  # Binary Images only: a symbol name in the call graph is not a loaded module
  modules=$(cat "$base".t*s.sample 2>/dev/null \
             | sed -n '/^Binary Images:/,$p' \
             | grep -oiE '/[^ ]*(MoltenVK|OpenGL|libGL[A-Za-z]*|D3DMetal|libd3dshared|vulkan)[^ ]*' \
             | sed 's|.*/||' | tr 'A-Z' 'a-z' | sort -u | paste -sd, -)

  {
    echo "exit=$rc"
    echo "survived-seconds=$survived_s"
    echo "fault-at-seconds=$fault_at"
    echo "screenshots=$shot"
    echo "modules=${modules:-none}"
    echo "fault=${fault:-none}"
  } > "$base.result"

  if [ -n "$fault" ]; then
    bad "$id: faulted at t=${fault_at}s (ran to ${survived_s}s)"
    echo "$fault" | sed 's/^/       /'
  elif [ "$rc" = running ]; then
    ok "$id: still running at ${survived_s}s, no fault in the log"
  else
    warn "$id: exited (rc=$rc) after ${survived_s}s with no fault signature"
  fi
  note "modules: ${modules:-none sampled}"
  if [ "$shot" -eq 0 ]; then
    warn "no screenshot: $(head -1 "$base.screencapture.err" 2>/dev/null || echo 'screencapture produced nothing')"
    warn "this run is verified mechanically only -- nothing here is a visual confirmation"
  else
    note "screenshots: $shot in ${OUT#$ROOT/}"
  fi
  grep -c 'err:' "$base.log" 2>/dev/null | sed 's/^/       err lines: /'
}

for c in $CASE_IDS; do run_case "$c"; done

echo
echo "summary"
for c in $CASE_IDS; do
  [ -f "$OUT/$c.result" ] || continue
  printf '  %-16s %s\n' "$c" "$(grep -h 'fault=' "$OUT/$c.result" | sed 's/^fault=//' | head -1)"
done
note "${OUT#$ROOT/}"
