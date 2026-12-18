#!/usr/bin/env bash
# Applies this project's tracked Wine patches to the extracted source drop.
#
#   scripts/lib/apply-wine-patches.sh          apply (idempotent)
#   scripts/lib/apply-wine-patches.sh --check  report state only, change nothing
#
# sources/ is git-ignored: the extracted drop is an input, not a source of
# truth. Every deviation from the audited drop lives in patches/ and is applied
# here, so a fresh extract plus this script reproduces the tree the engine is
# built from. scripts/configure-wine.sh runs it before Wine's configure, and
# scripts/build-wine.sh re-checks it before compiling.
#
# Each patch must be idempotent under re-runs: an already-applied patch is
# detected by a successful reverse dry-run and skipped.

set -uo pipefail

cd "$(dirname "$0")/../.." || exit 1
ROOT=$(pwd -P)
WINE_SRC="$ROOT/sources/crossover-26.3.0/wine"

# every patch under patches/ that applies to the Wine tree, in order
WINE_PATCHES="wine-11.0-drop-hardcoded-username.patch wine-11.0-gamebeyond-html-identity.patch
  wine-11.0-dllpath-first.patch wine-11.0-mountmgr-trim-property.patch
  wine-11.0-boolean-syscall-byte.patch wine-11.0-coreaudio-follow-default.patch
  wine-11.0-coreaudio-lost-device.patch wine-11.0-libvulkan-metal-backend.patch
  wine-11.0-append-switches.patch wine-11.0-no-exec-from-main-program.patch
  wine-11.0-delete-the-link-not-its-target.patch wine-11.0-wow64-no-2gb-block.patch
  wine-11.0-inseng-implementation.patch"

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
skip() { printf '  %s--%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 1; }

CHECK=0
case "${1:-}" in
  --check) CHECK=1 ;;
  -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  "") ;;
  *) die "unknown option $1" ;;
esac

[ -d "$WINE_SRC/dlls" ] || die "$WINE_SRC is not extracted — run: make verify-source"

# --forward is what makes these two questions distinguishable. Without it,
# Apple's patch(1) answers an unattended "Reversed (or previously applied)?"
# prompt with yes and exits 0, so a plain dry-run succeeds in both directions
# whatever the tree's state. With it, a hunk that is already applied is refused
# instead, and exactly one of the two probes succeeds.
fits()    { patch -d "$WINE_SRC" -p1 --forward --dry-run --silent <"$1" >/dev/null 2>&1; }
applied() { patch -d "$WINE_SRC" -p1 -R --forward --dry-run --silent <"$1" >/dev/null 2>&1; }

pending=0
for p in $WINE_PATCHES; do
  file="$ROOT/patches/$p"
  [ -f "$file" ] || die "missing patches/$p"
  if ! fits "$file"; then
    applied "$file" || die "patches/$p neither applies to $WINE_SRC nor is already applied — the drop may not be 26.3.0"
    ok "patches/$p already applied"
    continue
  fi
  if [ "$CHECK" -eq 1 ]; then
    skip "patches/$p not applied"
    pending=$((pending + 1))
    continue
  fi
  patch -d "$WINE_SRC" -p1 --forward --silent <"$file" >/dev/null 2>&1 \
    || die "patches/$p failed to apply"
  ok "patches/$p applied"
done

if [ "$CHECK" -eq 1 ] && [ "$pending" -gt 0 ]; then
  printf '  %d Wine patch(es) not applied — run: make configure-wine\n' "$pending" >&2
  exit 1
fi
