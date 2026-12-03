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

run graphics dxvk --game 620 >/dev/null
check "places the renderer beside a 64-bit program" "64 d3d11" "$(cat "$GAME_DIR/bin/d3d11.dll")"
check "and the 32-bit one beside a 32-bit program" "32 d3d9" "$(cat "$GAME_DIR/tools/d3d9.dll")"
check "records the game's choice" '{"620":{"choice":"dxvk"}}' "$(graphics_field '["games"]')"
check_true "launch lets a placed renderer win over the built-in one" \
  "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'd3d11,dxgi=n,b')"
check "and keeps Vulkan for it" "0" "$(launch_env | grep -c '^CX_LIBVULKAN=libvulkan.1.dylib')"
check "without taking the game off D3DMetal by name" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
run graphics builtin --game 620 >/dev/null
check "another choice takes the placed files away" "0" \
  "$(find "$GAME_DIR" -name '*.dll' | wc -l | tr -d ' ')"
check "Built-in keeps the game's programs off D3DMetal" "old.exe:portal2.exe" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=//p')"
check "and needs no override" "0" "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'n,b')"
run graphics auto --game 620 >/dev/null
check "Automatic forgets the game's choice" '{}' "$(graphics_field '["games"]')"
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
check "a game's choice survives a date in the property list" '{"620":{"choice":"dxvk"}}' \
  "$(graphics_field '["games"]')"
check_true "and still reaches the launch" \
  "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'd3d11,dxgi=n,b')"
plutil -remove 'Some Date' "$ROOT/Environments/steam.app/Contents/Info.plist"
run graphics auto --game 620 >/dev/null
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
