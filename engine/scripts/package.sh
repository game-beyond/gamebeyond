#!/usr/bin/env bash
# M6 packaging: produce a versioned distributable of
# the built artifact plus the LGPL corresponding-source bundle it requires.
#
# Read-only against artifacts/ and .cache/ apart from writing under the
# git-ignored .build/dist/. Never rebuilds Wine or any dependency — the
# artifact must already exist (make build-wine). Not staged under artifacts/
# itself: every other script in this repo assumes exactly one engine tree
# lives directly under artifacts/*/, and a sibling dist/ would break that.
#
#   scripts/package.sh [artifact-dir]        build both tarballs
#   scripts/package.sh --verify-only [...]   check bundle completeness, write nothing
#   scripts/package.sh --list [...]          show what would be packaged
#
# With no directory it packages the tree VERSION names, else the single tree under artifacts/.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
. "$ROOT/scripts/lib/contamination-scan.sh"
. "$ROOT/scripts/lib/pick-artifact.sh"

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
fail=0
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1"; fail=$((fail+1)); }
skip() { printf '  %s--%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 2; }

MODE=build
ART=""
while [ $# -gt 0 ]; do
  case "$1" in
    --verify-only) MODE=verify ;;
    --list) MODE=list ;;
    -h|--help)
      echo "usage: scripts/package.sh [artifact-dir] [--verify-only|--list]"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) ART=$1 ;;
  esac
  shift
done

if [ -z "$ART" ]; then
  ART=$(gbe_pick_artifact "$ROOT")
  case $? in
    1) die "no artifact under artifacts/ — run: make build-wine" ;;
    2) die "$ART artifacts under artifacts/, none named for VERSION; name the one to package" ;;
  esac
fi
ART=$(cd "$ART" 2>/dev/null && pwd -P) || die "no such artifact directory"
[ -f "$ART/MANIFEST.json" ] || die "$ART has no MANIFEST.json — not a packaged artifact"

NAME=$(basename "$ART")
DIST="$ROOT/.build/dist"
BUNDLE_NAME="$NAME-corresponding-source"

echo "GameBeyond Engine — packaging"
echo "  artifact  ${ART#$ROOT/}"

echo
echo "pre-flight: no proprietary or ship-list content in the artifact"
hits=$(gbe_scan_dir "$ART" "$GBE_CONTAM_GLOBS")
if [ -z "$hits" ]; then ok "no CrossOver product, cx* helper, bottle data, D3DMetal or libd3dshared"
else bad "refusing to package — proprietary artefact present:"; printf '       %s\n' $hits; fi
hits=$(gbe_scan_dir "$ART" "$GBE_SHIPLIST_GLOBS")
if [ -z "$hits" ]; then ok "no cabextract, Ghostscript, po4a or busybox"
else bad "refusing to package — ship-list component present:"; printf '       %s\n' $hits; fi
if [ "$fail" -gt 0 ]; then
  printf '  %d contamination failure(s) — not packaging\n' "$fail"
  exit 1
fi

echo
echo "pre-flight: ad-hoc code signatures"
sig_fail=0
while IFS= read -r f; do
  codesign -v "$f" >/dev/null 2>&1 || { sig_fail=$((sig_fail+1)); printf '       %s\n' "${f#$ART/}"; }
done < <(find "$ART" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0 \
          | xargs -0 file 2>/dev/null | sed -n 's/^\(.*\):[[:space:]][[:space:]]*Mach-O .*$/\1/p')
if [ "$sig_fail" -eq 0 ]; then
  ok "every Mach-O carries a valid ad-hoc signature (codesign --verify)"
else
  bad "$sig_fail file(s) fail codesign --verify — see scripts/verify-artifact.sh"
  exit 1
fi
skip "notarisation needs a Developer ID and is user-owned — not attempted here"

work=$(mktemp -d "${TMPDIR:-/tmp}/gbe-package.XXXXXX") || die "mktemp failed"
trap 'rm -rf -- "$work"' EXIT
BUNDLE="$work/$BUNDLE_NAME"
mkdir -p "$BUNDLE"

