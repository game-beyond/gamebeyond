#!/bin/bash
# The renderer tool harness against a real engine artifact's payloads.

source "${BASH_SOURCE[0]%/*}/../case.sh"

# The renderer tool against real payloads: every harness case but the 81-pair
# matrix, which takes another twenty minutes (GAMEBEYOND_TEST_MATRIX=1 adds it).
printf 'renderer tool harness\n'
ARTIFACT=${GAMEBEYOND_TEST_ARTIFACT:-$(ls -d "$FIXTURE_REPO"/engine/artifacts/gamebeyond-engine-* 2>/dev/null | tail -n 1)}
if [[ -n "$ARTIFACT" && -d "$ARTIFACT/share/gamebeyond/renderers" ]]; then
  HARNESS_CASES=(f1_newline f1_crafted f2_copy f3_readonly f3_disk f3_signal f4_overlap a3_refuse a4_unknown
    a1_lock a5_leftovers slash lock_edges receipt_shapes schema f5_hash)
  [[ -z "${GAMEBEYOND_TEST_MATRIX:-}" ]] || HARNESS_CASES+=(matrix)
  HARNESS_OUTPUT=$("$FIXTURE_REPO/tests/renderer-tool/run.sh" "$ARTIFACT" new "${HARNESS_CASES[@]}" 2>&1)
  harness_line=$(grep -E '^new: [0-9]+ pass, [0-9]+ fail$' <<<"$HARNESS_OUTPUT")
  if [[ -n "$harness_line" ]]; then
    harness_passed=${harness_line#new: }
    harness_failed=${harness_line#*pass, }
    passed=$((passed + ${harness_passed%% *}))
    failed=$((failed + ${harness_failed%% *}))
    grep '^  FAIL' <<<"$HARNESS_OUTPUT"
    printf '  %s\n' "$harness_line"
  else
    fail "the renderer tool harness did not finish: $(tail -n 1 <<<"$HARNESS_OUTPUT")"
  fi
else
  printf '  skipped: no engine artifact in engine/artifacts (or set GAMEBEYOND_TEST_ARTIFACT)\n'
fi
