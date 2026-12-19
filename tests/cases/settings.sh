#!/bin/bash
# Desktop, Windows version, launch options, retina, the XP profile, msync and home access.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'desktop\n'
# A launcher keeps a fixed Windows desktop for its login and browser windows;
# a game of your own gets none, so it goes full screen at the Mac's resolution.
new_fixture
run_env mygame new-env 'My Game' >/dev/null
check "a game of your own starts with no Windows desktop" "off" \
  "$(run_env my-game status | awk '/^desktop/ {print $2}')"
check "a launcher starts with the fixed desktop" "1280x800" \
  "$(run status | awk '/^desktop/ {print $2}')"
check "a game of your own starts on DXVK for Direct3D 9-11" '{"d3d10":"dxvk","d3d11":"dxvk","d3d9":"dxvk"}' \
  "$(run_env my-game status --json | jq -cS .activeRenderers)"
# Steam's browser helper draws through D3D11/DXGI and stops responding under
# DXVK, so a launcher keeps WineD3D.
check "a launcher stays on WineD3D" "{}" \
  "$(run status --json | jq -cS .activeRenderers)"
desktop_for() {
  GAMEBEYOND_SCREEN="$1" bash -c 'source "$2"; default_desktop' _ "$1" "$FIXTURE_REPO/bin/gamebeyond"
}
check "fits 16:10 under a 16-inch MacBook's usable area" "1560x975" "$(desktop_for 1728x1003)"
check "is limited by width on a narrow screen" "1280x800" "$(desktop_for 1280x2000)"
check "falls back when the screen cannot be read" "1280x800" "$(desktop_for garbage)"
new_fixture
check "reports the configured size" "1280x800" "$(run status | awk '/^desktop/ {print $2}')"
run desktop 1920x1200 >/dev/null
check "sets a new size" "1920x1200" "$(run status | awk '/^desktop/ {print $2}')"
check "keeps explorer as the program" "/windows/explorer.exe" "$(plist_value 'Program Name and Path')"
check_true "keeps Steam's arguments" "$(plist_value 'Program Flags' | grep -c -- '-no-cef-sandbox')"
run desktop off >/dev/null
check "off reports off" "off" "$(run status | awk '/^desktop/ {print $2}')"
check_true "off runs Steam directly" \
  "$(plist_value 'Program Name and Path' | grep -ci 'Steam/Steam.exe')"
check_true "off keeps Steam's arguments" "$(plist_value 'Program Flags' | grep -c -- '-no-cef-sandbox')"
run desktop 1600x1000 >/dev/null
check "a size restores the desktop" "/windows/explorer.exe" "$(plist_value 'Program Name and Path')"
check_true "rejects a non-size" "$(run desktop nonsense | grep -c 'error:')"
check_true "rejects an implausible size" "$(run desktop 9x9 | grep -c 'error:')"
check "a rejected size changes nothing" "1600x1000" "$(run status | awk '/^desktop/ {print $2}')"

printf 'windows version\n'
new_fixture
check "defaults to Windows 10" "win10" "$(status_field windows)"
run windows win7 >/dev/null
check "reports the version it was set to" "win7" "$(status_field windows)"
# Setting it twice must not leave two Version entries behind.
run windows winxp >/dev/null
check "replaces rather than appends" "1" \
  "$(grep -c '"Version"=' "$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg")"
# Written aside and renamed over the hive, so a full disk or a crash leaves
# the old one whole: here no file may grow at all.
USER_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg"
chmod 600 "$USER_REG"
cp "$USER_REG" "$ROOT/user.reg.before"
(ulimit -f 0; run windows win7 >/dev/null 2>&1)
check_true "a hive that cannot be written is left whole" "$(cmp -s "$USER_REG" "$ROOT/user.reg.before" && echo 1)"
check "with nothing beside it" "0" "$(find "$(dirname "$USER_REG")" -maxdepth 1 -name '.*gamebeyond-new*' | grep -c .)"
run windows win7 >/dev/null
check "a hive keeps its mode" "600" "$(stat -f %Lp "$USER_REG")"
sleep 0 & wait "$!"
: > "$(dirname "$USER_REG")/.user.reg.gamebeyond-new.$!"
run windows win10 >/dev/null
check "a temporary a killed write left is cleared" "0" \
  "$(find "$(dirname "$USER_REG")" -maxdepth 1 -name '.*gamebeyond-new*' | grep -c .)"
mv "$USER_REG" "$ROOT/user.reg.real"
ln -s "$ROOT/user.reg.real" "$USER_REG"
run windows win81 >/dev/null
check_true "a linked hive stays linked and is written where it leads" \
  "$([[ -L "$USER_REG" ]] && grep -c '"Version"="win81"' "$ROOT/user.reg.real")"