echo
echo "corresponding-source bundle"
if python3 "$ROOT/scripts/lib/build-sources-bundle.py" "$ART" "$ROOT" "$BUNDLE" >"$work/bundle.log" 2>&1; then
  sed 's/^/  /' "$work/bundle.log"
else
  bad "build-sources-bundle.py failed:"
  sed 's/^/       /' "$work/bundle.log"
  exit 1
fi

# our-source/: a git archive of the exact tracked tree this artifact was built
# from — patches/, scripts/, config/, checksums/, docs/. Not the working tree
# verbatim, so an uncommitted local edit cannot silently enter a release.
# Only the engine folder, also when it sits inside a larger repository: run
# from the top level, since git archive in a subfolder narrows paths once more.
if REV=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null); then
  TOP=$(git -C "$ROOT" rev-parse --show-toplevel)
  PREFIX=$(git -C "$ROOT" rev-parse --show-prefix)
  git -C "$TOP" archive --format=tar --prefix=our-source/ "$REV:$PREFIX" | tar -x -C "$BUNDLE"
  ok "our-source/ — git archive of $REV:$PREFIX"
  if ! git -C "$ROOT" diff --quiet HEAD -- . 2>/dev/null || ! git -C "$ROOT" diff --cached --quiet HEAD -- . 2>/dev/null; then
    skip "working tree has uncommitted changes not in this bundle — commit before releasing"
  fi
else
  bad "not a git repository — cannot record which revision built this artifact"
  exit 1
fi

if [ "$MODE" = verify ]; then
  echo
  echo "verify-only: bundle would satisfy the corresponding-source requirement"
  n=$(find "$BUNDLE/upstream" -type f | wc -l | tr -d ' ')
  printf '  %d upstream tarball(s), every hash checked above; nothing written to %s\n' "$n" "${DIST#$ROOT/}"
  exit 0
fi
if [ "$MODE" = list ]; then
  echo
  echo "would package:"
  echo "  ${NAME}.tar.xz              (artifact)"
  echo "  ${BUNDLE_NAME}.tar.xz       (corresponding source)"
  exit 0
fi

mkdir -p "$DIST"

# no build-host owner names, no com.apple.provenance/quarantine xattrs or ._
# AppleDouble files: the archive must unpack the same for every user
tar_c() { COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --no-acls --no-fflags \
            --uid 0 --gid 0 --uname root --gname wheel -cf - "$@"; }

echo
echo "distributable"
ART_TAR="$DIST/$NAME.tar.xz"
( cd "$(dirname "$ART")" && tar_c "$NAME" ) | xz -T0 -6 > "$ART_TAR.tmp" && mv "$ART_TAR.tmp" "$ART_TAR"
shasum -a 256 "$ART_TAR" | sed "s|$DIST/||" > "$ART_TAR.sha256"
ok "$(basename "$ART_TAR") — $(du -h "$ART_TAR" | cut -f1)"

BUNDLE_TAR="$DIST/$BUNDLE_NAME.tar.xz"
( cd "$work" && tar_c "$BUNDLE_NAME" ) | xz -T0 -6 > "$BUNDLE_TAR.tmp" && mv "$BUNDLE_TAR.tmp" "$BUNDLE_TAR"
shasum -a 256 "$BUNDLE_TAR" | sed "s|$DIST/||" > "$BUNDLE_TAR.sha256"
ok "$(basename "$BUNDLE_TAR") — $(du -h "$BUNDLE_TAR" | cut -f1)"

cp -p "$BUNDLE/SOURCES.md" "$DIST/SOURCES.md"
cp -p "$BUNDLE/THIRD-PARTY-LICENSES" "$DIST/THIRD-PARTY-LICENSES"
ok "SOURCES.md and THIRD-PARTY-LICENSES also copied to ${DIST#$ROOT/}/ for direct review"

echo
echo "summary"
if [ "$fail" -gt 0 ]; then
  printf '  %d failure(s)\n' "$fail"
  exit 1
fi
echo "  ${DIST#$ROOT/}/"
echo "  offer both tarballs, both .sha256 files, and the same terms/channel for both,"
echo "  per the LGPL corresponding-source requirement (docs/source-audit.md §6)."
exit 0
