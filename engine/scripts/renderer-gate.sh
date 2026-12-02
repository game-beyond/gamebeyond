#!/usr/bin/env bash
# Prove every renderer the artifact declares actually serves its API.
#
# The descriptor written by packaging (share/gamebeyond/renderers/renderers.json)
# is a claim. This is the check that turns it into evidence, and it is the
# check GameBeyond's own TODO blocks selectable renderers on: "expose it only
# after module-loading checks prove the selected renderer is active".
#
# For every cell the descriptor marks `supported`, in a fresh scratch prefix:
#
#   1. select it through the artifact's own bin/engine-renderer.sh -- the same
#      tool the app will call, so a break in it fails here first;
#   2. run the matching tests/pe probe under WINEDEBUG=+loaddll and require the
#      probe's own success sentinel, so the renderer created a device, compiled
#      the checked-in shader bytecode and completed shaded frames rather than
#      merely loading. The workload is shaded and offscreen: shaded because a
#      clear loop would never reach the renderer's shader path, offscreen
#      because nothing here may open a window.
#   3. require the loader to say `Loaded L"...\<api>.dll" at ...: native` for a
#      payload renderer's entry module and `: builtin` for a builtin one, and
#      require that no other DLL the cell overrides loaded with the opposite
#      order. Wine prints that word from the module it actually mapped
#      (dlls/ntdll/loader.c:2354), so it cannot be satisfied by setting an
#      environment variable or by copying a file;
#   4. for DXVK, additionally require the renderer's own version banner;
#   5. deselect it and require the prefix back byte-for-byte.
#
# It creates prefixes and opens no window (`--offscreen`); it never touches an
# installed product and never writes inside the artifact.
#
# usage: scripts/renderer-gate.sh [--artifact DIR] [--cells a:b:c,...]
#                                 [--frames N] [--keep] [--list] [--reap]
#                                 [--profile winxp32]
#
# --profile winxp32 boots each prefix as GameBeyond's legacy 32-bit Windows XP
# profile (Wine's #arch=win32 marker seeded before first boot, as
# create-prefix.sh does) and runs only the 32-bit cells: the path a 32-bit
# Direct3D 9 game such as NFS Most Wanted takes.
#
# A normal exit and a handled signal both remove every prefix this run made.
# A process killed with SIGKILL cannot reach its trap, so --reap removes marked
# prefixes any finished run left behind -- the same guards their creator used,
# minus the run id, and never one a live process still holds.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
RUNTIME="$ROOT/.build/runtime"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
OUT="$ROOT/.build/results/rgate-$RUN_ID"
SRC="$ROOT/tests/pe"
STAGE_INC="$ROOT/.build/stage/include"
PE_BIN="$ROOT/.build/pe-bin"
MARKER=".gbe-rgate-prefix"

. "$ROOT/scripts/lib/build-probes.sh" || exit 1
. "$ROOT/scripts/lib/orphans.sh" || exit 1

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
fail=0
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; fail=$((fail+1)); }
skip() { printf '  %s--%s   %s\n' "$DIM" "$OFF" "$1"; }
note() { printf '  %s..%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf 'renderer-gate: %s\n' "$1" >&2; exit 2; }

ART=""; CELLS=""; FRAMES=90; KEEP=0; LIST=0; REAP=0; PROFILE=modern
while [ $# -gt 0 ]; do
  case "$1" in
    --artifact) shift; ART=${1:-} ;;
    --cells)    shift; CELLS=${1:-} ;;
    --frames)   shift; FRAMES=${1:-90} ;;
    --keep)     KEEP=1 ;;
    --list)     LIST=1 ;;
    --reap)     REAP=1 ;;
    --profile)  shift; PROFILE=${1:-} ;;
    -h|--help)  sed -n '2,34p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

[ "$(uname -s)" = Darwin ] || die "macOS required"

