#!/bin/bash
# Moving an environment to real disk images: cancels, failures and other formats.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'moving to another disk\n'
# Real volumes: a disk image of each kind, attached for this section only.
new_fixture
if attach_volume APFS GBApple 200m && attach_volume ExFAT GBEXFAT 20m; then
  APPLE="$ROOT/GBApple"
  STUBS="$ROOT/stubs"
  mkdir -p "$STUBS"
  # A copier that copies, then stays running, so a cancel finds it mid-copy.
  printf '#!/bin/sh\n/usr/bin/ditto "$@" || exit\nprintf "%%s\\n" "$$" > "$GAMEBEYOND_TEST_COPIER_PID"\nexec /bin/sleep 60\n' \
    > "$STUBS/ditto"
  printf '#!/bin/sh\ncase "$*" in *"$GAMEBEYOND_TEST_FAIL_MV"*) echo "mv: refused" >&2; exit 1 ;; esac\nexec /bin/mv "$@"\n' \
    > "$STUBS/mv"
  chmod +x "$STUBS/ditto" "$STUBS/mv"
  staging_left() { find "$APPLE" -maxdepth 1 -name '.*.moving-*' | grep -c .; }
  copier_running() { kill -0 "$(cat "$ROOT/copier.pid" 2>/dev/null || echo 0)" 2>/dev/null && echo 1 || echo 0; }
  wait_for_copier() {
    wait_until 10 test -s "$ROOT/copier.pid"
  }
  still_home() { [[ -d "$ROOT/Environments/steam.app" && ! -L "$ROOT/Environments/steam.app" &&
                   -f "$ROOT/Environments/steam.app/Contents/Info.plist" ]] && echo 1 || echo 0; }

  rm -f "$ROOT/copier.pid"
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" PATH="$STUBS:$PATH" \
    GAMEBEYOND_TEST_COPIER_PID="$ROOT/copier.pid" \
    "$FIXTURE_REPO/bin/gamebeyond" move-env "$APPLE" > "$ROOT/cancel.out" 2>&1 &
  MOVER=$!
  wait_for_copier
  kill -TERM "$MOVER"
  wait "$MOVER"
  check "cancelling a copy stops the copier" "0" "$(copier_running)"
  check "and removes the half-made copy" "0" "$(staging_left)"
  check_true "and says so" "$(tail -1 "$ROOT/cancel.out" | grep -c 'cancelled; steam is unchanged')"
  check "the environment is where it was" "1" "$(still_home)"
  # The app no longer reading: the next progress line cannot be written.
  rm -f "$ROOT/copier.pid"
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" PATH="$STUBS:$PATH" \
    GAMEBEYOND_TEST_COPIER_PID="$ROOT/copier.pid" \
    "$FIXTURE_REPO/bin/gamebeyond" move-env "$APPLE" 2>/dev/null | head -1 >/dev/null
  check "a closed output stops the copy too" "0" "$(copier_running)"
  check "and leaves no half-made copy" "0" "$(staging_left)"
  check "the environment is still where it was" "1" "$(still_home)"
  # The rename after the copy failing must not lose anything.
  MOVE_OUT=$(PATH="$STUBS:$PATH" GAMEBEYOND_TEST_FAIL_MV=.moving- run move-env "$APPLE")
  check "a failed final rename says why, last" "error: moving failed; steam is unchanged" \
    "$(tail -1 <<<"$MOVE_OUT")"
  check "and leaves the environment where it was" "1" "$(still_home)"
  check "with nothing on the disk" "0" "$(find "$APPLE" -maxdepth 1 -name '*steam*' | grep -c .)"
  # A move that was killed outright leaves its staging folder for the next.
  mkdir -p "$APPLE/.steam.app.moving-99999/Contents"
  check_true "moves an environment to another disk" "$(run move-env "$APPLE" | grep -c 'Moved to')"
  check_true "its files are there, with a link in its place" \
    "$([[ -L "$ROOT/Environments/steam.app" && -f "$APPLE/steam.app/Contents/Info.plist" ]] && echo 1)"
  check "an earlier move's leftover staging folder is gone" "0" "$(staging_left)"
  check "and so is the original" "0" "$(find "$ROOT/Environments" -maxdepth 1 -name '.removing-*' | grep -c .)"
  check_true "moves back from the disk" "$(run move-env "$ROOT/Environments" | grep -c 'Moved to')"
  check "a plain folder again" "1" "$(still_home)"
  check "nothing left on the disk" "0" "$(find "$APPLE" -maxdepth 1 -name '*steam*' | grep -c .)"
  check_true "a new game can be made straight onto the disk" \
    "$(run new-env 'Disk Game' --in "$APPLE" | tail -1 | grep -c '^disk-game$')"
  check_true "kept there, by name" \
    "$([[ -f "$APPLE/disk-game.app/Contents/Info.plist" ]] && run environments | grep -c '^disk-game|Disk Game|stopped|')"
  check_true "an exFAT disk is refused" \
    "$(run move-env "$ROOT/GBEXFAT" | grep -c 'formatted exfat')"
  check_true "for a new game too" "$(run new-env 'Fat Game' --in "$ROOT/GBEXFAT" | grep -c 'formatted exfat')"
  check "before anything is made" "0" "$([[ -e "$ROOT/Environments/fat-game.app" ]] && echo 1 || echo 0)"
  check "the environment refused stays home" "1" "$(still_home)"
  ten_thousand_files() { mkdir -p "$1" && (cd "$1" && seq -f 'f%.0f' 0 9999 | xargs touch); }
  # A cancel while the original is deleted: the move is done by then and
  # stays done, so it succeeds and says the old copy goes later.
  ten_thousand_files "$ROOT/Environments/steam.app/Contents/Bulk"
  # The command given, cancelled once, as the app does, while it deletes the
  # old copy.
  cancel_late() {
    GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
      "$FIXTURE_REPO/bin/gamebeyond" "$@" > "$ROOT/late.out" 2>&1 &
    MOVER=$!
    for _ in {1..1200}; do
      grep -q '^Removing the old copy...$' "$ROOT/late.out" 2>/dev/null && break
      sleep 0.05
    done
    kill -TERM "$MOVER" 2>/dev/null
    wait "$MOVER"
  }
  cancel_late move-env "$APPLE"
  check "a cancel while the original is deleted still succeeds" "0" "$?"
  check_true "says it is removing the old copy" "$(grep -c '^Removing the old copy...$' "$ROOT/late.out")"
  check_true "and that the move is done, last" "$(tail -1 "$ROOT/late.out" | grep -c '^Moved to .*steam.app; the old copy will be cleared later.$')"
  check_true "the environment is moved all the same" \
    "$([[ -L "$ROOT/Environments/steam.app" && -f "$APPLE/steam.app/Contents/Info.plist" ]] && echo 1)"
  # Partly deleted, it must never pass for a complete original to put back.
  check "what is left is named for removal" "0:1" \
    "$(find "$ROOT/Environments" -maxdepth 1 -name '.steam.app.original-*' | grep -c .):$(find "$ROOT/Environments" -maxdepth 1 -name '.removing-steam-*' | grep -c .)"
  # Back again: the old copy is on the disk now, which nothing links to.
  cancel_late move-env "$ROOT/Environments"
  check "moving back, cancelled the same way, succeeds too" "0" "$?"
  check_true "and is home" "$(still_home)"
  check_true "leaving the old copy on the disk" \
    "$(find "$APPLE" -maxdepth 1 -name '.removing-steam-*' | grep -c .)"
  run new-env 'Sweeper' >/dev/null
  check "which the next sweep clears, with the earlier one" "0" \
    "$(find "$ROOT/Environments" "$APPLE" -maxdepth 1 -name '.removing-*' -o -maxdepth 1 -name '.*.original-*' | grep -c .)"
  # A new game on another disk is made there, a clone of a copy of the base
  # kept on that disk: never made at home, copied over and shared after.
  DISK_BASE="$APPLE/.gamebeyond-base.app"
  base_inode() { stat -f %i "$DISK_BASE" 2>/dev/null || echo none; }
  check_true "the first new game on a disk leaves a base there" \
    "$([[ -f "$DISK_BASE/Contents/Info.plist" ]] && grep -cxF "$(cd "$APPLE" && pwd -P)/.gamebeyond-base.app" "$ROOT/Environments/.disk-bases")"
  DISK_BASE_INODE=$(base_inode)
  LATE_OUT=$(run new-env 'Late Game' --in "$APPLE")
  check "the next is made there at once" "late-game" "$(tail -1 <<<"$LATE_OUT")"
  check "without copying or sharing anything" "0" "$(grep -c 'Copying\|Sharing\|Preparing\|old copy' <<<"$LATE_OUT")"
  check "from the same base" "$DISK_BASE_INODE" "$(base_inode)"
  check_true "kept on the disk, with its link" \
    "$([[ -L "$ROOT/Environments/late-game.app" && -f "$APPLE/late-game.app/Contents/Info.plist" ]] && run environments | grep -c '^late-game|Late Game|stopped|')"
  check "carrying no mark of the base" "" \
    "$(plutil -extract 'GameBeyond Base' raw "$APPLE/late-game.app/Contents/Info.plist" 2>/dev/null)"
  check "with nothing left beside it" "0" "$(find "$APPLE" -maxdepth 1 -name '.*moving-*' -o -maxdepth 1 -name '*.incoming' | grep -c .)"
  # A base made anew makes the copy out of date; cancelling its replacement
  # leaves neither half of it nor the game.
  plutil -replace 'GameBeyond Base' -string anew "$ROOT/Environments/.base.app/Contents/Info.plist"
  rm -f "$ROOT/copier.pid"
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" PATH="$STUBS:$PATH" GAMEBEYOND_TEST_FAIL_MV=/none/ \
    GAMEBEYOND_TEST_COPIER_PID="$ROOT/copier.pid" \
    "$FIXTURE_REPO/bin/gamebeyond" new-env 'Cut Game' --in "$APPLE" > "$ROOT/cut.out" 2>&1 &
  MOVER=$!
  wait_for_copier
  kill -TERM "$MOVER"
  { wait "$MOVER"; } 2>/dev/null
  check "a new game cancelled while its disk's base is copied is not made" "0:0" \
    "$([[ -e "$APPLE/cut-game.app" ]] && echo 1 || echo 0):$([[ -e "$ROOT/Environments/cut-game.app" || -L "$ROOT/Environments/cut-game.app" ]] && echo 1 || echo 0)"
  check "and leaves no half-made copy" "0" "$(find "$APPLE" -maxdepth 1 -name '*.incoming' -o -maxdepth 1 -name '.*moving-*' | grep -c .)"
  check_true "says it was preparing the disk" "$(grep -c '^Preparing this disk for games, once' "$ROOT/cut.out")"
  check "the next one replaces the old copy" "cut-game:1" \
    "$(run new-env 'Cut Game' --in "$APPLE" | tail -1):$([[ "$(base_inode)" != "$DISK_BASE_INODE" ]] && echo 1)"
  check "with the main base's mark" "anew" "$(plutil -extract 'GameBeyond Base' raw "$DISK_BASE/Contents/Info.plist")"
  # The copy goes with the last game on its disk.
  run remove-env cut-game >/dev/null
  run remove-env late-game >/dev/null
  check_true "kept while a game is on the disk" "$([[ -d "$DISK_BASE" ]] && echo 1)"
  run remove-env disk-game >/dev/null
  check "removed with the last" "0:0" \
    "$([[ -e "$DISK_BASE" ]] && echo 1 || echo 0):$([[ -e "$ROOT/Environments/.disk-bases" ]] && echo 1 || echo 0)"
  # A launcher cancelled the same way stays placed, and is not installed.
  mkdir -p "$ROOT/Environments/artifacts"
  printf 'MZ\n' > "$ROOT/Environments/artifacts/SteamSetup.exe"
  cancel_late install-client steam --in "$APPLE"
  check "a launcher cancelled while its old copy is deleted stops" "1" "$?"
  check_true "saying so, last" "$(tail -1 "$ROOT/late.out" | grep -c '^error: installing Steam was cancelled')"
  check "before its installer runs" "0" "$(grep -c '^Running the\|^Downloading' "$ROOT/late.out")"
  check_true "kept on the disk, with its link" \
    "$([[ -L "$ROOT/Environments/steam.app" && -f "$APPLE/steam.app/Contents/Info.plist" ]] && echo 1)"
  # Killed from one disk to another once the link points at the new copy:
  # the old one, recorded before, goes with the next sweep.
  LINK_STUBS="$ROOT/link-stubs"
  mkdir -p "$LINK_STUBS"
  printf '#!/bin/sh\n/bin/ln "$@" || exit\ncase "$*" in *"/Environments/hop-game.app") kill -9 $PPID ;; esac\n' \
    > "$LINK_STUBS/ln"
  chmod +x "$LINK_STUBS/ln"
  mkdir -p "$ROOT/hop"
  run new-env 'Hop Game' --in "$ROOT/hop" >/dev/null
  PATH="$LINK_STUBS:$PATH" run_env hop-game move-env "$APPLE" >/dev/null 2>&1
  check "a move killed once the link points at the new copy" "$(cd "$APPLE" && pwd -P)/hop-game.app" \
    "$(readlink "$ROOT/Environments/hop-game.app")"
  check_true "leaves the old copy recorded" "$(grep -c "/hop/hop-game.app$" "$ROOT/Environments/.leftovers")"
  run new-env 'Hop Sweeper' >/dev/null
  check "which the next sweep deletes" "0" "$([[ -e "$ROOT/hop/hop-game.app" ]] && echo 1 || echo 0)"
  check_true "keeping the new one" "$(run environments | grep -c '^hop-game|Hop Game|stopped|')"
else
  printf '  skipped: hdiutil could not make a disk image here\n'
fi
