# Known-good settings per Steam game, checked on a Mac: compat/game-profiles.json,
# by app id. A profile names the layer that runs the game ("graphics") or
# those that do not ("avoid"), with a note.
#
# What wins: the player's own choice, then the profile, then what the game's
# files say (lib/detection.sh), then the defaults. A profile acts only through
# Automatic: a game avoiding D3DMetal is kept off it, so Wine's own draws it.
GAME_PROFILES="$GAMEBEYOND_LIB/../compat/game-profiles.json"

# {APPID: profile} in a Steam launcher; {} anywhere else.
game_profiles() {
  if is_launcher && [[ -f "$STEAM_ROOT/steam.exe" ]]; then
    /usr/bin/jq -c '.steam // {}' "$GAME_PROFILES" 2>/dev/null || printf '{}\n'
  else
    printf '{}\n'
  fi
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
