#!/bin/bash
# What a game's own files say: its Direct3D, .NET and redistributables.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'game detection\n'
new_fixture
run remove-env steam >/dev/null
run create >/dev/null
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
mkdir -p "$STEAM_DIR/steamapps/common"
: > "$STEAM_DIR/steam.exe"
# steam_game APPID FOLDER: an installed game's manifest
steam_game() {
  mkdir -p "$STEAM_DIR/steamapps/common/$2"
  printf '"AppState"\n{\n\t"appid"\t\t"%s"\n\t"name"\t\t"%s"\n\t"installdir"\t\t"%s"\n}\n' "$1" "$2" "$2" \
    > "$STEAM_DIR/steamapps/appmanifest_$1.acf"
}
check "no games, nothing detected" '{}' "$(run detect)"
steam_game 35140 Batman
BATMAN="$STEAM_DIR/steamapps/common/Batman"
mkdir -p "$BATMAN/Binaries"
make_importing_exe "$BATMAN/BmLauncher.exe" --dotnet mscoree.dll
make_importing_exe "$BATMAN/Binaries/ShippingPC-BmGame.exe" --size 9000 KERNEL32.dll d3d9.dll
steam_game 203160 'Tomb Raider'
TOMB="$STEAM_DIR/steamapps/common/Tomb Raider/TombRaider.exe"
make_importing_exe "$TOMB" d3d11.dll dxgi.dll
steam_game 999 Empty
check "a Steam game's Direct3D, and its .NET launcher" '{"direct3d":[9],"dotnet":true}' \
  "$(run detect | jq -cS '.["35140"]')"
check "each installed game" '[11]' "$(run detect | jq -c '.["203160"].direct3d')"
check "a game with no program is unknown" '{"direct3d":[],"dotnet":false}' \
  "$(run detect | jq -cS '.["999"]')"

run_env mygame new-env 'My Game' >/dev/null
OWN="$ROOT/Environments/my-game.app/Contents/drive_c/Games"
mkdir -p "$OWN"
check "a game of your own with no program yet is nothing" '{}' "$(run_env my-game detect)"
make_importing_exe "$OWN/Game.exe" d3d12.dll
run_env my-game program "$OWN/Game.exe" >/dev/null
check "a game of your own is read from its program, under an empty key" '[12]' \
  "$(run_env my-game detect | jq -c '.[""].direct3d')"

printf 'detection cache\n'
CACHE="$ROOT/Environments/steam.app/Contents/SharedSupport/game-detection.jsonl"
check "what was read is kept, a line a game" '203160 35140 999' "$(jq -r .key "$CACHE" | sort | paste -sd' ' -)"
touch -r "$TOMB" "$ROOT/stamp"
make_importing_exe "$TOMB" d3d12.dll
touch -r "$ROOT/stamp" "$TOMB"
check "and not read again while its program is unchanged" '[11]' "$(run detect | jq -c '.["203160"].direct3d')"
touch -t 203001010000 "$STEAM_DIR/steamapps/appmanifest_203160.acf"
check "nor while Steam rewrites its manifest, downloading" '[11]' "$(run detect | jq -c '.["203160"].direct3d')"
sed -i '' 's/"installdir"/"StateFlags"\t\t"4"\n\t"installdir"/' "$STEAM_DIR/steamapps/appmanifest_203160.acf"
check "Steam's state for it changing reads it again" '[12]' "$(run detect | jq -c '.["203160"].direct3d')"
make_importing_exe "$TOMB" d3d10.dll
touch -t 203101010000 "$TOMB"
check "and so does its program changing" '[10]' "$(run detect | jq -c '.["203160"].direct3d')"
rm -rf "$STEAM_DIR/steamapps/common/Empty" "$STEAM_DIR/steamapps/appmanifest_999.acf"
run detect >/dev/null
check "a removed game is forgotten" '203160 35140' "$(jq -r .key "$CACHE" | sort | paste -sd' ' -)"
printf 'not json\n' > "$CACHE"
check "an unreadable record is read afresh" '[9]' "$(run detect | jq -c '.["35140"].direct3d')"
printf '{"flags":"","key":"35140","path":"%s","pending":true}\n' "$BATMAN" >> "$CACHE"
check "a reading cut short is unknown, not read again on every poll" '[]' \
  "$(run detect | jq -c '.["35140"].direct3d')"

printf '.NET before play\n'
make_importing_exe "$OWN/Game.exe" --dotnet mscoree.dll
touch -t 203001010000 "$OWN/Game.exe"
DOTNET_OUT=$(GAMEBEYOND_WINE_MONO_URL=https://127.0.0.1:9/wine-mono.msi run_env my-game launch)
check_true "a .NET game of your own adds .NET before it starts" \
  "$(grep -c 'This game needs .NET; adding it first.' <<<"$DOTNET_OUT")"
check "and when that fails, says so in one line" "1" "$(grep -c '^warning: could not add .NET' <<<"$DOTNET_OUT")"
check "and starts it anyway" "0" "$(grep -c '^error:' <<<"$DOTNET_OUT")"
run_env my-game stop >/dev/null
DOTNET_OUT=$(GAMEBEYOND_WINE_MONO_URL=https://127.0.0.1:9/wine-mono.msi run_env my-game launch)
check "a failure is not tried again on the next Play" "0" "$(grep -c 'adding it first' <<<"$DOTNET_OUT")"
check "which says where to add it instead" "1" "$(grep -c 'Windows extras' <<<"$DOTNET_OUT")"
run_env my-game stop >/dev/null
MONO="$ROOT/Environments/my-game.app/Contents/SharedSupport/prefix/drive_c/windows/mono/mono-2.0/bin"
mkdir -p "$MONO" && : > "$MONO/libmono-2.0-x86.dll"
check "with .NET there, nothing is added" "0" "$(run_env my-game launch | grep -c '.NET')"
run_env my-game stop >/dev/null
