# One "Graphics" choice in place of a renderer per Direct3D version: for the
# environment, and per game inside a launcher. See docs/runtime.md, "Graphics".
#
# A game of your own is its whole environment, so its choice maps onto the
# environment's own renderers and D3DMetal. A launcher's games share one
# environment, so a game's choice travels with the game instead: the renderer's
# DLLs sit beside its programs, where Windows looks first.
GRAPHICS_OVERRIDE='d3d9,d3d10,d3d10_1,d3d10core,d3d11,dxgi=n,b'

is_launcher() {
  client_name "$ENV_ID" >/dev/null 2>&1
}

graphics_payloads() {
  printf '%s\n' "$GAMEBEYOND_ENGINE/share/gamebeyond/renderers"
}

engine_carries() {
  /usr/bin/jq -e --arg id "$1" '.renderers | any(.id == $id and .kind == "payload")' \
    "$(graphics_payloads)/renderers.json" >/dev/null 2>&1
}

# Not a pipeline into `grep -q`: it exits at the first match, and `pipefail`
# then reports the writer's SIGPIPE as a failure.
offered() {
  grep -qx "$1" <<<"$2"
}

environment_graphics_available() {
  printf 'auto\n'
  if is_launcher; then
    [[ -z "$(d3dmetal_latest)" ]] || printf 'builtin\n'
    return 0
  fi
  local id
  for id in dxvk dxmt; do
    ! engine_carries "$id" || printf '%s\n' "$id"
  done
  printf 'builtin\n'
}

environment_graphics_choice() {
  if is_launcher; then
    if [[ -n "$(d3dmetal_latest)" && "$(d3dmetal_version)" == off ]]; then
      printf 'builtin\n'
    else
      printf 'auto\n'
    fi
    return 0
  fi
  plutil -extract 'GameBeyond Graphics' raw "$PLIST" 2>/dev/null || printf 'auto\n'
}

# What Automatic resolves to here.
environment_graphics_effective() {
  if [[ -n "$(d3dmetal_latest)" ]]; then
    printf 'd3dmetal\n'
  elif is_launcher; then
    printf 'builtin\n'
  else
    printf 'dxvk\n'
  fi
}

set_environment_graphics() {
  local choice="$1" api
  require_wrapper
  require_stopped
  offered "$choice" "$(environment_graphics_available)" ||
    die "graphics must be one of: $(environment_graphics_available | paste -sd' ' -)"
  if is_launcher; then
    case "$choice" in
      auto) [[ -z "$(d3dmetal_latest)" ]] || set_d3dmetal on >/dev/null ;;
      builtin) set_d3dmetal off >/dev/null ;;
    esac
  else
    if [[ "$choice" == auto && -n "$(d3dmetal_latest)" ]]; then
      set_d3dmetal on >/dev/null
    else
      set_d3dmetal off >/dev/null
    fi
    for api in d3d9 d3d10 d3d11; do
      select_renderer "$api" "$(environment_graphics_renderer "$choice" "$api")" >/dev/null
    done
    if [[ "$choice" == auto ]]; then
      plutil -remove 'GameBeyond Graphics' "$PLIST" 2>/dev/null || true
    else
      plutil -replace 'GameBeyond Graphics' -string "$choice" "$PLIST"
    fi
  fi
  printf 'Graphics set to %s.\n' "$choice"
}

# The engine renderer a choice means for one Direct3D version. D3DMetal has no
# Direct3D 9 and DXMT none either, so DXVK keeps that one.
environment_graphics_renderer() {
  local choice="$1" api="$2"
  case "$choice" in
    builtin) printf 'default\n' ;;
    dxmt) [[ "$api" == d3d9 ]] && printf 'dxvk\n' || printf 'dxmt\n' ;;
    dxvk) printf 'dxvk\n' ;;
    auto)
      if [[ -n "$(d3dmetal_latest)" && "$api" != d3d9 ]]; then
        printf 'default\n'
      else
        printf 'dxvk\n'
      fi
      ;;
  esac
}

game_graphics_available() {
  is_launcher && [[ -f "$STEAM_ROOT/steam.exe" ]] || return 0
  local id
  printf 'auto\n'
  for id in dxvk dxmt; do
    ! engine_carries "$id" || printf '%s\n' "$id"
  done
  # Only distinct from Automatic while D3DMetal is what Automatic means.
  [[ "$(d3dmetal_version)" == off ]] || printf 'builtin\n'
}

game_graphics_choice() {
  plutil -extract "GameBeyond Graphics $1" raw "$PLIST" 2>/dev/null || printf 'auto\n'
}

