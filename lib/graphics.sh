# One "Graphics" choice in place of a renderer per Direct3D version: for the
# environment, and per game inside a launcher. See docs/runtime.md, "Graphics".
#
# A game of your own is its whole environment, so its choice maps onto the
# environment's own renderers and D3DMetal. A launcher's games share one
# environment, so a game's choice travels with the game instead: the renderer's
# DLLs sit beside its programs, where Windows looks first.
#
# Wine prefers its built-in copy of these even with one beside the program;
# nothing but a placed renderer has a native one.
NATIVE_FIRST_DLLS='d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi'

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
  grep -qxF -- "$1" <<<"$2"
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

# What a launcher game may be set to; APPID adds what only that one needs.
game_graphics_available() {
  is_launcher && [[ -f "$STEAM_ROOT/steam.exe" ]] || return 0
  local id
  printf 'auto\n'
  for id in dxvk dxmt; do
    ! engine_carries "$id" || printf '%s\n' "$id"
  done
  # Only distinct from Automatic while that means D3DMetal, or its profile's layer.
  if [[ "$(d3dmetal_version)" != off || ( -n "${1:-}" && -n "$(profile_layer "$1")" ) ]]; then
    printf 'builtin\n'
  fi
}

game_graphics_choice() {
  plutil -extract "GameBeyond Graphics $1" raw "$PLIST" 2>/dev/null || printf 'auto\n'
}

# What a game's CHOICE (its saved one by default) is acted on as: Automatic
# takes its profile's layer, when it has one (lib/profiles.sh).
game_graphics_effective() {
  local choice="${2:-$(game_graphics_choice "$1")}" layer=''
  [[ "$choice" != auto ]] || layer=$(profile_layer "$1")
  printf '%s\n' "${layer:-$choice}"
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

# appid|choice for every installed game with a choice of its own or a
# profile's layer placed beside it: what is in effect, not only what was
# chosen. A choice outlives its game, and one on DXVK slows D3DMetal's games.
game_graphics_in_effect() {
  local appid layer folder saved
  saved=$(game_graphics_choices)
  while IFS='|' read -r appid layer; do
    ! ( game_folder "$appid" ) >/dev/null 2>&1 || printf '%s|%s\n' "$appid" "$layer"
  done <<<"$saved"
  while IFS='|' read -r appid layer; do
    folder=$(game_folder "$appid" 2>/dev/null) || continue
    [[ ! -f "$folder/.gamebeyond-graphics.json" ]] || printf '%s|%s\n' "$appid" "$layer"
  done < <(profile_layers "$saved")
}

# Applies at the game's next start, the launcher running or not: the files sit
# beside the game and the registry is read as each program starts. Built-in
# is the exception, an exclusion the launcher hands its games when it starts.
set_game_graphics() {
  local appid="$1" choice="$2" folder previous effective waits=DXVK
  require_wrapper
  [[ "$appid" =~ ^[0-9]+$ ]] || die 'graphics --game requires a numeric Steam app id'
  offered "$choice" "$(game_graphics_available "$appid")" ||
    die "graphics for a game must be one of: $(game_graphics_available "$appid" | paste -sd' ' -)"
  folder=$(game_folder "$appid")
  previous=$(game_graphics_choice "$appid")
  effective=$(game_graphics_effective "$appid" "$choice")
  if [[ "$previous" == builtin ]] || ! offered "$effective" "$(game_graphics_live)"; then
    [[ "$choice" != builtin && "$previous" != builtin ]] || waits=Built-in
    ! environment_running ||
      die "stop the environment first: $waits for a game takes effect when the launcher starts"
  elif game_running "$folder"; then
    die "quit the game first: its programs are running"
  fi
  place_game_renderer "$folder" "$effective"
  record_game_graphics "$appid" "$choice"
  if ! write_native_first "$(game_programs "$folder")"; then
    # as it was: the registry is what makes the placed DLLs count
    ( place_game_renderer "$folder" "$(game_graphics_effective "$appid" "$previous")" ) 2>/dev/null || true
    record_game_graphics "$appid" "$previous"
    die "could not set $choice for this game: $NATIVE_FIRST_ERROR"
  fi
  printf 'Graphics for game %s set to %s.\n' "$appid" "$choice"
  # The launcher keeps MoltenVK for its games while one is on DXVK or DXMT,
  # which slows D3DMetal's; leaving it takes a restart.
  if [[ -z "$(placed_game_programs)" && "$(d3dmetal_version)" != off &&
        "$(plutil -extract 'GameBeyond Launcher Vulkan' raw "$PLIST" 2>/dev/null)" == libMoltenVK.dylib ]] &&
     environment_running; then
    printf 'D3DMetal games run faster after Steam restarts.\n'
  fi
}

record_game_graphics() {
  if [[ "$2" == auto ]]; then
    plutil -remove "GameBeyond Graphics $1" "$PLIST" 2>/dev/null || true
  else
    plutil -replace "GameBeyond Graphics $1" -string "$2" "$PLIST"
  fi
}

# Choices recorded before each program kept its own order lack it, and the
# launch no longer hands one to every program, so a launch writes what is
# missing. Read from user.reg first: a launch with nothing missing pays no Wine
# start.
sync_native_first() {
  is_launcher || return 0
  local missing
  missing=$(programs_missing_native_first "$(placed_game_programs)")
  [[ -z "$missing" ]] || write_native_first "$missing" keep-server ||
    printf 'warning: %s\n' "$NATIVE_FIRST_ERROR" >&2
}

# Those of PROGRAMS whose own DllOverrides in user.reg lack any renderer DLL's
# native-first value.
programs_missing_native_first() {
  [[ -n "$1" ]] || return 0
  PROGRAMS="$1" DLLS="$NATIVE_FIRST_DLLS" awk '
    BEGIN {
      count = split(ENVIRON["PROGRAMS"], list, "\n")
      for (i = 1; i <= count; i++) if (list[i] != "") found[list[i]] = 0
      split(ENVIRON["DLLS"], dlls, " ")
      for (i in dlls) { wanted["\"" dlls[i] "\"=\"native,builtin\""] = 1; total++ }
      prefix = "[software\\\\wine\\\\appdefaults\\\\"
      suffix = "\\\\dlloverrides]"
    }
    /^\[/ {
      program = ""
      header = tolower($0)
      sub(/\] [0-9]+$/, "]", header)
      if (index(header, prefix) == 1 && substr(header, length(header) - length(suffix) + 1) == suffix)
        program = substr(header, length(prefix) + 1, length(header) - length(prefix) - length(suffix))
      next
    }
    program in found && ($0 in wanted) { found[program]++ }
    END { for (program in found) if (found[program] < total) print program }
  ' "$(environment_prefix)/user.reg" 2>/dev/null || printf '%s\n' "$1"
}

# Whether a program of the game in FOLDER runs. Windows programs are not
# named in the process list, but each maps its program and DLLs from there.
game_running() {
  local folder
  folder=$(cd -P "$1" 2>/dev/null && pwd) || return 1
  FOLDER="n$folder/" LC_ALL=C awk 'index($0, ENVIRON["FOLDER"]) == 1 { found = 1; exit }
    END { exit !found }' < <(LC_ALL=en_US.UTF-8 lsof -w -d txt -Fn 2>/dev/null)
}

# Lower-case program names of every game with a placed renderer.
placed_game_programs() {
  local appid choice
  while IFS='|' read -r appid choice; do
    case "$choice" in
      dxvk|dxmt) game_programs "$(game_folder "$appid" 2>/dev/null)" || true ;;
    esac
  done < <(game_graphics_in_effect) | sort -u
}

