#!/bin/bash
# Custom launch programs, disc images and running installers.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'custom launch executable\n'
new_fixture
run new-env 'Custom Game' >/dev/null
CUSTOM_PLIST="$ROOT/Environments/custom-game.app/Contents/Info.plist"
mkdir -p "$ROOT/Environments/custom-game.app/Contents/drive_c/Games/Custom Game"
CUSTOM_EXE="$ROOT/Environments/custom-game.app/Contents/drive_c/Games/Custom Game/game.exe"
printf 'windows executable fixture\n' > "$CUSTOM_EXE"
run_env custom-game program "$CUSTOM_EXE" >/dev/null
check "stores a custom launch executable relative to C" "Games/Custom Game/game.exe" \
  "$(plutil -extract 'GameBeyond Launch Executable' raw "$CUSTOM_PLIST")"
# A game of your own starts with no Windows desktop, so the executable is the
# program itself rather than an argument to explorer's desktop.
check "points the environment at the custom executable" "/Games/Custom Game/game.exe" \
  "$(plutil -extract 'Program Name and Path' raw "$CUSTOM_PLIST")"
run_env custom-game desktop off >/dev/null
check "native-window mode keeps the custom executable" "/Games/Custom Game/game.exe" \
  "$(plutil -extract 'Program Name and Path' raw "$CUSTOM_PLIST")"
run_env custom-game desktop 1600x1000 >/dev/null
check_true "resizing keeps the custom executable" \
  "$(plutil -extract 'Program Flags' raw "$CUSTOM_PLIST" | grep -c 'Custom Game\\game.exe')"
# The path a launcher, a shortcut or this command itself shows is a Windows one.
check "takes the program by its Windows path" "Launch executable set to Games/Custom Game/game.exe" \
  "$(run_env custom-game program 'C:\Games\Custom Game\game.exe')"
check "in any case and with either slash, kept as spelled on disk" \
  "Launch executable set to Games/Custom Game/game.exe" \
  "$(run_env custom-game program 'c:/GAMES/custom game\..\Custom Game/Game.EXE')"
check "a missing one is named as given" "error: launch executable does not exist: C:\Games\Missing.exe" \
  "$(run_env custom-game program 'C:\Games\Missing.exe' 2>&1 | tail -1)"
check "another drive is refused in words" "error: launch executable must be on drive C:, not E:" \
  "$(run_env custom-game program 'E:\Games\game.exe' 2>&1 | tail -1)"
check "and .. stops at the drive's top" "error: launch executable does not exist: C:\..\..\outside.exe" \
  "$(printf 'outside\n' > "$ROOT/Environments/custom-game.app/Contents/SharedSupport/outside.exe"
     run_env custom-game program 'C:\..\..\outside.exe' 2>&1 | tail -1)"
printf 'outside\n' > "$ROOT/outside.exe"
check_true "rejects a launch executable outside the environment" \
  "$(run_env custom-game program "$ROOT/outside.exe" | grep -c 'error:')"
check_true "rejects something Windows cannot start" \
  "$(printf x > "$ROOT/Environments/custom-game.app/Contents/drive_c/readme.txt";
     run_env custom-game program \
       "$ROOT/Environments/custom-game.app/Contents/drive_c/readme.txt" | grep -c 'error:')"
# A game may start from a script or its installer's shortcut, or need
# arguments; the fixture's wine records the argv it was given.
CUSTOM_C="$ROOT/Environments/custom-game.app/Contents/drive_c"
# One line per start, each argument in brackets.
launched_with() {
  export GAMEBEYOND_TEST_ARGV_LOG="$ROOT/custom-launch.argv"
  : > "$GAMEBEYOND_TEST_ARGV_LOG"
  run_env custom-game launch >/dev/null
  wait_until 2 test -s "$GAMEBEYOND_TEST_ARGV_LOG"
  cat "$GAMEBEYOND_TEST_ARGV_LOG"
}
run_env custom-game desktop off >/dev/null
run_env custom-game launch-arguments -windowed -skipintro >/dev/null
check "keeps a game's launch arguments" "-windowed -skipintro" \
  "$(run_env custom-game launch-arguments --show)"
check "and starts the game with them, one argument each" \
  '[C:\Games\Custom Game\game.exe][-windowed][-skipintro]' "$(launched_with)"
run_env custom-game launch-arguments >/dev/null
check "no arguments clears them" "" "$(run_env custom-game launch-arguments --show)"
run_env custom-game launch-arguments ' ' >/dev/null
check "arguments that are only a space start it with none" \
  '[C:\Games\Custom Game\game.exe]' "$(launched_with)"
