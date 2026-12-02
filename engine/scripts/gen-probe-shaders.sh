#!/usr/bin/env bash
# Regenerates tests/pe/gfxshaders.h from tests/pe/gfxworkload.hlsl.
#
#   scripts/gen-probe-shaders.sh [--check]
#
#     --check   recompile into a scratch directory and diff against the
#               checked-in header; changes nothing, exits 1 on a difference
#
# Why the header exists at all: the M5 probes must not compile a shader inside
# a timed section, and a runtime D3DCompile would also make every measurement
# depend on which d3dcompiler the stack under test happens to ship.
#
# Why it is not an opaque blob: the input is one in-repo HLSL file, the
# compiler is the engine's own builtin d3dcompiler_47.dll (Wine's, over
# vkd3d-shader from the audited crossover source drop), and the output carries
# the SHA-256 of the HLSL and of every blob. Running this script again on the
# same artifact reproduces the bytes exactly; --check is that assertion.
#
# It needs the built artifact because the compiler is part of it. It creates a
# marker-guarded scratch prefix under .build/runtime/ and removes it on exit.
# No installed product, bottle or live prefix is touched.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
. "$ROOT/scripts/lib/pick-artifact.sh"

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
note() { printf '  %s..%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 1; }

CHECK=0
case "${1:-}" in
  --check) CHECK=1 ;;
  -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  "") ;;
  *) die "unknown option $1" ;;
esac

HEADER="$ROOT/tests/pe/gfxshaders.h"
HLSL="$ROOT/tests/pe/gfxworkload.hlsl"
[ -f "$HLSL" ] || die "$HLSL is missing"

CC="$ROOT/.build/pe-bin/x86_64-w64-mingw32-clang"
[ -x "$CC" ] || die "pinned llvm-mingw missing from .build/pe-bin — run: make deps"

ART=$(gbe_pick_artifact "$ROOT" first) && ART=$(cd "$ART" && pwd -P)
[ -n "$ART" ] || die "no artifact under artifacts/ — run: make build-wine"
ENGINE_ID=$(basename "$ART")

STAMP="$(date +%Y%m%d-%H%M%S)-$$"
WORK="$ROOT/.build/scratch/shadergen-$STAMP"
PREFIX="$ROOT/.build/runtime/gbe-shadergen-$STAMP"
MARKER=".gbe-shadergen-prefix"

cleanup() {
  ( . "$ART/bin/engine-env.sh" 2>/dev/null
    WINEPREFIX="$PREFIX" "$ART/bin/wineserver" -k ) >/dev/null 2>&1
  case "$PREFIX" in
    "$ROOT"/.build/runtime/gbe-shadergen-*)
      [ -L "$PREFIX" ] || [ ! -f "$PREFIX/$MARKER" ] || rm -rf -- "$PREFIX" ;;
  esac
  rm -rf -- "$WORK"
}
trap cleanup EXIT INT TERM

mkdir -p "$WORK/blobs" || die "cannot create $WORK"
mkdir -p "$PREFIX" || die "cannot create $PREFIX"
: > "$PREFIX/$MARKER"

echo "GameBeyond Engine — probe shader generation"
note "engine   $ENGINE_ID"
note "source   tests/pe/gfxworkload.hlsl ($(shasum -a 256 "$HLSL" | cut -c1-16)…)"

"$CC" -O2 -Wall -Wl,--no-insert-timestamp -o "$WORK/shadergen.exe" \
  "$ROOT/tests/pe/shadergen.c" >"$WORK/build.log" 2>&1 \
  || { sed 's/^/       /' "$WORK/build.log"; die "shadergen.exe did not build"; }

# dos_path <unix path> -> Z:\... ; the generator runs as a PE and gets PE paths
dos_path() { printf 'Z:%s\n' "$1" | tr '/' '\\'; }

(
  cd / || exit 127
  . "$ART/bin/engine-env.sh" || exit 127
  export WINEPREFIX="$PREFIX" WINEDEBUG="-all" WINEDLLOVERRIDES="mscoree,mshtml="
  "$ART/bin/wine" wineboot --init
) >"$WORK/wineboot.log" 2>&1 || die "wineboot failed; see $WORK/wineboot.log"

(
  cd / || exit 127
  . "$ART/bin/engine-env.sh" || exit 127
  export WINEPREFIX="$PREFIX" WINEDEBUG="-all"
  "$ART/bin/wine" "$(dos_path "$WORK/shadergen.exe")" \
    "$(dos_path "$HLSL")" "$(dos_path "$WORK/blobs")"
) >"$WORK/gen.log" 2>&1
tr -d '\r' < "$WORK/gen.log" > "$WORK/gen.txt"

grep -q '^gen: done' "$WORK/gen.txt" || {
  grep -E '^gen: FAIL' "$WORK/gen.txt" | sed 's/^/       /'
  die "shadergen did not finish; see $WORK/gen.log"
}

COMPILER=$(grep -m1 '^compiler ' "$WORK/gen.txt" | sed 's/^compiler //')
[ -n "$COMPILER" ] || COMPILER="d3dcompiler_47.dll (path not reported)"
COMPILER="$COMPILER via $ENGINE_ID"
note "compiler $COMPILER"
grep -c '^blob ' "$WORK/gen.txt" | { read -r n; note "$n bytecode blobs compiled"; }

python3 "$ROOT/scripts/lib/emit-probe-shaders.py" \
  "$WORK/blobs" "$HLSL" "$COMPILER" "$ENGINE_ID" > "$WORK/gfxshaders.h" \
  || die "header emission failed"

if [ "$CHECK" -eq 1 ]; then
  [ -f "$HEADER" ] || die "tests/pe/gfxshaders.h is missing — run without --check"
  # The provenance lines name the engine that ran; only the bytecode has to
  # match, so compare the arrays and their recorded digests.
  strip_prov() { grep -v '^ \* \(Compiler\|Engine\):' "$1" | grep -v '^#define GBE_SHADER_\(COMPILER\|ENGINE\)'; }
  if diff -u <(strip_prov "$HEADER") <(strip_prov "$WORK/gfxshaders.h") > "$WORK/diff"; then
    ok "gfxshaders.h reproduces byte for byte from gfxworkload.hlsl"
    exit 0
  fi
  head -40 "$WORK/diff" | sed 's/^/       /'
  die "gfxshaders.h does not match a fresh compile"
fi

cp "$WORK/gfxshaders.h" "$HEADER" || die "cannot write $HEADER"
ok "tests/pe/gfxshaders.h regenerated"
note "$(shasum -a 256 "$HEADER" | cut -c1-16)…  $(wc -l < "$HEADER" | tr -d ' ') lines"
