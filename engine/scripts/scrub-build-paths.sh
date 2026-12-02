#!/usr/bin/env bash
# Removes the build machine's path from a packaged artifact without a rebuild.
#
#   scripts/scrub-build-paths.sh <artifact-dir> [--build-root <path>]
#
# The path is overwritten in place, at the same length, by /build padded with
# slashes. Changed Mach-O files are re-signed ad hoc and renderer checksums
# refreshed; any build-machine path that survives is a failure. MANIFEST.json
# must be written afterwards, or its byte total checked.
set -uo pipefail

SCRIPTS=$(cd "$(dirname "$0")" && pwd -P)
die() { printf '  FAIL %s\n' "$1" >&2; exit 1; }
ok()  { printf '  ok   %s\n' "$1"; }

BUILD_ROOT=$(cd "$SCRIPTS/.." && pwd -P)
ARTIFACT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --build-root) shift; BUILD_ROOT=${1:-} ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) ARTIFACT=$1 ;;
  esac
  shift
done
[ -n "$ARTIFACT" ] && [ -d "$ARTIFACT" ] || die "no such artifact directory: ${ARTIFACT:-<none>}"
ARTIFACT=$(cd "$ARTIFACT" && pwd -P)
case "$BUILD_ROOT" in /?*/?*) ;; *) die "not a build root: '$BUILD_ROOT'" ;; esac

work=$(mktemp -d "${TMPDIR:-/tmp}/gbe-scrub.XXXXXX") || die "mktemp failed"
trap 'rm -rf -- "$work"' EXIT

python3 "$SCRIPTS/lib/build-paths.py" scrub "$ARTIFACT" "$BUILD_ROOT" >"$work/changed" \
  || die "the build path could not be replaced safely"
ok "$(wc -l <"$work/changed" | tr -d ' ') files rewritten in place"

sed -n 's/^macho //p' "$work/changed" >"$work/macho"
while IFS= read -r file; do
  codesign --force --sign - --timestamp=none "$file" >/dev/null 2>&1 \
    && codesign -v "$file" >/dev/null 2>&1 \
    || die "could not re-sign ${file#"$ARTIFACT"/}"
done <"$work/macho"
ok "$(wc -l <"$work/macho" | tr -d ' ') Mach-O files re-signed"

for sums in "$ARTIFACT"/share/gamebeyond/renderers/*/SHA256SUMS; do
  [ -f "$sums" ] && grep -qF "${sums%SHA256SUMS}" "$work/changed" || continue
  ( cd "$(dirname "$sums")" && sed 's/^[0-9a-f]* [ *]//' SHA256SUMS | tr '\n' '\0' \
      | xargs -0 shasum -a 256 >"$work/sums" && cat "$work/sums" >SHA256SUMS ) \
    || die "could not refresh ${sums#"$ARTIFACT"/}"
done

python3 "$SCRIPTS/lib/build-paths.py" scan "$ARTIFACT" "$BUILD_ROOT" >"$work/hits" || {
  head -20 "$work/hits" | sed 's/^/       /' >&2
  die "$(wc -l <"$work/hits" | tr -d ' ') files still name a build-machine path"
}
ok "no build-machine path remains"