run_env custom-game launch-arguments >/dev/null
printf 'script\n' > "$CUSTOM_C/Games/Custom Game/start.bat"
run_env custom-game program "$CUSTOM_C/Games/Custom Game/start.bat" >/dev/null
check "a script starts through cmd, called so brackets keep its quotes" \
  '[cmd.exe][/c][call][C:\Games\Custom Game\start.bat]' "$(launched_with)"
printf 'shortcut\n' > "$CUSTOM_C/Games/Custom Game/Game.lnk"
run_env custom-game program "$CUSTOM_C/Games/Custom Game/Game.lnk" >/dev/null
check "a shortcut is resolved by start" \
  '[start.exe][/wait][C:\Games\Custom Game\Game.lnk]' "$(launched_with)"

printf 'disc images\n'
new_fixture
# Games still ship as ISOs, and mounting one by hand to hunt for setup.exe is
# work the app can do.
check_true "mounts a disc image rather than handing it to Wine" \
  "$(grep -c 'run_iso_installer' "$FIXTURE_REPO/lib/steam.sh")"
check_true "recognises the usual image extensions" \
  "$(grep -c 'iso|\*.dmg|\*.img|\*.cdr' "$FIXTURE_REPO/lib/steam.sh")"
check_true "unmounts even when no installer is found" \
  "$(awk '/^run_iso_installer/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'detach_environment_disc')"
check_true "remembers a disc image for later launches" \
  "$(awk '/^run_iso_installer/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'remember_environment_disc')"
check_true "maps mounted media to Wine drive D" \
  "$(awk '/^mount_environment_disc/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'DOSDEVICES/d:')"
check_true "launch remounts the remembered disc" \
  "$(awk '/^  launch\)/,/^    ;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'mount_remembered_disc')"
check_true "direct game launch also remounts the disc" \
  "$(awk '/^play_game/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'mount_remembered_disc')"
plutil -replace 'GameBeyond Disc Image' -string '/tmp/game.iso' \
  "$ROOT/Environments/steam.app/Contents/Info.plist"
run disc eject >/dev/null
check "eject keeps the selected image" "/tmp/game.iso" \
  "$(plist_value 'GameBeyond Disc Image')"
run disc clear >/dev/null
check "clear forgets the selected image" "1" \
  "$(plist_value 'GameBeyond Disc Image' >/dev/null 2>&1 || echo 1)"
check_true "mount has a clear error when no image is selected" \
  "$(run disc mount | grep -c 'no CD/DVD image is selected')"

printf 'installer validation\n'
new_fixture
# An installer of your own starts from a folder inside the environment that
# mirrors its Mac folder, real folders holding links to the files, so one that
# unpacks beside itself or into a folder beside it lands in the environment,
# not in the Mac folder it was downloaded to.
mkdir -p "$ROOT/Downloads/Game Disc/Data/Maps"
printf 'MZ\n' > "$ROOT/Downloads/Game Disc/Setup.exe"
printf 'cab\n' > "$ROOT/Downloads/Game Disc/data1.cab"
printf 'map\n' > "$ROOT/Downloads/Game Disc/Data/Maps/one.map"
: > "$ROOT/Downloads/Game Disc/.DS_Store"
export GAMEBEYOND_TEST_LOG="$ROOT/installer.log"
export GAMEBEYOND_TEST_ARGV_LOG="$ROOT/installer.argv"
: > "$GAMEBEYOND_TEST_LOG"
run home-access off >/dev/null
INSTALLER_HOME="$ROOT/Environments/steam.app/Contents/drive_c/Games/steam Setup"
link_folder() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV="${2:-steam}" bash -c \
    'source "$1"; '"$1" _ "$FIXTURE_REPO/bin/gamebeyond"
}
mac_folder() { (cd "$ROOT/Downloads/Game Disc" && find . | sort | tr '\n' ' '); }
MAC_BEFORE=$(mac_folder)
check "names the folder after the environment, as its setup" "steam Setup" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"')"
# A repack installs to C:\Games\<title>, and the environment is named after
# the game: that folder is the installer's own, cleaned up wholesale when it
# fails, so no link may be in it.
check "leaves C:\\Games\\<name> to an installer that picks it" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/drive_c/Games/steam" ]] && echo 1 || echo 0)"
check "links the installer and the files beside it, at any depth" "./Data/Maps/one.map ./Setup.exe ./data1.cab" \
  "$(cd "$INSTALLER_HOME" && find . -type l | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "a folder beside it is a real folder, not a link to the Mac's" "./Data ./Data/Maps" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 -type d | sort | tr '\n' ' ' | sed 's/ $//')"
