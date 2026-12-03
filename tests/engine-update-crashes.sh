#!/bin/bash
# Sourced by engine-update.sh: the runtime killed at every step of an update
# and of a Go Back, then the next command; and an update on another disk.

update_crashed() {
  GAMEBEYOND_TEST_CRASH_AT="$1" update_run "${@:2}" >/dev/null 2>&1
}
playable() { run environments | grep '^update-game|' | cut -d'|' -f6; }

printf 'engine update crashes\n'
engine_update_fixture
stage_pinned
BEFORE=$(update_snapshot)
# review (a): cut short between the engine's two renames, the game was offered
# only for removal; now it is listed as playable and put back
for step in preparing snapshot new-engine switching renderers-removed engine-set-aside engine-swapped \
  wineboot settings renderers-installed; do
  update_crashed "$step" engine-update
  check "killed at $step: cut short, still supported and playable" "true|true|yes" \
    "$(update_field engineUpdateInterrupted)|$(update_field supported)|$(playable)"
  update_run msync on >/dev/null
  check "and the next command puts the game back ($step)" "$BEFORE|0|false" \
    "$(update_snapshot)|$(point_exists)|$(update_field engineUpdateInterrupted)"
done
for step in ready compacted; do
  update_crashed "$step" engine-update
  check "killed once the update was recorded ($step), it stands" "false|$RELEASE_NAME|gamebeyond-engine-test" \
    "$(update_field engineUpdateInterrupted)|$(update_field engine)|$(update_field previousEngine)"
  update_run engine-rollback --yes >/dev/null
done
check "and goes back as usual" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"

# killed again while the next command puts it back
update_crashed engine-swapped engine-update
update_crashed restored-windows msync on
check "killed while putting it back, it is still cut short" "true" "$(update_field engineUpdateInterrupted)"
update_run msync on >/dev/null
check "and the command after puts it back" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"

# review: the kept engine lost after the swap is never reported as put back
update_crashed engine-swapped engine-update
rm -rf "$UPDATE_POINT/engine"
LOST=$(update_run engine-recover)
check "a record that lost the kept engine is refused, not put back" "1|0|true" \
  "$(grep -c "cannot be trusted.*ls -laR" <<<"$LOST")|$(grep -c "put back" <<<"$LOST")|$(update_field engineUpdateInterrupted)"
check_true "the status says what to send" "$(update_field engineUpdateProblem | grep -c "ls -laR")"
reset_update_game

update_run engine-update >/dev/null
AFTER=$(update_snapshot)
for step in rolling-back engine-restored restored-system.reg restored-user.reg restored-userdef.reg \
  restored-.gamebeyond-renderer.json restored-.update-timestamp restored-windows update-folder-renamed rolled-back; do
  update_crashed "$step" engine-rollback --yes
  case "$step" in
    update-folder-renamed|rolled-back) ;;
    *) check "killed going back at $step: cut short" "true|yes" "$(update_field engineUpdateInterrupted)|$(playable)" ;;
  esac
  LAUNCHED=$(update_run launch)
  check_true "and Play finishes going back first, then starts ($step)" \
    "$(grep -c '^Starting update-game' <<<"$LAUNCHED")"
  check "leaving the game as before the update ($step)" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"
  update_run engine-update >/dev/null
  check "after which it updates again ($step)" "$AFTER" "$(update_snapshot)"
done
update_run engine-rollback --yes >/dev/null
update_run engine-update >/dev/null
update_crashed rolled-back engine-rollback --yes
update_run msync on >/dev/null
check "a lock left by a crash once the way back went is removed by the next command" "0" \
  "$([[ -e "$UPDATE_SS/.engine-update.lock" ]] && echo 1 || echo 0)"
for step in update-folder-renamed; do
  update_run engine-update >/dev/null
  update_crashed "$step" engine-keep
  check "killed keeping at $step: the new engine stays, the way back goes" "$RELEASE_NAME||false" \
    "$(update_field engine)|$(update_field previousEngine)|$(update_field engineUpdateInterrupted)"
  update_run msync on >/dev/null
  check "with nothing left over ($step)" "0" "$(point_exists)"
  reset_update_game
done

printf 'engine update on another disk\n'
engine_update_fixture
stage_pinned
attach_update_volume() {
  local image="$UPDATE_WORK/$1.sparseimage" mountpoint="$ROOT/$1"
  hdiutil create -size "$2" -type SPARSE -fs HFS+ -volname "$1" -quiet "$UPDATE_WORK/$1" 2>/dev/null &&
    mkdir -p "$mountpoint" &&
    hdiutil attach "$image" -nobrowse -mountpoint "$mountpoint" -quiet 2>/dev/null || return 1
  VOLUMES+=("$mountpoint")
}
if attach_update_volume GBUpdate 320m && attach_update_volume GBTiny 40m; then
  update_run move-env "$ROOT/GBUpdate" >/dev/null
  MOVED_BEFORE=$(update_snapshot)
  check_true "updates a game on another disk, not APFS" "$(update_run engine-update | grep -c '^Updated\.')"
  check "copying the engine there" "$(stat -f %d "$ROOT/GBUpdate")|$RELEASE_NAME" \
    "$(stat -f %d "$UPDATE_SS/gamebeyond-engine/bin/wine")|$(update_field engine)"
  UPDATED_AT=$(update_field engineUpdatedAt)
  check_true "an update has a date" "$UPDATED_AT"
  sleep 1
  update_run move-env "$ROOT/Environments" >/dev/null
  check "moving it to another disk keeps the update's date" "$UPDATED_AT|$RELEASE_NAME" \
    "$(update_field engineUpdatedAt)|$(update_field engine)"
  update_run move-env "$ROOT/GBUpdate" >/dev/null
  dd if=/dev/zero of="$ROOT/GBUpdate/fill" bs=1m 2>/dev/null
  check "with that disk full" "0" "$(df -k "$ROOT/GBUpdate" | awk 'NR == 2 { print ($4 < 1024) ? 0 : 1 }')"
  check_true "Go Back still works" "$(update_run engine-rollback --yes | grep -c '^Back on')"
  check "and puts it back byte for byte" "$MOVED_BEFORE|0" "$(update_snapshot)|$(point_exists)"
  rm -f "$ROOT/GBUpdate/fill"
  update_run move-env "$ROOT/GBTiny" >/dev/null
  TINY_BEFORE=$(update_snapshot)
  check_true "refused without the space it needs" "$(update_run engine-update | grep -c 'not enough space')"
  check "changing nothing" "$TINY_BEFORE|0" "$(update_snapshot)|$(point_exists)"
  update_run remove-env update-game >/dev/null
else
  printf '  skipped: hdiutil could not make a disk image here\n'
fi
