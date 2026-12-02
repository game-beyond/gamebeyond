#!/usr/bin/env bash
# Proves that the Khronos Vulkan loader we ship finds the MoltenVK ICD we stage,
# and that the pair enumerates a real Metal device.
#
# This runs entirely host-side. It is not a Wine test and deliberately starts
# nothing from the engine: it links the same x86_64 libvulkan.1.dylib the engine
# links, so the result is evidence about the loader/ICD pair on its own.
#
#   scripts/vulkan-probe.sh                 probe the staged prefix (.build/stage)
#   scripts/vulkan-probe.sh --artifact DIR  probe a packaged artifact instead
#   scripts/vulkan-probe.sh --verbose       keep MoltenVK's own startup report
#
# Exit 0 means at least one device was enumerated. Anything else is reported
# verbatim; this script never reports Vulkan as working without a device count.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)

BUILD="$ROOT/.build"
STAGE="$BUILD/stage"
PROBE_SRC="$ROOT/scripts/lib/vulkan-probe.c"

RED=''; GRN=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; OFF=$'\033[0m'
fi
die() { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 2; }

PREFIX="$STAGE"
# MoltenVK reports its whole extension and GPU inventory at log level 3 (its
# default). Useful once, noise in a test harness, so quiet unless asked.
MVK_LOG=1
while [ $# -gt 0 ]; do
  case "$1" in
    --artifact)
      [ -n "${2:-}" ] || die "--artifact needs a directory"
      PREFIX=$(cd "$2" 2>/dev/null && pwd -P) || die "no such artifact directory: $2"
      shift ;;
    -v|--verbose) MVK_LOG=3 ;;
    -h|--help)
      echo "usage: scripts/vulkan-probe.sh [--artifact DIR] [--verbose]"; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

LOADER="$PREFIX/lib/libvulkan.1.dylib"
ICD="$PREFIX/share/vulkan/icd.d/MoltenVK_icd.json"
[ -f "$LOADER" ] || die "$LOADER missing — run: make deps"
[ -f "$ICD" ]    || die "$ICD missing — run: make deps"
[ -f "$PROBE_SRC" ] || die "$PROBE_SRC missing"

WORK="$BUILD/work/vulkan-probe"
mkdir -p "$WORK"
BIN="$WORK/vulkan-probe"

# Link the loader by path, not -lvulkan: the artifact ships the soname the
# engine dlopens and the real file behind it, but no bare libvulkan.dylib
# development symlink, and inventing one just to satisfy -l would put a file in
# the artifact that nothing at runtime uses. The -rpath makes the probe load
# this prefix's copy rather than any system one.
clang -arch x86_64 -O0 -g0 \
      -I"$STAGE/include" \
      -o "$BIN" "$PROBE_SRC" \
      "$LOADER" -Wl,-rpath,"$PREFIX/lib" \
  || die "could not build the probe"

archs=$(lipo -archs "$BIN")
[ "$archs" = "x86_64" ] || die "probe built as '$archs', expected x86_64"

printf 'GameBeyond Engine — Vulkan ICD probe\n'
printf '  prefix  %s\n' "${PREFIX#$ROOT/}"
printf '  loader  %s\n' "$(basename "$(readlink "$LOADER" 2>/dev/null || echo "$LOADER")")"
printf '  icd     %s\n' "${ICD#$PREFIX/}"
printf '\n'

# VK_DRIVER_FILES is the current name; VK_ICD_FILENAMES is its deprecated alias.
# Both are set so the probe behaves the same against an older loader.
VK_DRIVER_FILES="$ICD" VK_ICD_FILENAMES="$ICD" MVK_CONFIG_LOG_LEVEL="$MVK_LOG" "$BIN"
status=$?

printf '\n'
case "$status" in
  0) printf '  %sICD loaded and enumerated at least one device%s\n' "$GRN" "$OFF" ;;
  1) die "the loader started but enumerated zero physical devices" ;;
  *) die "probe exited $status" ;;
esac