check "files in it read through" "map" "$(cat "$INSTALLER_HOME/Data/Maps/one.map")"
check "leaves out dot-files" "0" "$([[ -e "$INSTALLER_HOME/.DS_Store" ]] && echo 1 || echo 0)"
# What an installer writes, into its folder or one beside it.
mkdir "$INSTALLER_HOME/Unpacked"
printf 'save\n' > "$INSTALLER_HOME/Data/Maps/two.map"
check "a file written into a folder beside it stays in the environment" "$MAC_BEFORE" "$(mac_folder)"
link_folder clear_installer_folder
check "afterwards the links go and what was unpacked stays" "./Data/Maps/two.map" \
  "$(cd "$INSTALLER_HOME" && find . -type f -o -type l | sort | tr '\n' ' ' | sed 's/ $//')"
check "an empty folder the installer made stays too" "1" \
  "$([[ -d "$INSTALLER_HOME/Unpacked" ]] && echo 1 || echo 0)"
check "and so does no record" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/SharedSupport/installer-folder" ]] && echo 1 || echo 0)"
check "the Mac folder is as it was" "$MAC_BEFORE" "$(mac_folder)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
# A patch runs in the game an earlier installer unpacked there: the game's own
# folders, empty ones such as Saves too, are not the mirror's to remove.
mkdir -p "$INSTALLER_HOME/Saves" "$ROOT/Patch"
printf 'game\n' > "$INSTALLER_HOME/game.exe"
printf 'MZ\n' > "$ROOT/Patch/Patch.exe"
check "a patch runs in the game unpacked there" "steam Setup" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Patch"')"
link_folder clear_installer_folder
check "and leaves the game's folders as they were, empty ones too" "./Saves ./game.exe" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
# An older run linked into C:\Games\<name> itself, and a game was installed
# among the links: the next run clears those links by their record and keeps
# the game.
OLD_HOME="$ROOT/Environments/steam.app/Contents/drive_c/Games/steam"
mkdir -p "$OLD_HOME"
ln -s "$ROOT/Downloads/Game Disc/Setup.exe" "$OLD_HOME/Setup.exe"
printf 'game\n' > "$OLD_HOME/DS2.exe"
printf 'd Games\nd Games/steam\nl Games/steam/Setup.exe\n' \
  > "$ROOT/Environments/steam.app/Contents/SharedSupport/installer-folder"
check "a run after an older one gets the new folder" "steam Setup" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"')"
check "and the older one's links go, the game stays" "./DS2.exe" \
  "$(cd "$OLD_HOME" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
link_folder clear_installer_folder
check "the Mac folder is untouched by both" "$MAC_BEFORE" "$(mac_folder)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
# A mirrored folder swapped for a link to one outside: what the record names
# there now is not the mirror's, though it has the same names.
link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' >/dev/null
mkdir -p "$ROOT/Outside/Maps"
ln -s "$ROOT/elsewhere" "$ROOT/Outside/Maps/one.map"
rm -rf "$INSTALLER_HOME/Data"
ln -s "$ROOT/Outside" "$INSTALLER_HOME/Data"
link_folder clear_installer_folder
check "cleanup does not follow a mirrored folder swapped for a link" "./Maps ./Maps/one.map" \
  "$(cd "$ROOT/Outside" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "and still clears the rest" "0" "$([[ -L "$INSTALLER_HOME/Setup.exe" ]] && echo 1 || echo 0)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games" "$ROOT/Outside"
# A build that fails partway leaves nothing: here a folder of the game's that
# cannot be written to, after two links and a folder of its own are made.
mkdir -p "$INSTALLER_HOME/Data/Maps" "$ROOT/Downloads/Game Disc/Extras"
printf 'read\n' > "$ROOT/Downloads/Game Disc/Extras/readme.txt"
chmod 555 "$INSTALLER_HOME/Data/Maps"
FAILED_LINK=$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' 2>&1)
check "a build that fails says so, last" "error: could not prepare a folder for the installer in steam" \
  "$(tail -1 <<<"$FAILED_LINK")"
