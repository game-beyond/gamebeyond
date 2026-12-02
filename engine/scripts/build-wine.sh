#!/usr/bin/env bash
# Builds Wine 11.0 from the audited CrossOver 26.3.0 source drop and packages it
# into a relocatable, self-contained x86_64 artifact (M3).
#
# Two phases, separately runnable:
#   --build-only     compile and `make install` into .build/engine-prefix
#   --package-only   assemble artifacts/<name>/ from an existing prefix
#
# The build environment is deliberately identical to scripts/configure-wine.sh:
# the same staged prefix, the same PE drivers, the same MACOSX_DEPLOYMENT_TARGET.
# Wine's Makefile records its own CC/CFLAGS from configure, so this script must
# not contradict them — it only supplies PATH.
#
# Packaging is scripts/lib/package-artifact.sh; verification is
# scripts/verify-artifact.sh, which the M3 gate runs against the result.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1

BUILD="$ROOT/.build"
STAGE="$BUILD/stage"
BUILDDIR="$BUILD/wine-build"
PREFIX="$BUILD/engine-prefix"
PE_BIN="$BUILD/pe-bin"
LOGS="$BUILD/logs"
ARTIFACTS="$ROOT/artifacts"

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
say()  { printf '%s\n' "$*"; }
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 1; }
step() { printf '\n%s==>%s %s\n' "$GRN" "$OFF" "$1"; }

JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
DO_BUILD=1; DO_PACKAGE=1; CLEAN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --build-only)   DO_PACKAGE=0 ;;
    --package-only) DO_BUILD=0 ;;
    --clean)        CLEAN=1 ;;
    --jobs) shift; JOBS=${1:-4} ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      echo
      echo "usage: scripts/build-wine.sh [--build-only|--package-only] [--clean] [--jobs N]"
      exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

# ------------------------------------------------------------------ preflight --
[ "$(uname -s)" = "Darwin" ] || die "macOS required"
if [ "$(uname -m)" = "arm64" ]; then
  arch -x86_64 /usr/bin/true >/dev/null 2>&1 \
    || die "Rosetta 2 missing — the build runs x86_64 tools it has just produced.
       run: softwareupdate --install-rosetta --agree-to-license"
