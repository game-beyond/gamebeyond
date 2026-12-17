# Which graphics choices can run a game, from the Direct3D versions its files
# import (lib/detection.sh), and the layer that draws it. The one place these
# rules live: the app reads them from `graphics --json`. Advice, never a lock:
# nothing is refused for them, Built-in and a game's saved choice are always
# offered, and an unknown game is offered everything.
#
#   Direct3D 9 or older   DXVK, Built-in
#   Direct3D 10 and 11    D3DMetal, DXVK, DXMT, Built-in
#   Direct3D 12           D3DMetal
GRAPHICS_FIT_JQ='
def fits: if length == 0 then ["d3dmetal", "dxvk", "dxmt", "builtin"]
  else [.[] | if . <= 9 then "dxvk", "builtin"
              elif . <= 11 then "d3dmetal", "dxvk", "dxmt", "builtin"
              else "d3dmetal" end] | unique end;
# What draws a game of known Direct3D on CHOICE; null when that is unknown.
# D3DMetal and DXMT have no Direct3D 9: a launcher game gets Wine'"'"'s own
# then, a game of your own DXVK. On Automatic, a profile avoiding D3DMetal
# keeps the game off it, onto Wine'"'"'s own. $d3dmetal is "on" when this
# environment loads D3DMetal.
def layer($choice; $direct3d; $avoid):
  ($direct3d | any(.[]; . >= 10)) as $modern |
  if ($direct3d | length) == 0 then null
  elif $choice == "auto" then
    if $d3dmetal == "on" and $modern then
      (if $avoid | index("d3dmetal") then "builtin" else "d3dmetal" end)
    elif $launcher then "builtin" else "dxvk" end
  elif $choice == "dxmt" and ($modern | not) then
    (if $launcher then "builtin" else "dxvk" end)
  else $choice end;
# The player'"'"'s choice wins over the profile, the profile over the files:
# Automatic takes a layer the profile names and the engine carries, placed
# beside the game at play (lib/profiles.sh).
def game($choice; $detection; $offered; $profile):
  ($detection.direct3d // []) as $direct3d | ($direct3d | fits) as $fits |
  ($profile.avoid // []) as $avoid |
  ($profile.graphics | if IN("dxvk", "dxmt") and IN($offered[]) then . else "auto" end) as $auto |
  layer(if $choice == "auto" then $auto else $choice end; $direct3d; $avoid) as $drawn |
  layer($auto; $direct3d; $avoid) as $automatic |
  {choice: $choice, direct3d: $direct3d,
   available: ([$offered[] | select(. == "auto" or . == "builtin" or . == $choice or IN($fits[]))] +
     if $auto != "auto" and ("builtin" | IN($offered[]) | not) then ["builtin"] else [] end),
   choiceFits: ($choice == "auto" or ($choice | IN($fits[]))),
   d3dmetalMissing: ($added == "" and ($direct3d == [12] or
     ($direct3d == [] and $profile.graphics == "d3dmetal")))}
  + if $drawn != null and ($drawn | IN($fits[])) then {layer: $drawn} else {} end
  + if $automatic != null and ($automatic | IN($fits[])) then {automatic: $automatic} else {} end
  + if $profile.note then {note: $profile.note} else {} end;
'

# Every game here, keyed by Steam app id, or "" for a game of your own:
#   choice           the saved choice, "auto" when none
#   direct3d         what its files import; [] unknown
#   available        the choices worth offering it
#   choiceFits       whether the saved choice can run it
#   layer            what draws it, when known and able to: d3dmetal, dxvk,
#                    dxmt or builtin
#   automatic        what Automatic would draw it with, the same way
#   d3dmetalMissing  a Direct3D 12 game, and D3DMetal is not added on this Mac
#   note             its profile's (lib/profiles.sh), when it has one
# graphics_games OFFERED CHOICES OWN: the choices a game here may be offered,
# the saved ones as appid|choice lines, and the environment's own choice.
graphics_games() {
  local launcher=false steam=false
  if is_launcher; then
    launcher=true
    [[ ! -f "$STEAM_ROOT/steam.exe" ]] || steam=true
  fi
  /usr/bin/jq -c --argjson launcher "$launcher" --argjson steam "$steam" --arg own "$3" \
    --arg d3dmetal "$([[ "$(d3dmetal_version)" == off ]] && printf off || printf on)" \
    --arg added "$(d3dmetal_latest)" --slurpfile profiles "$GAME_PROFILES" \
    --arg offered_lines "$1" --arg choices "$2" "$GRAPHICS_FIT_JQ"'
    def lines: split("\n") | map(select(length > 0));
    ($offered_lines | lines) as $offered |
    ([$choices | lines[] | index("|") as $bar | {key: .[:$bar], value: .[$bar + 1:]}] | from_entries) as $saved |
    (if $steam then $profiles[0].steam // {} else {} end) as $profiles |
    with_entries(.value = game(if .key == "" then $own else ($saved[.key] // "auto") end;
                               .value; $offered; $profiles[.key]))
  ' < <(game_detection)
}
