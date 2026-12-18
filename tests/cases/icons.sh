#!/bin/bash
# Program icons read from Windows executables.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'program icons\n'
new_fixture
STEAM_APP="$ROOT/Environments/steam.app"
GAME_FOLDER="$STEAM_APP/Contents/drive_c/Program Files/Rockstar Games/Red Dead Redemption 2"
mkdir -p "$GAME_FOLDER"
make_icon_exe "$GAME_FOLDER/RDR2.exe" first-image
touch -t 202001010000 "$GAME_FOLDER/RDR2.exe"
export GAMEBEYOND_TEST_LOG="$ROOT/icon.log"
: > "$GAMEBEYOND_TEST_LOG"
GAME_ICON=$(run exe-icon 'C:\Program Files\Rockstar Games\Red Dead Redemption 2\RDR2.exe')
check_true "prints one icon kept in the environment, by the program's Windows path" \
  "$([[ "$GAME_ICON" == "$STEAM_APP/Contents/Resources/Icons/"*.ico && $(wc -l <<<"$GAME_ICON") -eq 1 ]] && echo 1)"
check "an .ico of the program's own image" "first-image" "$(tail -c 11 "$GAME_ICON" 2>/dev/null)"
check "the same icon by its Unix path" "$GAME_ICON" "$(run exe-icon "$GAME_FOLDER/RDR2.exe")"
check "and in any letter case of the drive" "$GAME_ICON" \
  "$(run exe-icon 'c:\Program Files\Rockstar Games\Red Dead Redemption 2\RDR2.exe')"
check "or of its folders, with forward slashes" "$GAME_ICON" \
  "$(run exe-icon 'C:/program files/ROCKSTAR GAMES/red dead redemption 2/rdr2.EXE')"
touch -t 202101010000 "$GAME_ICON"
run exe-icon "$GAME_FOLDER/RDR2.exe" >/dev/null
check "an icon newer than its program is kept" "202101010000" "$(stat -f %Sm -t %Y%m%d%H%M "$GAME_ICON")"
make_icon_exe "$GAME_FOLDER/RDR2.exe" second-image
run exe-icon "$GAME_FOLDER/RDR2.exe" >/dev/null
check "a program updated since is extracted again" "second-image" "$(tail -c 12 "$GAME_ICON")"
check "another program gets another icon" "1" \
  "$(make_icon_exe "$STEAM_APP/Contents/drive_c/other.exe"; run exe-icon 'C:\other.exe' | grep -vc "^$GAME_ICON$")"
# Any drive the prefix maps.
mkdir -p "$ROOT/Library Disk"
make_icon_exe "$ROOT/Library Disk/Game.exe"
ln -s "$ROOT/Library Disk" "$STEAM_APP/Contents/SharedSupport/prefix/dosdevices/e:"
check_true "a program on another mapped drive has one too" \
  "$(run exe-icon 'E:\Game.exe' | grep -c "^$STEAM_APP/Contents/Resources/Icons/.*\.ico$")"
check "nothing for a drive the prefix does not map" "" "$(run exe-icon 'Q:\Game.exe')"
check "nothing for a program that is not there" "" "$(run exe-icon 'C:\Missing\Game.exe')"
check "nor one outside its drive" "" \
  "$(make_icon_exe "$STEAM_APP/Contents/SharedSupport/prefix/outside.exe"; run exe-icon 'C:\..\outside.exe')"
check "nor a Unix path outside the environment" "" "$(run exe-icon "$ROOT/Library Disk/Game.exe")"
check "nor a link inside it" "" \
  "$(ln -s "$ROOT/Library Disk/Game.exe" "$STEAM_APP/Contents/drive_c/linked.exe"; run exe-icon 'C:\linked.exe')"
check "nor a program without an icon" "" "$(run exe-icon 'C:\Program Files (x86)\Steam\Steam.exe')"
check "and each of those exits 0" "0" \
  "$(run exe-icon 'C:\Missing\Game.exe' >/dev/null; echo $?)"
check "no Wine is started for any of it" "0" "$(grep -c . "$GAMEBEYOND_TEST_LOG")"
# Cut short, as mid-download: nothing is kept, so a later call reads it again
# even when the finished program is no newer than that first call.
printf 'MZ' > "$STEAM_APP/Contents/drive_c/partial.exe"
touch -t 202001010000 "$STEAM_APP/Contents/drive_c/partial.exe"
ICONS_BEFORE=$(ls "$STEAM_APP/Contents/Resources/Icons" | wc -l)
check "nothing for a program cut short" "" "$(run exe-icon 'C:\partial.exe')"
check "which exits 75, to be asked again" "75" "$(run exe-icon 'C:\partial.exe' >/dev/null; echo $?)"
check "and nothing kept for it" "$ICONS_BEFORE" "$(ls "$STEAM_APP/Contents/Resources/Icons" | wc -l)"
# The listing reads the launch program's icon the same way, and still lists.
run program "$STEAM_APP/Contents/drive_c/partial.exe" >/dev/null
check "a launch program cut short still lists, with no icon" "0:steam|Steam|stopped||" \
  "$(LISTING=$(run environments); echo "$?:$(grep '^steam|' <<<"$LISTING" | cut -d'|' -f1-4)|")"
make_icon_exe "$STEAM_APP/Contents/drive_c/partial.exe" whole-image
touch -t 202001010000 "$STEAM_APP/Contents/drive_c/partial.exe"
check_true "its icon once it is whole" \
  "$(run exe-icon 'C:\partial.exe' | xargs tail -c 11 | grep -c 'whole-image')"
# Read in full and carrying none: an empty icon is kept, not read again.
printf 'plain text\n' > "$STEAM_APP/Contents/drive_c/plain.exe"
check "nothing for a file that is no executable" "" "$(run exe-icon 'C:\plain.exe')"
check "which keeps an empty icon" "1" \
  "$(find "$STEAM_APP/Contents/Resources/Icons" -name '*.ico' -empty | grep -c .)"
# While running: the stand-in maps code from the environment's engine.
printf '#include <unistd.h>\nint main(void){for(;;)pause();}\n' | cc -x c -o "$STEAM_APP/Contents/SharedSupport/gamebeyond-engine/bin/standin" -
"$STEAM_APP/Contents/SharedSupport/gamebeyond-engine/bin/standin" &
RUNNING_PID=$!
wait_until 2 runs_program "$RUNNING_PID" standin
check "works while the environment is running" "true $GAME_ICON" \
  "$(status_field running) $(run exe-icon "$GAME_FOLDER/RDR2.exe")"
kill -9 "$RUNNING_PID" 2>/dev/null
wait "$RUNNING_PID" 2>/dev/null
# The game's own launch program goes through the same extraction.
run program "$GAME_FOLDER/RDR2.exe" >/dev/null
check "the environment's own icon still comes from its program" "$STEAM_APP/Contents/Resources/GameIcon.ico" \
  "$(status_field icon)"
mkdir -p "$ROOT/disk"
run move-env "$ROOT/disk" >/dev/null
check "a moved environment keeps its icons' names" "${GAME_ICON##*/}" "$(run exe-icon "$GAME_FOLDER/RDR2.exe" | sed 's|.*/||')"
mv "$ROOT/disk" "$ROOT/unplugged"
check "an offline environment prints nothing" "" "$(run exe-icon 'C:\other.exe')"
check "and exits 0" "0" "$(run exe-icon 'C:\other.exe' >/dev/null; echo $?)"
unset GAMEBEYOND_TEST_LOG