game_folder() {
  local manifest="$STEAM_ROOT/steamapps/appmanifest_$1.acf" directory
  [[ -f "$manifest" ]] || die "Steam game $1 is not installed"
  directory=$(awk -F'"' '$2 == "installdir" {print $4; exit}' "$manifest")
  [[ -n "$directory" ]] || die "Steam game $1 has no install folder"
  printf '%s\n' "$STEAM_ROOT/steamapps/common/$directory"
}

# appid|choice for every game with a choice of its own. Keys listed from the
# XML form and read one by one: JSON cannot hold a date or data value, so
# converting the whole list to it failed on one and lost every choice.
game_graphics_choices() {
  local listing key choice
  listing=$(plutil -convert xml1 -o - "$PLIST" 2>/dev/null) || return 0
  while IFS= read -r key; do
    choice=$(plutil -extract "$key" raw "$PLIST" 2>/dev/null) || continue
    printf '%s|%s\n' "${key#GameBeyond Graphics }" "$choice"
  done < <(sed -n 's|^[[:space:]]<key>\(GameBeyond Graphics [0-9][0-9]*\)</key>$|\1|p' <<<"$listing" | LC_ALL=C sort)
}

set_game_graphics() {
  local appid="$1" choice="$2" folder
  require_wrapper
  require_stopped
  [[ "$appid" =~ ^[0-9]+$ ]] || die 'graphics --game requires a numeric Steam app id'
  offered "$choice" "$(game_graphics_available)" ||
    die "graphics for a game must be one of: $(game_graphics_available | paste -sd' ' -)"
  folder=$(game_folder "$appid")
  place_game_renderer "$folder" "$choice"
  if [[ "$choice" == auto ]]; then
    plutil -remove "GameBeyond Graphics $appid" "$PLIST" 2>/dev/null || true
  else
    plutil -replace "GameBeyond Graphics $appid" -string "$choice" "$PLIST"
  fi
  printf 'Graphics for game %s set to %s.\n' "$appid" "$choice"
}

# Takes away what an earlier choice placed, then places this one's DLLs beside
# every program of the game, in that program's own bitness. A DLL the game
# ships itself is never replaced.
place_game_renderer() {
  local folder="$1" choice="$2" receipt="$1/.gamebeyond-graphics.json" path
  if [[ -e "$receipt" ]]; then
    while IFS= read -r -d '' path; do
      path=$(placed_file "$folder" "$path") || continue
      /bin/rm -f "$folder/$path"
    done < <(/usr/bin/jq --raw-output0 '.[] | strings' "$receipt" 2>/dev/null)
    /bin/rm -f "$receipt"
  fi
  [[ "$choice" == dxvk || "$choice" == dxmt ]] || return 0
  copy_game_renderer "$folder" "$choice" "$receipt" ||
    die "could not place $choice beside this game: it has no program we can serve, or it ships these DLLs itself"
}