if [ "$REAP" -eq 1 ]; then
  # Orphans first: they hold their prefix open, so the in-use guard below
  # would otherwise keep a finished run's prefix, and its processes, forever.
  killed=$(reap_orphans "$RUNTIME" gbe-rgate-)
  reaped=0; held=0
  for p in "$RUNTIME"/gbe-rgate-*; do
    [ -d "$p" ] || continue
    [ -L "$p" ] && continue
    [ -f "$p/$MARKER" ] || continue
    if kill -0 "${p##*-}" >/dev/null 2>&1; then held=$((held+1)); continue; fi
    # A prefix a live process still has open belongs to a run in progress.
    if lsof -- "$p" >/dev/null 2>&1; then held=$((held+1)); continue; fi
    rm -rf -- "$p" && reaped=$((reaped+1))
  done
  printf '  reaped %d, still in use %d, orphaned processes killed %d\n' \
    "$reaped" "$held" "$killed"
  exit 0
fi
if [ -z "$ART" ]; then
  version=$(tr -d '[:space:]' <"$ROOT/VERSION" 2>/dev/null)
  ART="$ROOT/artifacts/gamebeyond-engine-$version"
  [ -d "$ART" ] || die "current artifact is missing: artifacts/gamebeyond-engine-$version — run: make build-wine"
fi
ART=$(cd "$ART" 2>/dev/null && pwd -P) || die "no such artifact directory"
[ -x "$ART/bin/wine" ] || die "$ART/bin/wine is missing or not executable"
TOOL="$ART/bin/engine-renderer.sh"
[ -x "$TOOL" ] || die "$ART/bin/engine-renderer.sh is missing — repackage: make build-wine"
DESCRIPTOR="$ART/share/gamebeyond/renderers/renderers.json"
[ -f "$DESCRIPTOR" ] || die "artifact carries no renderer descriptor — repackage: make build-wine"

# ---------------------------------------------------------------- the cells --
# Read straight out of the descriptor, so this gate covers exactly what the
# artifact promises GameBeyond -- no more, and no less.
supported_cells() {
  python3 - "$DESCRIPTOR" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for r in d["renderers"]:
    for c in r["apis"]:
        if c["status"] == "supported":
            print("%s:%s:%s\t%s\t%s" % (c["api"], c["bits"], r["id"],
                                        r["kind"], " ".join(c.get("dlls", []))))
PY
}

case "$PROFILE" in modern|winxp32) ;; *) die "--profile must be modern or winxp32" ;; esac

ALL=$(supported_cells)
[ -n "$ALL" ] || die "the descriptor marks no cell supported"
# A win32-only prefix hosts no 64-bit module, so only 32-bit cells apply.
[ "$PROFILE" = winxp32 ] && ALL=$(printf '%s\n' "$ALL" | awk -F'\t' '$1 ~ /:32:/')
if [ -n "$CELLS" ]; then
  want=$(printf '%s' "$CELLS" | tr ',' ' ')
  ALL=$(printf '%s\n' "$ALL" | awk -v w=" $want " 'index(w, " " $1 " ")')
  [ -n "$ALL" ] || die "no supported cell matches --cells $CELLS"
fi

if [ "$LIST" -eq 1 ]; then
  printf '%s\n' "$ALL" | awk -F'\t' '{printf "  %-22s %-8s %s\n", $1, $2, $3}'
  exit 0
fi

mkdir -p "$OUT" || die "cannot create $OUT"
echo "GameBeyond Engine — renderer gate"
echo "  artifact  ${ART#$ROOT/}"
echo "  results   ${OUT#$ROOT/}"
echo "  profile   $PROFILE"
echo "  cells     $(printf '%s\n' "$ALL" | wc -l | tr -d ' ')"

# ---------------------------------------------------------------- probes -----
echo
echo "probes"
for cc in i686-w64-mingw32-clang x86_64-w64-mingw32-clang; do
  [ -x "$PE_BIN/$cc" ] || die "$cc missing from .build/pe-bin — run: make deps"