# Native first for the renderer DLLs in each of PROGRAMS' own DllOverrides
# (HKCU\Software\Wine\AppDefaults\<program>), which Wine reads as that
# program starts, so no launcher restart is needed. A program no game with a
# placed renderer has loses those values; any others under its key stay.
# Through the engine's reg, never user.reg: a running Wine server keeps the
# registry and writes over that file. Unicode, for any program name. With
# keep-server, a Wine start follows, so the server is not waited out. On
# failure, NATIVE_FIRST_ERROR says why.
write_native_first() {
  local programs="$1" keep="${2:-}" placed program dll file output status=0 was_running=0
  [[ -n "$programs" ]] || return 0
  placed=$(placed_game_programs)
  file="$(environment_prefix)/drive_c/windows/temp/gamebeyond-graphics-$$.reg"
  mkdir -p "$(dirname "$file")"
  {
    printf '\xff\xfe'
    {
      printf 'Windows Registry Editor Version 5.00\r\n'
      while IFS= read -r program; do
        printf '\r\n[HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\%s\\DllOverrides]\r\n' "$program"
        for dll in $NATIVE_FIRST_DLLS; do
          if offered "$program" "$placed"; then
            printf '"%s"="native,builtin"\r\n' "$dll"
          else
            printf '"%s"=-\r\n' "$dll"
          fi
        done
      done <<<"$programs"
    } | iconv -f UTF-8 -t UTF-16LE
  } > "$file"
  [[ -n "$keep" ]] || ! environment_running || was_running=1
  output=$(run_gamebeyond_wine reg import "C:\\windows\\temp\\${file##*/}" 2>&1) || status=$?
  /bin/rm -f "$file"
  # the server started for this alone saves the registry as it exits
  [[ -n "$keep" || "$was_running" == 1 ]] || run_gamebeyond_command wineserver -w || true
  if [[ "$status" != 0 ]]; then
    output=$(sed -n 's/^error: //p; /[^[:space:]]/p' <<<"$output" | tail -n 1)
    NATIVE_FIRST_ERROR="Wine's registry tool failed (exit $status${output:+: $output})"
    return 1
  fi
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

# Exported at launch, after D3DMetal's own variables. A game on Built-in is
# kept off D3DMetal by name: the engine reads that list only from the
# environment. Nothing here names the renderer DLLs: WINEDLLOVERRIDES would
# win over each program's own native-first order (write_native_first).
graphics_environment() {
  is_launcher || return 0
  local appid choice names folder in_effect placed=0 excluded="${GAMEBEYOND_DLLPATH_FIRST_EXCLUDE:-}"
  in_effect=$(game_graphics_in_effect)
  while IFS='|' read -r appid choice; do
    case "$choice" in
      dxvk|dxmt) placed=1 ;;
      builtin)
        names=$(game_programs "$(game_folder "$appid" 2>/dev/null)" | paste -sd: -)
        [[ -z "$names" ]] || excluded="${excluded:+$excluded:}$names"
        ;;
    esac
  done <<<"$in_effect"
  # on Automatic, kept off D3DMetal by their profile
  while IFS= read -r appid; do
    folder=$(game_folder "$appid" 2>/dev/null) || continue
    names=$(game_programs "$folder" | paste -sd: -)
    [[ -z "$names" ]] || excluded="${excluded:+$excluded:}$names"
  done < <(launcher_games_avoiding_d3dmetal "$in_effect")
  if [[ "$placed" == 0 && "${CX_ACTIVE_GRAPHICS_BACKEND:-}" == d3dmetal ]]; then
    # MoltenVK chosen directly nearly halves D3DMetal's frame rate; the Khronos
    # loader hides it, and no library at all stops a game Steam starts. It
    # hides it from DXVK as well, so the launcher keeps this until it restarts.
    export CX_LIBVULKAN=libvulkan.1.dylib
  fi
  [[ -z "$excluded" || -z "${GAMEBEYOND_DLLPATH_FIRST:-}" ]] ||
    export GAMEBEYOND_DLLPATH_FIRST_EXCLUDE="$excluded"
  # what the launcher's games inherit, for game_graphics_live
  if [[ -n "${RECORD_GAMES_VULKAN:-}" ]]; then
    plutil -replace 'GameBeyond Launcher Vulkan' -string "${CX_LIBVULKAN:-}" "$PLIST" 2>/dev/null || true
  fi
}