check "and undoes what it made" "./Data ./Data/Maps" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | sort | tr '\n' ' ' | sed 's/ $//')"
check "with no record left" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/SharedSupport/installer-folder" ]] && echo 1 || echo 0)"
chmod 755 "$INSTALLER_HOME/Data/Maps"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games" "$ROOT/Downloads/Game Disc/Extras"
# A folder beside the installer that cannot be read is left out, not fatal.
mkdir -p "$ROOT/Downloads/Game Disc/Locked"
chmod 000 "$ROOT/Downloads/Game Disc/Locked"
check "an unreadable folder beside it does not stop the mirror" "steam Setup" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"')"
check "and is left out" "0" "$([[ -e "$INSTALLER_HOME/Locked" ]] && echo 1 || echo 0)"
link_folder clear_installer_folder
chmod 755 "$ROOT/Downloads/Game Disc/Locked"
rmdir "$ROOT/Downloads/Game Disc/Locked"
# Too many entries: the files beside the installer only, said in one line.
LIMITED=$(GAMEBEYOND_TEST_MIRROR_LIMIT=3 link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' 2>&1)
check "a folder with too much in it is mirrored at its top only" "./Setup.exe ./data1.cab" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "and says so in one line" "1" "$(grep -c 'holds too much to mirror' <<<"$LIMITED")"
link_folder clear_installer_folder
# A home folder is too broad to walk at all.
mkdir -p "$ROOT/Home/Documents"
printf 'MZ\n' > "$ROOT/Home/Setup.exe"
printf 'private\n' > "$ROOT/Home/Documents/letter.txt"
HOME_LINK=$(HOME="$ROOT/Home" link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Home"' 2>&1)
check "an installer in the home folder gets only the files beside it" "./Setup.exe" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | tr '\n' ' ' | sed 's/ $//')"
check "said in one line" "1" "$(grep -c 'holds too much to mirror' <<<"$HOME_LINK")"
link_folder clear_installer_folder
# Never into GameBeyond's data or an environment, wherever it is kept: an
# installer beside the folder holding them sees neither.
OUTER=$(mktemp -d)
TMPDIRS+=("$OUTER")
OUTER_DATA="$OUTER/Support/GameBeyond"
make_fixture "$OUTER_DATA"
printf 'MZ\n' > "$OUTER/Setup.exe"
mkdir -p "$OUTER/Kept"
GAMEBEYOND_ROOT="$OUTER_DATA" GAMEBEYOND_DATA="$OUTER_DATA" GAMEBEYOND_ENV=rockstar \
  "$FIXTURE_REPO/bin/gamebeyond" create >/dev/null 2>&1
GAMEBEYOND_ROOT="$OUTER_DATA" GAMEBEYOND_DATA="$OUTER_DATA" GAMEBEYOND_ENV=rockstar \
  "$FIXTURE_REPO/bin/gamebeyond" move-env "$OUTER/Kept" >/dev/null 2>&1
GAMEBEYOND_ROOT="$OUTER_DATA" GAMEBEYOND_DATA="$OUTER_DATA" bash -c \
  'source "$1"; link_installer_folder "$2"' _ "$FIXTURE_REPO/bin/gamebeyond" "$OUTER" >/dev/null 2>&1
check "the mirror leaves out GameBeyond's data and every environment" "./Kept ./Setup.exe ./Support" \
  "$(cd "$OUTER_DATA/Environments/steam.app/Contents/drive_c/Games/steam Setup" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
# A self-extractor left its own setup.exe behind; the installer picked now is
# the one that must run, from a folder of its own.
mkdir -p "$INSTALLER_HOME"
printf 'old\n' > "$INSTALLER_HOME/setup.exe"
: > "$GAMEBEYOND_TEST_ARGV_LOG"
run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null
check "a leftover of the same name gets a folder of its own" \
  '[start][/d][C:\Games\steam Setup 2][/wait][C:\Games\steam Setup 2\Setup.exe]' "$(cat "$GAMEBEYOND_TEST_ARGV_LOG")"
check "which goes afterwards, leaving the leftover alone" "setup.exe" \
  "$(ls "$ROOT/Environments/steam.app/Contents/drive_c/Games/"*)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
: > "$GAMEBEYOND_TEST_LOG"
run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null
check_true "starts it from that folder, by its path there" \
  "$(grep -c 'start /d C:\\Games\\steam Setup /wait C:\\Games\\steam Setup\\Setup.exe' "$GAMEBEYOND_TEST_LOG")"
check "a setup program that unpacks nothing leaves no folder" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/drive_c/Games" ]] && echo 1 || echo 0)"
check "and nothing is written beside the installer" "$MAC_BEFORE" "$(mac_folder)"
INSTALL_STATUS=$(GAMEBEYOND_TEST_START_STATUS=3 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null; echo $?)
check "an installer that fails passes its exit status on" "3" "$INSTALL_STATUS"
check "and says so in words, after anything Windows printed" \
  "error: the installer ended with an error (code 3); if the game is installed all the same, choose what starts it" \
  "$(GAMEBEYOND_TEST_START_STATUS=3 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" 2>&1 | tail -1)"
