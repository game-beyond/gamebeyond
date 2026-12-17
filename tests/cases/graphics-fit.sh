#!/bin/bash
# Graphics choices worth offering a game, by its Direct3D: advice, never a lock.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'graphics that fit the game\n'
new_fixture
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
ENGINE="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine"
add_shared_renderers "$ENGINE"
mkdir -p "$STEAM_DIR/bin/cef"
# play APPID with a stand-in Steam already up, so play hands it the game at once
play_beside_steam() {
  local standin="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/standin" pid
  [[ -x "$standin" ]] || printf '#include <unistd.h>\nint main(void){for(;;)pause();}\n' | cc -x c -o "$standin" -
  (exec -a 'C:\Program Files (x86)\Steam\Steam.exe' "$standin") >/dev/null 2>&1 &
  pid=$!
  wait_until 2 runs_program "$pid" "$standin"
  run play "$1"
  kill -9 "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
}
steam_game() {
  mkdir -p "$STEAM_DIR/steamapps/common/$2"
  printf '"AppState"\n{\n\t"appid"\t\t"%s"\n\t"name"\t\t"%s"\n\t"installdir"\t\t"%s"\n}\n' "$1" "$2" "$2" \
    > "$STEAM_DIR/steamapps/appmanifest_$1.acf"
  make_importing_exe "$STEAM_DIR/steamapps/common/$2/game.exe" "${@:3}"
}
steam_game 35140 Batman d3d9.dll
steam_game 100 Eleven d3d11.dll
steam_game 1174180 RDR2 d3d12.dll
steam_game 620 Unknown kernel32.dll
steam_game 780310 Riftbreaker kernel32.dll
steam_game 300 Both d3d12.dll vulkan-1.dll
game() {
  run graphics --json | jq -c --arg id "$1" ".games[\$id] | $2"
}
check "Direct3D 9 offers no DXMT" '["auto","dxvk"]' "$(game 35140 .available)"
check "Direct3D 11 offers every choice" '["auto","dxvk","dxmt"]' "$(game 100 .available)"
check "Direct3D 12 offers Automatic alone while it is Built-in" '["auto"]' "$(game 1174180 .available)"
check "unknown offers every choice" '["auto","dxvk","dxmt"]' "$(game 620 .available)"
check "Direct3D 12 beside Vulkan is unknown" '[[],["auto","dxvk","dxmt"]]' "$(game 300 '[.direct3d, .available]')"
check "Automatic draws Direct3D 9 with Wine's own in a launcher" '"builtin"' "$(game 35140 .layer)"
check "a game nothing here can draw has no layer" 'null' "$(game 1174180 .layer)"
check "nor has an unknown one" 'null' "$(game 620 .layer)"
check "the runtime still sets a choice that looks unfit" "Graphics for game 35140 set to dxmt." \
  "$(run graphics dxmt --game 35140)"

printf 'D3DMetal per game\n'
check "a Direct3D 12 game says D3DMetal is not added" 'true' "$(game 1174180 .d3dmetalMissing)"
check "as does one whose profile names it and whose files say nothing" 'true' "$(game 780310 .d3dmetalMissing)"
check "a Direct3D 9, 11 or unknown one says nothing" '[false,false,false]' \
  "$(run graphics --json | jq -c '[.games["35140", "100", "620"] | .d3dmetalMissing]')"
PLAY_OUT=$(play_beside_steam 1174180)
check "a Direct3D 12 game without it still starts" "1" "$(grep -c 'Asked Steam to start app 1174180' <<<"$PLAY_OUT")"

# Saved before the game was known: kept, offered and said plainly.
check "a saved choice that looks unfit is kept" '"dxmt"' "$(game 35140 .choice)"
check "still offered, marked" '[true,false]' "$(game 35140 '[(.available | index("dxmt") != null), .choiceFits]')"
check "and what draws it instead is said" '"builtin"' "$(game 35140 .layer)"
run graphics auto --game 35140 >/dev/null

