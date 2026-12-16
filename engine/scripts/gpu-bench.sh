#!/usr/bin/env bash
# M5 compatibility and GPU validation harness.
#
#   scripts/gpu-bench.sh [options]
#
#     --stacks LIST    ours,ref-cx,ref-gb          (default: all three)
#     --cells LIST     api:bits:layer,...          (default: the §5.2 matrix)
#     --repeats N      runs per cell               (default 3)
#     --frames N       frames per run              (default 3000)
#     --warmup N       frames excluded from stats  (default 300)
#     --draws N        draws per frame, 0 = the clear-only loop  (default 0)
#     --pixel-iters K  ALU iterations per pixel    (default 16)
#     --offscreen      render offscreen, never present
#     --settle N       seconds between timed runs  (default 2)
#     --trace LIST     call-level diagnostic instead of a timed run: run the
#                      probe under WINEDEBUG with these channels only, and
#                      produce a per-frame call census. Never timed.
#     --trace-frames LO,HI   the two frame counts a --trace run uses (default 4,12)
#     --moltenvk-ab PATH  diagnostic A/B: our selected renderer with our
#                         MoltenVK versus the dylib at PATH, reached through a
#                         scratch ICD; accepts exactly one explicit --cells value
#     --vkd3d-ab PATH   diagnostic A/B: our packaged engine versus the verified
#                       external-vkd3d overlay at PATH; D3D12/64 only
#     --build-only     compile the probes and stop
#     --keep           keep run-owned prefixes, clones, and A/B scratch
#     --reap           remove disposable clones and prefixes an earlier run
#                      left behind, then exit
#     --list           print the resolved cells and exit
#
# Every run is one probe PE from tests/pe/, launched by one engine, into a
# scratch prefix this script created under .build/runtime/. Nothing writes to
# an installed product, a user bottle, or a live prefix.
#
# A reference stack normally contributes its `wine` binary and nothing else. The
# one exception is a GameBeyond cell on a non-default renderer: those payloads
# are builtin-marked and can only be loaded from an engine directory,
# so the cell runs against a disposable APFS clone
# of the Sikarugir engine tree under .build/runtime/, made and destroyed by this
# run, with only the FOSS DXVK/D9VK DLLs installed into it. The installed engine
# stays byte-identical and read-only; builtin-WineD3D cells never clone at all.
# scripts/lib/engine-clone.sh holds the guards and the provenance record.
# The external-vkd3d A/B is similarly read-only: it accepts only the canonical,
# exact-diff-manifested overlay produced by build-vkd3d-wine-overlay.sh, hashes
# that overlay against our artifact again, and uses a fresh prefix per arm.
#
# --draws selects the shaded workload described in tests/pe/gfxprobe.h: N draws
# of a full-target quad through checked-in bytecode, --pixel-iters ALU
# iterations per pixel, frame time anchored on GPU completion rather than on
# submit return -- an event query for D3D9/D3D10/D3D11, the queue fence for
# D3D12. All four D3D probes implement it. --draws 0 is the default and
# reproduces the earlier clear-and-present behaviour exactly.
#
# Timings are only ever compared within one API and bitness across stacks: the
# APIs run equivalent work from one HLSL source, but different shader models
# and front ends make a cross-API comparison meaningless.
#
# What each run records, in .build/results/<run-id>/:
#   cmd          the exact argv and environment overrides
#   stdout       probe output, including one CSV row per frame
#   *.modules.log  Wine's PE load trace plus dyld's exact host-library paths;
#                  the honest answer to "which backend actually ran"
#   gpu          IOAccelerator device utilisation, polled during the run
#   load         host 1-minute load average, polled during the run: the record
#                of what else the machine was doing while this run was timed
#   rusage       /usr/bin/time -l: CPU time and peak resident memory
#   summary.tsv  one row per run, appended
#   clones/      for cloned cells only: the clone path, the engine it came
#                from and its version, the copy method, the payload's version
#                and licence file, and per-DLL sha256 of what was installed
#                alongside the builtin sha256 it displaced
#
# Configuration labels are never treated as evidence. A cell whose layer is not
# present for a stack is recorded as n/a with the reason, not silently skipped.
#
# --trace answers a different question from the rest of this script: not "how
# long does a frame take" but "which calls does a frame make". It runs the probe
# twice per cell, at LO and HI frames, with WINEDEBUG set to the named channels,
# and differences the two call censuses so per-frame calls fall out without a
# frame marker in the log. Nothing in that mode is timed, the run directory is
# stamped TRACE-ONLY, and scripts/lib/aggregate-bench.py refuses such a
# directory outright -- WINEDEBUG costs frame time, so a traced run must never
# become benchmark evidence.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)

# Disposable engine clones: the only route to a builtin-marked renderer payload
# that does not touch an installed product.
. "$ROOT/scripts/lib/engine-clone.sh" || exit 1
# What a layer must ship before a cell can be attributed to it, kept apart from
# this harness so it can be tested on its own.
. "$ROOT/scripts/lib/renderer-layers.sh" || exit 1
. "$ROOT/scripts/lib/build-probes.sh" || exit 1
. "$ROOT/scripts/lib/orphans.sh" || exit 1
. "$ROOT/scripts/lib/pick-artifact.sh" || exit 1

RED=''; GRN=''; YEL=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1"; }
na()   { printf '  %sn/a%s  %s\n' "$YEL" "$OFF" "$1"; }
note() { printf '  %s..%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 2; }

STACKS="ours,ref-cx,ref-gb"
CELLS=""
REPEATS=3
REPEATS_SET=0
FRAMES=3000
WARMUP=300
DRAWS=0
PIXEL_ITERS=16
OFFSCREEN=0
BUILD_ONLY=0
KEEP=0
LIST=0
REAP=0
SETTLE=2
TRACE=""
TRACE_FRAMES="4,12"
MOLTENVK_AB=""
MOLTENVK_AB_CELL=""
MOLTENVK_AB_CELL_DOT=""
VKD3D_AB=""
VKD3D_AB_CELL=""
VKD3D_AB_CELL_DOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --stacks)  STACKS=$2; shift ;;
    --cells)   CELLS=$2; shift ;;
    --repeats) REPEATS=$2; REPEATS_SET=1; shift ;;
    --frames)  FRAMES=$2; shift ;;
    --warmup)  WARMUP=$2; shift ;;
    --draws)   DRAWS=$2; shift ;;
    --pixel-iters) PIXEL_ITERS=$2; shift ;;
    --offscreen) OFFSCREEN=1 ;;
    --settle) SETTLE=$2; shift ;;
    --trace)  TRACE=$2; shift ;;
    --trace-frames) TRACE_FRAMES=$2; shift ;;
    --moltenvk-ab) MOLTENVK_AB=$2; shift ;;
    --vkd3d-ab) VKD3D_AB=$2; shift ;;
    --build-only) BUILD_ONLY=1 ;;
    --keep)    KEEP=1 ;;
    --list)    LIST=1 ;;
    --reap)    REAP=1 ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

[ -z "$MOLTENVK_AB" ] || [ -z "$VKD3D_AB" ] \
  || die "--moltenvk-ab and --vkd3d-ab are mutually exclusive"

