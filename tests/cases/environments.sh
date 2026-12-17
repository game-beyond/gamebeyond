#!/bin/bash
# Making, listing, naming, renaming and removing environments.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'fresh environments\n'
new_fixture
check_true "create refuses when no engine is staged" \
  "$(rm -rf "$ROOT/Engines"; run_env unstaged create | grep -c 'not staged')"
make_engine_source "$ROOT/engine-source"
run engine-stage "$ROOT/engine-source" >/dev/null
run_env fresh create >/dev/null
FRESH="$ROOT/Environments/fresh.app"
check_true "creates an environment with our engine and an initialised prefix" \
  "$([[ -x "$FRESH/Contents/SharedSupport/gamebeyond-engine/bin/wine" && \
       -d "$FRESH/Contents/SharedSupport/prefix/drive_c/windows" ]] && echo 1 || echo 0)"
# The point of the engine-only rule: nothing a previous generation needed is
# generated any more, so there is no second engine to fall back to.
check_true "carries no legacy launcher, engine or renderer payload" \
  "$([[ ! -e "$FRESH/Contents/MacOS/Sikarugir" && \
       ! -e "$FRESH/Contents/SharedSupport/wine" && \
       ! -e "$FRESH/Contents/Frameworks" ]] && echo 1 || echo 0)"
check "records our engine as the runner" "gamebeyond" \
  "$(plutil -extract 'GameBeyond Runner' raw "$FRESH/Contents/Info.plist")"
check_true "writes no renderer-selection keys" \
  "$([[ -z "$(plutil -extract D3DMETAL raw "$FRESH/Contents/Info.plist" 2>/dev/null)" && \
       -z "$(plutil -extract D9VK raw "$FRESH/Contents/Info.plist" 2>/dev/null)" ]] && echo 1 || echo 0)"
check_true "flushes and validates the base prefix before cloning" \
  "$([[ -s "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/system.reg" && \
       -s "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/user.reg" && \
       -s "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/userdef.reg" ]] && echo 1 || echo 0)"
check_true "turns off Wine's crash box in every environment" \
  "$(grep -c '^"ShowCrashDialog"=dword:00000000' "$FRESH/Contents/SharedSupport/prefix/user.reg")"
check_true "clones rather than copying, where the filesystem can" \
  "$(grep -c 'cp -c -R' "$FIXTURE_REPO/bin/gamebeyond")"
check_true "and falls back for filesystems that cannot clone" \
  "$(grep -c 'ditto' "$FIXTURE_REPO/bin/gamebeyond")"
check_true "refuses to overwrite an environment that exists" \
  "$(run_env fresh create | grep -c 'refusing to overwrite')"

printf 'environments an older version created\n'
new_fixture
make_legacy_environment "$ROOT" oldgame 'Old Game'
LEGACY="$ROOT/Environments/oldgame.app"
# Recognising and removing one is supported. Running it is not: both of its
# executables fail loudly, so "LEGACY … RAN" in any output is a defect.
check_true "lists it beside supported environments" \
  "$(run environments | grep -c '^oldgame|Old Game|')"
check "reports it as unsupported" "false" "$(run_env oldgame status --json |
  jq -r .supported)"
check_true "says so in the human report" \
  "$(run_env oldgame status | grep -c 'created by an older version')"
check "reports supported environments as supported" "true" "$(status_field supported)"
LEGACY_OUTPUT=$(
  run_env oldgame launch
  run_env oldgame tool winecfg
  run_env oldgame component corefonts
  run_env oldgame windows win7
  run_env oldgame msync off
  run_env oldgame home-access on
  run_env oldgame repair-ui
  run_env oldgame play 620
  run_env oldgame games
  run_env oldgame logs
  run_env oldgame desktop 1600x1000
)
check "never runs the engine it shipped with" "0" \
  "$(grep -c 'LEGACY LAUNCHER RAN\|LEGACY WINE RAN' <<<"$LEGACY_OUTPUT")"
check "refuses every command that would act on it" "11" \
  "$(grep -c 'no longer supported' <<<"$LEGACY_OUTPUT")"
check_true "leaves its files untouched" \
  "$([[ -x "$LEGACY/Contents/MacOS/Sikarugir" ]] && echo 1 || echo 0)"
# Removal is the whole point of still recognising one, and it must go through
# the same stop-first path as any other environment.
check_true "stops without executing anything of its own" \
  "$(run_env oldgame stop | grep -c 'Stopped oldgame')"
check_true "removes it" "$(run_env oldgame remove-env oldgame | grep -c 'Old Game removed')"
check "and it is gone" "0" "$([[ -e "$LEGACY" ]] && echo 1 || echo 0)"

