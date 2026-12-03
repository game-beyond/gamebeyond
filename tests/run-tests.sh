#!/bin/bash
# The runtime's tests, driving bin/gamebeyond from outside.
#
#   tests/run-tests.sh [area...]    the named cases in tests/cases, or all
#
# Every test runs against a throwaway fixture in a temporary directory, selected
# with GAMEBEYOND_ROOT and GAMEBEYOND_DATA. Nothing here touches real data, and
# nothing here launches a real engine: the fixture's `wine` records its
# arguments instead of running anything.
#
# Each case makes its own fixtures, so cases run side by side:
# GAMEBEYOND_TEST_JOBS at once, half the cores by default, 1 for one after
# another. Each has its own TMPDIR, and with it every fixture, disk image and
# scratch file it makes, and leads a process group of its own. Its output is
# kept and printed whole, in the order they start.

set -uo pipefail
FIXTURE_REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CASES="$FIXTURE_REPO/tests/cases"

# Longest first, so none of them starts last; a case not named here runs after.
ORDER=(engine-update-crashes engine-update moving engine-fetch remove-all
  renderer-harness moving-disk processes sharing installers busy graphics
  environments launch renderers icons settings d3dmetal tools engine-update-disk
  engine-staging static swift)
# Run last, one at a time, with no other case beside them.
SERIAL=()

listed() {
  local name="$1" item
  shift
  for item in "$@"; do [[ "$item" == "$name" ]] && return 0; done
  return 1
}

