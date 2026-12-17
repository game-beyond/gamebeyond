#!/bin/bash
# The Graphics setting per environment and per game, and the performance readout.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'graphics\n'
new_fixture
mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run remove-env steam >/dev/null
run create >/dev/null
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
PAYLOADS="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/share/gamebeyond/renderers"
GAME_DIR="$STEAM_DIR/steamapps/common/Portal 2"
mkdir -p "$STEAM_DIR/bin/cef" "$GAME_DIR/bin" "$GAME_DIR/tools" \
  "$PAYLOADS/dxvk/x86_64-windows" "$PAYLOADS/dxvk/i386-windows"
: > "$STEAM_DIR/steam.exe"
printf '"AppState"\n{\n\t"appid"\t\t"620"\n\t"name"\t\t"Portal 2"\n\t"installdir"\t\t"Portal 2"\n}\n' \
  > "$STEAM_DIR/steamapps/appmanifest_620.acf"
for dll in d3d9 d3d10 d3d10core d3d11 dxgi; do
  printf '64 %s\n' "$dll" > "$PAYLOADS/dxvk/x86_64-windows/$dll.dll"
  printf '32 %s\n' "$dll" > "$PAYLOADS/dxvk/i386-windows/$dll.dll"
done
# The least of a Windows program that says which processor it is for.
windows_program() {
  # MZ, its header up to where it points at the PE one (64), then the machine
  # type, little-endian
  { printf 'MZ'; head -c 58 /dev/zero; printf '\100\0\0\0PE\0\0'; printf "\\x${2:2:2}\\x${2:0:2}"; } > "$1"
}
windows_program "$GAME_DIR/bin/Portal2.exe" 8664
windows_program "$GAME_DIR/tools/Old.exe" 014c
graphics_field() {
  run graphics --json | jq -cS ".$1"
}
check "a launcher offers Automatic and Built-in" '["auto","builtin"]' \
  "$(graphics_field '["environment"]["available"]')"
check "Automatic means D3DMetal when there is a copy" '"d3dmetal"' \
  "$(graphics_field '["environment"]["effective"]')"
check "a game also offers the engine's own renderers" '["auto","dxvk","builtin"]' \
  "$(graphics_field '["gameAvailable"]')"
run graphics builtin >/dev/null
check "Built-in turns D3DMetal off for the launcher" "off" "$(status_field d3dmetal)"
check "and reads back as the choice" '"builtin"' "$(graphics_field '["environment"]["choice"]')"
check "a game no longer offers Built-in, which Automatic now is" '["auto","dxvk"]' \
  "$(graphics_field '["gameAvailable"]')"
run graphics auto >/dev/null
check "Automatic turns it back on" "4.0-test" "$(status_field d3dmetal)"
check_true "rejects a renderer a launcher cannot run on" "$(run graphics dxvk | grep -c 'error:')"

IMPORTED="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/last-import.reg"
# program|value for every renderer DLL in the last registry import
imported_overrides() {
  awk -F'"' '/^\[/ { split($0, path, "\\"); program = path[5] } /^"/ { print program "|" $2 $3 $4 }' "$IMPORTED" |
    LC_ALL=C sort | paste -sd' ' -
}
every_dll() {
  local program dll
  for program in "$@"; do
    for dll in d3d10 d3d10_1 d3d10core d3d11 d3d9 dxgi; do printf "%s|%s%s\n" "${program%%:*}" "$dll" "${program#*:}"; done
  done | LC_ALL=C sort | paste -sd' ' -
}
run graphics dxvk --game 620 >/dev/null
check "places the renderer beside a 64-bit program" "64 d3d11" "$(cat "$GAME_DIR/bin/d3d11.dll")"
check "and the 32-bit one beside a 32-bit program" "32 d3d9" "$(cat "$GAME_DIR/tools/d3d9.dll")"
check "records the game's choice" '"dxvk"' "$(graphics_field '["games"]["620"]["choice"]')"
check "puts each of the game's programs native first for the renderer's DLLs" \
  "$(every_dll 'old.exe:=native,builtin' 'portal2.exe:=native,builtin')" "$(imported_overrides)"
