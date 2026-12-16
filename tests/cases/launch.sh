#!/bin/bash
# Launching a launcher, the repairs that run before it, and play-title.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'launch\n'
new_fixture
make_steam_cef "$ROOT"
export GAMEBEYOND_TEST_LOG="$ROOT/launch.log"
: > "$GAMEBEYOND_TEST_LOG"
LAUNCH_START=$(date +%s)
LAUNCH_OUT=$(run launch)
wait_until 2 grep -qs 'explorer.exe' "$GAMEBEYOND_TEST_LOG"
check "launches without error" "0" "$(grep -c 'error:' <<<"$LAUNCH_OUT")"
check_true "detaches rather than holding the command pipe open" \
  "$(( $(date +%s) - LAUNCH_START < 3 ? 1 : 0 ))"
check_true "rebuilds the launch argv without eval and uses our engine" \
  "$(grep -c 'explorer.exe /desktop=GameBeyond,1280x800 C:\\Program Files (x86)\\Steam\\steam.exe' \
      "$GAMEBEYOND_TEST_LOG")"
check_true "hands the engine its own prefix and library environment" \
  "$([ "$(grep -c "$ROOT/Environments/steam.app/Contents/SharedSupport/prefix" \
          "$GAMEBEYOND_TEST_LOG")" = 1 ] && \
      [ "$(grep -c 'gamebeyond-engine/lib' "$GAMEBEYOND_TEST_LOG")" = 1 ] && echo 1 || echo 0)"
check_true "applies the Steam UI repair for Steam" \
  "$(grep -c 'Steam UI compatibility fix' <<<"$LAUNCH_OUT")"
check_true "dispatches launcher repairs only to their matching clients" \
  "$([ "$(awk '/^  launch\)/,/^    ;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'steam) prepare_steam_ui')" = 1 ] && \
      [ "$(awk '/^  launch\)/,/^    ;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'rockstar) prepare_rockstar_launch')" = 1 ] && echo 1 || echo 0)"
# Launching a singleton again is also the restore-window path used by the app.
# It must send the executable to the existing Wine session without creating a
# second virtual desktop, which leaves Chromium launchers waiting forever for
# a window on the wrong desktop.
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/server.pid"
"$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
  --serve >/dev/null 2>&1 &
wait_until 2 test -s "$GAMEBEYOND_TEST_SERVER_PID"
: > "$GAMEBEYOND_TEST_LOG"
run launch >/dev/null
wait_until 2 grep -qs 'Steam\\steam.exe' "$GAMEBEYOND_TEST_LOG"
check "a running environment reuses its existing virtual desktop" "0" \
  "$(grep -c 'explorer.exe /desktop=' "$GAMEBEYOND_TEST_LOG")"
check_true "and sends the launcher executable to that Wine session" \
  "$(grep -c 'C:\\Program Files (x86)\\Steam\\steam.exe' "$GAMEBEYOND_TEST_LOG")"
run stop >/dev/null
unset GAMEBEYOND_TEST_SERVER_PID
# A leftover renderer flag from an older environment must not stop a launch:
# the preflight that reapplied it aborted before Wine ever started.
plutil -insert D9VK -integer 1 "$ROOT/Environments/steam.app/Contents/Info.plist"
: > "$GAMEBEYOND_TEST_LOG"
LAUNCH_OUT=$(run launch)
wait_until 2 grep -qs 'explorer.exe' "$GAMEBEYOND_TEST_LOG"
check "a stale renderer flag does not abort launch" "0" "$(grep -c 'error:' <<<"$LAUNCH_OUT")"
check_true "the engine still starts" "$(grep -c 'explorer.exe' "$GAMEBEYOND_TEST_LOG")"

# Rockstar launches its Chromium UI through SocialClubHelper rather than the
# launcher command line. Preserve that vendor binary and put our flag-injecting
# shim in its place; repeat the operation to prove an updater is self-healed.
new_fixture
run_env rockstar create >/dev/null
make_rockstar_cef "$ROOT"
: > "$GAMEBEYOND_TEST_LOG"
LAUNCH_OUT=$(run_env rockstar launch)
ROCKSTAR_SOCIAL="$ROOT/Environments/rockstar.app/Contents/drive_c/Program Files/Rockstar Games/Social Club"
check_true "applies the Rockstar sign-in repair before launch" \
  "$(grep -c 'Rockstar sign-in compatibility fix' <<<"$LAUNCH_OUT")"