if [ -n "$MOLTENVK_AB" ]; then
  [ -z "$TRACE" ] || die "--moltenvk-ab cannot be combined with --trace"
  MOLTENVK_AB=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$MOLTENVK_AB") \
    || die "--moltenvk-ab: cannot resolve alternate dylib"
  [ -f "$MOLTENVK_AB" ] || die "--moltenvk-ab: no dylib at $MOLTENVK_AB"
  case "$MOLTENVK_AB" in "$ROOT"/*) die "--moltenvk-ab refuses a repository path: the alternate must remain external" ;; esac
  lipo -archs "$MOLTENVK_AB" 2>/dev/null | grep -qw x86_64 \
    || die "--moltenvk-ab: alternate dylib has no x86_64 slice"
  nm -gU "$MOLTENVK_AB" 2>/dev/null | grep -q ' _vkGetInstanceProcAddr$' \
    || die "--moltenvk-ab: alternate dylib does not export vkGetInstanceProcAddr"
  # This is intentionally one isolated variable, not another renderer matrix:
  # both arms use our Wine and the same builtin renderer. Only the host Vulkan
  # driver selected by the ICD changes.
  #
  # The cell defaults to D3D11/32 over WineD3D, which is what §6.12 ran, but an
  # explicit --cells is honoured: the A/B has to be able to isolate MoltenVK on
  # whichever cell is actually under investigation, and a single --cells value
  # changes no other variable. More than one cell is refused because the paired
  # comparator reads one driver-selection record per arm.
  STACKS="ours,ours-alt-mvk"
  if [ -z "$CELLS" ]; then
    CELLS="d3d11:32:wined3d"
  else
    case "$CELLS" in *,*) die "--moltenvk-ab takes a single --cells value" ;; esac
  fi
  MOLTENVK_AB_CELL=$CELLS
  MOLTENVK_AB_CELL_DOT=$(printf '%s' "$CELLS" | tr ':' '.')
fi

if [ -n "$VKD3D_AB" ]; then
  [ -z "$TRACE" ] || die "--vkd3d-ab cannot be combined with --trace"
  VKD3D_AB=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$VKD3D_AB") \
    || die "--vkd3d-ab: cannot resolve overlay"
  [ -d "$VKD3D_AB" ] || die "--vkd3d-ab: no overlay at $VKD3D_AB"
  case "$VKD3D_AB" in "$ROOT/.build/runtime/gbe-vkd3d-overlay-"*) ;; *)
    die "--vkd3d-ab: overlay must be a canonical run-scoped path under .build/runtime" ;;
  esac
  [ "$(dirname "$VKD3D_AB")" = "$ROOT/.build/runtime" ] \
    || die "--vkd3d-ab: nested overlay path refused"
  [ -f "$VKD3D_AB/.gbe-vkd3d-overlay" ] \
    || die "--vkd3d-ab: overlay lacks its build marker"
  [ -f "$VKD3D_AB/EXPERIMENT-MANIFEST.json" ] \
    || die "--vkd3d-ab: overlay lacks its exact-diff manifest"
  [ ! -L "$VKD3D_AB/EXPERIMENT-MANIFEST.json" ] \
    || die "--vkd3d-ab: overlay manifest may not be a symlink"
  STACKS="ours,ours-alt-vkd3d"
  if [ -z "$CELLS" ]; then
    CELLS="d3d12:64:vkd3d-mvk"
  else
    [ "$CELLS" = "d3d12:64:vkd3d-mvk" ] \
      || die "--vkd3d-ab accepts only --cells d3d12:64:vkd3d-mvk"
  fi
  VKD3D_AB_CELL=$CELLS
  VKD3D_AB_CELL_DOT=$(printf '%s' "$CELLS" | tr ':' '.')
fi

# The §5.2 matrix. D3D12 i386 is absent because no 32-bit D3D12 runtime exists.
DEFAULT_CELLS="d3d9:32:wined3d d3d9:64:wined3d
d3d9:32:d9vk d3d9:64:d9vk
d3d10:32:wined3d d3d10:64:wined3d
d3d10:32:dxvk d3d10:64:dxvk
d3d10:32:dxmt d3d10:64:dxmt
d3d11:32:wined3d d3d11:64:wined3d
d3d11:32:dxvk d3d11:64:dxvk
d3d11:32:dxmt d3d11:64:dxmt
d3d11:64:d3dmetal
d3d12:64:vkd3d-mvk d3d12:64:d3dmetal"
[ -n "$CELLS" ] && DEFAULT_CELLS=$(echo "$CELLS" | tr ',' ' ')

if [ "$LIST" -eq 1 ]; then
  echo "cells:"
  for c in $DEFAULT_CELLS; do echo "  $c"; done
  echo
  echo "stacks: $STACKS"
  exit 0
fi

RUNTIME="$ROOT/.build/runtime"
OURS_ART=$(gbe_pick_artifact "$ROOT" first) && OURS_ART=$(cd "$OURS_ART" && pwd -P)

if [ -n "$VKD3D_AB" ]; then
  [ -n "$OURS_ART" ] || die "--vkd3d-ab: no source-built artifact under artifacts/"
  python3 - "$OURS_ART" "$VKD3D_AB" <<'PY' \
    || die "--vkd3d-ab: overlay no longer matches its exact-diff manifest"
import hashlib, json, os, sys
base, overlay = sys.argv[1:]
manifest_path = os.path.join(overlay, "EXPERIMENT-MANIFEST.json")
manifest = json.load(open(manifest_path))
expected = {
    ".gbe-vkd3d-overlay",
    "lib/wine/x86_64-windows/wined3d.dll",
    "lib/wine/x86_64-windows/libvkd3d-1.dll",
    "lib/wine/x86_64-windows/libvkd3d-shader-1.dll",
    "lib/wine/x86_64-windows/libvkd3d-utils-1.dll",
    "licenses/standalone-vkd3d-LICENSE",
}
if manifest.get("kind") != "disposable-external-vkd3d-wined3d-overlay":
    raise SystemExit("wrong overlay kind")
if manifest.get("source_artifact") != os.path.basename(base):
    raise SystemExit("wrong source artifact")
changes = manifest.get("changes", [])
if {change.get("path") for change in changes} != expected:
    raise SystemExit("wrong change set")
def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()
def tree(root):
    result = {}
    for parent, dirs, files in os.walk(root):
        dirs.sort(); files.sort()
        for name in list(dirs):
            path = os.path.join(parent, name)
            if os.path.islink(path):
                result[os.path.relpath(path, root)] = {"kind": "symlink", "target": os.readlink(path)}
                dirs.remove(name)
        for name in files:
            path = os.path.join(parent, name)
            rel = os.path.relpath(path, root)
            if rel == "EXPERIMENT-MANIFEST.json":
                continue
            if os.path.islink(path):
                result[rel] = {"kind": "symlink", "target": os.readlink(path)}
            else:
                result[rel] = {"kind": "file", "sha256": digest(path), "bytes": os.path.getsize(path)}
    return result
before_tree, after_tree = tree(base), tree(overlay)
actual = {path for path in set(before_tree) | set(after_tree)
          if before_tree.get(path) != after_tree.get(path)}
if actual != expected:
    raise SystemExit("current tree diff escaped manifest")
for change in changes:
    rel = change["path"]
    after = change.get("after")
    if after != after_tree.get(rel):
        raise SystemExit("changed overlay payload: " + rel)
    before = change.get("before")
    if before != before_tree.get(rel):
        raise SystemExit("changed baseline payload: " + rel)
PY
fi

# The A/B scratch directory is created well before the ordinary prefix/clone
# cleanup exists (and --build-only exits before that point). Give it its own
# guard and trap now; the full cleanup below replaces this trap and calls the
# same helper. --keep deliberately retains every kind of run-owned scratch.
MOLTENVK_AB_DIR=""
cleanup_moltenvk_ab() {
  [ "$KEEP" -eq 1 ] && return 0
  if [ -n "$MOLTENVK_AB_DIR" ] && [ -f "$MOLTENVK_AB_DIR/.gbe-bench-moltenvk" ]; then
    case "$MOLTENVK_AB_DIR" in "$RUNTIME"/gbe-bench-moltenvk-*) rm -rf -- "$MOLTENVK_AB_DIR" ;; esac
  fi
}
early_signal() {
  trap - EXIT INT TERM
  cleanup_moltenvk_ab
  exit 130
}
trap cleanup_moltenvk_ab EXIT
trap early_signal INT TERM

# --reap closes the one hole in this route: a
# run killed with SIGKILL never reaches its EXIT trap, so a marked clone and a
# marked scratch prefix or MoltenVK ICD directory can outlive it. All three are
# removed here under the same
# guards their creator used, minus the current run's id -- the clones worth
# reaping belong to runs that are over. A path still held open by a process is
# left alone and reported, because that is a live run, not a leak.
if [ "$REAP" -eq 1 ]; then
  command -v lsof >/dev/null 2>&1 \
    || die "--reap requires lsof so an active run cannot be mistaken for stale state"
  # Orphans first: they hold their paths open, so the in-use guards below
  # would otherwise keep a finished run's state, and its processes, forever.
  killed=$(reap_orphans "$RUNTIME" gbe-bench-)
  [ "$killed" -eq 0 ] || ok "killed $killed orphaned Wine processes of finished runs"
  reaped=0; held=0
  for p in "$RUNTIME"/gbe-bench-engine-*; do
    engine_clone_reapable "$p" "$RUNTIME" || continue
    owner_pid=${p##*-}
    if kill -0 "$owner_pid" >/dev/null 2>&1; then
      note "owner pid $owner_pid is alive, left alone: ${p#$ROOT/}"; held=$((held+1)); continue
    fi
    if lsof -w +D "$p" >/dev/null 2>&1; then
      note "in use, left alone: ${p#$ROOT/}"; held=$((held+1)); continue
    fi
    engine_clone_reap "$p" "$RUNTIME" && { ok "removed clone ${p#$ROOT/}"; reaped=$((reaped+1)); }
  done
  for p in "$RUNTIME"/gbe-bench-moltenvk-*; do
    [ -L "$p" ] && continue
    [ -f "$p/.gbe-bench-moltenvk" ] || continue
    name=${p##*/}
    printf '%s\n' "$name" \
      | grep -Eq '^gbe-bench-moltenvk-[0-9]{8}-[0-9]{6}-[0-9]+$' \
      || continue
    owner_pid=${p##*-}
    if kill -0 "$owner_pid" >/dev/null 2>&1; then
      note "owner pid $owner_pid is alive, left alone: ${p#$ROOT/}"; held=$((held+1)); continue
    fi
    if lsof -w +D "$p" >/dev/null 2>&1; then
      note "in use, left alone: ${p#$ROOT/}"; held=$((held+1)); continue
    fi
    rm -rf -- "$p" && { ok "removed MoltenVK scratch ${p#$ROOT/}"; reaped=$((reaped+1)); }
  done
  for p in "$RUNTIME"/gbe-bench-*; do
    case "$p" in "$RUNTIME"/gbe-bench-engine-*) continue ;; esac
    case "$p" in *..*) continue ;; esac
    [ -L "$p" ] && continue
    [ -f "$p/.gbe-bench-prefix" ] || continue
    name=${p##*/}
    printf '%s\n' "$name" \
      | grep -Eq '^gbe-bench-(ours|ours-alt-mvk|ours-alt-vkd3d|ref-cx|ref-gb)-d3d(9|10|11|12)-(32|64)-(wined3d|d9vk|dxvk|dxmt|d3dmetal|vkd3d|vkd3d-mvk)-[0-9]{8}-[0-9]{6}-[0-9]+$' \
      || continue
    owner_pid=${p##*-}
    if kill -0 "$owner_pid" >/dev/null 2>&1; then
      note "owner pid $owner_pid is alive, left alone: ${p#$ROOT/}"; held=$((held+1)); continue
    fi
    if lsof -w +D "$p" >/dev/null 2>&1; then
      note "in use, left alone: ${p#$ROOT/}"; held=$((held+1)); continue
    fi
    rm -rf -- "$p" && { ok "removed prefix ${p#$ROOT/}"; reaped=$((reaped+1)); }
  done
  echo "  reaped $reaped, still in use $held"
  exit 0
fi

case "$DRAWS" in ''|*[!0-9]*) die "--draws takes a non-negative integer" ;; esac
case "$PIXEL_ITERS" in ''|*[!0-9]*) die "--pixel-iters takes a positive integer" ;; esac
case "$SETTLE" in ''|*[!0-9]*) die "--settle takes a non-negative integer" ;; esac
[ "$OFFSCREEN" -eq 1 ] && [ "$DRAWS" -eq 0 ] && die "--offscreen needs --draws N: there is nothing to render offscreen"

# ------------------------------------------------------- --trace guards
#
# Every one of these refusals exists because its absence produces a *plausible*
# wrong answer rather than an error:
#
#  * an unknown channel name is silently accepted by Wine and traces nothing, so
#    a typo reads as "the two stacks make identical calls". Only channels this
#    script knows are real are allowed, and each must exist in the audited
#    source drop.
#  * `relay`, `snoop` and `all` are not narrow: they produce gigabytes and take
#    the run into its watchdog, which reads as a crashed stack.
#  * a traced run is not a timed run, so --trace refuses to be combined with the
#    frame counts, warm-up and repeat settle a timed run uses.
#  * tracing forces an offscreen workload: no window is opened, and the
#    comparison is about submitted calls, not about presentation. That in turn
#    forces --draws through the existing --offscreen guard.
# Each name below is a WINE_DEFAULT_DEBUG_CHANNEL in the audited source drop's
# wined3d, d3d11, d3d10core, dxgi, opengl32, winevulkan or win32u. Note that
# wined3d's channel is `d3d`, not `wined3d`: asking for `+wined3d` traces
# nothing at all, silently. scripts/self-test.sh checks this list against the
# source so it cannot drift into naming a channel that does not exist.
TRACE_CHANNELS_ALLOWED="d3d d3d11 d3d10 dxgi d3d_shader d3d_perf d3d_sync d3d_decl
d3d_bytecode d3dkmt vkd3d opengl wgl gl_compat vulkan winediag fps frametime"
if [ -n "$TRACE" ]; then
  # --draws is reached through the --offscreen guard above: an empty frame
  # submits no calls to compare, and --offscreen already refuses one.
  [ "$OFFSCREEN" -eq 1 ] || die "--trace requires --offscreen: a call census must not depend on a window"
  [ "$REPEATS_SET" -eq 1 ] || REPEATS=1
  [ "$REPEATS" -eq 1 ] || die "--trace requires --repeats 1: comparison output currently represents one census pair"
  TRACE_SPEC=""
  for ch in $(echo "$TRACE" | tr ',' ' '); do
    case "$ch" in
      relay|snoop|all|+relay|+snoop|+all)
        die "--trace refuses '$ch': it is not a narrow channel and would swamp the run" ;;
    esac
    ch=${ch#+}
    case " $TRACE_CHANNELS_ALLOWED " in
      *" $ch "*) ;;
      *) die "--trace: unknown channel '$ch' (Wine accepts and ignores it, which would read as 'no difference'); allowed: $(echo $TRACE_CHANNELS_ALLOWED | tr ' ' ',')" ;;
    esac
    TRACE_SPEC="$TRACE_SPEC+$ch,"
  done
  TRACE_SPEC="${TRACE_SPEC%,}"
  case "$TRACE_FRAMES" in
    *,*) TRACE_LO=${TRACE_FRAMES%%,*}; TRACE_HI=${TRACE_FRAMES##*,} ;;
    *) die "--trace-frames takes LO,HI" ;;
  esac
  case "$TRACE_LO$TRACE_HI" in ''|*[!0-9]*) die "--trace-frames takes two integers" ;; esac
  [ "$TRACE_HI" -gt "$TRACE_LO" ] || die "--trace-frames: HI must exceed LO, or nothing can be differenced"
  # A trace log grows with the frame count and the busiest channel here is the
  # probe's own GPU-completion poll, which runs thousands of times per frame.
  [ "$TRACE_HI" -le 64 ] || die "--trace-frames: HI above 64 produces an unreviewable log; --trace is a census, not a benchmark"
fi

# The workload flags every timed run carries. Kept in one place so the .cmd
# record, the argv and the summary row cannot drift apart.
WORKLOAD_ARGV="--draws $DRAWS --pixel-iters $PIXEL_ITERS"
[ "$OFFSCREEN" -eq 1 ] && WORKLOAD_ARGV="$WORKLOAD_ARGV --offscreen"

RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
OUT="$ROOT/.build/results/$RUN_ID"
PE_BIN="$ROOT/.build/pe-bin"
SRC="$ROOT/tests/pe"
STAGE_INC="$ROOT/.build/stage/include"
mkdir -p "$OUT" || die "cannot create $OUT"