check "in the program's own key, which Wine reads as it starts" "1" \
  "$(grep -c '^\[HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\portal2.exe\\DllOverrides\]$' "$IMPORTED")"
check "and nothing for the whole environment" "0" "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'n,b')"
check "and keeps Vulkan for it" "0" "$(launch_env | grep -c '^CX_LIBVULKAN=libvulkan.1.dylib')"
check "without taking the game off D3DMetal by name" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
run graphics builtin --game 620 >/dev/null
check "another choice takes the placed files away" "0" \
  "$(find "$GAME_DIR" -name '*.dll' | wc -l | tr -d ' ')"
check "Built-in keeps the game's programs off D3DMetal" "old.exe:portal2.exe" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=//p')"
check "and takes the programs' native-first order away" \
  "$(every_dll 'old.exe:=-' 'portal2.exe:=-')" "$(imported_overrides)"
run graphics dxvk --game 620 >/dev/null
run graphics auto --game 620 >/dev/null
check "Automatic forgets the game's choice" '"auto"' "$(graphics_field '["games"]["620"]["choice"]')"
check "and its programs' native-first order" \
  "$(every_dll 'old.exe:=-' 'portal2.exe:=-')" "$(imported_overrides)"
check "and excludes nothing" "0" "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
check "D3DMetal alone launches without Vulkan" "1" "$(launch_env | grep -c '^CX_LIBVULKAN=libvulkan.1.dylib')"
printf 'mod\n' > "$GAME_DIR/bin/dxgi.dll"
check_true "refuses a game that ships one of these DLLs itself" \
  "$(run graphics dxvk --game 620 | grep -c 'error:')"
check "and leaves that DLL alone" "mod" "$(cat "$GAME_DIR/bin/dxgi.dll")"
check "placing nothing anywhere" "1" "$(find "$GAME_DIR" -name '*.dll' | wc -l | tr -d ' ')"
check_true "rejects a game that is not installed" "$(run graphics dxvk --game 999 | grep -c 'error:')"
check "launch asks Metal for frame timings" "1" \
  "$(launch_env | sed -n 's/^MTL_HUD_LOG_ENABLED=//p')"
check "with the overlay it needs for that fully transparent" "0" \
  "$(launch_env | sed -n 's/^MTL_HUD_OPACITY=//p')"

# A date in the property list, which JSON cannot hold, loses no game's choice.
rm -f "$GAME_DIR/bin/dxgi.dll"
run graphics dxvk --game 620 >/dev/null
plutil -insert 'Some Date' -date 2026-01-01T00:00:00Z "$ROOT/Environments/steam.app/Contents/Info.plist"
check "a game's choice survives a date in the property list" '"dxvk"' \
  "$(graphics_field '["games"]["620"]["choice"]')"
run graphics dxvk --game 620 >/dev/null
check "and still reaches the registry" \
  "$(every_dll 'old.exe:=native,builtin' 'portal2.exe:=native,builtin')" "$(imported_overrides)"
plutil -remove 'Some Date' "$ROOT/Environments/steam.app/Contents/Info.plist"
run graphics auto --game 620 >/dev/null

# Wine reads a program's own overrides as it starts, so a choice changes while
# Steam runs; only the game's own programs, which hold its DLLs open, stop it.
printf '#include <unistd.h>\nint main(void){for(;;)pause();}\n' | cc -x c -o "$ROOT/standin" -
STEAM_STANDIN="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/standin"
cp "$ROOT/standin" "$STEAM_STANDIN"
"$STEAM_STANDIN" >/dev/null 2>&1 &
STEAM_PID=$!
wait_until 2 runs_program "$STEAM_PID" "$STEAM_STANDIN"
check "a game's choice changes while Steam runs" "Graphics for game 620 set to dxvk." \
  "$(run graphics dxvk --game 620)"
check "and back" "Graphics for game 620 set to auto." "$(run graphics auto --game 620)"
plutil -replace 'GameBeyond Launcher Vulkan' -string libMoltenVK.dylib "$ROOT/Environments/steam.app/Contents/Info.plist"
run graphics dxvk --game 620 >/dev/null
check "the last game off DXVK says D3DMetal's games stay slower until Steam restarts" \
  "D3DMetal games run faster after Steam restarts." "$(run graphics auto --game 620 | tail -n 1)"