done
PE_OUT="$OUT/pe"
mkdir -p "$PE_OUT"
built=0
while IFS=$'\t' read -r cell _ _; do
  api=${cell%%:*}; rest=${cell#*:}; bits=${rest%%:*}
  [ -f "$PE_OUT/${api}probe$bits.exe" ] && continue
  if build_probe_pe "$PE_BIN" "$SRC" "$STAGE_INC" "$PE_OUT" \
       "$api" "$bits" "$OUT/build-$api$bits.log"; then
    built=$((built+1))
  else
    bad "${api}probe$bits failed to build"
    sed 's/^/       /' "$OUT/build-$api$bits.log" | head -8
  fi
done <<< "$ALL"
[ "$fail" -eq 0 ] || exit 1
ok "$built probe PEs built from tests/pe"

# ---------------------------------------------------------------- prefixes ---
# Same guard shape as the M4 smoke test: an rm -rf driven by a variable needs a
# proof, not a convention.
safe_remove_prefix() {
  local p=$1
  case "$p" in "$RUNTIME"/gbe-rgate-*-"$RUN_ID") ;; *) return 1 ;; esac
  [ -L "$p" ] && return 1
  [ -e "$p" ] || return 0
  [ -f "$p/$MARKER" ] || return 1
  rm -rf -- "$p"
  [ -e "$p" ] && return 1
  return 0
}

ACTIVE=""

# retire_prefix <prefix> — shut the prefix's own server down and wait for it.
# Done per cell rather than once at the end: a run leaving thirteen wineservers
# alive competes with the cells still to come, and this harness measures nothing
# it has not isolated.
retire_prefix() {
  local p=$1
  [ -d "$p" ] || return 0
  ( cd / && . "$ART/bin/engine-env.sh" && WINEPREFIX="$p" "$ART/bin/wineserver" -k ) \
    >/dev/null 2>&1
  ( cd / && . "$ART/bin/engine-env.sh" && WINEPREFIX="$p" "$ART/bin/wineserver" -w ) \
    >/dev/null 2>&1
  if [ "$KEEP" -eq 1 ]; then
    printf '  %s..%s   kept %s\n' "$DIM" "$OFF" "$p"
  else
    safe_remove_prefix "$p" \
      || printf '  %sFAIL%s could not remove %s\n' "$RED" "$OFF" "$p" >&2
  fi
  ACTIVE=$(printf '%s\n' $ACTIVE | grep -vxF "$p" | tr '\n' ' ')
}

cleanup() {
  local p
  for p in $ACTIVE; do retire_prefix "$p"; done
}
# A trap handler returns to where the shell was; only the EXIT trap is allowed
# to be the one that cleans up, or an interrupted run would tear down the very
# prefix the next cell is about to use and carry on regardless.
trap 'cleanup' EXIT
trap 'echo; echo "interrupted — cleaning up"; exit 130' INT TERM

# engine <timeout> <log> <prefix> <overrides> <command...>
#
# Runs from / with an environment built only from the artifact's own shim, so a
# caller outside the artifact is what is under test. WINEDEBUG carries
# +loaddll because the loader's own word for each module is this gate's
# evidence; err+all keeps a real failure visible in the same log.
engine() {
  local secs=$1 log=$2 prefix=$3 overrides=$4; shift 4
  local pid rc waited=0
  (
    cd / || exit 127
    # shellcheck disable=SC1090
    . "$ART/bin/engine-env.sh" || exit 127
    export WINEPREFIX="$prefix"
    unset WINEARCH
    export WINEDEBUG="+loaddll,err+all,fixme-all"
    export WINEDLLOVERRIDES="mscoree,mshtml=${overrides:+;$overrides}"
    export DXVK_LOG_LEVEL=info DXVK_LOG_PATH=none
    exec "$@"
  ) >"$log" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$secs" ]; then
      kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      echo "renderer-gate: timed out after ${secs}s" >>"$log"
      return 124
    fi
    sleep 1; waited=$((waited + 1))
  done
  wait "$pid"; rc=$?
  return $rc
}

# loaded_as <log> <dll> -> "native" | "builtin" | ""
#
# The loader prints the word for the image it mapped, so this distinguishes a
# renderer that was selected from one that was merely installed. The trace is
# debugstr_w output, so the path separators arrive doubled and the load address
# is bare hex; matching is anchored on the separator before the file name so
# `d3d11.dll` cannot be satisfied by a line about `xd3d11.dll`.
loaded_as() {
  tr -d '\r' < "$1" \
    | grep -oE 'Loaded L"[^"]*\\\\'"$2"'\.dll" at [0-9A-Fa-f]+: (native|builtin)' \
    | tail -1 | awk '{print $NF}'
}