# A diagnostic driver override is a manifest and symlink in ignored scratch
# space. The proprietary dylib remains in its installed product, is never
# copied, and no path beneath artifacts/ or the repository is modified.
if [ -n "$MOLTENVK_AB" ]; then
  MOLTENVK_AB_DIR="$RUNTIME/gbe-bench-moltenvk-$RUN_ID"
  mkdir -p "$MOLTENVK_AB_DIR" || die "cannot create MoltenVK A/B scratch directory"
  : > "$MOLTENVK_AB_DIR/.gbe-bench-moltenvk"
  ln -s "$MOLTENVK_AB" "$MOLTENVK_AB_DIR/libMoltenVK.dylib" \
    || die "cannot link the alternate MoltenVK into scratch space"
  printf '{"file_format_version":"1.0.0","ICD":{"library_path":"libMoltenVK.dylib","api_version":"1.2.0"}}\n' \
    > "$MOLTENVK_AB_DIR/MoltenVK_icd.json"
  {
    echo "mode=moltenvk-ab"
    echo "cell=$MOLTENVK_AB_CELL"
    baseline="$OURS_ART/lib/libMoltenVK.dylib"
    [ -f "$baseline" ] || die "--moltenvk-ab: our artifact has no MoltenVK dylib"
    echo "baseline=$baseline"
    echo "baseline-sha256=$(shasum -a 256 "$baseline" | awk '{print $1}')"
    echo "alternate=$MOLTENVK_AB"
    echo "alternate-sha256=$(shasum -a 256 "$MOLTENVK_AB" | awk '{print $1}')"
    echo "alternate-arch=$(lipo -archs "$MOLTENVK_AB" 2>/dev/null)"
    echo "selection=scratch ICD manifest plus symlink; alternate binary not copied"
  } > "$OUT/moltenvk-ab.provenance"
fi

if [ -n "$VKD3D_AB" ]; then
  {
    echo "mode=vkd3d-ab"
    echo "cell=$VKD3D_AB_CELL"
    echo "baseline=$OURS_ART"
    echo "alternate=$VKD3D_AB"
    echo "alternate-manifest=$VKD3D_AB/EXPERIMENT-MANIFEST.json"
    echo "baseline-wined3d-sha256=$(shasum -a 256 "$OURS_ART/lib/wine/x86_64-windows/wined3d.dll" | awk '{print $1}')"
    echo "alternate-wined3d-sha256=$(shasum -a 256 "$VKD3D_AB/lib/wine/x86_64-windows/wined3d.dll" | awk '{print $1}')"
    echo "causal-limit=source snapshot, linkage topology and build flags change together"
  } > "$OUT/vkd3d-ab.provenance"
fi

echo "GameBeyond Engine — GPU bench"
echo "  run       $RUN_ID"
echo "  results   ${OUT#$ROOT/}"
if [ "$DRAWS" -gt 0 ]; then
  echo "  workload  shaded — $DRAWS draws x $PIXEL_ITERS ALU iterations/pixel, target $([ "$OFFSCREEN" -eq 1 ] && echo offscreen || echo backbuffer)"
else
  echo "  workload  clear-only (--draws 0) — device and presentation evidence, not a throughput measurement"
fi
if [ -n "$TRACE" ]; then
  # Written before anything runs, so an interrupted trace run is still refused
  # by the aggregator rather than half-readable as a timing table.
  {
    echo "This run is a --trace call census, not a timed measurement."
    echo "WINEDEBUG=$TRACE_SPEC frames=$TRACE_LO,$TRACE_HI workload=$WORKLOAD_ARGV"
    echo "scripts/lib/aggregate-bench.py refuses this directory by design."
  } > "$OUT/TRACE-ONLY"
  echo "  mode      trace — WINEDEBUG=$TRACE_SPEC at $TRACE_LO and $TRACE_HI frames, UNTIMED"
fi

# ------------------------------------------------------------------ probes

echo
echo "probes (built here from tests/pe, pinned llvm-mingw)"
for cc in i686-w64-mingw32-clang x86_64-w64-mingw32-clang; do
  [ -x "$PE_BIN/$cc" ] || die "$cc missing from .build/pe-bin — run: make deps"
done
note "toolchain $(basename "$(dirname "$(dirname "$(readlink "$PE_BIN/x86_64-w64-mingw32-clang")")")")"

PE_OUT="$OUT/pe"
mkdir -p "$PE_OUT"

# build_probe <api> <bits>
#
# The compile itself lives in scripts/lib/build-probes.sh, shared with
# scripts/renderer-gate.sh, so the same probe cannot be built two ways.
build_probe() {
  local api=$1 bits=$2
  if build_probe_pe "$PE_BIN" "$SRC" "$STAGE_INC" "$PE_OUT" \
       "$api" "$bits" "$OUT/build-$api$bits.log"; then
    return 0
  fi
  bad "${api}probe$bits failed to build"
  sed 's/^/       /' "$OUT/build-$api$bits.log" | head -8
  return 1
}

built=0
for bits in 32 64; do
  build_probe d3d9  "$bits" && built=$((built+1))
  build_probe d3d10 "$bits" && built=$((built+1))
  build_probe d3d11 "$bits" && built=$((built+1))
  build_probe vk    "$bits" && built=$((built+1))