plutil -remove 'GameBeyond Launcher Vulkan' "$ROOT/Environments/steam.app/Contents/Info.plist"
check "offering every choice but Built-in then, and only what the engine carries" '["auto","dxvk"]' "$(graphics_field '["gameLive"]')"
check_true "Built-in still waits for Steam to stop" \
  "$(run graphics builtin --game 620 | grep -c 'stop the environment first: Built-in')"
cp "$ROOT/standin" "$GAME_DIR/bin/standin"
"$GAME_DIR/bin/standin" >/dev/null 2>&1 &
GAME_PID=$!
wait_until 2 runs_program "$GAME_PID" "$GAME_DIR/bin/standin"
check_true "refuses while the game's own programs run" \
  "$(run graphics dxvk --game 620 | grep -c 'quit the game first')"
check "placing nothing" "0" "$(find "$GAME_DIR" -name '*.dll' | grep -c .)"
kill -9 "$GAME_PID" 2>/dev/null
wait "$GAME_PID" 2>/dev/null
rm -f "$GAME_DIR/bin/standin"
plutil -replace 'GameBeyond Launcher Vulkan' -string libvulkan.1.dylib "$ROOT/Environments/steam.app/Contents/Info.plist"
check_true "DXVK waits too when Steam started on the loader that hides MoltenVK" \
  "$(run graphics dxvk --game 620 | grep -c 'stop the environment first: DXVK')"
check "which the choices say" '["auto"]' "$(graphics_field '["gameLive"]')"
kill -9 "$STEAM_PID" 2>/dev/null
wait "$STEAM_PID" 2>/dev/null
check "DXVK is offered again once Steam stops" '["auto","dxvk"]' "$(graphics_field '["gameLive"]')"
plutil -remove 'GameBeyond Launcher Vulkan' "$ROOT/Environments/steam.app/Contents/Info.plist"
record_launcher_vulkan() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=steam bash -c \
    'source "$1"; RECORD_GAMES_VULKAN=1; prepare_gamebeyond_environment' _ "$FIXTURE_REPO/bin/gamebeyond"
  plist_value 'GameBeyond Launcher Vulkan'
}
check "Steam started on D3DMetal alone records the loader its games inherit" "libvulkan.1.dylib" \
  "$(record_launcher_vulkan)"
run graphics dxvk --game 620 >/dev/null
check "and the engine's own with a game on DXVK" "" "$(record_launcher_vulkan)"
mv "$STEAM_DIR/steamapps/appmanifest_620.acf" "$ROOT/uninstalled.acf"
check "but not once that game is uninstalled" "libvulkan.1.dylib" "$(record_launcher_vulkan)"
mv "$ROOT/uninstalled.acf" "$STEAM_DIR/steamapps/appmanifest_620.acf"
check "its choice waits for it to come back" '"dxvk"' "$(graphics_field '["games"]["620"]["choice"]')"
run graphics auto --game 620 >/dev/null

# The record is what Steam itself was started with: written whenever a launch
# starts this environment's Steam, kept while it runs, gone when it stops.
make_steam_cef "$ROOT"
"$STEAM_STANDIN" >/dev/null 2>&1 &
STEAM_PID=$!
wait_until 2 runs_program "$STEAM_PID" "$STEAM_STANDIN"
plutil -replace 'GameBeyond Launcher Vulkan' -string stale "$ROOT/Environments/steam.app/Contents/Info.plist"
check "a launch that starts Steam in a running environment records afresh" "libvulkan.1.dylib" \
  "$(run launch >/dev/null; plist_value 'GameBeyond Launcher Vulkan')"
kill -9 "$STEAM_PID" 2>/dev/null
wait "$STEAM_PID" 2>/dev/null
(exec -a 'C:\Program Files (x86)\Steam\Steam.exe' "$STEAM_STANDIN") >/dev/null 2>&1 &
STEAM_PID=$!
wait_until 2 runs_program "$STEAM_PID" "$STEAM_STANDIN"
plutil -replace 'GameBeyond Launcher Vulkan' -string stale "$ROOT/Environments/steam.app/Contents/Info.plist"
check "one that only hands Steam a request keeps what Steam started with" "stale" \
  "$(run launch >/dev/null; plist_value 'GameBeyond Launcher Vulkan')"