# The lockout: Direct3D 12 and Vulkan, DXVK saved earlier, no D3DMetal.
run graphics dxvk --game 300 >/dev/null
check "a game saved on DXVK keeps DXVK and Automatic on offer" '["auto","dxvk","dxmt"]' "$(game 300 .available)"
PLAY_OUT=$(play_beside_steam 300)
check "and plays" "1" "$(grep -c 'Asked Steam to start app 300' <<<"$PLAY_OUT")"
run graphics auto --game 300 >/dev/null

mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run graphics auto >/dev/null
check "with D3DMetal, Automatic draws Direct3D 11 and 12 with it" '["d3dmetal","d3dmetal"]' \
  "$(run graphics --json | jq -c '[.games["100", "1174180"] | .layer]')"
check "and nothing says it is missing" 'false' "$(game 1174180 .d3dmetalMissing)"
check "Direct3D 9 still with Wine's own" '"builtin"' "$(game 35140 .layer)"
check "Built-in is on offer beside Automatic, even for Direct3D 12" '["auto","builtin"]' "$(game 1174180 .available)"
run graphics builtin >/dev/null
check "Steam set to Built-in with D3DMetal added draws Direct3D 11 with Wine's own" '"builtin"' "$(game 100 .layer)"
check "and does not call D3DMetal missing" 'false' "$(game 1174180 .d3dmetalMissing)"
run graphics auto >/dev/null

printf 'a game of your own\n'
OWN="$ROOT/Environments/my-game.app/Contents/drive_c/Games"
own() {
  run_env my-game graphics --json | jq -c "$1"
}
rm -rf "$ROOT/D3DMetal"
run_env mygame new-env 'My Game' >/dev/null
add_shared_renderers "$ROOT/Environments/my-game.app/Contents/SharedSupport/gamebeyond-engine"
mkdir -p "$OWN"
make_importing_exe "$OWN/Game.exe" d3d9.dll
run_env my-game program "$OWN/Game.exe" >/dev/null
check "its choices are what can run it" '["auto","dxvk","builtin"]' "$(own .environment.available)"
check "and its layer is under the empty key" '"dxvk"' "$(own '.games[""].layer')"
make_importing_exe "$OWN/Game.exe" d3d12.dll
touch -t 203001010000 "$OWN/Game.exe"
check "a Direct3D 12 game without D3DMetal says it is missing" 'true' "$(own '.games[""].d3dmetalMissing')"
check "and still starts" "0" "$(run_env my-game launch | grep -c '^error:')"
run_env my-game stop >/dev/null
# made before D3DMetal was added: it stays off here, but is not missing
mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
check "made before D3DMetal was added, it is not called missing" '[false,null]' \
  "$(own '.games[""] | [.d3dmetalMissing, .layer]')"
run_env my-game graphics auto >/dev/null
check "Automatic again then draws with it" '"d3dmetal"' "$(own '.games[""].layer')"

printf 'profiles\n'
rm -rf "$ROOT/Environments/my-game.app"
TOMB="$STEAM_DIR/steamapps/common/Tomb Raider"
IMPORTED="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/last-import.reg"
DESCRIPTOR="$ENGINE/share/gamebeyond/renderers/renderers.json"
excluded() {
  launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=//p'
}
steam_game 203160 'Tomb Raider' d3d11.dll
check "Automatic draws a game with the layer its profile names" '["auto","dxmt","dxmt"]' \
  "$(game 203160 '[.choice, .layer, .automatic]')"
check "and its note travels with the game" \
  '"Tomb Raider runs on DXMT; it shows a black screen on D3DMetal and stops on DXVK."' "$(game 203160 .note)"
