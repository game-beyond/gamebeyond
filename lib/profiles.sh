# Known-good settings per Steam game, checked on a Mac: compat/game-profiles.json,
# by app id. A profile names the layer that runs the game ("graphics") or
# those that do not ("avoid"), with a note.
#
# What wins: the player's own choice, then the profile, then what the game's
# files say (lib/detection.sh), then the defaults. A profile acts only through
# Automatic: a game naming DXVK or DXMT has it placed beside it, as if chosen,
# but never recorded; a game avoiding D3DMetal is otherwise kept off it, so
# Wine's own draws it.
GAME_PROFILES="$GAMEBEYOND_LIB/../compat/game-profiles.json"

# {APPID: profile} in a Steam launcher; {} anywhere else.
game_profiles() {
  if is_launcher && [[ -f "$STEAM_ROOT/steam.exe" ]]; then
    /usr/bin/jq -c '.steam // {}' "$GAME_PROFILES" 2>/dev/null || printf '{}\n'
  else
    printf '{}\n'
  fi
}

# appid|layer for each launcher game whose profile names a layer placed
# beside it (dxvk, dxmt) that the engine carries, but for those with a choice
# in SAVED (appid|choice lines).
profile_layers() {
  local carried='' id
  for id in dxvk dxmt; do
    ! engine_carries "$id" || carried="$carried$id"$'\n'
  done
  game_profiles | /usr/bin/jq -r --arg saved "$(cut -d'|' -f1 <<<"${1:-}")" \
    --arg carried "$carried" '
    ($saved | split("\n")) as $saved | ($carried | split("\n")) as $carried |
    to_entries[] | select(.value.graphics | IN($carried[])) |
    select(.key | IN($saved[]) | not) | "\(.key)|\(.value.graphics)"'
}

# The layer a launcher game gets on Automatic from its profile, when it has
# one the engine carries and that can draw the game: DXMT has no Direct3D 9.
profile_layer() {
  local layer
  layer=$(profile_layers | sed -n "s/^$1|//p")
  [[ -n "$layer" ]] || return 0
  if [[ "$layer" == dxmt ]]; then
    game_detection | /usr/bin/jq -e --arg id "$1" \
      '.[$id].direct3d // [] | length == 0 or any(. >= 10)' >/dev/null || return 0
  fi
  printf '%s\n' "$layer"
}

# Places each launcher game's layer beside it (or only APPID's), the player's
# own choice or its profile's, from the engine here now: at the launcher's
# start, and at play while it runs. So a game installed or updated since gets
# it, and none keeps the files of the engine before an update or going back,
# which would not match the rest of this one. Never one running, nor a layer
# that would not reach it before the launcher restarts.
place_layers_in_effect() {
  local saved appid layer folder
  saved=$(game_graphics_choices)
  while IFS='|' read -r appid layer; do
    case "$layer" in dxvk|dxmt) ;; *) continue ;; esac
    [[ -z "${1:-}" || "$appid" == "$1" ]] || continue
    engine_carries "$layer" || continue
    folder=$(game_folder "$appid" 2>/dev/null) || continue
    ! game_running "$folder" || continue
    # the profile's own may not fit this game; then whatever was placed goes
    layer=$(game_graphics_effective "$appid")
    if environment_running && ! offered "$layer" "$(game_graphics_live)"; then
      continue
    fi
    ( place_game_renderer "$folder" "$layer" ) 2>/dev/null ||
      printf 'warning: could not place %s beside game %s\n' "$layer" "$appid" >&2
  done < <(printf '%s\n' "$saved"; profile_layers "$saved")
}

# The launcher games on Automatic whose profile avoids D3DMetal, by app id,
# but for those with a layer in effect (IN_EFFECT, appid|choice lines).
launcher_games_avoiding_d3dmetal() {
  game_profiles | /usr/bin/jq -r --arg in_effect "$(cut -d'|' -f1 <<<"$1")" '
    ($in_effect | split("\n")) as $in_effect |
    to_entries[] | select((.value.avoid // []) | index("d3dmetal")) |
    select(.key | IN($in_effect[]) | not) | .key'
}
