# Which graphics choices can run a game, from the Direct3D versions its files
# import (lib/detection.sh), and the layer that actually draws it. The one
# place these rules live: the app reads them from `graphics --json`.
#
#   Direct3D 9 or older   DXVK, Built-in
#   Direct3D 10 and 11    D3DMetal, DXVK, DXMT, Built-in
#   Direct3D 12           D3DMetal
#   unknown               every one
#
# A saved choice that cannot run the game is kept, and applied as before; the
# game's layer then says what draws it, and works says whether anything can.
GRAPHICS_FIT_JQ='
def fits: if length == 0 then ["d3dmetal", "dxvk", "dxmt", "builtin"]
  else [.[] | if . <= 9 then "dxvk", "builtin"
              elif . <= 11 then "d3dmetal", "dxvk", "dxmt", "builtin"
              else "d3dmetal" end] | unique end;
# whether D3DMetal or DXMT, which have no Direct3D 9, serve it
def modern: length == 0 or any(.[]; . >= 10);
# What draws a game on CHOICE. A launcher game on DXMT that is only Direct3D 9
# gets Wine'"'"'s own, as DXMT places no d3d9; a game of your own gets DXVK.
# On Automatic, a profile avoiding D3DMetal keeps the game off it, onto
# Wine'"'"'s own. $d3dmetal is "on" when this environment loads D3DMetal.
def layer($choice; $direct3d; $avoid):
  if $choice == "auto" then
    if $d3dmetal == "on" and ($direct3d | modern) then
      (if $avoid | index("d3dmetal") then "builtin" else "d3dmetal" end)
    elif $launcher then "builtin" else "dxvk" end
  elif $choice == "dxmt" and ($direct3d | modern | not) then
    (if $launcher then "builtin" else "dxvk" end)
  else $choice end;
# The player'"'"'s choice wins over the profile, the profile over the files.
def game($choice; $detection; $offered; $profile):
  ($detection.direct3d // []) as $direct3d | ($direct3d | fits) as $fits |
  ($profile.avoid // []) as $avoid |
  layer($choice; $direct3d; $avoid) as $layer |
  {choice: $choice, direct3d: $direct3d, dotnet: ($detection.dotnet // false),
   available: [$offered[] | select(. == "auto" or IN($fits[]))],
   layer: $layer, works: ($layer | IN($fits[])), automatic: layer("auto"; $direct3d; $avoid),
   d3dmetalMissing: ($added == "" and $choice == "auto" and ($avoid | index("d3dmetal") | not) and
     ($profile.graphics == "d3dmetal" or ($direct3d | length > 0 and modern)))}
  + if $profile then {profile: $profile} else {} end;
'

# Every game here, keyed by Steam app id, or "" for a game of your own:
# {choice, direct3d, dotnet, available, layer, works, automatic,
# d3dmetalMissing, profile}: layer is what draws it, automatic what Automatic would,
# d3dmetalMissing that Automatic would use D3DMetal, were it added, profile
# the known-good settings (lib/profiles.sh) when there are any. Games
# with a saved choice that are no longer installed keep only it.
graphics_games() {
  local launcher=false offered choices own=auto
  if is_launcher; then
    launcher=true
    offered=$(game_graphics_available)
    choices=$(game_graphics_choices)
  else
    offered=$(environment_graphics_available)
    own=$(environment_graphics_choice)
  fi
  /usr/bin/jq -c --argjson launcher "$launcher" --arg own "$own" \
    --arg d3dmetal "$([[ "$(d3dmetal_version)" == off ]] && printf off || printf on)" \
    --arg added "$(d3dmetal_latest)" \
    --argjson profiles "$(game_profiles)" \
    --arg offered_lines "$offered" --arg choices "${choices:-}" "$GRAPHICS_FIT_JQ"'
    def lines: split("\n") | map(select(length > 0));
    ($offered_lines | lines) as $offered |
    ([$choices | lines[] | index("|") as $bar | {key: .[:$bar], value: .[$bar + 1:]}] | from_entries) as $saved |
    . as $detected |
    ($saved | map_values({choice: .})) +
    ($detected | with_entries(.value = game(if .key == "" then $own else ($saved[.key] // "auto") end; .value; $offered; $profiles[.key])))
  ' < <(game_detection)
}

# Refuses CHOICE for game KEY ("" for a game of your own) when it cannot run
# it, saying why.
require_graphics_fit() {
  local key="$1" choice="$2" verdict
  verdict=$(graphics_games | /usr/bin/jq -r --arg key "$key" --arg choice "$2" '
    .[$key] | select(. != null and (.available | index($choice) | not)) |
    .direct3d | map("DirectX \(.)") | join(" and ")')
  [[ -z "$verdict" ]] || die "$(graphics_name "$choice") cannot run this game: it uses $verdict"
}

graphics_name() {
  case "$1" in
    auto) printf 'Automatic\n' ;;
    d3dmetal) printf 'D3DMetal\n' ;;
    dxvk) printf 'DXVK\n' ;;
    dxmt) printf 'DXMT\n' ;;
    builtin) printf 'Built-in\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# Refuses to start game KEY ("" for a game of your own) when nothing it would
# draw with can run it: a Direct3D 12 game without D3DMetal, or on a saved
# choice that cannot.
require_game_runs() {
  local reason
  reason=$(graphics_games | /usr/bin/jq -r --arg key "$1" '
    .[$key] | select(. != null and .works == false) |
    (.direct3d | map("DirectX \(.)") | join(" and ")) as $direct3d |
    if .d3dmetalMissing then "this game needs Apple'"'"'s D3DMetal (\($direct3d)): add it in GameBeyond'"'"'s settings"
    else "\(.layer | {d3dmetal: "D3DMetal", dxvk: "DXVK", dxmt: "DXMT", builtin: "Built-in"}[.] // .) cannot run this game (\($direct3d)): set its Graphics to Automatic" end')
  [[ -z "$reason" ]] || die "$reason"
}
