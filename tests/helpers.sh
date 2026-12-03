#!/bin/bash
# What every case uses: counters, checks, the runtime run against a fixture,
# and cleanup of what a case made. Sourced by case.sh.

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

# Polls every twentieth of a second until COMMAND succeeds, at most SECONDS:
# counted in polls, not by the clock, so a Mac that sleeps meanwhile waits no less.
#
# wait_until SECONDS COMMAND...
wait_until() {
  local whole=${1%%.*} hundredths=0
  [[ "$1" != *.* ]] || hundredths=${1#*.}00
  local polls=$((${whole:-0} * 20 + 10#${hundredths:0:2} / 5 + 1))
  shift
  until "$@"; do
    polls=$((polls - 1))
    [[ $polls -gt 0 ]] || return 1
    sleep 0.05
  done
}

# Whether PID has become PROGRAM, past the fork that started it: what lsof,
# and so the runtime, sees it map.
#
# runs_program PID PROGRAM
runs_program() {
  lsof -w -a -p "$1" -d txt -Fn 2>/dev/null | grep -q "/${2##*/}\$"
}

# A real volume: a disk image of FORMAT, attached at $ROOT/NAME until cleanup.
#
# attach_volume FORMAT NAME SIZE
attach_volume() {
  local format="$1" image="$ROOT/$2.dmg" mountpoint="$ROOT/$2"
  hdiutil create -size "$3" -fs "$format" -volname "$2" -quiet "$image" 2>/dev/null &&
    mkdir -p "$mountpoint" &&
    hdiutil attach "$image" -nobrowse -mountpoint "$mountpoint" -quiet 2>/dev/null || return 1
  VOLUMES+=("$mountpoint")
}

# What launch exports, from the runtime's own function rather than a process.
launch_env() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=steam bash -c \
    'source "$1"; prepare_gamebeyond_environment; env' _ "$FIXTURE_REPO/bin/gamebeyond"
}

TMPDIRS=()
VOLUMES=()
# What the case left running first: run-tests.sh starts each case leading a
# process group of its own. Then disk images: a folder holding a mounted one
# cannot be deleted. Last the counts, and whether the case ran to its end,
# for run-tests.sh to add up.
cleanup() {
  local item
  if [[ "$(ps -o pgid= -p $$ | tr -d ' ')" == "$$" ]]; then
    trap '' TERM
    kill -TERM -- -$$ 2>/dev/null
  fi
  for item in ${VOLUMES[@]+"${VOLUMES[@]}"}; do hdiutil detach "$item" -force -quiet 2>/dev/null; done
  for item in ${TMPDIRS[@]+"${TMPDIRS[@]}"}; do rm -rf "$item"; done
  [[ -z "${GAMEBEYOND_TEST_COUNTS:-}" ]] ||
    printf '%d %d %d\n' "$passed" "$failed" "${FINISHED:-0}" > "$GAMEBEYOND_TEST_COUNTS"
}
trap cleanup EXIT