rm "$USER_REG" && mv "$ROOT/user.reg.real" "$USER_REG"
# Registry keys ignore case: written into a header spelled otherwise, a value
# reads back.
printf '\n[Software\\\\Wine\\\\mac driver] 1788606174\n"RetinaMode"="n"\n' >> "$USER_REG"
run retina on >/dev/null
check "a value under a header in other case reads back" "on:1" \
  "$(status_field retina):$(grep -ci '^\[Software\\\\Wine\\\\Mac Driver\]' "$USER_REG")"
check_true "rejects a version Wine does not know" \
  "$(run windows win95 | grep -c 'error:')"

printf 'launch options\n'
new_fixture
check "a game has none by default" "" "$(run launch-options 620 --show)"
run launch-options 620 -vulkan -novid >/dev/null
check "keeps what was set" "-vulkan -novid" "$(run launch-options 620 --show)"
check "per game" "" "$(run launch-options 400 --show)"
run launch-options 620 >/dev/null
check "no options clears them" "" "$(run launch-options 620 --show)"
check_true "and removes the key" \
  "$(plist_value 'GameBeyond Launch Options 620' >/dev/null || echo 1)"
check_true "rejects an app id that is not a number" \
  "$(run launch-options abc -vulkan | grep -c 'error:')"
check_true "play passes them after -applaunch" \
  "$(awk '/^play_game\(\)/,/^}/' "$FIXTURE_REPO/lib/steam.sh" |
     grep -c 'applaunch "$appid" ${options\[@\]+"${options\[@\]}"}')"
# Play pressed while an install's Wine was still shutting down: the
# environment looked running, so Steam was not started, then it stopped.
check "play starts Steam once what was running has stopped" "launched once, then applaunch 400" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c '
    source "$1"; set +e
    ticks=0 launched=0
    require_wrapper() { :; }; mount_remembered_disc() { :; }; prepare_steam_ui() { :; }
    launch_options() { :; }; sleep() { ticks=$((ticks + 1)); }
    environment_running() { (( ticks < 2 || launched )); }
    steam_running() { (( launched )); }
    launch_gamebeyond() { launched=$((launched + 1)); }
    run_gamebeyond_wine() { printf "launched %s, then %s %s\n" "$([[ $launched == 1 ]] && echo once)" "${2#-}" "$3"; }
    STEAM_ROOT=$(mktemp -d); : > "$STEAM_ROOT/steam.exe"
    play_game 400 | grep "then"; rm -rf "$STEAM_ROOT"' _ "$FIXTURE_REPO/bin/gamebeyond")"

printf 'retina\n'
new_fixture
USER_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg"
check "is off for a new environment" "off" "$(status_field retina)"
run retina on >/dev/null
check "turns on" "on" "$(status_field retina)"
check_true "where the Mac driver reads it" \
  "$(awk '/^\[Software\\\\Wine\\\\Mac Driver\]/{f=1; next} /^\[/{f=0} f' "$USER_REG" |
     grep -c '^"RetinaMode"="y"$')"
run retina on >/dev/null
check "replaces rather than appends" "1" "$(grep -c '"RetinaMode"=' "$USER_REG")"
run retina off >/dev/null
check "turns off" "off" "$(status_field retina)"
check "leaves the Windows version alone" "win10" "$(status_field windows)"
check_true "rejects anything else" "$(run retina maybe | grep -c 'error:')"

printf 'legacy 32-bit Windows XP profile\n'
new_fixture
run new-env 'Legacy Game' --profile winxp32 >/dev/null
LEGACY32="$ROOT/Environments/legacy-game.app"
check "reports the winxp32 profile" "winxp32" \
  "$(run_env legacy-game status --json |
     jq -r .profile)"
check_true "seeds and preserves the 32-bit registry marker" \
  "$(grep -c '#arch=win32' "$LEGACY32/Contents/SharedSupport/prefix/system.reg")"
check_true "caches a separate base for the profile" \
  "$(grep -c '#arch=win32' "$ROOT/Environments/.base-winxp32.app/Contents/SharedSupport/prefix/system.reg")"
check "leaves the modern base untouched" "0" \
  "$(grep -c '#arch=win32' "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/system.reg")"
check "a winxp32 prefix hosts only 32-bit renderers" "[32]" \
  "$(run_env legacy-game renderers --json |
     jq -c .bitnesses)"
run new-env 'Other Legacy' --profile winxp32 >/dev/null
check_true "a second winxp32 environment clones the cached base rather than rebuilding it" \
  "$([[ -d "$ROOT/Environments/other-legacy.app" ]] && echo 1 || echo 0)"