# 3010 reaches Unix as its low byte, 194, as the fixture's exit does too.
INSTALL_STATUS=$(GAMEBEYOND_TEST_START_STATUS=3010 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null; echo $?)
check "one that only asks for a restart succeeds" "0" "$INSTALL_STATUS"
INSTALL_STATUS=$(GAMEBEYOND_TEST_START_STATUS=1641 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null; echo $?)
check "as does one that started a restart" "0" "$INSTALL_STATUS"
check "and its links still go" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/drive_c/Games" ]] && echo 1 || echo 0)"
# A name Windows keeps for a device, or one too long to build paths under,
# still makes a folder.
run new-env 'Con' >/dev/null
check "a name Windows keeps for a device is changed" "Game Con Setup" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' con)"
run new-env 'CONIN$' >/dev/null
run new-env 'Com0' >/dev/null
check "so is a console or port 0 name" "Game CONIN$ Setup Game Com0 Setup" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' conin) $(
     link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' com0)"
LONG_ID=$(run new-env "$(printf 'Longname%.0s' {1..40})" | tail -1)
LONG_FOLDER=$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' "$LONG_ID")
check_true "a long name is shortened" "$(( ${#LONG_FOLDER} == 64 ))"
check_true "and the installer is there" \
  "$([[ -L "$ROOT/Environments/$LONG_ID.app/Contents/drive_c/Games/$LONG_FOLDER/Setup.exe" ]] && echo 1)"
# A folder such as Downloads holds thousands of files.
mkdir -p "$ROOT/Busy"
(cd "$ROOT/Busy" && for number in $(seq 3000); do : > "file$number"; done)
printf 'MZ\n' > "$ROOT/Busy/Setup.exe"
# the time it took, in seconds; its own errors still to the terminal
LINK_SECONDS=$( { TIMEFORMAT=%R; time link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Busy"' >/dev/null 2>&3; } 3>&2 2>&1 )
check_true "links a 3000-file folder in under two seconds" \
  "$(awk -v seconds="$LINK_SECONDS" 'BEGIN { print (seconds != "" && seconds < 2) ? 1 : 0 }')"
link_folder clear_installer_folder
unset GAMEBEYOND_TEST_ARGV_LOG
unset GAMEBEYOND_TEST_LOG
new_fixture
# Handed anything that is not a readable file, Wine opens a file browser rather
# than reporting a problem: a stray window with no explanation.
check_true "rejects a missing installer" \
  "$(run run-installer /nope/missing.exe | grep -c 'error:')"
check_true "rejects a directory" "$(run run-installer "$ROOT" | grep -c 'error:')"
check_true "rejects an empty path" "$(run run-installer '' 2>&1 | grep -c 'error:')"
# A `while read` loop ends on a failing read, which clears the variables it was
# assigning; that emptied the installer path and produced exactly that window.
check_true "looks the installer up without a clearing read loop" \
  "$(grep -c 'read -r _ _ url file _ <' "$FIXTURE_REPO/lib/steam.sh")"

# A name of 0 is a name, not an empty one to replace with the id.
ZERO_WORK=$(mktemp -d)
TMPDIRS+=("$ZERO_WORK")
mkdir -p "$ZERO_WORK/source" "$ZERO_WORK/drive_c"
printf 'MZ\n' > "$ZERO_WORK/source/Setup.exe"
check "an environment named 0 gets a folder named 0" "0 Setup" \
  "$(/usr/bin/perl "$FIXTURE_REPO/lib/installer-folder.pl" "$ZERO_WORK/source" "$ZERO_WORK/drive_c/Games" \
       0 zero-id "$ZERO_WORK/record" "$ZERO_WORK/data" "$ZERO_WORK/environments" 100 2>/dev/null)"
check "a name with nothing usable still gets the id" "zero-id Setup" \
  "$(/usr/bin/perl "$FIXTURE_REPO/lib/installer-folder.pl" "$ZERO_WORK/source" "$ZERO_WORK/drive_c/Games" \
       '???' zero-id "$ZERO_WORK/record" "$ZERO_WORK/data" "$ZERO_WORK/environments" 100 2>/dev/null)"
