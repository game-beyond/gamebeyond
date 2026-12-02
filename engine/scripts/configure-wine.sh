#!/usr/bin/env bash
# Runs Wine's configure for the GameBeyond Engine target, out of tree.
#
# This is the reproducible form of the invocation recorded in
# docs/wine-configure.md. It compiles nothing beyond configure's own probes; the
# engine build itself is M3.
#
# Target: x86_64 Mach-O unix side (Rosetta 2) with i386 + x86_64 PE modules,
# linked against the project-local staged prefix built by scripts/setup-deps.sh.
# Nothing from /opt/homebrew is on any include or link path.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1

WINE_SRC="$ROOT/sources/crossover-26.3.0/wine"
BUILD="$ROOT/.build"
STAGE="$BUILD/stage"
BUILDDIR="$BUILD/wine-build"
PREFIX="$BUILD/engine-prefix"
PE_BIN="$BUILD/pe-bin"
LOGS="$BUILD/logs"

RED=''; GRN=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; OFF=$'\033[0m'
fi
die() { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 1; }

KEEP=0
case "${1:-}" in
  --keep) KEEP=1 ;;
  -h|--help)
    echo "usage: scripts/configure-wine.sh [--keep]"
    echo "  --keep   reuse an existing .build/wine-build instead of recreating it"
    exit 0 ;;
  '') ;;
  *) die "unknown option $1" ;;
esac

[ -f "$WINE_SRC/configure" ] || die "$WINE_SRC/configure missing — run: make verify-source"

# The extracted drop is git-ignored, so our deviations from it live in patches/
# and are applied here — before configure reads the tree, and idempotently.
"$ROOT/scripts/lib/apply-wine-patches.sh" || die "could not apply the tracked Wine patches"

[ -d "$STAGE/lib/pkgconfig" ] || die "staged prefix missing — run: make deps"
[ -x "$PE_BIN/x86_64-w64-mingw32-clang" ] || die "PE toolchain missing — run: make deps"

# The compiler, the staged search paths and the PE bootstrap-program overrides
# all live in scripts/lib/wine-configure-env.sh, so that the isolated overlay
# tree built by scripts/build-vkd3d-wine-overlay.sh cannot drift from this one.
# shellcheck source=lib/wine-configure-env.sh
. "$ROOT/scripts/lib/wine-configure-env.sh" || die "cannot source lib/wine-configure-env.sh"
wine_configure_env "$STAGE" "$PE_BIN"

if [ "$KEEP" -eq 0 ]; then
  case "$BUILDDIR" in
    "$BUILD"/*) rm -rf -- "$BUILDDIR" ;;
    *) die "refusing to remove build dir outside $BUILD: ${BUILDDIR:-<empty>}" ;;
  esac
fi
mkdir -p "$BUILDDIR" "$LOGS"

# Kept in one place so the recorded command and the executed command cannot
# drift apart; scripts/summarize-config.sh reads it back out of config.log and
# scripts/self-test.sh diffs it against what config.log says was run.
set --
while IFS= read -r arg; do set -- "$@" "$arg"; done <<EOF
$(wine_configure_args "$PREFIX")
EOF

printf '%s\n' "GameBeyond Engine — wine configure"
printf '  source  %s\n' "${WINE_SRC#$ROOT/}"
printf '  build   %s\n' "${BUILDDIR#$ROOT/}"
printf '  prefix  %s\n' "${PREFIX#$ROOT/}"
printf '  cc      %s\n' "$CC"
printf '\n'

( cd "$BUILDDIR" && "$WINE_SRC/configure" "$@" ) 2>&1 | tee "$LOGS/wine-configure.log"
status=${PIPESTATUS[0]}

printf '\n'
if [ "$status" -ne 0 ]; then
  die "configure exited $status — see .build/logs/wine-configure.log"
fi
printf '  %sconfigure completed%s\n' "$GRN" "$OFF"
printf '  audit it with: make config-summary\n'
