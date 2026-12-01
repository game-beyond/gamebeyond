# Updating one environment to the staged engine, with a point to go back to.
# Everything lives in the environment's .engine-update folder, so it moves
# with the environment and goes with it:
#
#   state           preparing | switching | ready | rolling-back
#   engine/         the previous engine, moved aside
#   new-engine/     the incoming clone, until it is swapped in
#   prefix/         the hives, the renderer receipt (or no-receipt) and a
#                   clone of drive_c/windows, as they were
#   renderers       "api id" per renderer chosen, to install again
#   renderer-keys   "api fragment" per GameBeyond Renderer key
#   home-access, root-drive   to apply again after Windows' own update
#
# A crash while preparing leaves the environment untouched: the folder goes.
# One while switching or going back is rolled back. Every rollback step checks
# first whether it is still needed, so repeating it is safe.

ENGINE_UPDATE_MARGIN_KILOBYTES=204800

engine_update_folder() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/.engine-update"
}

engine_update_state() {
  cat "$(engine_update_folder)/state" 2>/dev/null || true
}

# Written aside and renamed, so a reader never sees half a state.
set_engine_update_state() {
  local folder
  folder=$(engine_update_folder)
  printf '%s\n' "$1" > "$folder/state.new" && mv -f "$folder/state.new" "$folder/state"
}

# Test-only: dies here as a crash would, when GAMEBEYOND_TEST_CRASH_AT names it.
engine_update_checkpoint() {
  [[ "${GAMEBEYOND_TEST_CRASH_AT:-}" != "$1" ]] || kill -9 $$
}

environment_label() {
  plutil -extract 'GameBeyond Name' raw "$PLIST" 2>/dev/null ||
    client_name "$ENV_ID" 2>/dev/null || printf '%s\n' "$ENV_ID"
}

# A clone where the disk can make one, a copy where it cannot.
clone_path() {
  cp -c -R "$1" "$2" 2>/dev/null && return 0
  /bin/rm -rf "$2"
  ditto "$1" "$2" || die "could not copy $1"
}

remove_engine_update_folder() {
  local folder
  folder=$(engine_update_folder)
  [[ ! -e "$folder" ]] || { /bin/rm -rf "$folder.removing"; mv "$folder" "$folder.removing"; }
  /bin/rm -rf "$folder.removing"
}

# The previous engine on another disk, or any disk that cannot clone, is a
# full copy; so is the Windows folder where it cannot be cloned.
engine_update_space_needed() {
  local staged="$1" shared="$WRAPPER/Contents/SharedSupport" needed=$ENGINE_UPDATE_MARGIN_KILOBYTES apfs=''
  [[ "$(volume_type "$shared")" == apfs ]] && apfs=1
  if [[ -z "$apfs" || "$(stat -f %d "$staged")" != "$(stat -f %d "$shared")" ]]; then
    needed=$(( needed + $(du -sk "$staged" | cut -f1) ))
  fi
  [[ -n "$apfs" ]] || needed=$(( needed + $(du -sk "$shared/prefix/drive_c/windows" | cut -f1) ))
  printf '%s\n' "$needed"
}

# Sets STAGED_ENGINE, or says why this environment cannot be updated to it.
engine_update_preflight() {
  local staged active="$GAMEBEYOND_ENGINE/MANIFEST.json" needed free
  staged=$(gamebeyond_engine_source) || die 'no Windows engine is downloaded; run: gamebeyond engine-fetch'
  staged=$(cd "$staged" && pwd -P)
  validate_gamebeyond_engine "$staged" || die 'the downloaded Windows engine failed validation'
  ! cmp -s "$staged/MANIFEST.json" "$active" || die "$ENV_ID already uses this Windows engine"
  [[ "$(manifest_value "$staged/MANIFEST.json" target.unix_side)" == "$(manifest_value "$active" target.unix_side)" ]] ||
    die "the downloaded Windows engine is of a different kind; $ENV_ID cannot be updated to it in place"
  needed=$(engine_update_space_needed "$staged")
  free=$(free_kilobytes "$WRAPPER/Contents/SharedSupport")
  (( needed < free )) ||
    die "not enough space: the update needs $(( needed / 1024 + 1 )) MB, $(( free / 1024 )) MB free"
  STAGED_ENGINE="$staged"
}

# What engine-update, engine-rollback and engine-keep all need first.
begin_engine_command() {
  lock_environment "$ENV_ID"
  require_wrapper
  finish_interrupted_engine_update
  require_stopped
}

update_environment_engine() {
  begin_engine_command
  engine_update_preflight
  [[ "$(engine_update_state)" != ready ]] || remove_engine_update_folder
  on_exit end_engine_update
  trap 'exit 130' INT TERM HUP
  prepare_engine_update "$STAGED_ENGINE"
  switch_engine
  printf 'Updated. If %s runs worse, you can go back.\n' "$(environment_label)"
}

