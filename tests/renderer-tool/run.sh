#!/bin/bash
# The renderer tool harness, against the engine's shell tool (old) and the
# Swift one in app/ (new), both over an engine artifact's renderer payloads.
#
#   tests/renderer-tool/run.sh ARTIFACT old|new [case...]
#   tests/renderer-tool/run.sh ARTIFACT sweep     same flows through both, transcripts diffed
#
# Works in a fresh temporary folder, removed afterwards; builds the Swift tool
# first. The harness attaches small disk images there and detaches them.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
[[ $# -ge 2 && -d "$1/share/gamebeyond/renderers" ]] || {
  printf 'usage: %s ARTIFACT old|new|sweep [case...]\n' "$0" >&2
  exit 2
}
ARTIFACT=$(cd "$1" && pwd -P)
MODE=$2
shift 2

# run-tests.sh builds it once before any case runs
[[ -n "${GAMEBEYOND_TEST_BUILT:-}" ]] ||
  swift build -c release --package-path "$REPO/app" --product gamebeyond >/dev/null ||
  { printf 'error: the Swift tool did not build\n' >&2; exit 1; }
BINARY="$REPO/app/.build/release/gamebeyond"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp "$HERE/harness.sh" "$HERE/sweep.sh" "$WORK/"
cp -R "$HERE/shim" "$WORK/shim"
for which in old new; do
  mkdir -p "$WORK/$which/bin" "$WORK/$which/share/gamebeyond"
  ln -s "$ARTIFACT/share/gamebeyond/renderers" "$WORK/$which/share/gamebeyond/renderers"
done
cp "$REPO/engine/scripts/artifact/engine-renderer.sh" "$WORK/old/bin/engine-renderer.sh"
# the Swift tool behind the shell tool's command line; the shims' fault
# variables become its GAMEBEYOND_TEST_* ones
cat > "$WORK/new/bin/engine-renderer.sh" <<SH
#!/bin/sh
engine=\$(cd "\$(dirname "\$0")/.." && pwd -P)
[ -z "\${GBE_SLOW_CP:-}" ] || export GAMEBEYOND_TEST_PAUSE_COPY="\$GBE_SLOW_CP"
[ -z "\${GBE_SLOW_MV:-}" ] || export GAMEBEYOND_TEST_PAUSE_RENAME="\$GBE_SLOW_MV"
[ -z "\${GBE_SHIM_STATE:-}" ] || export GAMEBEYOND_TEST_STATE="\$GBE_SHIM_STATE"
[ -z "\${GBE_FAKE_DF:-}" ] || export GAMEBEYOND_TEST_IGNORE_SPACE=1
[ -z "\${GBE_BROKEN_SHASUM:-}" ] || export GAMEBEYOND_TEST_HASH_FAILS=1
exec "$BINARY" renderer-tool "\$@" --engine "\$engine"
SH
chmod +x "$WORK/old/bin/engine-renderer.sh" "$WORK/new/bin/engine-renderer.sh"

case "$MODE" in
  old) "$WORK/harness.sh" old "$@" ;;
  new) LOCK_HOLDER=$BINARY "$WORK/harness.sh" new "$@" ;;
  sweep)
    "$WORK/sweep.sh" old "$WORK/sweep-old" > "$WORK/old.txt" 2>&1
    "$WORK/sweep.sh" new "$WORK/sweep-new" > "$WORK/new.txt" 2>&1
    sed -i '' "s|$WORK/sweep-[a-z]*|WORK|g" "$WORK/old.txt" "$WORK/new.txt"
    diff -u "$WORK/old.txt" "$WORK/new.txt"
    ;;
  *) printf 'error: unknown mode %s\n' "$MODE" >&2; exit 2 ;;
esac