# Prints PATH, a receipt entry, relative to FOLDER when it names a regular
# file inside it: the receipt sits where a Windows program can write, so it
# is not trusted to name anything else. One already gone is skipped quietly,
# anything else with a warning. Receipts before this version held absolute
# paths inside FOLDER; those are taken as relative to it.
placed_file() {
  local folder="$1" path="$2" real_folder="" parent=""
  path=${path#"$folder/"}
  if [[ -n "$path" && "$path" != /* && "/$path/" != */../* ]]; then
    [[ -e "$folder/$path" || -L "$folder/$path" ]] || return 1
    real_folder=$(cd -P "$folder" 2>/dev/null && pwd) || return 1
    parent=$(cd -P "$(dirname "$folder/$path")" 2>/dev/null && pwd) || parent=""
  fi
  if [[ -z "$path" || "$path" == /* || "/$path/" == */../* || -L "$folder/$path" ||
        ! -f "$folder/$path" || "$parent/" != "$real_folder/"* ]]; then
    printf 'warning: left %s alone: the graphics receipt may only name files it placed in the game folder\n' "$path" >&2
    return 1
  fi
  printf '%s\n' "$path"
}

copy_game_renderer() {
  local folder="$1" choice="$2" receipt="$3" payloads directory arch source name index
  local -a names=() copies=() targets=()
  payloads=$(graphics_payloads)
  while IFS= read -r name; do names+=("$name"); done < <(
    /usr/bin/jq -er --arg id "$choice" '
      first(.renderers[] | select(.id == $id)) | [.apis[].dlls // [] | .[]] | unique | .[]' \
      "$payloads/renderers.json")
  while IFS= read -r -d '' directory && IFS= read -r -d '' arch; do
    source="$payloads/$choice/$arch"
    for name in ${names[@]+"${names[@]}"}; do
      [[ -f "$source/$name.dll" ]] || continue
      [[ -z "$(find "$directory" -mindepth 1 -maxdepth 1 -iname "$name.dll" -print -quit)" ]] || return 1
      copies+=("$source/$name.dll")
      targets+=("$directory/$name.dll")
    done
  done < <(game_program_architectures "$folder")
  [[ ${#copies[@]} -gt 0 ]] || return 1
  # Recorded before any is copied, so whatever a failed or killed copy placed
  # is taken away like the rest, not mistaken for the game's own next time.
  /usr/bin/jq -nc '$ARGS.positional' --args "${targets[@]#"$folder/"}" > "$receipt" || return 1
  for ((index = 0; index < ${#copies[@]}; index++)); do
    if ! /bin/cp "${copies[index]}" "${targets[index]}"; then
      /bin/rm -f "${targets[@]}" "$receipt"
      return 1
    fi
  done
}

# Each directory holding a program of the game, with the architecture its
# programs ask for: x86_64 when any of them does, else i386. The machine type
# is read from the PE header, which is binary work for perl.
game_program_architectures() {
  find "$1" -maxdepth 7 -iname '*.exe' ! -type d -print0 2>/dev/null | /usr/bin/perl -e '
    $/ = "\0";
    my %architectures;
    while (my $path = <STDIN>) {
      chomp $path;
      open(my $program, "<:raw", $path) or next;
      read($program, my $header, 0x40) == 0x40 or next;
      seek($program, unpack("V", substr($header, 0x3C, 4)) + 4, 0) or next;
      read($program, my $bytes, 2) == 2 or next;
      my $machine = unpack("v", $bytes);
      my $architecture = $machine == 0x8664 ? "x86_64-windows" : $machine == 0x014C ? "i386-windows" : next;
      (my $directory = $path) =~ s{/[^/]*\z}{};
      $architectures{$directory}{$architecture} = 1;
    }
    for my $directory (sort keys %architectures) {
      print $directory, "\0", ($architectures{$directory}{"x86_64-windows"} ? "x86_64-windows" : "i386-windows"), "\0";
    }'
}

# Lower-case program names of a game, for the loader's exclusion list.
game_programs() {
  find "$1" -maxdepth 7 -iname '*.exe' -exec basename {} \; 2>/dev/null | tr '[:upper:]' '[:lower:]' | sort -u
}

# Exported at launch, after D3DMetal's own variables. A placed renderer needs
# Windows' native-first order, which Wine does not use for these DLLs by
# default; nothing else has a native copy, so nothing else changes. A game on
# Built-in is kept off D3DMetal by name.
graphics_environment() {
  is_launcher || return 0
  local appid choice names placed=0 excluded="${GAMEBEYOND_DLLPATH_FIRST_EXCLUDE:-}"
  while IFS='|' read -r appid choice; do
    case "$choice" in
      dxvk|dxmt) placed=1 ;;
      builtin)
        names=$(game_programs "$(game_folder "$appid" 2>/dev/null)" | paste -sd: -)
        [[ -z "$names" ]] || excluded="${excluded:+$excluded:}$names"
        ;;
    esac
  done < <(game_graphics_choices)
  if [[ "$placed" == 1 ]]; then
    export WINEDLLOVERRIDES="$WINEDLLOVERRIDES;$GRAPHICS_OVERRIDE"
  elif [[ "${CX_ACTIVE_GRAPHICS_BACKEND:-}" == d3dmetal ]]; then
    # MoltenVK chosen directly nearly halves D3DMetal's frame rate; the Khronos
    # loader hides it, and no library at all stops a game Steam starts
    export CX_LIBVULKAN=libvulkan.1.dylib
  fi
  [[ -z "$excluded" || -z "${GAMEBEYOND_DLLPATH_FIRST:-}" ]] ||
    export GAMEBEYOND_DLLPATH_FIRST_EXCLUDE="$excluded"
}

graphics_json() {
  require_wrapper
  /usr/bin/jq -nc \
    --arg choice "$(environment_graphics_choice)" \
    --arg effective "$(environment_graphics_effective)" \
    --arg environment_available "$(environment_graphics_available)" \
    --arg game_available "$(game_graphics_available)" \
    --arg games "$(game_graphics_choices)" '
    def lines: split("\n") | map(select(length > 0));
    {environment: {choice: $choice, effective: $effective, available: ($environment_available | lines)},
     games: ([$games | lines[] | index("|") as $bar | {key: .[:$bar], value: {choice: .[$bar + 1:]}}] | from_entries),
     gameAvailable: ($game_available | lines)}'
}

print_graphics() {
  local appid choice
  printf 'environment  %s (automatic means %s)\n' \
    "$(environment_graphics_choice)" "$(environment_graphics_effective)"
  while IFS='|' read -r appid choice; do
    printf 'game %-8s %s\n' "$appid" "$choice"
  done < <(game_graphics_choices)
}