printf 'removing any environment\n'
new_fixture
# Every environment goes through one flow, including the predefined ones: a
# client that cannot be removed from the app is a client that cannot be fixed.
check_true "removes a predefined client environment" \
  "$(run remove-env steam | grep -c 'Steam removed')"
run_env ubisoft create >/dev/null
check_true "removes another predefined client environment" \
  "$(run_env ubisoft remove-env ubisoft | grep -c 'removed')"
run_env rockstar create >/dev/null
check_true "removes Rockstar, which once had a bottle of its own" \
  "$(run_env rockstar remove-env rockstar | grep -c 'removed')"
run new-env 'Diablo II' >/dev/null
check_true "removes a custom environment" \
  "$(run remove-env diablo-ii | grep -c 'removed')"
check_true "rejects traversal as an environment id" \
  "$(run remove-env '../steam' | grep -c 'error:')"
check_true "refuses to remove a missing environment" \
  "$(run remove-env nothing-here | grep -c 'error:')"
# The base is a by-product, not an environment: it must never be listed or
# removable through the environment id.
mkdir -p "$ROOT/Environments/.base.app"
check "the base is not listed as an environment" "0" \
  "$(run environments | grep -c 'base')"
check_true "the base is not reachable as an environment id" \
  "$(run remove-env .base | grep -c 'error:')"

printf 'renaming\n'
new_fixture
run_env mygame new-env 'My Game' >/dev/null
run_env my-game rename-env 'Diablo II' >/dev/null
check_true "a renamed environment lists under its new name, same id" \
  "$(run environments | grep -c '^my-game|Diablo II|')"
run rename-env 'Valve Stuff' >/dev/null
check_true "a launcher can be renamed too" "$(run environments | grep -c '^steam|Valve Stuff|')"
check_true "rejects an unusable name" "$(run rename-env '***' | grep -c 'error:')"
check_true "rejects a bar, which the app reads as a field" \
  "$(run rename-env 'Tom | Jerry' | grep -c 'error:')"
# Cut to 40 characters, then trimmed: an id ending in a dash is refused by
# the listing and by remove-env, so it could be neither seen nor removed.
FORTY=$(printf 'a%.0s' {1..39})
check "an id cut to 40 characters does not end in a dash" "$FORTY" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; environment_id "$2"' _ \
     "$FIXTURE_REPO/bin/gamebeyond" "$FORTY b")"
check "other characters become one dash, none at either end" "hello-world-2" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; environment_id "$2"' _ \
     "$FIXTURE_REPO/bin/gamebeyond" '--Hello, World! 2--')"
check "a game with such a name gets that id" "$FORTY" "$(run new-env "$FORTY b" | tail -1)"
check_true "it lists" "$(run environments | grep -c "^$FORTY|$FORTY b|")"
check_true "and can be removed" "$(run remove-env "$FORTY" | grep -c 'removed')"

printf 'environment leftovers\n'
new_fixture
LEFTOVER="$ROOT/Environments/rockstar.app"
# The app's status poll can write an icon into an environment mid-removal,
# leaving a folder that is not an environment. It must not pass for one.
mkdir -p "$LEFTOVER/Contents/Resources" && printf 'icon\n' > "$LEFTOVER/Contents/Resources/GameIcon.ico"
GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=rockstar bash -c \
  'source "$1"; ensure_environment' _ "$FIXTURE_REPO/bin/gamebeyond" >/dev/null 2>&1
check_true "a leftover folder becomes a real environment" \
  "$([[ -f "$LEFTOVER/Contents/Info.plist" ]] && echo 1 || echo 0)"
check_true "without the debris" \
  "$([[ ! -e "$LEFTOVER/Contents/Resources/GameIcon.ico" ]] && echo 1 || echo 0)"
run remove-env rockstar >/dev/null
check_true "removal leaves nothing behind" \
  "$([[ -z "$(ls -A "$ROOT/Environments" | grep -i rockstar)" ]] && echo 1 || echo 0)"

printf 'client environments\n'
new_fixture
CLIENTS=$(run clients)
check_true "lists clients as id|name|state" "$(grep -c '^steam|Steam|' <<<"$CLIENTS")"
check "lists clients alphabetically by name" "$(cut -d'|' -f2 <<<"$CLIENTS" | sort -f)" \
  "$(cut -d'|' -f2 <<<"$CLIENTS")"
check "reports a client with no environment as available" "available" \
  "$(grep '^rockstar|' <<<"$CLIENTS" | cut -d'|' -f3)"
check "reports a client present in its environment as installed" "installed" \
  "$(grep '^steam|' <<<"$CLIENTS" | cut -d'|' -f3)"
check_true "Battle.net targets the installed client rather than its updater stub" \
  "$(awk -F'|' '$1 == "battlenet" { print $5 }' < <(bash -c 'source "$0"; client_catalog' "$FIXTURE_REPO/bin/gamebeyond") |
     grep -c 'Battle.net/Battle.net.exe$')"
