# engine-update, engine-rollback (Go Back), engine-keep and engine-recover:
# one environment's engine replaced by the engine this version is pinned to,
# with the previous one kept to go back to. The steps and their record live
# in `gamebeyond engine-update` (app/Sources/GameBeyondKit/EngineUpdate);
# this file holds the environment, stops its Wine and runs Wine's own prefix
# update between them. Any failure, and any crash at the next command, puts
# the environment back as it was.

engine_update_tool() {
  # a crash the tests ask for takes this runtime down with the tool
  [[ -z "${GAMEBEYOND_TEST_CRASH_AT:-}" ]] || export GAMEBEYOND_TEST_CRASH_PID=$$
  "$GAMEBEYOND_SWIFT" engine-update "$1" --environment "$WRAPPER" "${@:2}"
}

# Whether there is anything of an update to look at; most environments have
# none, so status asks the tool only then. A lock left by a crash counts, so
# the next command removes it.
engine_update_pending() {
  local support="$WRAPPER/Contents/SharedSupport" name
  for name in .engine-update .engine-update.removing .engine-update.lock; do
    [[ -e "$support/$name" || -L "$support/$name" ]] && return 0
  done
  return 1
}

# {"phase", "previousEngine", "problem"}, always one JSON object.
engine_update_status() {
  local answer none='{"phase":"none","previousEngine":"","problem":""}'
  if engine_update_pending && ! environment_offline; then
    answer=$(engine_update_tool status 2>/dev/null | /usr/bin/jq -c 'select(type == "object")' 2>/dev/null) || answer=""
    [[ -n "$answer" ]] ||
      answer='{"phase":"unreadable","previousEngine":"","problem":"the engine update tool did not answer"}'
  fi
  printf '%s\n' "${answer:-$none}"
}

engine_update_phase() {
  engine_update_status | /usr/bin/jq -r .phase
}

# The tests kill the runtime at a named step, as a power loss would.
engine_update_crash_point() {
  [[ -n "${GAMEBEYOND_DATA:-}" && "${GAMEBEYOND_TEST_CRASH_AT:-}" == "$1" ]] || return 0
  kill -9 $$
}

environment_label() {
  plutil -extract 'GameBeyond Name' raw "$PLIST" 2>/dev/null || client_name "$ENV_ID" 2>/dev/null || printf '%s\n' "$ENV_ID"
}

# Wine's own update of the prefix to the engine now in place: without the
# game's graphics settings or D3DMetal, as when the prefix was created.
run_engine_wineboot() (
  require_gamebeyond_engine
  . "$GAMEBEYOND_ENGINE/bin/engine-env.sh"
  export WINEPREFIX="$(environment_prefix)" WINEDEBUG=-all
  export WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe=d'
  unset WINEARCH
  mkdir -p "$WRAPPER/Contents/SharedSupport/Logs"
  exec_in_wine_environment "$GAMEBEYOND_ENGINE/bin/wine" wineboot --update >>"$WRAPPER/Contents/SharedSupport/Logs/EngineUpdate.log" 2>&1
)

# Only the update's own Wine can be running here: every start finishes an
# interrupted update first, and none starts while this holds the environment.
stop_engine_update_processes() {
  if server_running && [[ -x "$GAMEBEYOND_ENGINE/bin/wineserver" ]]; then
    (
      . "$GAMEBEYOND_ENGINE/bin/engine-env.sh"
      export WINEPREFIX="$(environment_prefix)"
      exec_in_wine_environment "$GAMEBEYOND_ENGINE/bin/wineserver" -k
    ) >/dev/null 2>&1 || true
    wait_until_stopped || true
  fi
  reap_environment_processes
  ! environment_running
}

# An update cut short, finished or undone; the caller holds the lock. A
# record that cannot be trusted stops everything: nothing acts on it.
finish_interrupted_engine_update() {
  local status phase found
  engine_update_pending || return 0
  status=$(engine_update_status)
  phase=$(/usr/bin/jq -r .phase <<<"$status")
  case "$phase" in
    # a finished update is the way back, nothing to finish; only a delete
    # cut short may be left beside it
    none|ready)
      [[ -e "$WRAPPER/Contents/SharedSupport/.engine-update.removing" ||
         ( "$phase" == none && -e "$WRAPPER/Contents/SharedSupport/.engine-update.lock" ) ]] || return 0 ;;
    preparing) ;;
    switching|rolling-back)
      stop_engine_update_processes || die "$ENV_ID could not be stopped to finish its last engine update" ;;
    *) die "$(/usr/bin/jq -r .problem <<<"$status")" ;;
  esac
  found=$(engine_update_tool recover) || {
    local code=$?
    # the tool has said why a record cannot be trusted, and what to send
    (( code != 3 )) || exit 3
    die "$ENV_ID's last engine update could not be finished; nothing more was changed. Try again."
  }
  case "$found" in
    preparing) printf 'The last engine update was cut short before it changed anything.\n' ;;
    switching|rolling-back) printf 'The last engine update was cut short; %s was put back the way it was.\n' "$(environment_label)" ;;
  esac
}

# Before any command that starts Wine in this environment or changes it.
recover_engine_update() {
  engine_update_pending || return 0
  ! environment_offline || return 0
  lock_environment "$ENV_ID"
  finish_interrupted_engine_update
}