fi
# The compile needs room for Wine's object tree; packaging only needs room for
# one more copy of the artifact, so the two phases are checked separately.
# Demanding the build's headroom for a repackage refuses a run that would fit.
avail_gb=$(( $(df -k "$ROOT" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
if [ "$DO_BUILD" -eq 1 ]; then
  [ "$avail_gb" -ge 15 ] || die "only ${avail_gb}G free; the compile needs at least 15G headroom"
else
  [ "$avail_gb" -ge 4 ] || die "only ${avail_gb}G free; packaging needs at least 4G headroom"
fi
# Both phases need these: packaging reads the build's config.h for the dlopened
# sonames and copies the staged dylibs into the tree.
[ -f "$BUILDDIR/Makefile" ] || die "$BUILDDIR is not configured — run: make configure-wine"
[ -f "$STAGE/lib/libvulkan.1.dylib" ] || die "staged prefix incomplete — run: make deps"
[ -f "$STAGE/lib/libMoltenVK.dylib" ] || die "MoltenVK not staged — run: make deps"
mkdir -p "$LOGS"

WINE_VERSION=$(sed -n 's/^#define PACKAGE_VERSION "\(.*\)"$/\1/p' "$BUILDDIR/include/config.h")
[ -n "$WINE_VERSION" ] || die "could not read PACKAGE_VERSION from $BUILDDIR/include/config.h"
# The artifact carries the *source drop* version, not just Wine's: two drops can
# both say 11.0 and differ by a few hundred CodeWeavers patches. That belongs in
# MANIFEST.json as provenance; it is not part of the product's name, which is
# GameBeyond's own release version from the tracked VERSION file.
DROP_VERSION=$(sed -n 's/.*"id": "crossover-sources-\([0-9.]*\)".*/\1/p' "$ROOT/checksums/manifest.json" | head -1)
[ -n "$DROP_VERSION" ] || die "could not read the source drop version from checksums/manifest.json"
ENGINE_VERSION=$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null)
[ -n "$ENGINE_VERSION" ] || die "could not read the engine version from VERSION"
NAME="gamebeyond-engine-$ENGINE_VERSION"
DEST="$ARTIFACTS/$NAME"

# ------------------------------------------------------------------- build ----
setup_env() {
  local bison_prefix
  bison_prefix=$(brew --prefix bison 2>/dev/null || true)
  [ -n "$bison_prefix" ] && [ -d "$bison_prefix/bin" ] && PATH="$bison_prefix/bin:$PATH"
  [ -d "$PE_BIN" ] || die "PE toolchain missing — run: make deps"
  PATH="$PE_BIN:$PATH"
  export PATH
  export MACOSX_DEPLOYMENT_TARGET=11.0
  export PKG_CONFIG_LIBDIR="$STAGE/lib/pkgconfig:$STAGE/share/pkgconfig"
  unset PKG_CONFIG_PATH
}

if [ "$DO_BUILD" -eq 1 ]; then
  # configure applied them; a re-extract of the drop since then would silently
  # put CodeWeavers' behaviour back into the binaries we are about to build.
  "$ROOT/scripts/lib/apply-wine-patches.sh" --check \
    || die "the tracked Wine patches are not applied — run: make configure-wine"

  say "GameBeyond Engine — wine build"
  say "  engine   $ENGINE_VERSION"
  say "  source   sources/crossover-$DROP_VERSION/wine (Wine $WINE_VERSION)"
  say "  build    ${BUILDDIR#$ROOT/}"
  say "  prefix   ${PREFIX#$ROOT/}"
  say "  jobs     $JOBS"

  setup_env

  if [ "$CLEAN" -eq 1 ]; then
    step "make clean"
    ( cd "$BUILDDIR" && make clean >/dev/null 2>&1 )
  fi

  step "compiling (this takes a while; log: .build/logs/wine-build.log)"
  rm -f -- "$LOGS/wine-build.log"
  started=$(date +%s)
  if ! ( cd "$BUILDDIR" && make -j"$JOBS" ) >"$LOGS/wine-build.log" 2>&1; then
    printf '  %sFAIL%s make exited non-zero — last 40 log lines:\n' "$RED" "$OFF" >&2
    tail -40 "$LOGS/wine-build.log" | sed 's/^/       /' >&2
    die "build failed — full log: .build/logs/wine-build.log"
  fi
  build_seconds=$(( $(date +%s) - started ))
  ok "compiled in $((build_seconds / 60))m $((build_seconds % 60))s"

  step "make install"
  case "$PREFIX" in
    "$BUILD"/*) rm -rf -- "$PREFIX" ;;
    *) die "refusing to remove a prefix outside $BUILD: ${PREFIX:-<empty>}" ;;
  esac
  if ! ( cd "$BUILDDIR" && make install ) >"$LOGS/wine-install.log" 2>&1; then
    tail -40 "$LOGS/wine-install.log" | sed 's/^/       /' >&2
    die "make install failed — full log: .build/logs/wine-install.log"
  fi
  ok "installed into ${PREFIX#$ROOT/}"

  # the build duration is a deliverable, so it is recorded rather than narrated
  printf '%s\n' "$build_seconds" > "$BUILD/wine-build-seconds"
fi

# ----------------------------------------------------------------- package ----
if [ "$DO_PACKAGE" -eq 1 ]; then
  [ -x "$PREFIX/bin/wine" ] || die "${PREFIX#$ROOT/}/bin/wine missing — run without --package-only"
  step "packaging artifacts/$NAME"
  # shellcheck source=lib/package-artifact.sh
  . "$ROOT/scripts/lib/package-artifact.sh"
  package_artifact "$PREFIX" "$STAGE" "$DEST" "$WINE_VERSION" "$DROP_VERSION" "$BUILDDIR" || exit 1
  ok "artifact  artifacts/$NAME  ($(du -sh "$DEST" | awk '{print $1}'))"

  step "verifying the artifact contract"
  NO_COLOR=${NO_COLOR:-} "$ROOT/scripts/verify-artifact.sh" "$DEST" || exit 1
fi

say ""
say "done."