check_true "rejects an unknown profile" \
  "$(run new-env 'Bad Profile' --profile win95 | grep -c 'error:')"

printf 'msync\n'
new_fixture
check "is on for a new environment" "true" "$(status_field msync)"
# the app's old switch wrote WINEMSYNC; an off left there no longer counts
plutil -replace WINEMSYNC -integer 0 "$ROOT/Environments/steam.app/Contents/Info.plist"
check "an off left by the app's old switch is on" "true" "$(status_field msync)"
run msync off >/dev/null
check "turns off" "false" "$(status_field msync)"
run msync on >/dev/null
check "turns back on" "true" "$(status_field msync)"
check_true "rejects anything else" "$(run msync maybe | grep -c 'error:')"

printf 'home folder access\n'
new_fixture
PROFILE="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/drive_c/users/tester"
# Wine links the profile's folders at the real ones when it creates the prefix,
# so a new environment must come up with them closed. The property-list keys
# the legacy launcher read mean nothing to our engine: writing them reported
# "off" while the whole home folder stayed readable.
check "a new environment comes up closed" "off" "$(status_field homeAccess)"
check_true "with real directories rather than links out of the prefix" \
  "$([[ -d "$PROFILE/Desktop" && ! -L "$PROFILE/Desktop" && \
       -d "$PROFILE/Documents" && ! -L "$PROFILE/Documents" ]] && echo 1 || echo 0)"
run home-access on >/dev/null
check "turning it on reports on" "on" "$(status_field homeAccess)"
check_true "and links an empty folder at the real one" \
  "$([[ -L "$PROFILE/Desktop" ]] && echo 1 || echo 0)"
run home-access off >/dev/null
check "turning it off reports off" "off" "$(status_field homeAccess)"
check_true "replaces the escaping links with directories inside the prefix" \
  "$([[ -d "$PROFILE/Desktop" && ! -L "$PROFILE/Desktop" ]] && echo 1 || echo 0)"
check_true "leaves the user's real folders alone" \
  "$([[ -d "$HOME/Desktop" && -d "$HOME/Documents" ]] && echo 1 || echo 0)"
# Files the prefix already holds must never be hidden behind a new link.
printf 'save\n' > "$PROFILE/Documents/save.dat"
run home-access on >/dev/null
check "keeps a folder that has contents" "save" "$(cat "$PROFILE/Documents/save.dat")"
check_true "and does not link over it" \
  "$([[ ! -L "$PROFILE/Documents" ]] && echo 1 || echo 0)"
# Z: maps the whole filesystem, so it is as open as the profile links were:
# closed means gone too.
DRIVES="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/dosdevices"
run home-access off >/dev/null
check_true "off drops Wine's root drive" "$([[ ! -e "$DRIVES/z:" ]] && echo 1 || echo 0)"
check_true "and keeps C:" "$([[ -L "$DRIVES/c:" ]] && echo 1 || echo 0)"
run home-access on >/dev/null
check "on brings the root drive back" "/" "$(readlink "$DRIVES/z:")"
run home-access off >/dev/null
ln -sfn "$ROOT" "$DRIVES/z:"
run home-access off >/dev/null
check_true "a Z: someone pointed elsewhere is left alone" \
  "$([[ -L "$DRIVES/z:" ]] && echo 1 || echo 0)"
rm -f "$DRIVES/z:"
check_true "winetricks gets the root drive back only while it runs" \
  "$(awk '/^run_winetricks\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -c 'apply_root_drive on\|apply_root_drive off' | grep -c '^2$')"
check_true "rejects anything but on or off" "$(run home-access maybe | grep -c 'error:')"
# Fonts get a drive: without one Wine records them by a path no .NET window
# can read (\??\unix\...).
rm -f "$DRIVES/f:"
run tool winecfg >/dev/null 2>&1
check "a Wine start maps the Mac's fonts as F:" "/System/Library/Fonts" "$(readlink "$DRIVES/f:")"
ln -sfn "$ROOT" "$DRIVES/f:"
run tool winecfg >/dev/null 2>&1
check "an F: someone pointed elsewhere is left alone" "$ROOT" "$(readlink "$DRIVES/f:")"
rm -f "$DRIVES/f:"
# Applied after the prefix exists, not before: earlier there are no profile
# folders to act on, and the environment came up exposing the home folder.
check_true "is applied after the prefix is initialised" \
  "$(awk '/^build_base_env/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -n 'wineboot --init\|set_home_access off' | tail -1 | grep -c 'set_home_access')"
