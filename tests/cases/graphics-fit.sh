#!/bin/bash
# Graphics choices offered only where they can run the game, by its Direct3D.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'graphics that fit the game\n'
new_fixture
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
ENGINE="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine"
add_shared_renderers "$ENGINE"
mkdir -p "$STEAM_DIR/bin/cef"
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
game() {
  run graphics --json | jq -c --arg id "$1" ".games[\$id] | $2"
}
check "Direct3D 9 offers no DXMT" '["auto","dxvk"]' "$(game 35140 .available)"
check "Direct3D 11 offers every choice" '["auto","dxvk","dxmt"]' "$(game 100 .available)"
check "Direct3D 12 offers Automatic alone" '["auto"]' "$(game 1174180 .available)"
check "unknown offers every choice, as before" '["auto","dxvk","dxmt"]' "$(game 620 .available)"
check "Automatic draws Direct3D 9 with Wine's own in a launcher" '"builtin"' "$(game 35140 .layer)"
check "and Direct3D 12 with nothing that can run it without D3DMetal" '["builtin",false]' \
  "$(game 1174180 '[.layer, .works]')"
check_true "the runtime refuses DXMT for a Direct3D 9 game, saying why" \
  "$(run graphics dxmt --game 35140 | grep -c 'DXMT cannot run this game: it uses DirectX 9')"
check_true "and DXVK for a Direct3D 12 one" \
  "$(run graphics dxvk --game 1174180 | grep -c 'DXVK cannot run this game: it uses DirectX 12')"
check "placing nothing" "0" "$(find "$STEAM_DIR/steamapps/common" -name '*.dll' | grep -c .)"
check "a choice that fits is still set" "Graphics for game 100 set to dxmt." \
  "$(run graphics dxmt --game 100)"
run graphics auto --game 100 >/dev/null

printf 'D3DMetal per game\n'
check "a Direct3D 11 or 12 game on Automatic says D3DMetal is missing" '[true,true]' \
  "$(run graphics --json | jq -c '[.games["100", "1174180"] | .d3dmetalMissing]')"
check "a profile naming D3DMetal says so for a game whose files do not" 'true' \
  "$(game 780310 .d3dmetalMissing)"
check "a Direct3D 9 or unknown one does not" '[false,false]' \
  "$(run graphics --json | jq -c '[.games["35140", "620"] | .d3dmetalMissing]')"
PLAY_OUT=$(run play 1174180)
check_true "a Direct3D 12 game without it does not start, saying why" \
  "$(grep -c "needs Apple.s D3DMetal (DirectX 12): add it" <<<"$PLAY_OUT")"
check "before Steam is even started" "0" "$(grep -c 'Waiting for Steam' <<<"$PLAY_OUT")"

# Saved before the game was known: kept and applied, and said plainly.
plutil -replace 'GameBeyond Graphics 35140' -string dxmt "$ROOT/Environments/steam.app/Contents/Info.plist"
check "a saved choice that cannot run the game is kept" '"dxmt"' "$(game 35140 .choice)"
check "not offered" 'false' "$(game 35140 '.available | index("dxmt") != null')"
check "and what draws it instead is said" '["builtin",true]' "$(game 35140 '[.layer, .works]')"

mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run graphics auto >/dev/null
check "with D3DMetal, Automatic draws Direct3D 11 and 12 with it" '["d3dmetal","d3dmetal"]' \
  "$(run graphics --json | jq -c '[.games["100", "1174180"] | .layer]')"
check "and Direct3D 12 then works" 'true' "$(game 1174180 .works)"
check "Direct3D 9 still with Wine's own" '"builtin"' "$(game 35140 .layer)"

printf 'a game of your own\n'
run_env mygame new-env 'My Game' >/dev/null
add_shared_renderers "$ROOT/Environments/my-game.app/Contents/SharedSupport/gamebeyond-engine"
OWN="$ROOT/Environments/my-game.app/Contents/drive_c/Games"
mkdir -p "$OWN"
make_importing_exe "$OWN/Game.exe" d3d9.dll
run_env my-game program "$OWN/Game.exe" >/dev/null
own() {
  run_env my-game graphics --json | jq -c "$1"
}
check "its choices are what can run it" '["auto","dxvk","builtin"]' "$(own .environment.available)"
check "and its layer is under the empty key" '"dxvk"' "$(own '.games[""].layer')"
check_true "the runtime refuses DXMT for it" \
  "$(run_env my-game graphics dxmt | grep -c 'DXMT cannot run this game: it uses DirectX 9')"
make_importing_exe "$OWN/Game.exe" d3d12.dll
touch -t 203001010000 "$OWN/Game.exe"
check "a Direct3D 12 game of your own offers Automatic alone" '["auto"]' "$(own .environment.available)"
check "and draws with D3DMetal" '"d3dmetal"' "$(own '.games[""].layer')"
rm -rf "$ROOT/D3DMetal"
run_env my-game graphics auto >/dev/null
check_true "without D3DMetal it does not start" \
  "$(run_env my-game launch | grep -c "needs Apple.s D3DMetal")"

printf 'profiles\n'
rm -rf "$ROOT/Environments/my-game.app"
steam_game 203160 'Tomb Raider' d3d11.dll
mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run graphics auto >/dev/null
check "a profile avoiding D3DMetal keeps Automatic off it" '["builtin","builtin"]' \
  "$(game 203160 '[.layer, .automatic]')"
check "and its note travels with the game" '["d3dmetal","dxvk"]' "$(game 203160 .profile.avoid)"
check "the launcher keeps its programs off D3DMetal" "game.exe" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=//p')"
run graphics dxmt --game 203160 >/dev/null
check "the player's own choice wins over it" '"dxmt"' "$(game 203160 .layer)"
check "and the launcher no longer keeps it off" "" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=//p')"
run graphics auto --game 203160 >/dev/null
check "a game without a profile has none" 'null' "$(game 35140 .profile)"

# A game of your own is matched by its program's name.
export GAMEBEYOND_GAME_PROFILES="$ROOT/profiles.json"
printf '{"steam": {}, "programs": {"game.exe": {"avoid": ["d3dmetal"], "note": "test"}}}\n' > "$GAMEBEYOND_GAME_PROFILES"
run_env mine new-env 'Mine' >/dev/null
MINE="$ROOT/Environments/mine.app/Contents/drive_c/Games"
mkdir -p "$MINE"
make_importing_exe "$MINE/Game.exe" d3d11.dll
run_env mine program "$MINE/Game.exe" >/dev/null
check "a game of your own's profile is found by its program's name" '["builtin","test"]' \
  "$(run_env mine graphics --json | jq -c '.games[""] | [.layer, .profile.note]')"
check "and it starts without D3DMetal" "0" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=mine bash -c \
    'source "$1"; prepare_gamebeyond_environment; env' _ "$FIXTURE_REPO/bin/gamebeyond" |
    grep -c '^CX_ACTIVE_GRAPHICS_BACKEND=')"
unset GAMEBEYOND_GAME_PROFILES
check "which it otherwise does" "1" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=mine bash -c \
    'source "$1"; prepare_gamebeyond_environment; env' _ "$FIXTURE_REPO/bin/gamebeyond" |
    grep -c '^CX_ACTIVE_GRAPHICS_BACKEND=')"
check "the shipped profiles are valid JSON keyed by app id" 'true' \
  "$(jq '(.steam | keys | all(test("^[0-9]+$"))) and (.programs | type == "object")' "$FIXTURE_REPO/compat/game-profiles.json")"