run stop >/dev/null
check "and stopping forgets it" "" "$(plist_value 'GameBeyond Launcher Vulkan')"
kill -9 "$STEAM_PID" 2>/dev/null
wait "$STEAM_PID" 2>/dev/null

# A choice recorded before programs kept their own order gets it at launch.
run graphics dxvk --game 620 >/dev/null
rm -f "$IMPORTED"
check "a launch writes a placed renderer's order its programs lack" \
  "$(every_dll 'old.exe:=native,builtin' 'portal2.exe:=native,builtin')" \
  "$(run launch >/dev/null; imported_overrides)"
USER_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg"
for program in old.exe portal2.exe; do
  printf '\n[Software\\\\Wine\\\\AppDefaults\\\\%s\\\\DllOverrides] 1796472849\n' "$program"
  for dll in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do printf '"%s"="native,builtin"\n' "$dll"; done
done >> "$USER_REG"
rm -f "$IMPORTED"
run launch >/dev/null
check "and starts no Wine for it when they have it" "0" "$([[ -e "$IMPORTED" ]] && echo 1 || echo 0)"
run stop >/dev/null

# A registry that cannot be written leaves the game as it was, and says why.
run graphics auto --game 620 >/dev/null
REG_OUT=$(GAMEBEYOND_TEST_REG_STATUS=1 run graphics dxvk --game 620)
check_true "a registry write that fails is refused" "$(grep -c "registry tool failed (exit 1)" <<<"$REG_OUT")"
check "keeping the game's choice" '"auto"' "$(graphics_field '["games"]["620"]["choice"]')"
check "and placing nothing" "0" "$(find "$GAME_DIR" -name '*.dll' | grep -c .)"

# Games sharing a program name share its order; a name is never a pattern.
OTHER_DIR="$STEAM_DIR/steamapps/common/Other"
mkdir -p "$OTHER_DIR"
printf '"AppState"\n{\n\t"appid"\t\t"700"\n\t"name"\t\t"Other"\n\t"installdir"\t\t"Other"\n}\n' \
  > "$STEAM_DIR/steamapps/appmanifest_700.acf"
windows_program "$OTHER_DIR/Game [x64].exe" 8664
windows_program "$OTHER_DIR/Old.exe" 8664
run graphics dxvk --game 620 >/dev/null
run graphics dxvk --game 700 >/dev/null
check "a program named like a pattern gets its order" \
  "$(every_dll 'game [x64].exe:=native,builtin' 'old.exe:=native,builtin')" "$(imported_overrides)"
run graphics auto --game 700 >/dev/null
check "and a game going back keeps a name another game still needs" \
  "$(every_dll 'game [x64].exe:=-' 'old.exe:=native,builtin')" "$(imported_overrides)"
run graphics auto --game 620 >/dev/null
rm -rf "$OTHER_DIR" "$STEAM_DIR/steamapps/appmanifest_700.acf"
# A copy that fails partway takes back what it placed, so trying again works.
chmod 555 "$GAME_DIR/tools"
check_true "a placement that cannot finish is refused" "$(run graphics dxvk --game 620 | grep -c 'error:')"
check "and leaves no file of it behind" "0" "$(find "$GAME_DIR" -name '*.dll' | grep -c .)"
chmod 755 "$GAME_DIR/tools"
check "so the next try places it" "64 d3d11" "$(run graphics dxvk --game 620 >/dev/null; cat "$GAME_DIR/bin/d3d11.dll" 2>/dev/null)"
run graphics auto --game 620 >/dev/null

# The receipt sits where a Windows program can write: it names nothing
# outside the game, and no link, that is then deleted.
OUTSIDE_DLL="$STEAM_DIR/steamapps/common/outside.dll"
printf 'mine\n' > "$OUTSIDE_DLL"
printf 'mine\n' > "$ROOT/absolute.dll"
printf 'mine\n' > "$ROOT/linked.dll"
ln -s "$ROOT/linked.dll" "$GAME_DIR/bin/link.dll"
/usr/bin/jq -nc --arg absolute "$ROOT/absolute.dll" '["../outside.dll", $absolute, "bin/link.dll"]' \
  > "$GAME_DIR/.gamebeyond-graphics.json"