NAMED=()
if [[ $# -gt 0 ]]; then
  for area in "$@"; do
    area=${area%.sh}
    area=${area##*/}
    [[ -f "$CASES/$area.sh" ]] || {
      printf 'error: no case %s; the cases are: %s\n' "$area" \
        "$(cd "$CASES" && ls *.sh | sed 's/\.sh$//' | tr '\n' ' ')" >&2
      exit 2
    }
    listed "$area" ${NAMED[@]+"${NAMED[@]}"} || NAMED+=("$area")
  done
else
  NAMED=("${ORDER[@]}")
  for file in "$CASES"/*.sh; do
    area=$(basename "$file" .sh)
    listed "$area" "${NAMED[@]}" || NAMED+=("$area")
  done
fi
AREAS=()
for area in "${NAMED[@]}"; do listed "$area" ${SERIAL[@]+"${SERIAL[@]}"} || AREAS+=("$area"); done
for area in "${NAMED[@]}"; do listed "$area" ${SERIAL[@]+"${SERIAL[@]}"} && AREAS+=("$area"); done

# the runtime reaches its Swift half through libexec/gamebeyond: no tests without it
printf 'swift runtime build\n'
products=(gamebeyond)
listed swift "${AREAS[@]}" && products+=(GameBeyondCoreTests GameBeyondKitTests)
for product in "${products[@]}"; do
  swift build -c release --package-path "$FIXTURE_REPO/app" --product "$product" >/dev/null || {
    printf 'ABORT: the %s Swift product did not build\n' "$product" >&2
    exit 1
  }
done
export GAMEBEYOND_TEST_BUILT=1

JOBS=${GAMEBEYOND_TEST_JOBS:-$(( $(sysctl -n hw.ncpu) / 2 ))}
[[ "$JOBS" =~ ^[0-9]+$ && "$JOBS" -ge 1 ]] || JOBS=1
LABELS=${GAMEBEYOND_TEST_LABELS:-}
unset GAMEBEYOND_TEST_LABELS
SCRATCH=$(cd "$(mktemp -d -t gamebeyond-tests)" && pwd -P)

PIDS=()      # per area, while it runs
STARTED=()   # per area, $SECONDS when it started
RUNNING=0

gone_within() {
  local polls="$2"
  while kill -0 "$1" 2>/dev/null; do
    polls=$((polls - 1))
    [[ $polls -gt 0 ]] || return 1
    sleep 0.1
  done
}

# Whatever a case could not clean up, interrupted or killed: its processes,
# then disk images still attached in its folder, then the folder.
finish() {
  local index pid mounted
  for index in ${PIDS[@]+"${!PIDS[@]}"}; do
    pid=${PIDS[index]}
    [[ -n "$pid" ]] && kill -TERM -- "-$pid" 2>/dev/null
  done
  for index in ${PIDS[@]+"${!PIDS[@]}"}; do
    pid=${PIDS[index]}
    [[ -n "$pid" ]] || continue
    gone_within "$pid" 100 || kill -KILL -- "-$pid" 2>/dev/null
  done
  mount | awk -v scratch="$SCRATCH/" '{
    point = $0; sub(/^.* on /, "", point); sub(/ \([^(]*\)$/, "", point)
    if (index(point, scratch) == 1) print point }' |
    while IFS= read -r mounted; do hdiutil detach "$mounted" -force -quiet 2>/dev/null; done
  rm -rf "$SCRATCH"
}
trap finish EXIT
trap 'exit 130' INT TERM

# Each case in a process group of its own, so what it leaves running can be
# stopped with it; job control only for that, so ^C still reaches this script.
# Sourced, so FINISHED says it ran to its end rather than exiting partway.
start() {
  local index="$1" folder="$SCRATCH/${AREAS[$1]}"
  mkdir -p "$folder/tmp"
  set -m
  TMPDIR="$folder/tmp" GAMEBEYOND_TEST_COUNTS="$folder/counts" \
    GAMEBEYOND_TEST_LABELS="${LABELS:+$folder/labels}" \
    /bin/bash -c 'source "$0"; FINISHED=1' "$CASES/${AREAS[index]}.sh" \
    </dev/null >"$folder/out" 2>&1 &
  PIDS[index]=$!
  set +m
  STARTED[index]=$SECONDS
  RUNNING=$((RUNNING + 1))
}

# Reaps the cases that have ended, keeping each one's exit status and time.
reap() {
  local index pid folder
  for index in "${!PIDS[@]}"; do
    pid=${PIDS[index]}
    [[ -n "$pid" ]] || continue
    kill -0 "$pid" 2>/dev/null && continue
    folder="$SCRATCH/${AREAS[index]}"
    wait "$pid"
    printf '%d\n' "$?" > "$folder/status"
    printf '%d\n' $((SECONDS - STARTED[index])) > "$folder/seconds"
    PIDS[index]=""
    RUNNING=$((RUNNING - 1))
  done
}

passed=0
failed=0
REPORTED=0
# Prints each case that has ended once every case before it has.
report() {
  local area folder case_passed case_failed finished
  while [[ $REPORTED -lt ${#AREAS[@]} && -e "$SCRATCH/${AREAS[REPORTED]}/status" ]]; do
    area=${AREAS[REPORTED]}
    folder="$SCRATCH/$area"
    printf '== %s (%s s)\n' "$area" "$(cat "$folder/seconds")"
    cat "$folder/out"
    read -r case_passed case_failed finished 2>/dev/null < "$folder/counts" ||
      { case_passed=0; case_failed=0; finished=0; }
    passed=$((passed + case_passed))
    failed=$((failed + case_failed))
    if [[ "$finished" != 1 ]]; then
      printf '  FAIL %s did not finish (exit %s)\n' "$area" "$(cat "$folder/status")"
      failed=$((failed + 1))
    fi
    [[ -z "$LABELS" || ! -f "$folder/labels" ]] || cat "$folder/labels" >> "$LABELS"
    REPORTED=$((REPORTED + 1))
  done
}

for index in "${!AREAS[@]}"; do
  if listed "${AREAS[index]}" ${SERIAL[@]+"${SERIAL[@]}"}; then
    while [[ $RUNNING -gt 0 ]]; do sleep 0.2; reap; report; done
  else
    while [[ $RUNNING -ge $JOBS ]]; do sleep 0.2; reap; report; done
  fi
  start "$index"
done
while [[ $RUNNING -gt 0 ]]; do sleep 0.2; reap; report; done
report

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[[ "$failed" -eq 0 ]]