check "preserves Rockstar's original Chromium helper" "vendor-v1" \
  "$(dd if="$ROCKSTAR_SOCIAL/SocialClubHelper_real.exe" bs=1 skip=2 count=9 2>/dev/null)"
check_true "preserves Rockstar's original Chromium library" \
  "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll.gamebeyond-original")"
check "disables Rockstar's broken legacy GL switch" "0|1" \
  "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll")|$(grep -c 'xse-gl' "$ROCKSTAR_SOCIAL/libcef.dll")"
check_true "installs the dedicated Rockstar shim" \
  "$(cmp -s "$ROOT/compat/socialclubhelper-wrapper.exe" \
      "$ROCKSTAR_SOCIAL/SocialClubHelper.exe" && echo 1 || echo 0)"
LAUNCH_OUT=$(run_env rockstar launch)
check "leaves an already installed Rockstar shim untouched" "0" \
  "$(grep -c 'Rockstar sign-in compatibility fix' <<<"$LAUNCH_OUT")"
# macOS refuses writes into a bundle for a moment after a program in it starts
wait_until 10 touch "$ROCKSTAR_SOCIAL/SocialClubHelper.exe" 2>/dev/null
dd if=/dev/zero bs=1024 count=600 of="$ROCKSTAR_SOCIAL/SocialClubHelper.exe" 2>/dev/null
printf 'MZvendor-v2' | dd of="$ROCKSTAR_SOCIAL/SocialClubHelper.exe" conv=notrunc 2>/dev/null
printf 'MZ updated Chromium switch: use-gl\n' > "$ROCKSTAR_SOCIAL/libcef.dll"
run_env rockstar launch >/dev/null
check "preserves an updated Rockstar helper on the next launch" "vendor-v2" \
  "$(dd if="$ROCKSTAR_SOCIAL/SocialClubHelper_real.exe" bs=1 skip=2 count=9 2>/dev/null)"
check_true "reinstalls the shim after Rockstar updates itself" \
  "$(cmp -s "$ROOT/compat/socialclubhelper-wrapper.exe" \
      "$ROCKSTAR_SOCIAL/SocialClubHelper.exe" && echo 1 || echo 0)"
# Play while Rockstar still runs from before its update: the repair used to be
# skipped, leaving only Dock icons. Stubs stand in for a running environment.
rockstar_launch_with() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=rockstar bash -c '
    source "$1"; game="$2"
    environment_running() { [[ ! -f "$ROOT/stopped" ]]; }
    stop_environment() { : > "$ROOT/stopped"; echo STOPPED; }
    rockstar_game_running() { [[ "$game" == yes ]]; }
    prepare_rockstar_launch' _ "$FIXTURE_REPO/bin/gamebeyond" "$1"
}
printf 'MZvendor-v3' | dd of="$ROCKSTAR_SOCIAL/SocialClubHelper.exe" conv=notrunc 2>/dev/null
cp "$ROCKSTAR_SOCIAL/libcef.dll.gamebeyond-original" "$ROCKSTAR_SOCIAL/libcef.dll"
rm -f "$ROOT/stopped"
ROCKSTAR_OUT=$(ROOT="$ROOT" rockstar_launch_with yes)
check "never restarts Rockstar under a running game" "0" "$(grep -c STOPPED <<<"$ROCKSTAR_OUT")"
check "and leaves the files for the next start" "1" "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll")"
ROCKSTAR_OUT=$(ROOT="$ROOT" rockstar_launch_with no)
check "restarts a launcher left without its repair" "1" "$(grep -c STOPPED <<<"$ROCKSTAR_OUT")"
check_true "then repairs it" "$(grep -c 'xse-gl' "$ROCKSTAR_SOCIAL/libcef.dll")"
rm -f "$ROOT/stopped"
ROCKSTAR_OUT=$(ROOT="$ROOT" rockstar_launch_with no)
check "leaves a repaired launcher running" "0" "$(grep -c STOPPED <<<"$ROCKSTAR_OUT")"
rm -f "$ROOT/stopped"
check_true "repair-ui repairs Rockstar too" \
  "$(awk '/^  repair-ui\)/,/;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'prepare_rockstar_ui')"
