# What a game's own files say about it: the Direct3D versions its main
# program imports and whether it, or the launcher beside it, is .NET. Read in
# Swift (`gamebeyond game-detect`, app/Sources/GameBeyondKit/GameDetection),
# which keeps each answer in the environment and reads a game again only
# when its program or Steam's state for it changes. Advice, never a lock: an
# empty direct3d is unknown.

detection_cache() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/game-detection.jsonl"
}

# KEY, FLAGS and PATH for each game here: a Steam game's app id, its
# StateFlags and folder, from one awk over every manifest; or "", "" and the
# program a game of your own starts.
detection_targets() {
  local executable
  if is_launcher; then
    [[ -f "$STEAM_ROOT/steam.exe" ]] || return 0
    set -- "$STEAM_ROOT/steamapps"/appmanifest_*.acf
    [[ -f "$1" ]] || return 0
    COMMON="$STEAM_ROOT/steamapps/common" awk -F'"' '
      FNR == 1 { if (appid != "" && folder != "") print appid "\n" flags "\n" ENVIRON["COMMON"] "/" folder
                 appid = ""; flags = ""; folder = "" }
      $2 == "appid" && appid == "" && $4 ~ /^[0-9]+$/ { appid = $4 }
      $2 == "StateFlags" && flags == "" { flags = $4 }
      $2 == "installdir" && folder == "" { folder = $4 }
      END { if (appid != "" && folder != "") print appid "\n" flags "\n" ENVIRON["COMMON"] "/" folder }
    ' "$@"
    return 0
  fi
  executable=$(plutil -extract 'GameBeyond Launch Executable' raw "$PLIST" 2>/dev/null) || return 0
  case "$(printf '%s' "$executable" | tr '[:upper:]' '[:lower:]')" in
    *.exe) printf '\n\n%s\n' "$WRAPPER/Contents/drive_c/$executable" ;;
  esac
}

# {KEY: {direct3d, dotnet}}; {} when nothing is read.
game_detection() {
  detection_targets | "$GAMEBEYOND_SWIFT" game-detect "$(detection_cache)" 2>/dev/null || printf '{}\n'
}

# Before game KEY ("" for a game of your own) starts: .NET (Wine Mono) when
# its main program, or the launcher beside it, is a .NET program and this
# environment lacks it. Tried once: after a failure it is left to the .NET
# component. Never holds the game back: what goes wrong is one line.
ensure_game_dotnet() {
  local failed="$WRAPPER/Contents/SharedSupport/.dotnet-failed"
  ! dotnet_installed || return 0
  [[ "$(game_detection | /usr/bin/jq -r --arg key "$1" '.[$key].dotnet // false')" == true ]] || return 0
  if [[ -e "$failed" ]]; then
    printf 'warning: this game needs .NET, which could not be added before: add it under Settings, Windows extras\n' >&2
    return 0
  fi
  if environment_running; then
    printf 'warning: this game needs .NET: stop the environment and play again to add it\n' >&2
    return 0
  fi
  printf 'This game needs .NET; adding it first.\n'
  if ! ( install_dotnet ) 2>/dev/null; then
    : > "$failed"
    printf 'warning: could not add .NET for this game; starting it anyway\n' >&2
  fi
}