# Any failure from the first change on: the environment goes back as it was.
fail_engine_update() {
  local label="$1" status=0
  stop_engine_update_processes || status=2
  (( status != 0 )) || engine_update_tool recover >/dev/null || status=$?
  case "$status" in
    0) die "The update didn't finish, so $label was put back the way it was. Nothing was lost." ;;
    3) exit 3 ;;
    *) die "The update didn't finish and putting $label back was cut short; nothing was deleted, and the next time you play or change $label it is put back." ;;
  esac
}

update_environment_engine() {
  local pinned="$GAMEBEYOND_ENGINES/$ENGINE_RELEASE_NAME" label status=0
  lock_environment "$ENV_ID"
  require_environment
  finish_interrupted_engine_update
  require_wrapper
  require_stopped
  label=$(environment_label)
  # held while it is copied, so no fetch or stage replaces it meanwhile
  lock_engines --wait
  validate_gamebeyond_engine "$pinned" ||
    die "the Windows engine this GameBeyond uses ($ENGINE_RELEASE_NAME) is not downloaded yet; download it on Home first"
  printf 'Updating the Windows engine...\n'
  engine_update_tool begin --engine "$pinned" --name "$label" || status=$?
  unlock_engines
  case "$status" in
    0) ;;
    1) exit 1 ;;
    *) fail_engine_update "$label" ;;
  esac
  # a game started just before this took the lock passed its busy check
  if environment_running; then
    engine_update_tool recover >/dev/null || true
    die "$label started while its engine was being updated, so nothing was changed; quit it and update again"
  fi
  engine_update_tool switch || fail_engine_update "$label"
  run_engine_wineboot || fail_engine_update "$label"
  engine_update_crash_point wineboot
  stop_engine_update_processes || fail_engine_update "$label"
  engine_update_tool finish --name "$label" || fail_engine_update "$label"
  # shares what the update rewrote; it is no part of the update, so it cannot fail it
  ( compact_environment "$WRAPPER" ) >/dev/null 2>&1 || true
  engine_update_crash_point compacted
  printf 'Updated. If %s runs worse, you can go back.\n' "$label"
}

# What Go Back puts back from the copies taken when the update was prepared,
# and so what it undoes; said before it acts.
go_back_consequences() {
  local made
  made=$(engine_update_status | /usr/bin/jq -r '.updatedAt // 0')
  [[ "$made" =~ ^[1-9][0-9]*$ ]] && made="on $(date -r "$made" '+%-d %B %Y')" || made=''
  printf 'Going back undoes Windows settings and anything installed into Windows since the update%s, including sign-ins some launchers keep there.\n' "${made:+ $made}"
  printf 'Kept: your games and the files in your user folders.\n'
  printf 'A few older games save into Windows settings; their saves from after the update would be lost.\n'
}

rollback_environment_engine() {
  local confirmed="${1:-}" status=0
  lock_environment "$ENV_ID"
  require_environment
  finish_interrupted_engine_update
  require_wrapper
  require_stopped
  [[ "$(engine_update_phase)" == ready ]] || die 'there is no earlier Windows engine to go back to'
  local problem
  problem=$(engine_update_status | /usr/bin/jq -r '.goBackProblem // ""')
  [[ -z "$problem" ]] || die "$problem"
  go_back_consequences
  [[ "$confirmed" == --yes ]] || die 'nothing was changed; to go back, run: gamebeyond engine-rollback --yes'
  engine_update_tool rollback || status=$?
  case "$status" in
    0) printf 'Back on the previous Windows engine.\n' ;;
    1|3) exit "$status" ;;
    *) die "going back was cut short; nothing was deleted, and the next time you play or change $(environment_label) it is finished" ;;
  esac
}

# Only deletes the way back, so a running game is no reason to refuse.
keep_environment_engine() {
  lock_environment "$ENV_ID"
  require_environment
  finish_interrupted_engine_update
  [[ "$(engine_update_phase)" == ready ]] || die 'there is no earlier Windows engine kept to drop'
  engine_update_tool keep || die 'the earlier Windows engine could not be dropped; try again'
  printf 'Kept the new Windows engine.\n'
}

# The way forward from a record that cannot be trusted, never taken by
# itself: the engine in place stays and the record, with the way back, goes.
forget_environment_engine() {
  local confirmed="${1:-}"
  lock_environment "$ENV_ID"
  require_environment
  [[ "$(engine_update_phase)" == unreadable ]] ||
    die 'only a record that cannot be trusted is dropped this way; use Keep or Go Back'
  printf '%s stays on the engine now in place (%s), and the last update'"'"'s record is dropped: going back is no longer possible.\n' \
    "$(environment_label)" "$(gamebeyond_engine_label)"
  [[ "$confirmed" == --yes ]] || die 'nothing was changed; to do it, run: gamebeyond engine-forget --yes'
  engine_update_tool forget || exit $?
  printf 'Dropped the update'"'"'s record.\n'
}

recover_environment_engine() {
  lock_environment "$ENV_ID"
  require_environment
  finish_interrupted_engine_update
  printf 'Nothing is left to finish.\n'
}

# For status --json: whether the engine this version is pinned to is here and
# differs from the environment's own.
engine_update_available() {
  local pinned="$GAMEBEYOND_ENGINES/$ENGINE_RELEASE_NAME/MANIFEST.json"
  [[ -f "$pinned" && -f "$GAMEBEYOND_ENGINE/MANIFEST.json" ]] && ! cmp -s "$pinned" "$GAMEBEYOND_ENGINE/MANIFEST.json"
}