done
build_probe d3d12 64 && built=$((built+1))
[ "$built" -eq 9 ] || die "only $built of 9 probes built"
ok "$built probe PEs built"
( cd "$PE_OUT" && shasum -a 256 ./*.exe ) > "$OUT/pe-sha256.txt"
for f in "$PE_OUT"/*.exe; do
  note "$(basename "$f") — $(file -b "$f" | cut -d, -f1-2)"
done

[ "$BUILD_ONLY" -eq 1 ] && { echo; ok "build-only: stopping here"; exit 0; }

# ------------------------------------------------------------------ stacks
#
# A stack contributes an engine and nothing else. `ours` additionally sources
# its own environment shim, which is how a relocatable artifact has to be
# reached; the two references are launched exactly as their own products
# launch them, from their install location.

# bin/wine is CrossOver's product launcher: it insists on a named bottle and
# ignores WINEPREFIX. bin/wineloader is the engine underneath it and takes a
# plain WINEPREFIX, which is what lets this run against a scratch prefix
# instead of one of the user's bottles.
REF_CX_WINE=/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wineloader
REF_GB_ENV="$HOME/Library/Application Support/GameBeyond/Environments/nfu-mw.app/Contents"
REF_GB_WINE="$REF_GB_ENV/SharedSupport/wine/bin/wine"

# Sikarugir's engine links @rpath/libinotify.0.dylib, which lives in the
# wrapper bundle rather than beside the engine; its own launcher supplies this.
stack_env() {
  case "$1" in
    ref-gb) export DYLD_FALLBACK_LIBRARY_PATH="$REF_GB_ENV/Frameworks:/usr/local/lib:/usr/lib" ;;
    ours-alt-mvk)
      export DYLD_LIBRARY_PATH="$MOLTENVK_AB_DIR${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
      export VK_DRIVER_FILES="$MOLTENVK_AB_DIR/MoltenVK_icd.json"
      export VK_ICD_FILENAMES="$VK_DRIVER_FILES"
      ;;
  esac
}

is_ours_stack() { case "$1" in ours|ours-alt-mvk|ours-alt-vkd3d) return 0 ;; *) return 1 ;; esac; }

stack_artifact() {
  case "$1" in
    ours|ours-alt-mvk) echo "$OURS_ART" ;;
    ours-alt-vkd3d) echo "$VKD3D_AB" ;;
    *) return 1 ;;
  esac
}

source_stack_env() {
  local artifact
  artifact=$(stack_artifact "$1") || return 1
  # shellcheck disable=SC1090 -- each path is an already verified artifact.
  . "$artifact/bin/engine-env.sh"
}

# The engine tree a disposable clone is made from. Cloning stops at the engine
# directory: the wrapper's Frameworks (libinotify, MoltenVK, GStreamer) stay
# where they are installed and are reached read-only through
# DYLD_FALLBACK_LIBRARY_PATH, exactly as stack_env already arranges.
REF_GB_ENGINE="$REF_GB_ENV/SharedSupport/wine"

# Clone bookkeeping. One clone per (stack, layer): the two bitnesses of a layer
# install into different lib/wine/<arch>-windows directories of the same tree
# and cannot collide, while two different layers must not share an engine or a
# d9vk cell would be measured against a dxvk-modified engine.
#
# The map is a file per clone rather than a shell variable because every timed
# run resolves its engine inside a subshell.
CLONE_MAP="$OUT/clones"
mkdir -p "$CLONE_MAP" || die "cannot create $CLONE_MAP"

# clone_for <stack> <layer> -> the clone root, or empty when the cell uses the
# installed engine read-only. Builtin WineD3D always resolves to empty here.
clone_for() {
  local f="$CLONE_MAP/$1.$2.path"
  [ -f "$f" ] || return 0
  cat "$f"
}

stack_wine() {
  local clone; clone=$(clone_for "$1" "${2:-}")
  [ -n "$clone" ] && { echo "$clone/bin/wine"; return; }
  case "$1" in
    ours|ours-alt-mvk|ours-alt-vkd3d) echo "$(stack_artifact "$1")/bin/wine" ;;
    ref-cx) echo "$REF_CX_WINE" ;;
    ref-gb) echo "$REF_GB_WINE" ;;
  esac
}
stack_server() {
  local clone; clone=$(clone_for "$1" "${2:-}")
  [ -n "$clone" ] && { echo "$clone/bin/wineserver"; return; }
  case "$1" in
    ours|ours-alt-mvk|ours-alt-vkd3d) echo "$(stack_artifact "$1")/bin/wineserver" ;;
    ref-cx) echo "${REF_CX_WINE%/wineloader}/wineserver" ;;
    ref-gb) echo "${REF_GB_WINE%/wine}/wineserver" ;;
  esac
}
# Renderer payload roots, read-only. Only the FOSS ones are ever copied into a
# scratch prefix; D3DMetal is Apple-proprietary and is never copied anywhere
# (docs/source-audit.md §4).
CX_ROOT=/Applications/CrossOver.app/Contents/SharedSupport/CrossOver
GB_RENDERER="$HOME/Library/Application Support/Sikarugir/Template/Template-1.0.11.app/Contents/Frameworks/renderer"
OURS_RENDERER="$OURS_ART/share/gamebeyond/renderers"

# layer_dir <stack> <layer> <bits> -> directory holding the layer's PE DLLs
layer_dir() {
  local stack=$1 layer=$2 bits=$3 arch
  arch=x86_64-windows; [ "$bits" = 32 ] && arch=i386-windows
  case "$stack:$layer" in
    *:wined3d)      echo "" ;;                       # builtin, nothing to install
    ref-cx:dxvk|ref-cx:d9vk) echo "$CX_ROOT/lib/dxvk/$arch" ;;
    ref-cx:dxmt)    echo "$CX_ROOT/lib/dxmt/$arch" ;;
    ref-gb:dxvk)    echo "$GB_RENDERER/dxvk/wine/$arch" ;;
    ref-gb:d9vk)    echo "$GB_RENDERER/d9vk/wine/$arch" ;;
    ref-gb:dxmt)    echo "$GB_RENDERER/dxmt/wine/$arch" ;;
    ours:dxvk|ours:d9vk|ours-alt-mvk:dxvk|ours-alt-mvk:d9vk) echo "$OURS_RENDERER/dxvk/$arch" ;;
    ours:dxmt|ours-alt-mvk:dxmt) echo "$OURS_RENDERER/dxmt/$arch" ;;
    *)              echo "" ;;
  esac
}

# api_dlls, api_entry_dll and layer_entry_reason live in
# scripts/lib/renderer-layers.sh, sourced above, so the composition rules can
# be driven against synthetic payload trees by the self-test.

# layer_dlls <stack> <layer> <api> <bits>
#
# The DLLs of api_dlls that this layer actually ships. Layers do not all cover
# the same set: DXMT has no d3d10.dll or d3d10_1.dll, only d3d10core, and
# overriding a DLL to native that is not there makes the load fail outright
# rather than fall back. Installation and the override string are both driven
# from this one answer so they cannot disagree.
layer_dlls() {
  dir_dlls "$(layer_dir "$1" "$2" "$4")" "$3"
}

# layer_env <stack> <layer> <bits>
#
# `vkd3d-mvk` is not a different D3D12 implementation: it is Wine's builtin
# vkd3d with the engine's Vulkan library switched from the Khronos loader to
# MoltenVK, through the CX_LIBVULKAN hook already in the source drop
# (dlls/win32u/vulkan.c:3005, "CW HACK 25909"). That hook only fires when
# CX_ACTIVE_GRAPHICS_BACKEND is also set; "wined3d" is the inert value for it
# (only "d3dmetal" changes anything else -- dlls/win32u/d3dkmt.c:719).
#
# It exists as a cell because the Khronos loader hides MoltenVK from any
# application that does not request VK_KHR_portability_enumeration, and Wine's
# own Vulkan users -- vkd3d behind d3d12.dll among them -- do not.
layer_env() {
  local stack=$1 layer=$2 bits=$3 dir
  case "$layer" in
    dxmt)
      # winemetal.dll is builtin-marked, because Wine binds a unix library only
      # to a builtin image (dlls/ntdll/unix/loader.c, load_builtin_unixlib) --
      # so unlike the D3D front ends it cannot be installed into a prefix's
      # system32 as native. WINEDLLPATH adds the payload root to the engine's
      # builtin search path, where Wine looks for <root>/<arch>-windows/*.dll
      # and <root>/<arch>-unix/*.so under exactly the names we stage them.
      # The front ends sitting in that same root are harmless: they are not
      # builtin-marked, so the builtin search rejects them and the native
      # copies installed into the prefix are what load.
      dir=$(layer_dir "$stack" "$layer" "$bits")
      [ -n "$dir" ] && export WINEDLLPATH="$(dirname "$dir")" ;;
    vkd3d)
      # Diagnostic loader path. The packaged shim defaults to direct MoltenVK,
      # so force the Khronos loader here to keep this cell distinct.
      export CX_LIBVULKAN=libvulkan.1.dylib
      export CX_ACTIVE_GRAPHICS_BACKEND=wined3d ;;
    vkd3d-mvk)
      export CX_LIBVULKAN=libMoltenVK.dylib
      export CX_ACTIVE_GRAPHICS_BACKEND=wined3d ;;
  esac
}

# --------------------------------------------------------- engine clones

ACTIVE_CLONES=""

# prepare_engine <stack> <layer> -> "" when the cell is ready to run, a reason
# otherwise. Cells that do not need a clone return "" without doing anything,
# so builtin WineD3D keeps using the installed engine read-only.
#
# Creating the clone before the scratch prefix matters: wineboot must run under
# the same engine the timed run will use, or the prefix is initialised by one
# engine and measured by another.
prepare_engine() {
  local stack=$1 layer=$2 dest reason src version reason_file
  engine_clone_layer_supported "$stack" "$layer" || { echo ""; return; }
  [ -n "$(clone_for "$stack" "$layer")" ] && { echo ""; return; }

  case "$stack" in ref-gb) src="$REF_GB_ENGINE" ;; *) echo "no engine source for $stack"; return ;; esac
  dest=$(engine_clone_path "$RUNTIME" "$stack" "$layer" "$RUN_ID")
  reason_file="$CLONE_MAP/$stack.$layer.create"
  # Run in this shell rather than a command substitution: both the copy method
  # and ACTIVE_CLONES are state needed later for provenance and safe cleanup.
  engine_clone_create "$src" "$dest" "$RUNTIME" "$RUN_ID" > "$reason_file"
  reason=$(cat "$reason_file")
  [ -n "$reason" ] && { echo "$reason"; return; }

  printf '%s' "$dest" > "$CLONE_MAP/$stack.$layer.path"
  ACTIVE_CLONES="$ACTIVE_CLONES $stack:$layer"
  version=$(tr -d '\n' < "$src/version" 2>/dev/null)
  {
    echo "stack=$stack"
    echo "layer=$layer"
    echo "run-id=$RUN_ID"
    echo "source=$src"
    echo "source-version=${version:-unknown}"
    echo "source-wine-sha256=$(engine_clone_sha "$src/bin/wine")"
    echo "clone=$dest"
    echo "clone-method=$GBE_CLONE_METHOD"
  } > "$CLONE_MAP/$stack.$layer.provenance"
  # stdout is this function's return channel, so progress goes to stderr.
  note "$stack/$layer: engine clone ($GBE_CLONE_METHOD) at ${dest#$ROOT/}" >&2
  echo ""
}

# ------------------------------------------------------------------ prefixes

MARKER=".gbe-bench-prefix"
# One prefix per matrix cell. Reusing a prefix across APIs changes later
# results (observed when D3D10 failed only after D3D9 had run), so stack-level
# isolation is insufficient for a comparison harness.
prefix_for() { echo "$RUNTIME/gbe-bench-$1-$2-$3-$4-$RUN_ID"; }

# Refuses anything that is not a prefix this run created. Same shape as the
# M4 guard, for the same reason: an rm -rf driven by a variable needs a proof,
# not a convention.
remove_prefix() {
  local p=$1
  case "$p" in "$RUNTIME"/gbe-bench-*-"$RUN_ID") ;; *) return 1 ;; esac
  [ -L "$p" ] && return 1
  [ -f "$p/$MARKER" ] || return 1
  rm -rf -- "$p"
}

ACTIVE_PREFIXES=""
ACTIVE_IMAGE_PID=""
shutdown_stack() {
  local stack=$1 api=$2 bits=$3 layer=$4 p server
  p=$(prefix_for "$stack" "$api" "$bits" "$layer")
  [ -d "$p" ] || return 0
  (
    is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
    stack_env "$stack"; layer_env "$stack" "$layer" "$bits"
    server=$(stack_server "$stack" "$layer")
    WINEPREFIX="$p" "$server" -k || true
    WINEPREFIX="$p" "$server" -w
  ) >/dev/null 2>&1
}

# Wine keys one server to the prefix directory's device and inode. Computing
# the same path lets a timed run prove that its old server is gone and that the
# foreground server it starts is ready before the PE is launched. /tmp is
# intentional: it is the path Wine itself hard-codes (macOS resolves it to
# /private/tmp).
wine_server_socket() {
  local p=$1 dev ino
  case "$p" in /*) ;; *) return 1 ;; esac
  [ -d "$p" ] || return 1
  dev=$(stat -f '%d' "$p") || return 1
  ino=$(stat -f '%i' "$p") || return 1
  printf '/tmp/.wine-%s/server-%x-%x/socket\n' "$(id -u)" "$dev" "$ino"
}

# Sets TIMED_SERVER_PID. The server stays attached to /usr/bin/time instead of
# daemonising, so time's wait4 accounts for the exact wineserver rather than a
# launcher. --persistent closes the small readiness-to-client race; the exact
# prefix is explicitly shut down after the probe sentinel arrives.
start_timed_server() {
  local stack=$1 api=$2 bits=$3 layer=$4 base=$5
  local p server socket waited
  p=$(prefix_for "$stack" "$api" "$bits" "$layer")
  server=$(stack_server "$stack" "$layer")

  shutdown_stack "$stack" "$api" "$bits" "$layer" || return 1
  socket=$(wine_server_socket "$p") || return 1
  [ ! -e "$socket" ] || return 1

  (
    cd / || exit 127
    is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
    stack_env "$stack"; layer_env "$stack" "$layer" "$bits"
    export WINEPREFIX="$p"
    dyld_env=()
    [ -n "${DYLD_LIBRARY_PATH:-}" ] &&
      dyld_env[${#dyld_env[@]}]="DYLD_LIBRARY_PATH=$DYLD_LIBRARY_PATH"
    [ -n "${DYLD_FALLBACK_LIBRARY_PATH:-}" ] &&
      dyld_env[${#dyld_env[@]}]="DYLD_FALLBACK_LIBRARY_PATH=$DYLD_FALLBACK_LIBRARY_PATH"
    # SIP strips DYLD_* on entry to /usr/bin/time. Re-inject only variables
    # that were set, after time and before the engine's server executable.
    exec /usr/bin/time -l env ${dyld_env[@]+"${dyld_env[@]}"} \
      "$server" -f --persistent
  ) >"$base.wineserver.stdout" 2>"$base.wineserver.rusage" &
  TIMED_SERVER_PID=$!

  waited=0
  while [ "$waited" -lt 50 ]; do
    [ -S "$socket" ] && return 0
    kill -0 "$TIMED_SERVER_PID" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done
  shutdown_stack "$stack" "$api" "$bits" "$layer" || true
  wait "$TIMED_SERVER_PID" 2>/dev/null || true
  TIMED_SERVER_PID=
  return 1
}

# Stop the exact prefix, then reap the foreground server and /usr/bin/time with
# a bound. This is used on success, probe failure, timeout, and launcher exit.
stop_timed_server() {
  local stack=$1 api=$2 bits=$3 layer=$4 pid=$5 waited=0 socket
  socket=$(wine_server_socket "$(prefix_for "$stack" "$api" "$bits" "$layer")") || return 1
  shutdown_stack "$stack" "$api" "$bits" "$layer" || return 1
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 100 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null || true
    sleep 1
    kill -KILL "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || true
  TIMED_SERVER_PID=
  [ ! -S "$socket" ]
}
cleanup() {
  local entry stack api bits layer
  if [ -n "${ACTIVE_IMAGE_PID:-}" ]; then
    kill "$ACTIVE_IMAGE_PID" 2>/dev/null || true
    wait "$ACTIVE_IMAGE_PID" 2>/dev/null || true
    ACTIVE_IMAGE_PID=
  fi
  for entry in $ACTIVE_PREFIXES; do
    IFS=: read -r stack api bits layer <<EOF
$entry
EOF
    shutdown_stack "$stack" "$api" "$bits" "$layer"
    [ "$KEEP" -eq 1 ] || remove_prefix "$(prefix_for "$stack" "$api" "$bits" "$layer")"
  done
  if [ -n "${TIMED_SERVER_PID:-}" ]; then
    kill -TERM "$TIMED_SERVER_PID" 2>/dev/null || true
    sleep 1
    kill -KILL "$TIMED_SERVER_PID" 2>/dev/null || true
    wait "$TIMED_SERVER_PID" 2>/dev/null || true
    TIMED_SERVER_PID=
  fi
  # Clones go last: a prefix shutdown above still needs its clone's wineserver.
  for entry in $ACTIVE_CLONES; do
    IFS=: read -r stack layer <<EOF
$entry
EOF
    [ "$KEEP" -eq 1 ] && continue
    engine_clone_remove "$(clone_for "$stack" "$layer")" "$RUNTIME" "$RUN_ID"
  done
  cleanup_moltenvk_ab
}
on_signal() {
  trap - EXIT INT TERM
  cleanup
  exit 130
}
trap cleanup EXIT
trap on_signal INT TERM

# init_prefix <stack> <api> <bits> <layer> -> 0 if a usable prefix exists
init_prefix() {
  local stack=$1 api=$2 bits=$3 layer=$4 p wine
  p=$(prefix_for "$stack" "$api" "$bits" "$layer"); wine=$(stack_wine "$stack" "$layer")
  [ -x "$wine" ] || { bad "$stack: $wine is missing"; return 1; }
  mkdir -p "$p" || return 1
  : > "$p/$MARKER"
  ACTIVE_PREFIXES="$ACTIVE_PREFIXES $stack:$api:$bits:$layer"
  # mscoree/mshtml off: without it wineboot stops to fetch Mono and Gecko and
  # leaves syswow64 empty, which then looks exactly like a broken WoW64.
  (
    cd / || exit 127
    is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
    stack_env "$stack"
    export WINEPREFIX="$p" WINEDEBUG="err+all,fixme-all" WINEDLLOVERRIDES="mscoree,mshtml="
    exec "$wine" wineboot --init
  ) >"$OUT/wineboot-$stack.log" 2>&1
  local rc=$?
  if [ $rc -ne 0 ]; then bad "$stack: wineboot exited $rc"; return 1; fi
  # A probe crash is evidence to capture, not a modal dialog the operator must
  # dismiss. This changes only the scratch prefix owned by this matrix cell.
  (
    cd / || exit 127
    is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
    stack_env "$stack"
    export WINEPREFIX="$p" WINEDEBUG="-all"
    exec "$wine" reg add 'HKCU\Software\Wine\WineDbg' \
      /v ShowCrashDialog /t REG_DWORD /d 0 /f
  ) >>"$OUT/wineboot-$stack.log" 2>&1 || {
    bad "$stack: could not disable crash dialogs in scratch prefix"
    return 1
  }
  local n32; n32=$(ls "$p/drive_c/windows/syswow64" 2>/dev/null | wc -l | tr -d ' ')
  if [ "$n32" -lt 100 ]; then bad "$stack: syswow64 has $n32 files — no WoW64 path"; return 1; fi
  ok "$stack: prefix ready (syswow64 $n32 files)"
  return 0
}

# ------------------------------------------------------------------ one run
#
# install_layer <stack> <layer> <api> <bits> -> "" on success, a reason on n/a
#
# Native DLLs are copied into the scratch prefix's system32/syswow64 and
# overridden to native, which is the ordinary way a renderer is installed and
# leaves the source install untouched. D3DMetal is refused here by name.
# install_layer_clone <stack> <layer> <api> <bits> -> "" on success, a reason
#
# Installs the FOSS payload's DLLs over the clone's own builtins of the same
# name, and records provenance: the payload hash, the builtin hash it displaced,
# and the payload's own version/licence files. That record is what makes a
# cloned cell reviewable -- a builtin load leaves the same DLL *name* in the
# +loaddll trace whichever implementation is behind it, so the hash is the
# evidence, not the name.
install_layer_clone() {
  local stack=$1 layer=$2 api=$3 bits=$4
  local clone dir arch d reason prov root before after expected installed=0
  clone=$(clone_for "$stack" "$layer")
  [ -n "$clone" ] || { echo "no engine clone for $stack/$layer"; return; }
  arch=x86_64-windows; [ "$bits" = 32 ] && arch=i386-windows
  dir=$(layer_dir "$stack" "$layer" "$bits")
  [ -n "$dir" ] && [ -d "$dir" ] || { echo "no $layer payload at ${dir:-<undefined>}"; return; }
  prov="$CLONE_MAP/$stack.$layer.provenance"
  for d in $(layer_dlls "$stack" "$layer" "$api" "$bits"); do
    before=$(engine_clone_sha "$clone/lib/wine/$arch/$d.dll")
    expected=$(engine_clone_sha "$dir/$d.dll")
    if [ "$before" = "$expected" ]; then
      printf 'already-installed\t%s\t%s\t%s\tpayload-sha256=%s\n' \
        "$api" "$arch" "$d.dll" "$expected" >> "$prov"
      installed=$((installed+1))
      continue
    fi
    reason=$(engine_clone_install_dll "$clone" "$dir" "$arch" "$d" "$RUNTIME" "$RUN_ID")
    [ -n "$reason" ] && { echo "$reason"; return; }
    after=$(engine_clone_sha "$clone/lib/wine/$arch/$d.dll")
    [ "$after" = "$expected" ] \
      || { echo "installed $d.dll does not match the $layer payload"; return; }
    printf 'installed\t%s\t%s\t%s\tpayload-sha256=%s\treplaced-builtin-sha256=%s\n' \
      "$api" "$arch" "$d.dll" "$after" "$before" >> "$prov"
    installed=$((installed+1))
  done
  [ "$installed" -gt 0 ] || { echo "$layer has no DLL for $api in $dir"; return; }
  if ! grep -q '^payload-root=' "$prov" 2>/dev/null; then
    root=$(dirname "$(dirname "$dir")")
    {
      echo "payload-root=$root"
      echo "payload-version=$(tr -d '\n' < "$root/version" 2>/dev/null)"
      echo "payload-licence=$([ -f "$root/LICENSE" ] && echo LICENSE || echo missing)"
    } >> "$prov"
  fi
  echo ""
}

install_layer() {
  local stack=$1 layer=$2 api=$3 bits=$4
  local dir sysdir d src entry_reason
  if [ "$api:$layer:$stack" = d3d12:vkd3d:ref-gb ]; then
    echo "this engine has no CX_LIBVULKAN selector; its fixed direct-MoltenVK path cannot be relabelled as the Khronos loader"
    return
  fi
  case "$layer" in wined3d|vkd3d|vkd3d-mvk) echo ""; return ;; esac
  if [ "$layer" = d3dmetal ]; then
    echo "D3DMetal is Apple-proprietary; no in-place selection method has produced module evidence"
    return
  fi
  case "$stack" in
    ref-cx)
      # CrossOver's payloads are builtin-marked too, and the same clone route
      # would work mechanically -- but its engine tree carries D3DMetal,
      # libd3dshared and apple_gptk, which we will not copy anywhere. The
      # clone source scan refuses that tree by name; this is the honest
      # statement of why, ahead of the scan.
      echo "$layer payload is builtin-marked, and the CrossOver engine tree carries proprietary payloads that must not be cloned"
      return ;;
  esac
  if [ "$stack" = ours ] && [ "$layer" = dxmt ] &&
     ! xcrun -f metal >/dev/null 2>&1; then
    echo "dxmt needs Apple's Metal shader compiler, which is not installed on this host"
    return
  fi
  # A payload that has the api's core but not its entry point cannot serve the
  # api at all: the entry point stays builtin and hands the layer's core an
  # adapter it does not know. That is an n/a with a reason, not a failure to
  # record against the layer. scripts/lib/renderer-layers.sh states the rule.
  entry_reason=$(layer_entry_reason "$layer" "$api" "$(layer_dir "$stack" "$layer" "$bits")")
  [ -n "$entry_reason" ] && { echo "$entry_reason"; return; }
  # A cell whose engine is a disposable clone installs into the clone's own
  # lib/wine/<arch>-windows, not into the prefix: the payload is builtin-marked
  # and only the engine's system_dll_path can load it.
  # Nothing of the installed product is written.
  if [ -n "$(clone_for "$stack" "$layer")" ]; then
    install_layer_clone "$stack" "$layer" "$api" "$bits"
    return
  fi
  if [ "$stack" = ref-gb ]; then
    echo "$layer payload is builtin-marked and no disposable engine clone covers this layer"
    return
  fi
  dir=$(layer_dir "$stack" "$layer" "$bits")
  [ -n "$dir" ] || { echo "no $layer payload is defined for $stack"; return; }
  [ -d "$dir" ] || { echo "no $layer payload at $dir"; return; }
  # DXMT's front ends are only half of it: the DXBC-to-AIR translator lives in
  # the x86_64 unix library, which Wine binds to the builtin winemetal.dll.
  # 32-bit has no unix half of its own and thunks into the 64-bit one, so both
  # bitnesses need the same single winemetal.so.
  # Our packaged artifact keeps winemetal in its own lib/wine, not in the payload.
  if [ "$layer" = dxmt ]; then
    case "$stack" in
      ours*)
        [ -f "$OURS_ART/lib/wine/x86_64-unix/winemetal.so" ] \
          || { echo "the artifact has no lib/wine/x86_64-unix/winemetal.so"; return; } ;;
      *)
        [ -f "$dir/winemetal.dll" ] || { echo "$layer payload at $dir has no winemetal.dll"; return; }
        [ -f "$(dirname "$dir")/x86_64-unix/winemetal.so" ] \
          || { echo "$layer payload has no x86_64-unix/winemetal.so"; return; } ;;
    esac
  fi
  sysdir="$(prefix_for "$stack" "$api" "$bits" "$layer")/drive_c/windows/system32"
  [ "$bits" = 32 ] && sysdir="$(prefix_for "$stack" "$api" "$bits" "$layer")/drive_c/windows/syswow64"
  local copied=0
  for d in $(layer_dlls "$stack" "$layer" "$api" "$bits"); do
    src="$dir/$d.dll"
    cp -f "$src" "$sysdir/$d.dll" || { echo "cannot install $d.dll"; return; }
    copied=$((copied+1))
  done
  [ "$copied" -gt 0 ] || { echo "$layer has no DLL for $api in $dir"; return; }
  echo ""
}

# overrides_for <stack> <layer> <api> <bits>
overrides_for() {
  local stack=$1 layer=$2 api=$3 bits=$4 d out=""
  case "$layer" in wined3d|vkd3d|vkd3d-mvk) echo "mscoree,mshtml="; return ;; esac
  for d in $(layer_dlls "$stack" "$layer" "$api" "$bits"); do out="$out$d,"; done
  [ -n "$out" ] || { echo "mscoree,mshtml="; return; }
  # A cloned cell's payload sits in the engine's own system_dll_path and is
  # builtin-marked, so it must load *builtin*. Asking for native here would be
  # a c0000135 refusal.
  if [ -n "$(clone_for "$stack" "$layer")" ]; then
    echo "mscoree,mshtml=;${out%,}=b"
    return
  fi
  echo "mscoree,mshtml=;${out%,}=n"
}

SUMMARY="$OUT/summary.tsv"
printf 'stack\tapi\tbits\tlayer\trepeat\tstatus\tschema\tworkload\tdraws\tpixel_iters\ttarget\tgpu_anchor\tfirst_frame_ms\tframes\tmean_ms\tp50_ms\tp99_ms\tworst1_ms\tsubmit_mean_ms\twait_mean_ms\tcpu_s\tpeak_rss_mb\tgpu_util_max\tgpu_util_mean\tload_max\tload_mean\tbackend_modules\twineserver_cpu_s\twineserver_peak_rss_mb\tresource_accounting\n' > "$SUMMARY"

# verify_vulkan_selection <stack> <layer> <module-log-base>
#
# A configuration variable is not renderer evidence. The CrossOver hook logs
# the SONAME it was asked to dlopen; dyld proves the full mapped path where the
# executable signature permits DYLD_PRINT_LIBRARIES. CrossOver's hardened
# wineloader strips that variable, so its D3D12 module pass samples the tagged
# process with lsof and requires the exact mapped library path instead.
verify_vulkan_selection() {
  local stack=$1 layer=$2 base=$3 expected
  case "$layer:$stack" in
    vkd3d:ours|vkd3d:ours-alt-mvk)
      grep -q 'vulkan_init_once Using libvulkan\.1\.dylib' "$base.log" || return 1
      ! grep -q 'vulkan_init_once Failed to load libvulkan\.1\.dylib' "$base.log" || return 1
      grep -F "$OURS_ART/lib/libvulkan.1.4.357.dylib" "$base.log" >/dev/null || return 1
      echo "khronos-loader:$OURS_ART/lib/libvulkan.1.4.357.dylib" > "$base.vulkan" ;;
    vkd3d:ref-cx)
      grep -F "$CX_ROOT/lib64/libvulkan.1.dylib" "$base.lsof" >/dev/null || return 1
      echo "khronos-loader:lsof:$CX_ROOT/lib64/libvulkan.1.dylib" > "$base.vulkan" ;;
    vkd3d:ref-gb)
      return 1 ;;
    vkd3d-mvk:ours)
      grep -q 'vulkan_init_once Using libMoltenVK\.dylib' "$base.log" || return 1
      ! grep -q 'vulkan_init_once Failed to load libMoltenVK\.dylib' "$base.log" || return 1
      grep -F "$OURS_ART/lib/libMoltenVK.dylib" "$base.log" >/dev/null || return 1
      echo "direct-moltenvk:$OURS_ART/lib/libMoltenVK.dylib" > "$base.vulkan" ;;
    vkd3d-mvk:ours-alt-vkd3d)
      grep -q 'vulkan_init_once Using libMoltenVK\.dylib' "$base.log" || return 1
      ! grep -q 'vulkan_init_once Failed to load libMoltenVK\.dylib' "$base.log" || return 1
      grep -F "$VKD3D_AB/lib/libMoltenVK.dylib" "$base.log" >/dev/null || return 1
      echo "direct-moltenvk:$VKD3D_AB/lib/libMoltenVK.dylib" > "$base.vulkan" ;;
    vkd3d-mvk:ours-alt-mvk)
      grep -q 'vulkan_init_once Using libMoltenVK\.dylib' "$base.log" || return 1
      ! grep -q 'vulkan_init_once Failed to load libMoltenVK\.dylib' "$base.log" || return 1
      grep -F "$MOLTENVK_AB" "$base.log" >/dev/null || return 1
      echo "direct-moltenvk:$MOLTENVK_AB" > "$base.vulkan" ;;
    vkd3d-mvk:ref-cx)
      grep -F "$CX_ROOT/lib64/libMoltenVK.dylib" "$base.lsof" >/dev/null || return 1
      echo "direct-moltenvk:lsof:$CX_ROOT/lib64/libMoltenVK.dylib" > "$base.vulkan" ;;
    vkd3d-mvk:ref-gb)
      # This engine has no selector hook and always names MoltenVK directly.
      # Require dyld's full path inside the installed wrapper Frameworks tree.
      expected="$REF_GB_ENV/Frameworks/"
      grep -F "$expected" "$base.log" | grep -F 'libMoltenVK.dylib' >/dev/null || return 1
      echo "direct-moltenvk:${expected}libMoltenVK.dylib" > "$base.vulkan" ;;
    *) return 1 ;;
  esac
}

# module_evidence <stack> <api> <bits> <layer>
#
# A short, separate run with WINEDEBUG=+loaddll. This is the only way to prove
# which d3d9.dll/d3d11.dll a run actually mapped and whether it came in builtin
# or native -- `sample` sees the host dylibs, not Wine's PE modules, and a DLL
# override is a request, not a result. +loaddll is not used for the timed runs
# because it measurably costs frame time (GameBeyond hit exactly that with
# Portal 2).
module_evidence() {
  local stack=$1 api=$2 bits=$3 layer=$4
  local base="$OUT/$stack.$api.$bits.$layer.modules"
  local wine p exe pid evidence_frames evidence_tag rc waited image_pid=""
  local evidence_sample_attempts=300
  wine=$(stack_wine "$stack" "$layer"); p=$(prefix_for "$stack" "$api" "$bits" "$layer")
  exe="$PE_OUT/${api}probe$bits.exe"
  evidence_tag="gbemod-$RUN_ID-$stack-$api-$bits-$layer"
  # Always two clear-only frames, whatever the timed runs use: device creation
  # maps every layer we need to identify. The old 20,000-frame helper relied on
  # killing a launcher PID and could leave its detached Windows child rendering
  # beside the timed run. A short probe can finish normally instead.
  evidence_frames=2
  # CrossOver's hardened wineloader strips DYLD_PRINT_LIBRARIES. Give its
  # D3D12 probe a finite window in which an untimed lsof sampler can observe
  # the mapped host Vulkan library. Completion and exact-prefix shutdown remain
  # mandatory, so this cannot recreate the old detached evidence helper.
  case "$stack:$api" in
    ref-cx:d3d12|ours-alt-vkd3d:d3d12) evidence_frames=2000 ;;
  esac
  (
    cd / || exit 127
    is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
    stack_env "$stack"; layer_env "$stack" "$layer" "$bits"
    export WINEPREFIX="$p" WINEDEBUG="+loaddll" MVK_CONFIG_LOG_LEVEL=0
    # Host-side selection proof, emitted by dyld itself. This is more precise
    # than sampling a launcher PID and records the full MoltenVK/OpenGL path.
    export DYLD_PRINT_LIBRARIES=1
    # DXVK and D9VK announce their own version on the first device creation.
    # That line is the only evidence that says which *implementation* answered:
    # a builtin-marked payload loaded from an engine clone leaves the same DLL
    # name and the same "builtin" word in the +loaddll trace as the WineD3D it
    # displaced, and the installed hash proves only what was copied, not what
    # ran. log-path none keeps it on stderr and writes no file into the prefix.
    export DXVK_LOG_LEVEL=info DXVK_LOG_PATH=none
    export WINEDLLOVERRIDES="$(overrides_for "$stack" "$layer" "$api" "$bits")"
    exec "$wine" "$exe" --frames "$evidence_frames" --warmup 0 --seconds 60 \
      --tag "$evidence_tag"
  ) >"$base.log" 2>&1 &
  pid=$!
  if [ "$stack:$api" = ref-cx:d3d12 ] || [ "$stack:$api" = ours-alt-vkd3d:d3d12 ]; then
    (
      n=0
      # A cold Rosetta translation of CrossOver's renderer can take more than
      # ten seconds to reach the host Vulkan dlopen. Keep sampling for up to
      # 30 seconds, still well inside the module probe's 120-second watchdog.
      while [ "$n" -lt "$evidence_sample_attempts" ]; do
        for image_process in $(pgrep -f "$evidence_tag" 2>/dev/null); do
          lsof -Fn -p "$image_process" 2>/dev/null || true
        done
        if [ "$stack" = ref-cx ]; then
          grep -F "$CX_ROOT/lib64/libMoltenVK.dylib" "$base.lsof" >/dev/null 2>&1 && break
          grep -F "$CX_ROOT/lib64/libvulkan.1.dylib" "$base.lsof" >/dev/null 2>&1 && break
        elif grep -F "$VKD3D_AB/lib/wine/x86_64-windows/wined3d.dll" "$base.lsof" >/dev/null 2>&1 &&
             grep -F "$VKD3D_AB/lib/wine/x86_64-windows/libvkd3d-1.dll" "$base.lsof" >/dev/null 2>&1 &&
             grep -F "$VKD3D_AB/lib/wine/x86_64-windows/libvkd3d-shader-1.dll" "$base.lsof" >/dev/null 2>&1 &&
             grep -F "$VKD3D_AB/lib/wine/x86_64-windows/libvkd3d-utils-1.dll" "$base.lsof" >/dev/null 2>&1; then
          break
        fi
        sleep 0.1
        n=$((n + 1))
      done
    ) > "$base.lsof" &
    image_pid=$!
    ACTIVE_IMAGE_PID=$image_pid
  fi
  waited=0
  while kill -0 "$pid" 2>/dev/null; do
    # The Windows child can finish while start.exe remains resident. The
    # probe's sentinel says evidence is complete; shut down the exact prefix
    # before waiting on the launcher, never the other way around.
    grep -q '^probe: done' "$base.log" 2>/dev/null && break
    if [ "$waited" -ge 120 ]; then
      shutdown_stack "$stack" "$api" "$bits" "$layer" || true
      break
    fi
    sleep 1; waited=$((waited + 1))
  done
  if [ -n "$image_pid" ]; then
    kill "$image_pid" 2>/dev/null || true
    wait "$image_pid" 2>/dev/null || true
    ACTIVE_IMAGE_PID=
  fi
  # Shut down before waiting: start.exe may remain resident after the Windows
  # child printed its completion sentinel. wineserver -w proves the prefix has
  # quiesced; waiting first recreated the long-lived evidence-helper bug.
  shutdown_stack "$stack" "$api" "$bits" "$layer" || {
    bad "$stack $api/$bits/$layer: wineserver refused final evidence shutdown"
    return 1
  }
  # wineserver shutdown should release its launcher too, but do not turn a
  # failed launcher reap into an unbounded harness hang.
  waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 10 ]; do
    sleep 1; waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null; sleep 1
    kill -KILL "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null; rc=$?
  # Also covers startup timeout paths, then proves the tagged
  # evidence process is gone before this cell can be marked ready for timing.
  if pgrep -f "$evidence_tag" >/dev/null 2>&1; then
    bad "$stack $api/$bits/$layer: module-evidence process survived prefix shutdown"
    return 1
  fi
  # Wine can propagate a non-zero Windows status after a completed console PE
  # (45 is observed here); the probe's own completion sentinel is authoritative,
  # matching summarize_run's rule for timed evidence.
  if ! grep -q '^probe: done' "$base.log" 2>/dev/null; then
    bad "$stack $api/$bits/$layer: module-evidence probe did not complete (rc=$rc)"
    return 1
  fi
  if [ "$api" = d3d12 ] && ! verify_vulkan_selection "$stack" "$layer" "$base"; then
    bad "$stack $api/$bits/$layer: requested Vulkan route lacks positive selection evidence"
    return 1
  fi
  if [ "$stack:$api" = ours-alt-vkd3d:d3d12 ]; then
    local mapped
    for mapped in wined3d.dll libvkd3d-1.dll libvkd3d-shader-1.dll libvkd3d-utils-1.dll; do
      grep -F "$VKD3D_AB/lib/wine/x86_64-windows/$mapped" "$base.lsof" >/dev/null 2>&1 || {
        bad "$stack $api/$bits/$layer: lsof did not map $mapped from the verified overlay"
        return 1
      }
    done
    printf '%s\n' \
      "$VKD3D_AB/lib/wine/x86_64-windows/wined3d.dll" \
      "$VKD3D_AB/lib/wine/x86_64-windows/libvkd3d-1.dll" \
      "$VKD3D_AB/lib/wine/x86_64-windows/libvkd3d-shader-1.dll" \
      "$VKD3D_AB/lib/wine/x86_64-windows/libvkd3d-utils-1.dll" > "$base.vkd3d"
    note "$stack/$api/$bits/$layer: lsof mapped alternate wined3d and all three standalone vkd3d DLLs"
  fi
  if [ -n "$MOLTENVK_AB" ]; then
    local expected_mvk
    case "$stack" in
      ours) expected_mvk="$OURS_ART/lib/libMoltenVK.dylib" ;;
      # dyld reports the canonical target after resolving our scratch symlink.
      ours-alt-mvk) expected_mvk="$MOLTENVK_AB" ;;
    esac
    if ! grep -F "$expected_mvk" "$base.log" >/dev/null 2>&1; then
      bad "$stack $api/$bits/$layer: dyld did not report selected MoltenVK at $expected_mvk"
      return 1
    fi
    printf '%s\n' "$expected_mvk" > "$base.moltenvk"
    note "$stack/$api/$bits/$layer: dyld selected $expected_mvk"
  fi
  tr -d '\r' < "$base.log" | grep -oE 'Loaded L?"[^"]+" *(at [^ ]+ )?(builtin|native)?' \
    | sed 's/.*\\\\//; s/"//g' | sort -u > "$base.txt"
  grep -iE '^(d3d|dxgi|wined3d|winemetal|vulkan|opengl)' "$base.txt" | sed 's/^/       /'

  # The renderer's own version banner, when it has one. Recorded next to the
  # module list, and appended to the clone's provenance for a cloned cell so
  # the record says what ran and not only what was installed -- GameBeyond's
  # dxvk directory is labelled 1.10.3 while its d3d11.dll reports 1.10.4-async.
  local self
  self=$(tr -d '\r' < "$base.log" \
    | grep -m1 -oE '(DXVK|D9VK)[A-Za-z0-9_-]*: v[0-9][^ ]*' | head -1)
  if [ -n "$self" ]; then
    printf '%s\n' "$self" > "$base.renderer"
    note "$stack/$api/$bits/$layer: renderer reports $self"
    local prov="$CLONE_MAP/$stack.$layer.provenance"
    if [ -f "$prov" ] && ! grep -q "^payload-self-reported=$self\$" "$prov"; then
      echo "payload-self-reported=$self" >> "$prov"
    fi
  fi
}

# run_once <stack> <api> <bits> <layer> <repeat>
run_once() {
  local stack=$1 api=$2 bits=$3 layer=$4 rep=$5
  local tag="gbebench-$RUN_ID-$stack-$api-$bits-$layer-$rep"
  local base="$OUT/$stack.$api.$bits.$layer.$rep"
  local wine p exe rc
  wine=$(stack_wine "$stack" "$layer"); p=$(prefix_for "$stack" "$api" "$bits" "$layer")
  exe="$PE_OUT/${api}probe$bits.exe"

  {
    echo "stack=$stack api=$api bits=$bits layer=$layer repeat=$rep"
    echo "wine=$wine"
    echo "prefix=$p"
    echo "WINEDLLOVERRIDES=$(overrides_for "$stack" "$layer" "$api" "$bits")"
    echo "argv=$exe --frames $FRAMES --warmup $WARMUP --seconds 90 $WORKLOAD_ARGV --tag $tag"
    echo "resource-accounting=probe-win32+wineserver-time-fg-v1"
    if [ -n "$MOLTENVK_AB" ]; then
      case "$stack" in
        ours)
          echo "moltenvk-expected=$OURS_ART/lib/libMoltenVK.dylib"
          ;;
        ours-alt-mvk)
          echo "DYLD_LIBRARY_PATH-prepend=$MOLTENVK_AB_DIR"
          echo "VK_DRIVER_FILES=$MOLTENVK_AB_DIR/MoltenVK_icd.json"
          echo "VK_ICD_FILENAMES=$MOLTENVK_AB_DIR/MoltenVK_icd.json"
          echo "moltenvk-expected=$MOLTENVK_AB"
          ;;
      esac
    fi
    if [ -n "$VKD3D_AB" ]; then
      echo "engine-artifact=$(stack_artifact "$stack")"
      echo "vkd3d-ab-manifest=$VKD3D_AB/EXPERIMENT-MANIFEST.json"
      case "$stack" in
        ours) echo "wined3d-mode=Wine-bundled-vkd3d" ;;
        ours-alt-vkd3d) echo "wined3d-mode=standalone-shared-vkd3d" ;;
      esac
    fi
  } > "$base.cmd"

  TIMED_SERVER_PID=
  if ! start_timed_server "$stack" "$api" "$bits" "$layer" "$base"; then
    bad "$stack $api/$bits/$layer #$rep: exact-prefix wineserver did not become ready"
    : > "$base.stdout"; : > "$base.stderr"; : > "$base.gpu"; : > "$base.load"
    summarize_run "$stack" "$api" "$bits" "$layer" "$rep" "$base" 127
    return 1
  fi
  local server_pid=$TIMED_SERVER_PID

  # GPU utilisation, polled for the duration of the run. IOAccelerator is the
  # only device-wide number macOS exposes without instruments.
  ( while :; do
      ioreg -r -d 1 -w 0 -c IOAccelerator 2>/dev/null \
        | grep -oE '"Device Utilization %"=[0-9]+' | grep -oE '[0-9]+$'
      sleep 0.25
    done ) > "$base.gpu" 2>/dev/null &
  local gpu_pid=$!

  # Host-wide runnable/queued work, including this run, polled at 1 Hz.
  # Without it a run that overlapped a Spotlight or mediaanalysisd burst is
  # indistinguishable from a slow renderer, and the upper tail of these runs is
  # exactly where that difference shows up.
  # vm.loadavg is one sysctl read: cheap enough not to perturb the run it
  # measures, unlike `sample`.
  ( while :; do
      sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{print $1}'
      sleep 1
    done ) > "$base.load" 2>/dev/null &
  local load_pid=$!

  (
    cd / || exit 127
    is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
    stack_env "$stack"; layer_env "$stack" "$layer" "$bits"
    export WINEPREFIX="$p" WINEDEBUG="${BENCH_WINEDEBUG:--all}" MVK_CONFIG_LOG_LEVEL=0
    export WINEDLLOVERRIDES="$(overrides_for "$stack" "$layer" "$api" "$bits")"
    # The tagged PE reports its own CPU and peak RSS. Do not put time around
    # this launcher: some Wine paths detach the Windows child it would need to
    # account for.
    exec "$wine" "$exe" \
      --frames "$FRAMES" --warmup "$WARMUP" --seconds 90 $WORKLOAD_ARGV --tag "$tag"
  ) >"$base.stdout" 2>"$base.stderr" &
  local pid=$!

  # Completion follows the tagged PE's sentinel, never the launcher PID. A
  # launcher may exit while its Windows child remains alive, or remain resident
  # after that child has finished.
  local waited=0
  while ! grep -q '^probe: \(done\|FAIL\)' "$base.stdout" 2>/dev/null; do
    if [ "$waited" -ge 120 ]; then
      break
    fi
    sleep 1; waited=$((waited+1))
  done
  if ! stop_timed_server "$stack" "$api" "$bits" "$layer" "$server_pid"; then
    echo "exact-prefix wineserver did not stop cleanly" > "$base.lifecycle-fail"
  fi

  if pgrep -f "$tag" >/dev/null 2>&1; then
    echo "timed probe tag survived exact-prefix shutdown" > "$base.lifecycle-fail"
  fi

  waited=0
  while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 10 ]; do
    sleep 1; waited=$((waited + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null; sleep 1
    kill -KILL "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null; rc=$?
  kill "$gpu_pid" 2>/dev/null; wait "$gpu_pid" 2>/dev/null
  kill "$load_pid" 2>/dev/null; wait "$load_pid" 2>/dev/null

  tr -d '\r' < "$base.stdout" > "$base.stdout.tmp" && mv "$base.stdout.tmp" "$base.stdout"
  summarize_run "$stack" "$api" "$bits" "$layer" "$rep" "$base" "$rc"
}

# trace_once <stack> <api> <bits> <layer> <repeat>
#
# The --trace counterpart of run_once. Two probe runs at TRACE_LO and TRACE_HI
# frames under the requested WINEDEBUG channels, then a differenced census.
# Deliberately unlike run_once in three ways: no /usr/bin/time, no GPU or load
# poller, and no summary.tsv row. The probe still prints frame times and they
# are still written to .stdout -- they are the record of what tracing costs,
# never a measurement of the stack.
trace_once() {
  local stack=$1 api=$2 bits=$3 layer=$4 rep=$5
  local base="$OUT/$stack.$api.$bits.$layer.$rep.trace"
  local wine p exe n rc
  wine=$(stack_wine "$stack" "$layer"); p=$(prefix_for "$stack" "$api" "$bits" "$layer")
  exe="$PE_OUT/${api}probe$bits.exe"

  {
    echo "stack=$stack api=$api bits=$bits layer=$layer repeat=$rep MODE=trace"
    echo "wine=$wine"
    echo "prefix=$p"
    echo "WINEDEBUG=$TRACE_SPEC"
    echo "WINEDLLOVERRIDES=$(overrides_for "$stack" "$layer" "$api" "$bits")"
    echo "frames=$TRACE_LO,$TRACE_HI workload=$WORKLOAD_ARGV"
    echo "untimed=yes: frame times in the .stdout files measure WINEDEBUG, not the engine"
  } > "$base.cmd"

  # Run one trace probe under the same external watchdog as timed probes. The
  # probe's own --seconds guard starts too late to cover Wine startup stalls.
  run_trace_probe() {
    local out_file=$1 log_file=$2 frame_count=$3 debug_spec=$4 tag=$5
    (
      cd / || exit 127
      is_ours_stack "$stack" && { source_stack_env "$stack" || exit 127; }
      stack_env "$stack"; layer_env "$stack" "$layer" "$bits"
      export WINEPREFIX="$p" WINEDEBUG="$debug_spec" MVK_CONFIG_LOG_LEVEL=0
      export WINEDLLOVERRIDES="$(overrides_for "$stack" "$layer" "$api" "$bits")"
      exec "$wine" "$exe" --frames "$frame_count" --warmup 0 --seconds 300 \
        $WORKLOAD_ARGV --tag "$tag"
    ) >"$out_file" 2>"$log_file" &
    local trace_pid=$! waited=0
    while kill -0 "$trace_pid" 2>/dev/null; do
      if [ "$waited" -ge 360 ]; then
        kill -TERM "$trace_pid" 2>/dev/null; sleep 2
        kill -KILL "$trace_pid" 2>/dev/null
        break
      fi
      sleep 1; waited=$((waited+1))
    done
    wait "$trace_pid" 2>/dev/null
  }

  # A discarded warm-up run at LO frames. Without it the LO run is the first
  # process in a cold prefix and pays start-up its own services do not repeat --
  # an extra Vulkan instance creation and physical-device enumeration showed up
  # as a *negative* per-frame rate for those calls, which is start-up leaking
  # into a per-frame estimate that assumes stable fixed work.
  run_trace_probe "$base.warmup.stdout" "$base.warmup.log" "$TRACE_LO" "-all" \
    "gbetrace-$RUN_ID-$stack-warmup"
  rc=$?
  tr -d '\r' < "$base.warmup.stdout" > "$base.warmup.stdout.tmp" &&
    mv "$base.warmup.stdout.tmp" "$base.warmup.stdout"
  if [ "$rc" -ne 0 ] || ! grep -q '^probe: done' "$base.warmup.stdout" 2>/dev/null; then
    bad "$stack $api/$bits/$layer #$rep trace warm-up — probe did not complete (rc=$rc)"
    return 1
  fi

  for n in "$TRACE_LO" "$TRACE_HI"; do
    # No warm-up frames are excluded: differencing removes stable fixed work,
    # and skipping frames here would only shrink the observed span.
    run_trace_probe "$base.$n.stdout" "$base.$n.log" "$n" "$TRACE_SPEC" \
      "gbetrace-$RUN_ID-$stack-$api-$bits-$layer-$rep-$n"
    rc=$?
    tr -d '\r' < "$base.$n.stdout" > "$base.$n.stdout.tmp" &&
      mv "$base.$n.stdout.tmp" "$base.$n.stdout"
    if [ "$rc" -ne 0 ] || ! grep -q '^probe: done' "$base.$n.stdout" 2>/dev/null; then
      bad "$stack $api/$bits/$layer #$rep trace@$n frames — probe did not complete (rc=$rc)"
      return 1
    fi
    if ! python3 "$ROOT/scripts/lib/trace-census.py" census "$base.$n.log" > "$base.$n.census" ||
       ! python3 "$ROOT/scripts/lib/trace-census.py" normalize "$base.$n.log" > "$base.$n.norm"; then
      bad "$stack $api/$bits/$layer #$rep trace@$n frames — trace parsing failed"
      return 1
    fi
    if [ "$(awk 'END {print NR-1}' "$base.$n.census")" -le 0 ]; then
      bad "$stack $api/$bits/$layer #$rep trace@$n frames — selected channels emitted no calls"
      return 1
    fi
  done

  python3 "$ROOT/scripts/lib/trace-census.py" perframe \
    "$base.$TRACE_LO.census" "$base.$TRACE_HI.census" "$TRACE_LO" "$TRACE_HI" \
    > "$base.perframe.tsv" || { bad "$stack $api/$bits/$layer #$rep — census failed"; return 1; }
  local sites calls
  sites=$(awk -F'\t' 'NR>1 && $6+0 > 0' "$base.perframe.tsv" | wc -l | tr -d ' ')
  if [ "$sites" -eq 0 ]; then
    bad "$stack $api/$bits/$layer #$rep — no positive per-frame call sites; trace is not actionable"
    return 1
  fi
  calls=$(awk -F'\t' 'NR>1 {s+=$6} END {printf "%.1f", s}' "$base.perframe.tsv")
  ok "$stack $api/$bits/$layer #$rep trace — $sites per-frame call sites, $calls calls/frame"
  return 0
}

summarize_run() {
  local stack=$1 api=$2 bits=$3 layer=$4 rep=$5 base=$6 rc=$7
  local status first frames mean p50 p99 worst cpu rss gmax gmean lmax lmean mods line
  local schema workload draws iters target anchor submit wait_ms wline resource_line resource_count
  local rss_bytes server_cpu server_rss resource_method

  if grep -q '^probe: done' "$base.stdout" 2>/dev/null; then status=ok
  elif grep -q '^probe: FAIL' "$base.stdout" 2>/dev/null; then
    status="fail:$(grep -m1 '^probe: FAIL' "$base.stdout" | sed 's/^probe: FAIL //' | tr ' \t' '__')"
  else status="fail:no-probe-output(rc=$rc)"; fi

  schema=$(grep -m1 '^probe: schema=' "$base.stdout" | sed 's/.*=//')
  if [ "$status" = ok ] && [ "$schema" != 2 ]; then
    status="fail:unexpected-probe-schema=${schema:-missing}"
  fi
  [ -f "$base.lifecycle-fail" ] && status="fail:timed_probe_survived_prefix_shutdown"

  # The workload the probe says it ran, not the one this script asked for: a
  # cell that snapped --pixel-iters to a compiled variant, or that could not
  # create an event query, must not be filed under the requested numbers.
  wline=$(grep -m1 '^probe: workload=' "$base.stdout")
  workload=$(echo "$wline" | sed -n 's/.*workload=\([a-z]*\).*/\1/p')
  draws=$(echo "$wline"    | sed -n 's/.*draws=\([0-9]*\).*/\1/p')
  target=$(echo "$wline"   | sed -n 's/.*target=\([a-z]*\).*/\1/p')
  iters=$(grep -m1 '^probe: pixel-iters-used=' "$base.stdout" | sed -n 's/.*pixel-iters-used=\([0-9]*\).*/\1/p')
  [ -n "$iters" ] || iters=0
  anchor=$(grep -m1 '^probe: gpu-anchor=' "$base.stdout" | sed 's/.*gpu-anchor=//')

  first=$(grep -m1 '^probe: first-frame-ms=' "$base.stdout" | sed 's/.*=//')
  line=$(grep -m1 '^probe: frames=' "$base.stdout")
  frames=$(echo "$line" | sed -n 's/.*frames=\([0-9]*\).*/\1/p')
  mean=$(echo "$line"  | sed -n 's/.*mean=\([0-9.]*\).*/\1/p')
  p50=$(echo "$line"   | sed -n 's/.*p50=\([0-9.]*\).*/\1/p')
  p99=$(echo "$line"   | sed -n 's/.*p99=\([0-9.]*\).*/\1/p')
  worst=$(echo "$line" | sed -n 's/.*worst1=\([0-9.]*\).*/\1/p')
  line=$(grep -m1 '^probe: submit-mean=' "$base.stdout")
  submit=$(echo "$line" | sed -n 's/.*submit-mean=\([0-9.]*\).*/\1/p')
  wait_ms=$(echo "$line" | sed -n 's/.*wait-mean=\([0-9.]*\).*/\1/p')

  # The tagged PE reports its own accounting after the measured loop. Require
  # exactly one line so a concatenated/reused output cannot look valid.
  resource_count=$(grep -c '^probe: resources-schema=' "$base.stdout" 2>/dev/null || true)
  resource_line=$(grep '^probe: resources-schema=' "$base.stdout" 2>/dev/null || true)
  cpu=$(echo "$resource_line" | sed -n 's/.*process-cpu-s=\([0-9.]*\).*/\1/p')
  rss_bytes=$(echo "$resource_line" | sed -n 's/.*peak-rss-bytes=\([0-9]*\).*/\1/p')
  rss=$(awk -v n="${rss_bytes:-x}" 'BEGIN {if (n ~ /^[0-9]+$/ && n > 0) printf "%.1f", n/1048576}')
  server_cpu=$(awk '/real .* user .* sys/ {v=$3+$5;n++} END {if(n==1) printf "%.2f",v}' \
    "$base.wineserver.rusage" 2>/dev/null)
  server_rss=$(awk '/maximum resident set size/ {v=$1;n++} END {if(n==1 && v>0) printf "%.1f",v/1048576}' \
    "$base.wineserver.rusage" 2>/dev/null)
  resource_method="probe-win32+wineserver-time-fg-v1"
  if [ "$status" = ok ]; then
    if [ "$resource_count" -ne 1 ] ||
       ! printf '%s\n' "$resource_line" | grep -Eq '^probe: resources-schema=1 process-cpu-s=[0-9]+(\.[0-9]+)? peak-rss-bytes=[0-9]+$' ||
       [ -z "$cpu" ] || [ -z "$rss" ] || [ -z "$server_cpu" ] || [ -z "$server_rss" ]; then
      status="fail:missing_or_invalid_resource_accounting"
    fi
  fi
  gmax=$(sort -n "$base.gpu" 2>/dev/null | tail -1)
  gmean=$(awk '{s+=$1;n++} END{if(n)printf "%.1f", s/n}' "$base.gpu" 2>/dev/null)
  lmax=$(sort -n "$base.load" 2>/dev/null | tail -1)
  lmean=$(awk '{s+=$1;n++} END{if(n)printf "%.2f", s/n}' "$base.load" 2>/dev/null)

  # host-side images from dyld (which backend the Unix side reached) plus the
  # PE modules the +loaddll run recorded (which d3d DLL was mapped).
  mods=$( { grep '^dyld\[' "$OUT/$stack.$api.$bits.$layer.modules.log" 2>/dev/null \
              | grep -oiE '/[^ ]*(MoltenVK|OpenGL|libGL[A-Za-z]*|D3DMetal|libd3dshared|vulkan)[^ ]*' \
              | sed 's|.*/||'
            awk -F'[ :]' '$1 !~ /probe/ && $1 ~ /^([Dd]3[Dd]|[Dd][Xx][Gg][Ii]|wined3d|winemetal|winevulkan|opengl32)/ {print $1"/"$NF}' \
              "$OUT/$stack.$api.$bits.$layer.modules.txt" 2>/dev/null
          } | tr 'A-Z' 'a-z' | sed 's/\.so$//;s/\.dylib$//' | sort -u | paste -sd, - )

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$stack" "$api" "$bits" "$layer" "$rep" "$status" \
    "${schema:--}" "${workload:--}" "${draws:--}" "${iters:--}" "${target:--}" "${anchor:--}" \
    "${first:--}" "${frames:--}" "${mean:--}" "${p50:--}" "${p99:--}" "${worst:--}" \
    "${submit:--}" "${wait_ms:--}" \
    "${cpu:--}" "${rss:--}" "${gmax:--}" "${gmean:--}" \
    "${lmax:--}" "${lmean:--}" "${mods:--}" \
    "${server_cpu:--}" "${server_rss:--}" "${resource_method:--}" >> "$SUMMARY"

  if [ "$status" = ok ]; then
    ok "$stack $api/$bits/$layer #$rep — p50 ${p50}ms p99 ${p99}ms (submit ${submit:--} wait ${wait_ms:--}, anchor ${anchor:--}), modules: ${mods:-none sampled}"
  else
    bad "$stack $api/$bits/$layer #$rep — $status"
  fi
}

