#!/bin/bash
# Sourced first by every file in tests/cases. run-tests.sh runs each case in a
# process group and a TMPDIR of its own; started directly, a case hands itself
# to run-tests.sh, which builds what it needs first.

set -uo pipefail
FIXTURE_REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ -z "${GAMEBEYOND_TEST_COUNTS:-}" ]]; then
  exec "$FIXTURE_REPO/tests/run-tests.sh" "$(basename "$0" .sh)"
fi
# A launcher's desktop is sized from the screen; pin one so results do not
# depend on the Mac the suite runs on. 1280x828 leaves 1280x800 after the
# window's title bar.
export GAMEBEYOND_SCREEN=1280x828
# A new environment fetches Wine Mono; offline here unless a case serves one.
export GAMEBEYOND_WINE_MONO_URL="file:///nonexistent/wine-mono.msi"
# Wine gets none of the caller's variables but these, which the engine's
# stand-ins read.
export GAMEBEYOND_WINE_ENV='GAMEBEYOND_TEST_*'
source "$FIXTURE_REPO/tests/fixture.sh"
source "$FIXTURE_REPO/tests/helpers.sh"