# The choices a game can change to while its launcher runs, and from anything
# but Built-in: that reaches a game only through the launcher's start, and so
# does DXVK when the launcher started on the Khronos loader, which hides
# MoltenVK from it.
game_graphics_live() {
  printf 'auto\n'
  ! engine_carries dxmt || printf 'dxmt\n'
  engine_carries dxvk || return 0
  [[ "$(plutil -extract 'GameBeyond Launcher Vulkan' raw "$PLIST" 2>/dev/null)" == libvulkan.1.dylib ]] &&
    environment_running || printf 'dxvk\n'
}

graphics_json() {
  require_wrapper
  local choice environment_available game_available choices='' offered
  choice=$(environment_graphics_choice)
  environment_available=$(environment_graphics_available)
  game_available=$(game_graphics_available)
  offered=$environment_available
  if is_launcher; then
    choices=$(game_graphics_choices)
    offered=$game_available
  fi
  /usr/bin/jq -nc --argjson games "$(graphics_games "$offered" "$choices" "$choice")" \
    --arg choice "$choice" \
    --arg effective "$(environment_graphics_effective)" \
    --arg environment_available "$environment_available" \
    --arg game_available "$game_available" \
    --arg game_live "$(game_graphics_live)" '
    def lines: split("\n") | map(select(length > 0));
    {environment: {choice: $choice, effective: $effective,
                   available: ($games[""].available // ($environment_available | lines))},
     games: $games,
     gameAvailable: ($game_available | lines),
     gameLive: ($game_live | lines)}'
}

print_graphics() {
  local appid choice saved
  printf 'environment  %s (automatic means %s)\n' \
    "$(environment_graphics_choice)" "$(environment_graphics_effective)"
  saved=$(game_graphics_choices)
  while IFS='|' read -r appid choice; do
    [[ -n "$appid" ]] || continue
    if offered "$appid|$choice" "$saved"; then
      printf 'game %-8s %s\n' "$appid" "$choice"
    else
      printf 'game %-8s auto (its profile placed %s)\n' "$appid" "$choice"
    fi
  done < <(game_graphics_in_effect)
}
