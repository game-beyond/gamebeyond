#!/bin/bash
# The Swift test executables.

source "${BASH_SOURCE[0]%/*}/../case.sh"

for suite in GameBeyondCoreTests GameBeyondKitTests; do
  printf '%s (swift)\n' "$suite"
  if SWIFT_OUTPUT=$(cd "$FIXTURE_REPO/app" && swift run --skip-build -c release "$suite" 2>&1); then
    swift_line=$(grep -E '^[0-9]+ passed' <<<"$SWIFT_OUTPUT")
    passed=$((passed + ${swift_line%% *}))
    printf '  %s\n' "$swift_line"
  else
    grep -E '^  FAIL|^[0-9]+ passed' <<<"$SWIFT_OUTPUT"
    failed=$((failed + 1))
  fi
done