# Column count has to track the header exactly, or every n/a row shifts the
# table by one field and the summary reads as if it held data.
NA_COLUMNS=$(head -1 "$SUMMARY" | awk -F'\t' '{print NF}')
record_na() {
  local i
  printf '%s\t%s\t%s\t%s\t%s\tn/a:%s' \
    "$1" "$2" "$3" "$4" "-" "$(echo "$5" | tr ' \t' '__')" >> "$SUMMARY"
  i=6
  while [ "$i" -lt "$NA_COLUMNS" ]; do printf '\t-' >> "$SUMMARY"; i=$((i+1)); done
  printf '\n' >> "$SUMMARY"
  na "$1 $2/$3/$4 — $5"
}

# ------------------------------------------------------------------ drive

# Prepare every scratch cell before timing. Timed runs are then interleaved by
# cell and stack, rotating which stack goes first on each repeat. This prevents
# the old all-ref-cx, then-all-ref-gb, then-all-ours ordering from confounding a
# stack with elapsed wall time, thermal state, or background host activity.
READY_DIR="$OUT/ready"
mkdir -p "$READY_DIR"
for stack in $(echo "$STACKS" | tr ',' ' '); do
  echo
  echo "$stack setup"
  case "$stack" in
    ours|ours-alt-mvk) [ -n "$OURS_ART" ] || { bad "no artifact under artifacts/"; continue; } ;;
    ours-alt-vkd3d) [ -n "$VKD3D_AB" ] || { bad "no verified vkd3d overlay"; continue; } ;;
  esac
  for cell in $DEFAULT_CELLS; do
    api=${cell%%:*}; rest=${cell#*:}; bits=${rest%%:*}; layer=${rest##*:}
    [ -f "$PE_OUT/${api}probe$bits.exe" ] || { record_na "$stack" "$api" "$bits" "$layer" "no probe for $api/$bits"; continue; }
    # Before the prefix, so wineboot runs under the same engine as the timed
    # run. A cell that needs no clone returns immediately.
    prepare_file="$OUT/prepare-$stack-$layer.txt"
    prepare_engine "$stack" "$layer" > "$prepare_file"
    reason=$(cat "$prepare_file")
    if [ -n "$reason" ]; then record_na "$stack" "$api" "$bits" "$layer" "$reason"; continue; fi
    if ! init_prefix "$stack" "$api" "$bits" "$layer"; then
      record_na "$stack" "$api" "$bits" "$layer" "scratch prefix initialization failed"
      continue
    fi
    reason=$(install_layer "$stack" "$layer" "$api" "$bits")
    if [ -n "$reason" ]; then record_na "$stack" "$api" "$bits" "$layer" "$reason"; continue; fi
    if ! module_evidence "$stack" "$api" "$bits" "$layer"; then
      record_na "$stack" "$api" "$bits" "$layer" "module evidence did not quiesce"
      continue
    fi
    : > "$READY_DIR/$stack.$api.$bits.$layer"
  done
done

if [ -n "$MOLTENVK_AB" ]; then
  for stack in ours ours-alt-mvk; do
    [ -f "$READY_DIR/$stack.$MOLTENVK_AB_CELL_DOT" ] \
      || die "MoltenVK A/B setup is incomplete; refusing a one-arm timing run"
  done
fi

if [ -n "$VKD3D_AB" ]; then
  for stack in ours ours-alt-vkd3d; do
    [ -f "$READY_DIR/$stack.$VKD3D_AB_CELL_DOT" ] \
      || die "vkd3d A/B setup is incomplete; refusing a one-arm timing run"
  done
fi

# The rotation runs over the stacks this run actually selected, not over a
# fixed list of three. A modulo-3 rotation of a hard-coded three-name list is
# only balanced when all three are selected: with `--stacks ours,ref-cx` two of
# its three arms lead with `ours`, which is exactly the ordering bias the
# rotation exists to remove. Rotating the selected list left by one per repeat
# gives every selected stack the lead equally often.
SELECTED_STACKS=$(echo "$STACKS" | tr ',' ' ')
STACK_COUNT=$(echo $SELECTED_STACKS | wc -w | tr -d ' ')
[ "$STACK_COUNT" -ge 1 ] || die "--stacks selected nothing"
rotate_stacks() {
  local rep=$1 i=0 shift_by head='' tail='' s
  shift_by=$(((rep - 1) % STACK_COUNT))
  for s in $SELECTED_STACKS; do
    if [ "$i" -lt "$shift_by" ]; then tail="$tail $s"; else head="$head $s"; fi
    i=$((i + 1))
  done
  echo $head $tail
}

TRACE_FAILED=0
rep=1
while [ "$rep" -le "$REPEATS" ]; do
  RUN_STACKS=$(rotate_stacks "$rep")
  echo
  echo "repeat $rep — $RUN_STACKS"
  for cell in $DEFAULT_CELLS; do
    api=${cell%%:*}; rest=${cell#*:}; bits=${rest%%:*}; layer=${rest##*:}
    for stack in $RUN_STACKS; do
      case ",$STACKS," in *",$stack,"*) ;; *) continue ;; esac
      [ -f "$READY_DIR/$stack.$api.$bits.$layer" ] || continue
      if [ -n "$TRACE" ]; then
        trace_once "$stack" "$api" "$bits" "$layer" "$rep" || TRACE_FAILED=1
      else
        run_once "$stack" "$api" "$bits" "$layer" "$rep"
      fi
      [ "$SETTLE" -eq 0 ] || sleep "$SETTLE"
    done
  done
  rep=$((rep+1))
