#!/bin/bash
# What every test section uses: counters, checks, the runtime run against a
# fixture, and cleanup of what a section made. Sourced by run-tests.sh and
# by a section run on its own.

passed=0
failed=0

fail() {
  printf '  FAIL %s\n' "$1"
  failed=$((failed + 1))
}

ok() {
  passed=$((passed + 1))
}

# each check label, one per line, to GAMEBEYOND_TEST_LABELS when it is set
record_label() {
  [[ -z "${GAMEBEYOND_TEST_LABELS:-}" ]] || printf "%s\n" "$1" >> "$GAMEBEYOND_TEST_LABELS"
}

check() {
  local label="$1" expected="$2" actual="$3"
  record_label "$label"
  if [[ "$expected" == "$actual" ]]; then
    ok
  else
    fail "$label: expected [$expected], got [$actual]"
  fi
}

check_true() {
  record_label "$1"
  if [[ -n "$2" && "$2" != 0 ]]; then ok; else fail "$1"; fi
}

# Runs gamebeyond against the fixture and prints its output.
#
# GAMEBEYOND_DATA matters as much as GAMEBEYOND_ROOT: without it the runtime
# resolves to the real data directory and these tests reconfigure the user's
# live environments. assert_isolated below refuses to let that happen again.
run() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
    "$FIXTURE_REPO/bin/gamebeyond" "$@" 2>&1
}

run_env() {
  local environment="$1"
  shift
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV="$environment" \
    "$FIXTURE_REPO/bin/gamebeyond" "$@" 2>&1
}

# Refuses to continue unless the runtime is pointed at the fixture.
assert_isolated() {
  local resolved
  resolved=$(run status 2>/dev/null | awk '/^wrapper/ {$1=""; sub(/^ +/, ""); print}')
  case "$resolved" in
    "$ROOT"/*) return 0 ;;
    *)
      printf 'ABORT: tests would operate on %s, not the fixture at %s\n' \
        "${resolved:-<unknown>}" "$ROOT" >&2
      exit 1
      ;;
  esac
}

plist_value() {
  plutil -extract "$1" raw "$ROOT/Environments/steam.app/Contents/Info.plist" 2>/dev/null
}

status_field() {
  run "${2:-status}" --json | jq -r --arg field "$1" '.[$field]'
}

new_fixture() {
  ROOT=$(mktemp -d)
  TMPDIRS+=("$ROOT")
  make_fixture "$ROOT"
  assert_isolated
}

TMPDIRS=()
VOLUMES=()
# Disk images first: a folder holding a mounted one cannot be deleted.
cleanup() {
  local item
  for item in ${VOLUMES[@]+"${VOLUMES[@]}"}; do hdiutil detach "$item" -force -quiet 2>/dev/null; done
  for item in ${TMPDIRS[@]+"${TMPDIRS[@]}"}; do rm -rf "$item"; done
}
trap cleanup EXIT