check "Battle.net draws its browser in process with SwiftShader" \
  "--disable-gpu-compositing --from-launcher --in-process-gpu --use-gl=swiftshader" \
  "$(bash -c 'source "$0"; client_launch_flags battlenet' "$FIXTURE_REPO/bin/gamebeyond")"
check "Battle.net's Wine simulates copy-on-write pages" "1" \
  "$(bash -c 'source "$0"; ENV_ID=battlenet; client_environment; printf %s "$WINE_SIMULATE_WRITECOPY"' "$FIXTURE_REPO/bin/gamebeyond")"
check "no other client's does" "" \
  "$(bash -c 'source "$0"; ENV_ID=steam; client_environment; printf %s "${WINE_SIMULATE_WRITECOPY:-}"' "$FIXTURE_REPO/bin/gamebeyond")"
ea_drawing() {
  bash -c 'source "$0"; ENV_ID="$1"; STEAM_ROOT="$2"; WRAPPER="$2/wrapper"; client_environment
    printf %s "${ANGLE_DEFAULT_PLATFORM:-} ${GAMEBEYOND_APPEND_SWITCHES:-}"' "$FIXTURE_REPO/bin/gamebeyond" "$1" "$ROOT/ea steam"
}
EA_DRAWING='swiftshader EADesktop.exe=--in-process-gpu --disable-gpu --disable-gpu-compositing'
check "the EA app draws its window in software" "$EA_DRAWING" "$(ea_drawing ea)"
check "a Steam without EA games is left alone" " " "$(ea_drawing steam)"
mkdir -p "$ROOT/ea steam/steamapps/common/Mass Effect"
: > "$ROOT/ea steam/steamapps/common/Mass Effect/EAappInstaller_installScript.vdf"
check "one with a game that brings the EA app draws it so too" "$EA_DRAWING" "$(ea_drawing steam)"
rm -r "$ROOT/ea steam/steamapps"
mkdir -p "$ROOT/ea steam/wrapper/Contents/SharedSupport/prefix/drive_c/Program Files/Electronic Arts/EA Desktop"
check "and one with the EA app already installed" "$EA_DRAWING" "$(ea_drawing steam)"
# Exercise the real command path too: catalog lookup must replace a stale or
# default target, persist the flag through desktop settings, and pass it to
# Wine without inheriting Steam's unrelated Chromium workarounds.
run_env battlenet create >/dev/null
BATTLENET="$ROOT/Environments/battlenet.app"
mkdir -p "$BATTLENET/Contents/drive_c/Program Files (x86)/Battle.net"
: > "$BATTLENET/Contents/drive_c/Program Files (x86)/Battle.net/Battle.net.exe"
export GAMEBEYOND_TEST_LOG="$ROOT/battlenet-launch.log"
: > "$GAMEBEYOND_TEST_LOG"
run_env battlenet launch >/dev/null
wait_until 2 grep -qs 'Battle.net.exe' "$GAMEBEYOND_TEST_LOG"
check_true "Battle.net launch uses its real client with the CEF GPU workaround" \
  "$(grep -c 'Battle.net\\Battle.net.exe --disable-gpu' "$GAMEBEYOND_TEST_LOG")"
check "Battle.net launch does not inherit Steam-only flags" "0" \
  "$(grep -c -- '-no-cef-sandbox\|-cef-single-process\|-noverifyfiles' "$GAMEBEYOND_TEST_LOG")"
run_env battlenet desktop off >/dev/null
check "desktop off preserves Battle.net's client flag" \
  "--disable-gpu-compositing --from-launcher --in-process-gpu --use-gl=swiftshader" \
  "$(plutil -extract 'Program Flags' raw "$BATTLENET/Contents/Info.plist")"
run_env battlenet desktop 1600x900 >/dev/null
check_true "a desktop size preserves Battle.net's client flag" \
  "$(plutil -extract 'Program Flags' raw "$BATTLENET/Contents/Info.plist" | grep -c -- '--use-gl=swiftshader$')"
run_env battlenet remove-env battlenet >/dev/null
# EA links EA Desktop\EA Desktop to its versioned folder; Wine keeps that link
# as a folder named "EA Desktop?" carrying the reparse data.
run_env ea create >/dev/null
check "a new launcher environment inherits nothing of Steam" "0" \
  "$(plutil -extract "Program Flags" raw "$ROOT/Environments/ea.app/Contents/Info.plist" | grep -ci steam)"