prepare_engine_update() {
  local staged="$1" folder prefix file api value
  folder=$(engine_update_folder)
  prefix=$(environment_prefix)
  mkdir -p "$folder/prefix"
  set_engine_update_state preparing
  engine_update_checkpoint preparing
  printf 'Keeping a copy to go back to...\n'
  for file in system.reg user.reg userdef.reg; do clone_path "$prefix/$file" "$folder/prefix/$file"; done
  if [[ -f "$prefix/.gamebeyond-renderer.json" ]]; then
    clone_path "$prefix/.gamebeyond-renderer.json" "$folder/prefix/.gamebeyond-renderer.json"
  else
    : > "$folder/prefix/no-receipt"
  fi
  clone_path "$prefix/drive_c/windows" "$folder/prefix/windows"
  active_renderers_json "$prefix/.gamebeyond-renderer.json" |
    /usr/bin/jq -r 'to_entries[] | "\(.key) \(.value)"' > "$folder/renderers"
  for api in $RENDERER_APIS; do
    value=$(plutil -extract "$(renderer_plist_key "$api")" raw "$PLIST" 2>/dev/null) || continue
    printf '%s %s\n' "$api" "$value"
  done > "$folder/renderer-keys"
  home_access > "$folder/home-access"
  if [[ -L "$(root_drive)" ]]; then echo on; else echo off; fi > "$folder/root-drive"
  engine_update_checkpoint snapshot
  printf 'Copying the new Windows engine...\n'
  clone_path "$staged" "$folder/new-engine"
  validate_gamebeyond_engine "$folder/new-engine" || die 'the copied Windows engine failed validation'
  engine_update_checkpoint new-engine
}

switch_engine() {
  local folder api id log
  folder=$(engine_update_folder)
  set_engine_update_state switching
  engine_update_checkpoint switching
  printf 'Updating the Windows engine...\n'
  while read -r api id; do remove_renderer "$api" >/dev/null; done < "$folder/renderers"
  engine_update_checkpoint renderers-removed
  mv "$GAMEBEYOND_ENGINE" "$folder/engine"
  engine_update_checkpoint engine-set-aside
  mv "$folder/new-engine" "$GAMEBEYOND_ENGINE"
  engine_update_checkpoint engine-swapped
  log="$WRAPPER/Contents/SharedSupport/Logs/EngineUpdate.log"
  mkdir -p "$(dirname "$log")"
  run_gamebeyond_wine wineboot --update >"$log" 2>&1 || die 'Windows could not be updated with the new engine'
  run_gamebeyond_command "$GAMEBEYOND_ENGINE/bin/wineserver" -k >/dev/null 2>&1 || true
  wait_until_stopped || die 'Windows did not stop after its update'
  engine_update_checkpoint wineboot
  restore_folder_access "$folder"
  engine_update_checkpoint settings
  reinstall_renderers "$folder"
  engine_update_checkpoint renderers-installed
  compact_environment "$WRAPPER" >/dev/null
  engine_update_checkpoint compacted
  set_engine_update_state ready
}

# Wine links the profile folders at the Mac's own when it updates a prefix,
# as when it makes one; the choice made before is applied again.
restore_folder_access() {
  [[ -f "$1/home-access" ]] && apply_prefix_home_access "$(cat "$1/home-access")"
  [[ -f "$1/root-drive" ]] && apply_root_drive "$(cat "$1/root-drive")"
  return 0
}

# Each choice the new engine offers is installed by its own tool; one it
# does not falls back to its default, and the player is told.
reinstall_renderers() {
  local folder="$1" offered api id name told=' '
  [[ -s "$folder/renderers" ]] || return 0
  offered=$(renderers_json)
  while read -r api id; do
    if /usr/bin/jq -e --arg api "$api" --arg id "$id" \
         '.apis[$api] // [] | any(.id == $id and .status == "supported")' <<<"$offered" >/dev/null; then
      select_renderer "$api" "$id" >/dev/null
      continue
    fi
    [[ "$told" != *" $id "* ]] || continue
    told+="$id "
    name=$(/usr/bin/jq -r --arg id "$id" 'first(.renderers[] | select(.id == $id) | .name) // $id' \
      "$folder/engine/share/gamebeyond/renderers/renderers.json" 2>/dev/null) || name="$id"
    printf "The graphics choice %s isn't in the new engine, so %s uses the default again.\n" \
      "$name" "$(environment_label)"
  done < "$folder/renderers"
}

# However engine-update ends: cut short while preparing, nothing was
# touched; while switching, everything goes back.
end_engine_update() {
  case "$(engine_update_state)" in
    preparing) remove_engine_update_folder ;;
    switching)
      trap '' INT TERM HUP
      roll_back_engine_update
      printf "The update didn't finish, so %s was put back the way it was. Nothing was lost.\n" \
        "$(environment_label)"
      ;;
  esac
}