done

if [ -n "$TRACE" ]; then
  # One comparison per cell from the first selected stack to every other
  # selected stack. The census is
  # the deliverable; the timing columns of summary.tsv stay empty by design.
  echo
  echo "trace comparison (calls per frame)"
  first_stack=$(echo $SELECTED_STACKS | awk '{print $1}')
  for cell in $DEFAULT_CELLS; do
    api=${cell%%:*}; rest=${cell#*:}; bits=${rest%%:*}; layer=${rest##*:}
    a="$OUT/$first_stack.$api.$bits.$layer.1.trace.perframe.tsv"
    [ -f "$a" ] || continue
    for stack in $SELECTED_STACKS; do
      [ "$stack" = "$first_stack" ] && continue
      b="$OUT/$stack.$api.$bits.$layer.1.trace.perframe.tsv"
      [ -f "$b" ] || continue
      out="$OUT/compare.$api.$bits.$layer.$first_stack-vs-$stack.tsv"
      if ! python3 "$ROOT/scripts/lib/trace-census.py" compare "$a" "$b" \
        --labels "$first_stack,$stack" > "$out" 2>"$out.summary"; then
        bad "$api/$bits/$layer $first_stack vs $stack — comparison failed"
        TRACE_FAILED=1
        continue
      fi
      note "$api/$bits/$layer $first_stack vs $stack: $(cat "$out.summary")"
      note "  ${out#$ROOT/}"
      awk -F'\t' 'NR>1 && $6 != "+0.0000" {printf "       %s %s/%s: %s vs %s (%s)\n", $1, $2, $3, $4, $5, $6}' "$out"
    done
  done
  echo
  note "untimed diagnostic: no gate verdict is produced or implied by this run"
  [ "$TRACE_FAILED" -eq 0 ] || die "one or more trace diagnostics failed"
else
  echo
  echo "summary"
  note "${SUMMARY#$ROOT/}"
  awk -F'\t' '{printf "  "; for(i=1;i<=NF;i++) printf "%-14s", $i; printf "\n"}' "$SUMMARY"
fi
