# What engine-fetch clears once the pinned engine is staged: engines no
# environment holds, partial downloads of other releases and bases built on
# an engine that is no longer current, with their copies on other disks
# (lib/bases.sh). Environments hold their own clone of
# an engine, so none of this is needed by a game, only by a command cloning
# from it, which is why nothing goes while one may be.

# One command at a time stages, fetches, clears or creates from engines.
# Whoever holds it never waits for an environment's lock, so create, which
# holds one and waits for this (--wait), cannot deadlock with it.
ENGINES_LOCK="$GAMEBEYOND_ENGINES/.lock"
ENGINES_LOCKED=""
lock_engines() {
  [[ -z "$ENGINES_LOCKED" ]] || return 0
  if ! try_lock_engines; then
    [[ "${1:-}" == --wait ]] || die 'the Windows engine is busy with another command'
    printf 'Waiting for another Windows engine command to finish...\n'
    until try_lock_engines; do sleep 1; done
  fi
}

try_lock_engines() {
  [[ -z "$ENGINES_LOCKED" ]] || return 0
  mkdir -p "$GAMEBEYOND_ENGINES"
  take_lock "$ENGINES_LOCK" || return 1
  ENGINES_LOCKED=1
  on_exit unlock_engines
}

unlock_engines() {
  [[ "$(cat "$ENGINES_LOCK" 2>/dev/null)" != "$$" ]] || /bin/rm -f "$ENGINES_LOCK"
  ENGINES_LOCKED=""
}

# Engines engine-fetch downloaded, marked so: only those are ever removed as
# old. One engine-stage put there from a local build may be newer than
# anything released, so it stays until removed by hand.
ENGINES_RELEASED="$GAMEBEYOND_ENGINES/.released"

mark_engine_released() {
  mkdir -p "$ENGINES_RELEASED"
  : > "$ENGINES_RELEASED/$1"
}

unmark_engine_released() {
  /bin/rm -f "$ENGINES_RELEASED/$1"
}

remove_other_engine_downloads() {
  local part
  for part in "$ENGINE_DOWNLOADS"/*.part; do
    [[ -f "$part" && "${part##*/}" != "$ENGINE_RELEASE_ASSET.part" ]] || continue
    /bin/rm -f "$part"
  done
}

# Whether another command holds an environment's lock. Every command that
# clones an engine or a base (create, a base build) holds one, and takes it
# before it looks at current: one that takes it after this check sees the
# engine just staged.
environment_command_running() {
  local lock holder
  for lock in "$ENVIRONMENTS"/.*.lock; do
    holder=$(cat "$lock" 2>/dev/null) || continue
    [[ "$holder" != "$$" ]] && owner_alive "$lock" "$holder" && return 0
  done
  return 1
}

# The engine names environments hold, a line each, with the ones kept in an
# environment's .engine-update for going back. Fails while what an
# environment holds cannot be known: its disk is not connected, or a folder
# on the way to its engine cannot be read.
environment_engine_names() {
  local environment folder manifest
  for environment in "$ENVIRONMENTS"/*.app; do
    [[ -e "$environment" || -L "$environment" ]] || continue
    ! environment_offline "$environment" || return 1
    for folder in "$environment" "$environment/Contents" "$environment/Contents/SharedSupport" \
      "$environment/Contents/SharedSupport/gamebeyond-engine" \
      "$environment/Contents/SharedSupport/.engine-update" \
      "$environment/Contents/SharedSupport/.engine-update"/*/; do
      [[ ! -e "$folder" || ( -r "$folder" && -x "$folder" ) ]] || return 1
    done
    for manifest in "$environment/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json" \
      "$environment/Contents/SharedSupport/.engine-update"/*/MANIFEST.json; do
      [[ -e "$manifest" ]] || continue
      manifest_value "$manifest" name || return 1
    done
  done
}

# Renamed away first, so a removal cut short never leaves a partial engine or
# base under a name that is looked for; the next fetch, or for a base the next
# sweep of leftovers, finishes it.
remove_unused_engines() {
  local current used engine name profile base leftover
  if environment_command_running; then
    printf 'Old engines are kept for now: another command is using them.\n'
    return 0
  fi
  for profile in $GAMEBEYOND_PROFILES; do
    base=$(base_env_for_profile "$profile")
    [[ -d "$base" ]] || continue
    ! base_environment_is_current "$profile" || continue
    leftover="$ENVIRONMENTS/.removing-$(basename "$base" .app)-$$"
    /bin/mv "$base" "$leftover" && /bin/rm -rf "$leftover"
  done
  prune_disk_bases
  for leftover in "$GAMEBEYOND_ENGINES"/.removing-*; do
    [[ ! -e "$leftover" ]] || /bin/rm -rf "$leftover"
  done
  used=$(environment_engine_names) || {
    printf 'Old engines are kept for now: not every game could be checked.\n'
    return 0
  }
  current=$(readlink "$GAMEBEYOND_ENGINE_CURRENT" 2>/dev/null) || return 0
  for engine in "$GAMEBEYOND_ENGINES"/gamebeyond-engine-*; do
    name=${engine##*/}
    case "$name" in "$ENGINE_RELEASE_NAME"|"${current##*/}") continue ;; esac
    ! grep -qxF "$name" <<<"$used" || continue
    # a link is only a name: it goes, never what it points at
    if [[ -L "$engine" ]]; then
      /bin/rm -f "$engine"
      continue
    fi
    [[ -d "$engine" && -f "$ENGINES_RELEASED/$name" ]] || continue
    leftover="$GAMEBEYOND_ENGINES/.removing-$name"
    /bin/mv "$engine" "$leftover" || continue
    unmark_engine_released "$name"
    /bin/rm -rf "$leftover"
    printf 'Removed %s, which no game uses.\n' "$name"
  done
}
