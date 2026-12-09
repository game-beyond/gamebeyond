# What a game's own files say about it: the Direct3D versions its program
# imports, whether it or its launcher is .NET, and the redistributables Steam
# installs first. Read in Swift (`gamebeyond game-detect`,
# app/Sources/GameBeyondKit/GameDetection); an empty direct3d is unknown.
#
# Kept per environment, read again only when what it was read from changes:
# the library is read every few seconds, and walking a large game's folder
# each time would wake its disk.
DETECTION_VERSION=1

detection_cache() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/game-detection.json"
}

# KEY, STAMP and PATH for each game here: a Steam game's app id, its
# manifest's time (Steam rewrites it as the game updates) and folder, or ""
# and the program a game of your own starts.
detection_targets() {
  local manifest appid directory executable
  if is_launcher; then
    [[ -f "$STEAM_ROOT/steam.exe" ]] || return 0
    for manifest in "$STEAM_ROOT/steamapps"/appmanifest_*.acf; do
      [[ -f "$manifest" ]] || continue
      appid=$(awk -F'"' '$2 == "appid" {print $4; exit}' "$manifest")
      directory=$(awk -F'"' '$2 == "installdir" {print $4; exit}' "$manifest")
      [[ "$appid" =~ ^[0-9]+$ && -n "$directory" ]] || continue
      printf '%s\n%s\n%s\n' "$appid" "$(stat -f %m "$manifest")" "$STEAM_ROOT/steamapps/common/$directory"
    done
    return 0
  fi
  executable=$(plutil -extract 'GameBeyond Launch Executable' raw "$PLIST" 2>/dev/null) || return 0
  executable="$WRAPPER/Contents/drive_c/$executable"
  case "$(printf '%s' "$executable" | tr '[:upper:]' '[:lower:]')" in
    *.exe) [[ ! -f "$executable" ]] ||
             printf '\n%s|%s\n%s\n' "$(stat -f %m "$executable")" "$executable" "$executable" ;;
  esac
}

# {KEY: {direct3d, dotnet, program, redistributables}}; {} when nothing is read.
game_detection() {
  local cache stamps fresh='{}' key stamp path cached updated
  local -a stale=() keys=() paths=()
  cache=$(detection_cache)
  cached=$(/usr/bin/jq -c --argjson version "$DETECTION_VERSION" \
    'select(.version == $version) | .games | objects' "$cache" 2>/dev/null) || cached=''
  [[ -n "$cached" ]] || cached='{}'
  while IFS= read -r key && IFS= read -r stamp && IFS= read -r path; do
    keys+=("$key" "$stamp")
    paths+=("$key" "$path")
  done < <(detection_targets)
  stamps=$(/usr/bin/jq -nc '$ARGS.positional as $list | [range(0; $list | length; 2) |
    {key: $list[.], value: $list[. + 1]}] | from_entries' --args ${keys[@]+"${keys[@]}"})
  while IFS= read -r key; do
    stale+=("$key" "$(pair_value "$key" ${paths[@]+"${paths[@]}"})")
  done < <(/usr/bin/jq -r --argjson stamps "$stamps" \
    '. as $cached | $stamps | to_entries[] | select($cached[.key].stamp != .value) | .key' <<<"$cached")
  if [[ ${#stale[@]} -gt 0 ]]; then
    fresh=$("$GAMEBEYOND_SWIFT" game-detect "${stale[@]}" 2>/dev/null) || fresh='{}'
  fi
  updated=$(/usr/bin/jq -c --argjson fresh "$fresh" --argjson stamps "$stamps" '
    . as $cached | $stamps | to_entries | map(
      if $fresh[.key] then {key, value: {stamp: .value, detection: $fresh[.key]}}
      else {key, value: $cached[.key]} end) | map(select(.value != null)) | from_entries' <<<"$cached")
  if [[ "$updated" != "$cached" ]]; then
    /usr/bin/jq -c --argjson version "$DETECTION_VERSION" '{version: $version, games: .}' \
      <<<"$updated" > "$cache.$$" 2>/dev/null && mv "$cache.$$" "$cache" 2>/dev/null ||
      /bin/rm -f "$cache.$$"
  fi
  /usr/bin/jq -c 'map_values(.detection)' <<<"$updated"
}

# The value after KEY in KEY VALUE pairs.
pair_value() {
  local key="$1"
  shift
  while [[ $# -gt 1 ]]; do
    [[ "$1" != "$key" ]] || { printf '%s\n' "$2"; return 0; }
    shift 2
  done
}

# Before game KEY ("" for a game of your own) starts: .NET (Wine Mono) when
# it or its launcher is a .NET program and this environment lacks it. Never
# holds the game back: what goes wrong is one line.
ensure_game_dotnet() {
  [[ "$(game_detection | /usr/bin/jq -r --arg key "$1" '.[$key].dotnet // false')" == true ]] || return 0
  ! dotnet_installed || return 0
  if environment_running; then
    printf 'warning: this game needs .NET: stop the environment and play again to add it\n' >&2
    return 0
  fi
  printf 'This game needs .NET; adding it first.\n'
  ( install_dotnet ) >/dev/null 2>&1 ||
    printf 'warning: could not add .NET for this game; starting it anyway\n' >&2
}
