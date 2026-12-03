#!/bin/bash
# What the engine update sections share: a game of your own on the fixture's
# engine, a sibling, the pinned engine staged beside, and ways to read them.

engine_update_fixture() {
  new_fixture
  RELEASE_NAME=$(source "$FIXTURE_REPO/lib/engine-release.sh"; printf '%s' "$ENGINE_RELEASE_NAME")
  PINNED="$ROOT/Engines/$RELEASE_NAME"
  UPDATE_ENV="$ROOT/Environments/update-game.app"
  UPDATE_SS="$UPDATE_ENV/Contents/SharedSupport"
  UPDATE_POINT="$UPDATE_SS/.engine-update"
  # logs and pids outside the fixture, so they count as no change there
  UPDATE_WORK=$(mktemp -d)
  TMPDIRS+=("$UPDATE_WORK")
  export GAMEBEYOND_TEST_SERVER_PID="$UPDATE_WORK/wineserver.pid"
  run new-env 'Update Game' >/dev/null
  run new-env 'Sibling' >/dev/null
  mkdir -p "$UPDATE_ENV/Contents/drive_c/Games"
  printf 'game\n' > "$UPDATE_ENV/Contents/drive_c/Games/game.exe"
  update_run program "$UPDATE_ENV/Contents/drive_c/Games/game.exe" >/dev/null
  SIBLING_BEFORE=$(sibling_snapshot)
}

# the engine this version is pinned to, staged; the game as it is now is
# kept, so a section can start again from it
stage_pinned() {
  make_engine_source "$UPDATE_WORK/pinned" "$RELEASE_NAME"
  run engine-stage "$UPDATE_WORK/pinned" >/dev/null
  ditto "$UPDATE_ENV" "$UPDATE_WORK/saved.app"
}

reset_update_game() {
  rm -rf "$UPDATE_ENV"
  ditto "$UPDATE_WORK/saved.app" "$UPDATE_ENV"
}

update_run() { run_env update-game "$@"; }
update_field() { update_run status --json | /usr/bin/jq -r ".$1"; }
update_renderers() {
  update_run status --json | /usr/bin/jq -r '.activeRenderers | to_entries[] | "\(.key) \(.value)"' | sort | paste -sd'|' -
}
point_exists() {
  [[ -e "$UPDATE_POINT" || -e "$UPDATE_SS/.engine-update.removing" ]] && echo 1 || echo 0
}

# The engine and the whole prefix, by content: files, links and folders.
update_snapshot() {
  (cd "$UPDATE_SS" && {
    find gamebeyond-engine prefix -type f ! -name '*.lock' -exec md5 -r {} +
    find gamebeyond-engine prefix -type l -exec stat -f '%N -> %Y' {} +
    find gamebeyond-engine prefix -type d
  } | sort) | md5 -q
}

# Everything outside the game being updated, by name, size and time.
outside_update() {
  find "$ROOT" -path "$UPDATE_ENV" -prune -o ! -name '*.lock' -print0 |
    xargs -0 stat -f '%N %z %m %HT' | sed 's/ [0-9]* [0-9]* Directory$//' | sort | md5 -q
}

sibling_snapshot() {
  find "$ROOT/Environments/sibling.app" -print0 | xargs -0 stat -f '%N %z %m' | md5 -q
}

# The game's own Wine server, as a running game has.
start_server() {
  rm -f "$GAMEBEYOND_TEST_SERVER_PID"
  "$UPDATE_SS/gamebeyond-engine/bin/wineserver" --serve >/dev/null 2>&1 &
  for _ in {1..40}; do [[ -s "$GAMEBEYOND_TEST_SERVER_PID" ]] && break; sleep 0.05; done
}

stop_server() {
  local pid
  pid=$(cat "$GAMEBEYOND_TEST_SERVER_PID" 2>/dev/null) || return 0
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  rm -f "$GAMEBEYOND_TEST_SERVER_PID"
}

# the runtime killed at a named step, as a power loss would stop it
update_crashed() {
  GAMEBEYOND_TEST_CRASH_AT="$1" update_run "${@:2}" >/dev/null 2>&1
}