check_true "reapplies the Chromium patch after Rockstar updates itself" \
  "$([ "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll")" = 0 ] && \
      [ "$(grep -c 'xse-gl' "$ROCKSTAR_SOCIAL/libcef.dll")" = 1 ] && echo 1 || echo 0)"
check_true "uses CrossOver's proven in-process ANGLE SwiftShader route" \
  "$([ "$(grep -c -- '--in-process-gpu' "$FIXTURE_REPO/compat/socialclubhelper-wrapper.c")" = 1 ] && \
      [ "$(grep -c -- '--use-gl=angle --use-angle=swiftshader' "$FIXTURE_REPO/compat/socialclubhelper-wrapper.c")" = 1 ] && echo 1 || echo 0)"

# A title starts through the launcher, its folder one argument however many
# words it has; a launcher that is not there starts nothing.
export GAMEBEYOND_TEST_ARGV_LOG="$ROOT/play-title.argv"
: > "$GAMEBEYOND_TEST_ARGV_LOG"
TITLE_OUT=$(run_env rockstar play-title 'Red Dead Redemption 2')
wait_until 2 grep -qs 'launchTitleInFolder' "$GAMEBEYOND_TEST_ARGV_LOG"
check_true "play-title hands the launcher the folder as one argument" \
  "$(grep -c 'Launcher\\Launcher.exe\]\[-launchTitleInFolder\]\[Red Dead Redemption 2\]$' "$GAMEBEYOND_TEST_ARGV_LOG")"
rm "$ROOT/Environments/rockstar.app/Contents/drive_c/Program Files/Rockstar Games/Launcher/Launcher.exe"
TITLE_OUT=$(run_env rockstar play-title 'Red Dead Redemption 2')
check_true "play-title refuses a launcher that is not installed" \
  "$(grep -c 'error: launch executable is missing' <<<"$TITLE_OUT")"
check "and does not claim to start it" "0" "$(grep -c 'Starting' <<<"$TITLE_OUT")"
unset GAMEBEYOND_TEST_ARGV_LOG

# GOG Galaxy installs to Program Files, not (x86), and its Chromium aborts
# unless its own setting turns GPU compositing off; GOG may rewrite that file.
new_fixture
run_env gog create >/dev/null
GOG_DRIVE="$ROOT/Environments/gog.app/Contents/drive_c"
mkdir -p "$GOG_DRIVE/Program Files/GOG Galaxy" "$GOG_DRIVE/ProgramData/GOG.com/Galaxy"
printf 'MZ' > "$GOG_DRIVE/Program Files/GOG Galaxy/GalaxyClient.exe"
GOG_CONFIG="$GOG_DRIVE/ProgramData/GOG.com/Galaxy/config.json"
printf '{"libraryPath": "C:\\\\Games"}\n' > "$GOG_CONFIG"
check "GOG Galaxy counts as installed in Program Files" "gog|GOG Galaxy|installed" \
  "$(run clients | grep '^gog|')"
export GAMEBEYOND_TEST_LOG="$ROOT/gog.log"
: > "$GAMEBEYOND_TEST_LOG"
run_env gog launch >/dev/null
wait_until 2 grep -qs 'GalaxyClient.exe' "$GAMEBEYOND_TEST_LOG"
check_true "launches GOG Galaxy itself" \
  "$(grep -c 'C:\\Program Files\\GOG Galaxy\\GalaxyClient.exe' "$GAMEBEYOND_TEST_LOG")"
check "turns GOG's GPU compositing off in its own setting" \
  '--disable-gpu --disable-gpu-compositing --disable-renderer-accessibility' \
  "$(/usr/bin/jq -r '.chromiumClientAppArguments | keys | join(" ")' "$GOG_CONFIG")"
check "keeps GOG's other settings" 'C:\Games' "$(/usr/bin/jq -r .libraryPath "$GOG_CONFIG")"
run_env gog stop >/dev/null
printf '{"libraryPath": "C:\\\\Games"}\n' > "$GOG_CONFIG"
run_env gog launch >/dev/null
check "sets it again after GOG rewrote its settings" "1" \
  "$(/usr/bin/jq '.chromiumClientAppArguments | has("--disable-gpu")' "$GOG_CONFIG" | grep -c true)"
run_env gog stop >/dev/null
