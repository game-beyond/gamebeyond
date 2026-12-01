# Going back from an engine update, keeping it, finishing one a dead process
# left, and what status says about it. See lib/engine-update.sh for the layout.

# Puts BACKUP where CURRENT is, CURRENT going to DISCARD first. Nothing to do
# once the backup is in place, so a repeat is safe.
restore_part() {
  local backup="$1" current="$2" discard="$3"
  [[ -e "$backup" ]] || return 0
  if [[ -e "$current" || -L "$current" ]]; then
    /bin/rm -rf "$discard"
    mv "$current" "$discard"
  fi
  mv "$backup" "$current"
}

# Whatever a cut-short update left running, such as Windows' own update.
stop_engine_update_processes() {
  environment_running || return 0
  if [[ -x "$GAMEBEYOND_ENGINE/bin/wineserver" && -f "$GAMEBEYOND_ENGINE/bin/engine-env.sh" ]]; then
    run_gamebeyond_command "$GAMEBEYOND_ENGINE/bin/wineserver" -k >/dev/null 2>&1 || true
    wait_until_stopped || true
  fi
  reap_environment_processes
}

roll_back_engine_update() {
  local folder prefix discard file api value
  folder=$(engine_update_folder)
  prefix=$(environment_prefix)
  discard="$folder/discard"
  [[ "$(engine_update_state)" == rolling-back ]] || set_engine_update_state rolling-back
  engine_update_checkpoint rolling-back
  stop_engine_update_processes
  mkdir -p "$discard"
  restore_part "$folder/engine" "$GAMEBEYOND_ENGINE" "$discard/engine"
  engine_update_checkpoint engine-restored
  restore_part "$folder/prefix/windows" "$prefix/drive_c/windows" "$discard/windows"
  engine_update_checkpoint windows-restored
  for file in system.reg user.reg userdef.reg; do
    restore_part "$folder/prefix/$file" "$prefix/$file" "$discard/$file"
  done
  engine_update_checkpoint registry-restored
  if [[ -f "$folder/prefix/no-receipt" ]]; then
    [[ ! -e "$prefix/.gamebeyond-renderer.json" ]] || mv -f "$prefix/.gamebeyond-renderer.json" "$discard/receipt"
    /bin/rm -f "$folder/prefix/no-receipt"
  else
    restore_part "$folder/prefix/.gamebeyond-renderer.json" "$prefix/.gamebeyond-renderer.json" "$discard/receipt"
  fi
  engine_update_checkpoint receipt-restored
  if [[ -f "$folder/renderer-keys" ]]; then
    for api in $RENDERER_APIS; do clear_renderer_override "$api"; done
    while read -r api value; do set_renderer_override "$api" "$value"; done < "$folder/renderer-keys"
    /bin/rm -f "$folder/renderer-keys"
  fi
  engine_update_checkpoint keys-restored
  restore_folder_access "$folder"
  remove_engine_update_folder
}

roll_back_environment_engine() {
  begin_engine_command
  [[ "$(engine_update_state)" == ready ]] ||
    die "there is no earlier Windows engine of $ENV_ID to go back to"
  printf 'Going back to the previous Windows engine...\n'
  roll_back_engine_update
  printf 'Back on %s.\n' "$(gamebeyond_engine_label)"
}

keep_environment_engine() {
  begin_engine_command
  [[ "$(engine_update_state)" == ready ]] || die "$ENV_ID has nothing to keep: no engine update to go back from"
  remove_engine_update_folder
  printf 'Kept the new Windows engine.\n'
}

# A state a dead process left: preparing touched nothing, so its folder
# goes; switching and rolling back are rolled back. Called holding the lock.
finish_interrupted_engine_update() {
  local folder
  folder=$(engine_update_folder)
  /bin/rm -rf "$folder.removing"
  [[ -d "$folder" ]] || return 0
  case "$(engine_update_state)" in
    ready) ;;
    switching|rolling-back)
      printf "The last Windows engine update of %s didn't finish, so it is put back the way it was.\n" \
        "$(environment_label)"
      roll_back_engine_update
      ;;
    *) remove_engine_update_folder ;;
  esac
}

# Before any command that starts Wine in the environment or changes it.
# The lock is held only for this: the command takes it again if it needs it.
recover_engine_update() {
  local folder
  folder=$(engine_update_folder)
  [[ -d "$folder.removing" || ( -d "$folder" && "$(engine_update_state)" != ready ) ]] || return 0
  lock_environment "$ENV_ID"
  finish_interrupted_engine_update
  /bin/rm -f "$(environment_lock "$ENV_ID")"
  LOCKED_ENVIRONMENT=""
}

# For status: the engine compared with the staged one, the one a rollback
# would bring back, and a state no live command is working on.
engine_current() {
  local staged
  staged=$(gamebeyond_engine_source 2>/dev/null) || { echo true; return 0; }
  cmp -s "$staged/MANIFEST.json" "$GAMEBEYOND_ENGINE/MANIFEST.json" && echo true || echo false
}

previous_engine() {
  [[ "$(engine_update_state)" == ready ]] || return 0
  manifest_value "$(engine_update_folder)/engine/MANIFEST.json" name || true
}

engine_update_interrupted() {
  case "$(engine_update_state)" in
    preparing|switching|rolling-back) environment_held_elsewhere && echo false || echo true ;;
    *) echo false ;;
  esac
}
