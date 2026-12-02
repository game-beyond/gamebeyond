# What engine-fetch clears once the pinned engine is staged: engines no
# environment holds, partial downloads of other releases and bases built on
# an engine that is no longer current. Environments hold their own clone of
# an engine, so none of this is needed by a game, only by a command cloning
# from it, which is why nothing goes while one may be.

# One command at a time stages, fetches or clears engines.
ENGINES_LOCK="$GAMEBEYOND_ENGINES/.lock"
ENGINES_LOCKED=""
lock_engines() {
  [[ -z "$ENGINES_LOCKED" ]] || return 0
  mkdir -p "$GAMEBEYOND_ENGINES"
  take_lock "$ENGINES_LOCK" || die 'the Windows engine is busy with another command'
  ENGINES_LOCKED=1
  on_exit unlock_engines
}

unlock_engines() {
  [[ "$(cat "$ENGINES_LOCK" 2>/dev/null)" != "$$" ]] || /bin/rm -f "$ENGINES_LOCK"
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
# environment's .engine-update for going back. Fails while an environment's
# disk is not connected, as what that one holds cannot be known.
environment_engine_names() {
  local environment manifest
  for environment in "$ENVIRONMENTS"/*.app; do
    ! environment_offline "$environment" || return 1
    for manifest in "$environment/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json" \
      "$environment/Contents/SharedSupport/.engine-update"/*/MANIFEST.json; do
      [[ ! -f "$manifest" ]] || manifest_value "$manifest" name || true
    done
  done
}

# Renamed away first, so a removal cut short never leaves a partial engine or
# base under a name that is looked for; the next fetch, or for a base the next
# sweep of leftovers, finishes it.
remove_unused_engines() {
  local current used engine profile base leftover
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
  for leftover in "$GAMEBEYOND_ENGINES"/.removing-*; do
    [[ ! -e "$leftover" ]] || /bin/rm -rf "$leftover"
  done
  used=$(environment_engine_names) || {
    printf 'Old engines are kept for now: a disk with games on it is not connected.\n'
    return 0
  }
  current=$(readlink "$GAMEBEYOND_ENGINE_CURRENT" 2>/dev/null) || return 0
  for engine in "$GAMEBEYOND_ENGINES"/gamebeyond-engine-*; do
    [[ -d "$engine" && ! -L "$engine" ]] || continue
    case "${engine##*/}" in "$ENGINE_RELEASE_NAME"|"${current##*/}") continue ;; esac
    ! grep -qxF "${engine##*/}" <<<"$used" || continue
    leftover="$GAMEBEYOND_ENGINES/.removing-${engine##*/}"
    /bin/mv "$engine" "$leftover" && /bin/rm -rf "$leftover"
    printf 'Removed %s, which no game uses.\n' "${engine##*/}"
  done
}