check "until it is placed, the launcher keeps it off D3DMetal" "game.exe" "$(excluded)"
make_steam_cef "$ROOT"
run launch >/dev/null
check "the launcher's start places it beside the game" "1" "$(find "$TOMB" -iname d3d11.dll | grep -c .)"
check "never beside the launcher" "0" "$(find "$STEAM_DIR" -maxdepth 1 -iname '*.dll' | grep -c .)"
check "without recording a choice" "" "$(plutil -extract 'GameBeyond Graphics 203160' raw \
  "$ROOT/Environments/steam.app/Contents/Info.plist" 2>/dev/null)"
check "with its programs native first" "1" \
  "$(grep -c '^"d3d11"="native,builtin"' "$IMPORTED")"
check "and no longer kept off D3DMetal" "" "$(excluded)"
check "the status says its profile placed it" "game 203160   auto (its profile placed dxmt)" \
  "$(run graphics | grep '^game 203160')"
rm -f "$TOMB"/*.dll "$TOMB/.gamebeyond-graphics.json"
PLAY_OUT=$(play_beside_steam 203160)
check "a game installed while Steam runs gets it at play" "1" "$(find "$TOMB" -iname d3d11.dll | grep -c .)"
check "and plays" "1" "$(grep -c 'Asked Steam to start app 203160' <<<"$PLAY_OUT")"
run graphics dxvk --game 203160 >/dev/null
check "the player's own choice wins over it" '["dxvk","dxvk","dxmt"]' \
  "$(game 203160 '[.choice, .layer, .automatic]')"
check "placing that instead" "1" "$(find "$TOMB" -iname d3d9.dll | grep -c .)"
run graphics builtin --game 203160 >/dev/null
check "Built-in takes the layer away" "0" "$(find "$TOMB" -iname '*.dll' | grep -c .)"
check "and keeps the game off D3DMetal" "game.exe" "$(excluded)"
run graphics auto --game 203160 >/dev/null
check "Automatic again places the profile's layer" "1" "$(find "$TOMB" -iname d3d11.dll | grep -c .)"
check "and draws with it" '["auto","dxmt"]' "$(game 203160 '[.choice, .layer]')"
# an engine update, or going back, changes the DLLs the engine carries
run graphics dxmt --game 203160 >/dev/null
run stop >/dev/null
for dll in "$ENGINE"/share/gamebeyond/renderers/dxmt/*/d3d11.dll; do printf 'newer engine' >> "$dll"; done
run launch >/dev/null
check "the player's own choice follows the engine at the launcher's next start" "1" \
  "$(grep -c 'newer engine' "$(find "$TOMB" -iname d3d11.dll | head -1)")"
check "and stays the player's choice" "dxmt" "$(plutil -extract 'GameBeyond Graphics 203160' raw \
  "$ROOT/Environments/steam.app/Contents/Info.plist")"
run graphics auto --game 203160 >/dev/null
cp "$DESCRIPTOR" "$DESCRIPTOR.kept"
jq '.renderers |= map(select(.id != "dxmt"))' "$DESCRIPTOR.kept" > "$DESCRIPTOR"
check "an engine without the layer falls back as before" '["builtin","builtin"]' "$(game 203160 '[.layer, .automatic]')"
check "keeping the game off D3DMetal" "game.exe" "$(excluded)"
mv "$DESCRIPTOR.kept" "$DESCRIPTOR"
make_importing_exe "$TOMB/game.exe" d3d9.dll
touch -t 203001010000 "$TOMB/game.exe"
check "nor does DXMT draw a Direct3D 9 game" '["builtin","builtin"]' "$(game 203160 '[.layer, .automatic]')"
play_beside_steam 203160 >/dev/null
check "nor is it placed beside one" "0" "$(find "$TOMB" -iname '*.dll' | grep -c .)"
check "a game without a profile has no note" 'null' "$(game 35140 .note)"
check "the shipped profiles are keyed by Steam app id" 'true' \
  "$(jq '.steam | keys | all(test("^[0-9]+$"))' "$FIXTURE_REPO/compat/game-profiles.json")"