RECEIPT_OUT=$(run graphics auto --game 620)
check "a crafted graphics receipt touches nothing it should not" "mine:mine:mine:1" \
  "$(cat "$OUTSIDE_DLL"):$(cat "$ROOT/absolute.dll"):$(cat "$ROOT/linked.dll"):$([[ -L "$GAME_DIR/bin/link.dll" ]] && echo 1)"
check "and says so for each" "3" "$(grep -c '^warning: left .* alone' <<<"$RECEIPT_OUT")"
rm -f "$GAME_DIR/bin/link.dll" "$OUTSIDE_DLL"

run_env mygame new-env 'My Game' >/dev/null
own_graphics() {
  run_env my-game graphics --json | jq -cS ".$1"
}
own_renderers() {
  run_env my-game status --json | jq -cS .activeRenderers
}
check "a game of your own offers every renderer for itself" '["auto","dxvk","builtin"]' \
  "$(own_graphics '["environment"]["available"]')"
check "and has no games inside to choose for" '[]' "$(own_graphics '["gameAvailable"]')"
run_env my-game graphics dxvk >/dev/null
check "DXVK serves Direct3D 9 to 11" '{"d3d10":"dxvk","d3d11":"dxvk","d3d9":"dxvk"}' "$(own_renderers)"
check "with D3DMetal out of its way" "off" \
  "$(run_env my-game status --json | jq -r .d3dmetal)"
check "and reads back" '"dxvk"' "$(own_graphics '["environment"]["choice"]')"
run_env my-game graphics builtin >/dev/null
check "Built-in selects nothing" '{}' "$(own_renderers)"
run_env my-game graphics auto >/dev/null
check "Automatic returns to D3DMetal with DXVK for Direct3D 9" '{"d3d9":"dxvk"}' "$(own_renderers)"
check "Automatic is the default, not a stored choice" '"auto"' "$(own_graphics '["environment"]["choice"]')"
check_true "rejects a choice that does not exist" "$(run_env my-game graphics fastest | grep -c 'error:')"

printf 'performance\n'
LOG_DIR="$ROOT/Environments/steam.app/Contents/SharedSupport/Logs"
mkdir -p "$LOG_DIR"
check "reports nothing measured without a log" '{"seconds": 0}' "$(run performance --since 0 --json)"
hud_line() {
  printf '2026-11-14 18:%s.100 wine[%s:7a] metal-HUD: 100,356.09,1830.58,%s\n' "$1" "$2" "$3"
}
{
  hud_line 51:03 900 '16.67,0.50,16.67,0.60'
  hud_line 51:04 901 '50.00,45.00,50.00,47.00'
  hud_line 51:05 901 '50.00,46.00,50.00,46.00'
  hud_line 51:06 901 '40.00,35.00,60.00,57.00'
  printf 'wine: unrelated line\n'
} > "$LOG_DIR/GameBeyondEngine.log"
check "takes the process that drew longest, and names the graphics card as the limit" \
  '{"fps":20.0,"frameMs":50.0,"gpuMs":46.0,"limit":"gpu","seconds":3}' \
  "$(run performance --since 0 --json | jq -cS .)"
{
  hud_line 51:04 901 '50.00,5.00,50.00,7.00'
  hud_line 51:05 901 '50.00,6.00,50.00,6.00'
} > "$LOG_DIR/GameBeyondEngine.log"
check "slow with an idle graphics card is the processor's side" "cpu" \
  "$(run performance --since 0 --json | jq -r .limit)"
{
  hud_line 51:04 901 '50.00,45.00,50.00,47.00'
  hud_line 51:05 901 'nan,inf,50.00,46.00'
} > "$LOG_DIR/GameBeyondEngine.log"
check "a second with nan or inf is left out, keeping the answer JSON" '{"seconds":1}' \
  "$(run performance --since 0 --json | jq -c '{seconds}')"
check "ignores what came before the session" '{"seconds": 0}' \
  "$(run performance --since 4102444800 --json)"
check_true "rejects a time that is not a number" "$(run performance --since yesterday --json | grep -c 'error:')"
