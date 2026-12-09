# Known-good settings per game, checked on a Mac: compat/game-profiles.json,
# by Steam app id under "steam" and by a game of your own's program name
# (lower case) under "programs". A profile says the layer that runs the game
# ("graphics") or those that do not ("avoid"), with a note.
#
# What wins: the player's own choice, then the profile, then what the game's
# files say (lib/detection.sh), then the defaults. A profile acts only through
# Automatic: D3DMetal avoided keeps the game off it, so Wine's own draws it;
# D3DMetal named makes a game it is not added for say so.
GAME_PROFILES="${GAMEBEYOND_GAME_PROFILES:-$GAMEBEYOND_LIB/../compat/game-profiles.json}"

# {KEY: profile} for the games here, keyed as graphics_games keys them.
game_profiles() {
  local executable=''
  if is_launcher; then
    [[ -f "$STEAM_ROOT/steam.exe" ]] || { printf '{}\n'; return 0; }
  else
    executable=$(plutil -extract 'GameBeyond Launch Executable' raw "$PLIST" 2>/dev/null) || executable=''
    executable=$(basename "$executable" | tr '[:upper:]' '[:lower:]')
  fi
  /usr/bin/jq -c --argjson launcher "$(is_launcher && printf true || printf false)" \
    --arg program "$executable" '
    if $launcher then .steam // {}
    elif $program != "" and .programs[$program] then {"": .programs[$program]}
    else {} end' "$GAME_PROFILES" 2>/dev/null || printf '{}\n'
}

# The launcher games on Automatic whose profile avoids D3DMetal, by app id.
launcher_games_avoiding_d3dmetal() {
  local saved
  saved=$(game_graphics_choices | cut -d'|' -f1)
  game_profiles | /usr/bin/jq -r --arg saved "$saved" '
    ($saved | split("\n")) as $saved |
    to_entries[] | select((.value.avoid // []) | index("d3dmetal")) |
    select(.key | IN($saved[]) | not) | .key'
}

# Whether this game of your own, on Automatic, starts without D3DMetal.
own_game_avoids_d3dmetal() {
  ! is_launcher && [[ "$(environment_graphics_choice)" == auto ]] &&
    game_profiles | /usr/bin/jq -e '.[""].avoid // [] | index("d3dmetal") != null' >/dev/null
}
