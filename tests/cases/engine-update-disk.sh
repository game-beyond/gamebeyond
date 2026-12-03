#!/bin/bash
# An engine update on another disk: not APFS, full, and too small.

source "${BASH_SOURCE[0]%/*}/../case.sh"
source "$FIXTURE_REPO/tests/engine-update-helpers.sh"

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