PROBE_DONE=45
SUMMARY="$OUT/summary.tsv"
printf 'api\tbits\trenderer\tkind\tstatus\tmodules\tbanner\tdetail\n' > "$SUMMARY"

record() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$SUMMARY"
}

# --------------------------------------------------------------- the gate ----
while IFS=$'\t' read -r cell kind dlls; do
  api=${cell%%:*}; rest=${cell#*:}; bits=${rest%%:*}; renderer=${rest#*:}
  echo
  echo "$api/$bits on $renderer ($kind)"

  [ -n "${PREV:-}" ] && retire_prefix "$PREV"
  tag=$api; [ "$PROFILE" = modern ] || tag="$PROFILE-$api"
  prefix="$RUNTIME/gbe-rgate-$tag-$bits-$renderer-$RUN_ID"
  PREV=$prefix
  [ -e "$prefix" ] && { bad "$cell: $prefix already exists"; continue; }
  mkdir -p "$RUNTIME" && mkdir "$prefix" || { bad "$cell: cannot create prefix"; continue; }
  printf 'created by scripts/renderer-gate.sh run %s\n' "$RUN_ID" > "$prefix/$MARKER"
  ACTIVE="$ACTIVE $prefix"

  base="$OUT/$tag.$bits.$renderer"
  [ "$PROFILE" = winxp32 ] && printf 'WINE REGISTRY Version 2\n\n#arch=win32\n' > "$prefix/system.reg"
  if ! engine 240 "$base.wineboot.log" "$prefix" "" "$ART/bin/wine" wineboot --init; then
    bad "$cell: wineboot --init failed"
    record "$api" "$bits" "$renderer" "$kind" fail - - "wineboot failed"
    continue
  fi
  ok "fresh prefix booted"

  # A prefix state fingerprint taken before selection, so "removal restores the
  # prefix" is checked against what was there rather than against an assumption.
  # It hashes the Direct3D modules and lists every file beside them, so a
  # leftover backup copy counts as residue just as a wrong DLL does.
  fingerprint() {
    local dir
    for dir in "$prefix/drive_c/windows/system32" "$prefix/drive_c/windows/syswow64"; do
      [ -d "$dir" ] || continue
      ( cd "$dir" && ls -1 | grep -E '^(d3d|dxgi)' | sort | sed "s|^|$dir/|" )
    done | while read -r f; do
      if [ -f "$f" ]; then shasum -a 256 "$f"; else printf 'not-a-file  %s\n' "$f"; fi
    done
  }
  fingerprint > "$base.before.sums"

  if ! "$TOOL" install --api "$api" --renderer "$renderer" --prefix "$prefix" \
        > "$base.install.log" 2>&1; then
    bad "$cell: engine-renderer.sh install failed"
    sed 's/^/       /' "$base.install.log" | head -6
    record "$api" "$bits" "$renderer" "$kind" fail - - "install failed"
    continue
  fi
  overrides=$(grep -m1 '^WINEDLLOVERRIDES=' "$base.install.log")
  overrides=${overrides#WINEDLLOVERRIDES=}
  note "selected with WINEDLLOVERRIDES=${overrides:-<none>}"

  engine 240 "$base.probe.log" "$prefix" "$overrides" \
    "$ART/bin/wine" "$PE_OUT/${api}probe$bits.exe" \
    --frames "$FRAMES" --warmup 10 --draws 4 --pixel-iters 16 --offscreen \
    --seconds 120 --tag "rgate-$cell"
  rc=$?
  if [ "$rc" -ne "$PROBE_DONE" ]; then
    bad "$cell: probe exited $rc (expected $PROBE_DONE)"
    grep -E 'probe: (FAIL|api=)' "$base.probe.log" | sed 's/^/       /' | head -4
    record "$api" "$bits" "$renderer" "$kind" fail - - "probe rc=$rc"
    continue
  fi
  ok "probe created a device and completed $FRAMES shaded frames"

  # The evidence. A builtin layer must show its entry module as builtin; a
  # payload layer must show every DLL it installed as native, because a single
  # builtin one among them means the composition under test was not the one
  # the descriptor names.
  # The rule: the API's *entry* module must load with the expected order, and
  # no other DLL the cell overrides may load with the opposite one.
  #
  # Requiring every overridden DLL to load would be wrong. The override list is
  # the set that must not be builtin *if used*; which of them a given path
  # touches is the renderer's business. DXVK's D3D10 entry, for instance, loads
  # `d3d10.dll` and `dxgi.dll` natively and never maps `d3d10core` or `d3d11`
  # for this probe — that is the layer working, not a miss. What would be a
  # miss is Wine's builtin appearing under any of those names.
  #
  # A builtin layer names no DLLs in the descriptor because it installs none;
  # its entry module shares the API's name.
  want=native; check=$dlls
  [ "$kind" = builtin ] && { want=builtin; check=$api; }
  entry=$api
  # DXMT ships no d3d10.dll: its D3D10 path is Wine's builtin front end over
  # DXMT's own d3d10core (the exception in renderer-layers.sh), so the module
  # that proves the layer is d3d10core, and a builtin d3d10.dll is expected.
  [ "$renderer:$api" = dxmt:d3d10 ] && entry=d3d10core
  entry_got=$(loaded_as "$base.probe.log" "$entry")
  wrong=""; seen=""
  for d in $check; do
    got=$(loaded_as "$base.probe.log" "$d")
    [ -z "$got" ] && continue
    seen="$seen $d"
    [ "$got" = "$want" ] || wrong="$wrong $d=$got"
  done
  if [ "$entry_got" != "$want" ]; then
    bad "$cell: the $entry entry module loaded as ${entry_got:-not at all}, expected $want"
    record "$api" "$bits" "$renderer" "$kind" fail "entry=${entry_got:-none}" - "entry module"
    continue
  fi
  if [ -n "$wrong" ]; then
    bad "$cell: an overridden module loaded with the wrong order:$wrong"
    record "$api" "$bits" "$renderer" "$kind" fail "wrong:$wrong" - "module evidence"
    continue
  fi
  ok "loader mapped $entry as $want; every module it touched agrees:${seen:- $entry}"

  banner=$(tr -d '\r' < "$base.probe.log" \
           | grep -m1 -oE '(DXVK|D9VK)[A-Za-z0-9_-]*: v[0-9][^ ]*' | head -1)
  if [ "$renderer" = dxvk ]; then
    if [ -n "$banner" ]; then
      ok "renderer self-reported: $banner"
    else
      bad "$cell: no DXVK version banner in the probe log"
      record "$api" "$bits" "$renderer" "$kind" fail ok - "no banner"
      continue
    fi
  fi

  # Deselecting has to give the prefix back. A gate that only proves selection
  # leaves the app with a switch it can turn on and not off.
  if ! "$TOOL" remove --api "$api" --prefix "$prefix" > "$base.remove.log" 2>&1; then
    bad "$cell: engine-renderer.sh remove failed"
    record "$api" "$bits" "$renderer" "$kind" fail ok "${banner:--}" "remove failed"
    continue
  fi
  fingerprint > "$base.after.sums"
  if cmp -s "$base.before.sums" "$base.after.sums"; then
    ok "deselection restored the prefix byte-for-byte"
  else
    bad "$cell: the prefix differs after removal"
    diff "$base.before.sums" "$base.after.sums" | sed 's/^/       /' | head -8
    record "$api" "$bits" "$renderer" "$kind" fail ok "${banner:--}" "removal left residue"
    continue
  fi

  record "$api" "$bits" "$renderer" "$kind" pass "${seen# }" "${banner:--}" -
done <<< "$ALL"

# ---------------------------------------------------------------- summary ----
echo
echo "summary"
column -t -s $'\t' "$SUMMARY" 2>/dev/null | sed 's/^/  /' || cat "$SUMMARY"
passed=$(awk -F'\t' 'NR>1 && $5=="pass"' "$SUMMARY" | wc -l | tr -d ' ')
total=$(awk -F'\t' 'NR>1' "$SUMMARY" | wc -l | tr -d ' ')
echo
if [ "$fail" -eq 0 ]; then
  ok "$passed of $total declared cells proved their renderer loaded"
else
  bad "$fail check(s) failed; $passed of $total cells passed"
fi
printf '  %s..%s   evidence in %s\n' "$DIM" "$OFF" "${OUT#$ROOT/}"
[ "$fail" -eq 0 ] || exit 1