EA_DESKTOP="$ROOT/Environments/ea.app/Contents/drive_c/Program Files/Electronic Arts/EA Desktop"
mkdir -p "$EA_DESKTOP/13.1/EA Desktop" "$EA_DESKTOP/EA Desktop?"
: > "$EA_DESKTOP/13.1/EA Desktop/EADesktop.exe"
xattr -wx user.WINEREPARSE "$(perl -MEncode -e '
  my $target = encode("UTF-16LE", "13.1\\EA Desktop"); my $length = length $target;
  print unpack("H*", pack("V v v v v v v V", 0xA000000C, 12 + 2 * $length, 0,
    0, $length, $length, $length, 1) . $target . $target)')" "$EA_DESKTOP/EA Desktop?"
check "a client behind a Wine symbolic link counts as installed" "installed" \
  "$(run clients | grep '^ea|' | cut -d'|' -f3)"
export GAMEBEYOND_TEST_LOG="$ROOT/ea-launch.log"
: > "$GAMEBEYOND_TEST_LOG"
run_env ea launch >/dev/null
wait_until 2 grep -qs 'EADesktop.exe' "$GAMEBEYOND_TEST_LOG"
check_true "EA launches through the link's target, its browser GPU off" \
  "$(grep -c 'EA Desktop\\13.1\\EA Desktop\\EADesktop.exe --disable-gpu' "$GAMEBEYOND_TEST_LOG")"
run_env ea remove-env ea >/dev/null
# An interrupted install leaves an environment with nothing in it. That must
# not count as installed, and must not be thrown away either. Rockstar's
# installer unpacks its support files and only then fetches the launcher, so
# hide the executable rather than the directory to reproduce it.
mv "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/steam.exe" \
   "$ROOT/Environments/steam.app/Contents/drive_c/steam.exe.hidden"
check "a populated directory with no launcher is incomplete" "incomplete" \
  "$(run clients | grep '^steam|' | cut -d'|' -f3)"
check_true "keeps the incomplete environment" \
  "$([[ -d "$ROOT/Environments/steam.app" ]] && echo 1 || echo 0)"
check "still lists it as an environment" "steam" \
  "$(run environments | head -1 | cut -d'|' -f1)"
mv "$ROOT/Environments/steam.app/Contents/drive_c/steam.exe.hidden" \
   "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/steam.exe"
check "recovers once the client is present again" "installed" \
  "$(run clients | grep '^steam|' | cut -d'|' -f3)"
check_true "refuses to remove a client that is not installed" \
  "$(run remove-client rockstar | grep -c 'error:')"
check_true "refuses an unknown client" "$(run remove-client nope | grep -c 'error:')"
mkdir -p "$ROOT/Environments/"$'bad\nid.app'
check "hides malformed environment directory names" "0" \
  "$(run environments | grep -c 'bad')"

printf 'named environments\n'
new_fixture
# The fixture's Steam executable is empty: playable, but carrying no icon.
check "lists environments as id|name|state|icon|lastPlayed|playable" "steam|Steam|stopped|||yes" \
  "$(run environments | head -1)"
check "the Steam UI fix is found in whichever cef folder Steam uses" "true" \
  "$(mkdir -p "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64" &&
     : > "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64/steamwebhelper_real.exe" &&
     status_field steamUIFix)"
check_true "the icon extractor refuses a non-executable without leaving a file" \
  "$(/usr/bin/perl "$FIXTURE_REPO/lib/pe-icon.pl" "$ROOT/Environments/steam.app/Contents/Info.plist" "$ROOT/no.ico" 2>/dev/null; \
     [[ $? -ne 0 && ! -e "$ROOT/no.ico" ]] && echo 1 || echo 0)"
check_true "refuses a name with nothing usable in it" \
  "$(run new-env '///' | grep -c 'error:')"
check_true "refuses a name that clashes with a known client" \
  "$(run new-env 'Steam' | grep -c 'error:')"
# Names are typed by people; the directory has to be something else.
check "flattens a typed name into an id" "diablo-ii-resurrected" \
  "$(bash -c 'source "$0"; environment_id "Diablo II: Resurrected"' "$FIXTURE_REPO/bin/gamebeyond")"
# Byte by byte in ASCII, as the app does: under a UTF-8 locale tr would
# lowercase İ to i and the Kelvin sign to k, and the two would disagree.
check "a capital outside ASCII is a separator, whatever the locale" "stanbul-elvin" \
  "$(LC_ALL=en_US.UTF-8 bash -c 'source "$0"; environment_id "$1"' "$FIXTURE_REPO/bin/gamebeyond" $'İstanbul \xe2\x84\xaaelvin')"
run new-env 'Diablo II' >/dev/null
check_true "keeps the typed name for the app to show" \
  "$(run environments | grep -c '^diablo-ii|Diablo II|')"
check_true "refuses a name that is already taken" \
  "$(run new-env 'Diablo II' | grep -c 'already exists')"
# `new-env` prints progress before the id, and the app parses the last line.
check "prints the id on its final line" "some-game" \
  "$(run new-env 'Some Game' | tail -1)"
