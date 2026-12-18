#!/bin/bash
# Steam and the other game clients: installing, launching and games.
#
# Sourced by bin/gamebeyond; not run on its own.

# Windows game clients this can fetch and install, as id|name|url|filename.
# Every URL is the vendor's own current installer; nothing is redistributed
# here. Each was checked to return a binary rather than an error page.
# id|name|url|filename|the client's own executable inside the prefix.
#
# The last field decides whether a client is really installed. A directory is
# not enough: Rockstar's installer unpacks 98 MB of support files and only then
# fetches the launcher itself, so an interrupted install leaves a populated
# directory with no launcher in it.
#
# Alphabetical by name: any popularity ordering is a judgement that ages badly,
# and a list someone scans for a name is easier to scan when it is sorted.
client_catalog() {
  cat <<'CATALOG'
battlenet|Battle.net|https://www.battle.net/download/getInstallerForGame?os=win&gameProgram=BATTLENET_APP&version=LIVE|Battle.net-Setup.exe|Program Files (x86)/Battle.net/Battle.net.exe
ea|EA app|https://origin-a.akamaihd.net/EA-Desktop-Client-Download/installer-releases/EAappInstaller.exe|EAappInstaller.exe|Program Files/Electronic Arts/EA Desktop/EA Desktop/EADesktop.exe
epic|Epic Games Store|https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncherInstaller.msi|EpicGamesLauncherInstaller.msi|Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe
gog|GOG Galaxy|https://webinstallers.gog-statics.com/download/GOG_Galaxy_2.0.exe|GOG_Galaxy_2.0.exe|Program Files/GOG Galaxy/GalaxyClient.exe
rockstar|Rockstar Games Launcher|https://gamedownloads.rockstargames.com/public/installer/Rockstar-Games-Launcher.exe|Rockstar-Games-Launcher.exe|Program Files/Rockstar Games/Launcher/Launcher.exe
steam|Steam|https://cdn.akamai.steamstatic.com/client/installer/SteamSetup.exe|SteamSetup.exe|Program Files (x86)/Steam/steam.exe
ubisoft|Ubisoft Connect|https://ubistatic3-a.akamaihd.net/orbit/launcher_installer/UbisoftConnectInstaller.exe|UbisoftConnectInstaller.exe|Program Files (x86)/Ubisoft/Ubisoft Game Launcher/upc.exe
CATALOG
}

client_name() {
  local id name rest
  while IFS='|' read -r id name rest; do
    [[ "$id" == "$1" ]] && { printf '%s\n' "$name"; return 0; }
  done < <(client_catalog)
  return 1
}

# Flags required by a client's own embedded browser. These apply only to the
# launcher executable; games started by it retain the environment's selected
# Direct3D renderer. Battle.net's CEF otherwise starts ANGLE's Vulkan backend,
# requests VK_KHR_win32_surface from Wine/MoltenVK, and terminates its GPU
# process because that Windows surface extension cannot exist on macOS.
# Installers run without a click where they can: Steam and Ubisoft Connect
# (NSIS) and Epic (MSI) silently; Battle.net past its language screen, which
# the app's own settings change later. EA's would otherwise start the app
# while the install is still being reported; it still needs one click.
client_installer_args() {
  case "$1" in
    steam|ubisoft) printf '%s\n' /S ;;
    epic) printf '%s\n' /qn ;;
    battlenet) printf '%s\n' --lang=enUS ;;
    ea) printf '%s\n' 'EAX_LAUNCH_CLIENT=0' ;;
  esac
}

# EALauncher.exe passes no arguments on, so EA starts as EADesktop.exe.
# Battle.net draws with SwiftShader inside its browser process: a separate GPU
# process dies and leaves the window transparent. Battle.net Launcher.exe
# would drop these, so the catalogue starts Battle.net.exe.
client_launch_flags() {
  case "$1" in
    steam) printf '%s\n' "$STEAM_ARGS" ;;
    battlenet) printf '%s\n' '--disable-gpu-compositing --from-launcher --in-process-gpu --use-gl=swiftshader' ;;
    ea) printf '%s\n' '--disable-gpu' ;;
  esac
}

# Battle.net's CEF renderer writes to pages Windows maps copy-on-write and
# crash-loops without it (WineHQ 29384); the engine simulates them on request.
client_environment() {
  case "$ENV_ID" in
    battlenet) export WINE_SIMULATE_WRITECOPY=1 ;;
    ea) ea_app_environment ;;
    steam) ! steam_uses_ea_app || ea_app_environment ;;
  esac
}

# The EA app draws its window with Qt over ANGLE, which loses the web page in
# it on Direct3D 11; ANGLE's own software drawing shows it. Its browser then
# must not start a GPU process, which crashes. Chromium names its platform
# itself, so the variable reaches only programs that leave it to ANGLE.
ea_app_environment() {
  export ANGLE_DEFAULT_PLATFORM=swiftshader
  export GAMEBEYOND_APPEND_SWITCHES='EADesktop.exe=--in-process-gpu --disable-gpu --disable-gpu-compositing'
}

# Whether the EA app is here, or a game that brings it along: known before that
# game's first start installs it, as Steam hands its games what it started with.
steam_uses_ea_app() {
  local script
  [[ ! -d "$(environment_prefix)/drive_c/Program Files/Electronic Arts/EA Desktop" ]] || return 0
  for script in "$STEAM_ROOT"/steamapps/common/*/EAappInstaller_installScript.vdf; do
    [[ ! -f "$script" ]] || return 0
  done
  return 1
}

# Wine keeps a Windows symbolic link as a folder named NAME? holding the link
# in its user.WINEREPARSE attribute, so the Mac sees no NAME. EA installs to
# a versioned folder and links EA Desktop\EA Desktop to it. Prints PATH under
# DRIVE with such links followed; only relative ones, never leaving the drive.
resolve_wine_links() {
  local drive="$1" resolved='' part target
  local IFS=/
  for part in $2; do
    if [[ ! -e "$drive/${resolved:+$resolved/}$part" && -d "$drive/${resolved:+$resolved/}$part?" ]]; then
      part=$(xattr -px user.WINEREPARSE "$drive/${resolved:+$resolved/}$part?" 2>/dev/null |
        perl -MEncode -0777 -ne '
          s/\s+//g; my $data = pack("H*", $_);
          my ($tag, $offset, $length, $flags) = unpack("V x4 v v x4 V", $data);
          exit 1 unless defined $flags && $tag == 0xA000000C && ($flags & 1);
          my $target = decode("UTF-16LE", substr($data, 20 + $offset, $length));
          $target =~ tr{\\}{/};
          exit 1 if $target eq "" || $target =~ m{(^|/)\.\.?(/|$)};
          binmode STDOUT, ":utf8"; print $target') || return 1
    fi
    resolved="${resolved:+$resolved/}$part"
  done
  printf '%s\n' "$resolved"
}

# Launchers that install but cannot show their window yet (their embedded
# browser draws nothing on this engine). Not offered; one already made stays.
client_not_working() {
  case "$1" in ubisoft) return 0 ;; esac
  return 1
}

# id|name|state, where state is one of:
#   available   no environment
#   incomplete  an environment exists but the client is not in it, which is
#               what an interrupted install leaves; still usable, so it can be
#               retried or repaired rather than thrown away
#   installed   both
#   offline     moved to a disk that is not connected
list_clients() {
  local id name url file dir state
  while IFS='|' read -r id name url file dir; do
    [[ -n "$id" ]] || continue
    ! client_not_working "$id" || [[ -d "$ENVIRONMENTS/$id.app" ]] || continue
    if environment_offline "$ENVIRONMENTS/$id.app"; then
      state=offline
    elif [[ ! -d "$ENVIRONMENTS/$id.app" ]]; then
      state=available
    elif dir=$(resolve_wine_links "$ENVIRONMENTS/$id.app/Contents/drive_c" "$dir") &&
         [[ -f "$ENVIRONMENTS/$id.app/Contents/drive_c/$dir" ]]; then
      state=installed
    else
      state=incomplete
    fi
    printf '%s|%s|%s\n' "$id" "$name" "$state"
  done < <(client_catalog)
}

# Removing a client removes its environment, and with it that client's games.
# Isolation is what makes this safe to do without touching anything else.
remove_client() {
  local id="$1" name target
  name=$(client_name "$id") || die "unknown client: $id (see: gamebeyond clients)"
  target="$ENVIRONMENTS/$id.app"
  [[ -d "$target" || -L "$target" ]] || die "$name is not installed"
  remove_environment "$id"
}

# Points an environment at its own client, so launching it starts that client
# rather than whatever the base was configured for. Steam keeps its extra
# arguments: its Chromium UI needs them on Apple silicon. Run before every
# launch, so a link a client's update moved is followed anew.
configure_client_launch() {
  local id="$1" exe
  IFS='|' read -r _ _ _ _ exe < <(client_catalog | grep "^$id|") || true
  [[ -n "$exe" ]] || return 0
  exe=$(resolve_wine_links "$WRAPPER/Contents/drive_c" "$exe") || return 0
  [[ -f "$WRAPPER/Contents/drive_c/$exe" ]] || return 0
  apply_launch_executable "$exe"
  return 0
}

# Steam's environment predates the key; no other one may fall back to Steam,
# or a launcher not found after its install showed and started Steam.
current_launch_executable() {
  local executable
  executable=$(plutil -extract 'GameBeyond Launch Executable' raw "$PLIST" 2>/dev/null) ||
    { [[ "$ENV_ID" == steam ]] && executable='Program Files (x86)/Steam/Steam.exe'; } ||
    return 0
  printf '%s\n' "$executable"
}

# Without one, Wine would be started on nothing and still say "Starting".
require_launch_executable() {
  local executable
  executable=$(plutil -extract 'GameBeyond Launch Executable' raw "$PLIST" 2>/dev/null) ||
    die 'no launch executable is selected'
  [[ -f "$WRAPPER/Contents/drive_c/$executable" ]] ||
    die "launch executable is missing: $executable"
}

apply_launch_executable() {
  local executable="$1" windows_path flags size extras=''
  windows_path="C:\\${executable//\//\\}"
  extras=$(client_launch_flags "$ENV_ID")
  [[ -z "$extras" ]] || extras=" $extras"
  size=$(current_desktop)
  # The icon kept is the previous program's, and may look newer than this one.
  [[ "$(current_launch_executable)" == "$executable" ]] ||
    /bin/rm -f "$WRAPPER/Contents/Resources/GameIcon.ico"
  plutil -replace 'GameBeyond Launch Executable' -string "$executable" "$PLIST"
  if [[ "$size" == off ]]; then
    plutil -replace 'Program Name and Path' -string "/$executable" "$PLIST"
    plutil -replace 'Program Flags' -string "${extras# }" "$PLIST"
  else
    flags="/desktop=GameBeyond,${size:-$DEFAULT_DESKTOP} \"$windows_path\"$extras"
    plutil -replace 'Program Name and Path' -string '/windows/explorer.exe' "$PLIST"
    plutil -replace 'Program Flags' -string "$flags" "$PLIST"
  fi
}

# By its Mac path, or by its Windows one on C:, the drive the game is kept on.
set_launch_executable() {
  local path="$1" drive directory absolute relative extension
  case "$path" in
    [Cc]:[\\/]*) path=$(windows_path_on_disk "$path") || path="$1" ;;
    [A-Za-z]:[\\/]*) die "launch executable must be on drive C:, not ${path:0:2}" ;;
  esac
  [[ -f "$path" && ! -L "$path" ]] || die "launch executable does not exist: $path"
  extension=$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')
  # What Windows starts a game from: the program itself, a script, or the
  # shortcut its installer made, which carries arguments and a folder.
  case "$extension" in
    *.exe|*.bat|*.cmd|*.lnk) ;;
    *) die 'launch executable must be an .exe, .bat, .cmd or .lnk file' ;;
  esac
  drive=$(cd "$WRAPPER/Contents/drive_c" && pwd -P)
  directory=$(cd "$(dirname "$path")" && pwd -P)
  absolute="$directory/$(basename "$path")"
  case "$absolute" in
    "$drive"/*) relative=${absolute#"$drive/"} ;;
    *) die 'launch executable must be inside this environment C: drive' ;;
  esac
  apply_launch_executable "$relative"
  printf 'Launch executable set to %s\n' "$relative"
}

# A disc-installed game may check for its original media every time it starts.
# Keep the image path with its environment and expose a mounted image as Wine's
# D: drive. The double-colon link gives Wine the backing device as well as the
# volume path, which is how it recognises CD/DVD media.
disc_mount_point() {
  [[ -n "$ENV_ID" && "$ENV_ID" == "$(environment_id "$ENV_ID")" ]] ||
    die 'invalid environment id'
  printf '%s/%s' "$DISC_MOUNTS" "$ENV_ID"
}

detach_environment_disc() {
  local mount_point
  mount_point=$(disc_mount_point)
  hdiutil detach "$mount_point" -quiet 2>/dev/null || true
  rm -f "$DOSDEVICES/d:" "$DOSDEVICES/d::"
  rmdir "$mount_point" 2>/dev/null || true
}

mount_environment_disc() {
  local image="$1" mount_point device
  [[ -f "$image" && -r "$image" ]] || die "disc image cannot be read: $image"
  mount_point=$(disc_mount_point)
  detach_environment_disc
  mkdir -p "$mount_point" "$DOSDEVICES"
  printf 'Mounting %s as CD/DVD drive D:\n' "$(basename "$image")"
  if ! hdiutil attach "$image" -mountpoint "$mount_point" -nobrowse -readonly -quiet; then
    rmdir "$mount_point" 2>/dev/null || true
    die "could not mount: $image"
  fi
  device=$(df "$mount_point" | awk 'END {print $1}')
  ln -sfn "$mount_point" "$DOSDEVICES/d:"
  [[ "$device" == /dev/* ]] && ln -sfn "$device" "$DOSDEVICES/d::"
}

remember_environment_disc() {
  local image="$1" directory absolute
  [[ -f "$image" && -r "$image" ]] || die "disc image cannot be read: $image"
  directory=$(cd "$(dirname "$image")" && pwd -P)
  absolute="$directory/$(basename "$image")"
  plutil -replace 'GameBeyond Disc Image' -string "$absolute" "$PLIST"
}

mount_remembered_disc() {
  local image
  image=$(plutil -extract 'GameBeyond Disc Image' raw "$PLIST" 2>/dev/null) || return 0
  [[ -n "$image" ]] || return 0
  mount_environment_disc "$image"
}

mount_selected_environment_disc() {
  local image
  image=$(plutil -extract 'GameBeyond Disc Image' raw "$PLIST" 2>/dev/null) ||
    die 'no CD/DVD image is selected'
  [[ -n "$image" ]] || die 'no CD/DVD image is selected'
  mount_environment_disc "$image"
}

clear_environment_disc() {
  detach_environment_disc
  plutil -remove 'GameBeyond Disc Image' "$PLIST" 2>/dev/null || true
  printf 'CD/DVD image cleared.\n'
}

# Mounts a disc image, runs the installer inside it, and unmounts afterwards.
# The association remains, so launch mounts the same image again for games that
# require their original media.
run_iso_installer() {
  local image="$1" mount_point found
  mount_environment_disc "$image"
  mount_point=$(disc_mount_point)

  # Installers are usually at the root; the common alternatives are shallow.
  found=$(find "$mount_point" -maxdepth 2 -iname '*.exe' \
    \( -iname 'setup*' -o -iname 'install*' -o -iname 'autorun*' \) \
    -print -quit 2>/dev/null)
  [[ -n "$found" ]] ||
    found=$(find "$mount_point" -maxdepth 1 -iname '*.exe' -print -quit 2>/dev/null)

  if [[ -z "$found" ]]; then
    detach_environment_disc
    die "no installer was found on $(basename "$image")"
  fi

  remember_environment_disc "$image"
  printf 'Running %s\n' "$(basename "$found")"
  run_environment_installer "$found" || true
  detach_environment_disc
}

# Refuse a path that is not a readable file before handing it to Wine: given
# one, Wine opens a file browser rather than reporting anything, which reaches
# the user as a stray Windows window with no explanation.
run_windows_installer() {
  local path="$1"
  require_stopped
  [[ -n "$path" ]] || die 'no installer was given'
  [[ -e "$path" ]] || die "installer does not exist: $path"
  [[ -f "$path" ]] || die "not an installer file: $path"
  [[ -r "$path" ]] || die "installer cannot be read: $path"

  # `${path,,}` is bash 4; macOS ships 3.2, where it is a syntax error that
  # kills the script the moment an install starts.
  case "$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')" in
    *.iso|*.dmg|*.img|*.cdr) run_iso_installer "$path"; return 0 ;;
  esac
  run_own_installer "$path"
}
# Downloads a client's own installer and runs it in the prefix. Most are
# interactive, exactly as they are on Windows; see client_installer_args.
install_client() {
  local id="$1" location="${2:-}" name url file target
  name=$(client_name "$id") || die "unknown client: $id (see: gamebeyond clients)"
  ! client_not_working "$id" || [[ -d "$ENVIRONMENTS/$id.app" ]] ||
    die "$name does not work in GameBeyond yet"

  # Each client gets its own prefix, so one client's settings, redistributables
  # and DLL overrides cannot affect another's.
  ENV_ID="$id"
  WRAPPER="$ENVIRONMENTS/$id.app"
  refresh_env_paths
  [[ -z "$location" ]] || require_destination "$location"
  lock_environment "$id"
  # it may start Wine in an environment whose engine update was cut short
  [[ ! -d "$WRAPPER" ]] || finish_interrupted_engine_update
  ensure_environment "$location"
  OLD_COPY_KEPT=""
  place_environment "$location"
  # Cancelled once the move was done: it stays placed, and nothing is installed.
  [[ -z "$OLD_COPY_KEPT" ]] || die "installing $name was cancelled; it is kept in $location"
  # Two Wines in one prefix corrupt it; a crashed install can leave one behind.
  require_stopped

  # One read, not a loop: a `while read` ends on EOF, and that final failing
  # read clears the variables it was setting. The installer path came out empty
  # and a file browser opened on the artifacts folder instead.
  IFS='|' read -r _ _ url file _ < <(client_catalog | grep "^$id|")
  [[ -n "$url" && -n "$file" ]] || die "no installer is recorded for $name"
  target="$ENVIRONMENTS/artifacts/$file"
  mkdir -p "$(dirname "$target")"
  if [[ ! -s "$target" ]]; then
    printf 'Downloading %s...\n' "$name"
    curl --fail --location --progress-bar --proto '=https' --tlsv1.2 \
      "$url" --output "$target"
  fi
  printf 'Running the %s installer...\n' "$name"
  # Wine and the graphics driver narrate on stderr; the app shows the last
  # line of output as progress, so that goes to the log instead.
  mkdir -p "$WRAPPER/Contents/SharedSupport/Logs"
  local installer_args=()
  read -r -a installer_args <<<"$(client_installer_args "$id")"
  run_environment_installer "$target" ${installer_args[@]+"${installer_args[@]}"} \
    2>>"$WRAPPER/Contents/SharedSupport/Logs/Install.log"
  configure_client_launch "$id"
  printf '%s installed in its own environment.\n' "$name"
}
install_steam() {
  install_client steam
}
# Starts a game through Steam itself. Running a game's executable directly
# bypasses Steam's launch handshake, which leaves Source titles stuck on their
# loading screen, so always go through -applaunch.
play_game() {
  local appid="$1" waited=0
  require_wrapper
  mount_remembered_disc
  [[ "$appid" =~ ^[0-9]+$ ]] || die 'play requires a numeric Steam app id'
  [[ -f "$STEAM_ROOT/steam.exe" ]] || die 'Steam is not installed'
  ensure_game_dotnet "$appid"

  # The environment can be up with Steam gone, so wait on Steam itself rather
  # than on the wrapper having any processes at all.
  if ! steam_running; then
    prepare_steam_ui
    environment_running || launch_gamebeyond
    printf 'Waiting for Steam...\n'
    until steam_running || (( waited >= 180 )); do
      sleep 1
      waited=$((waited + 1))
      # what was running a moment ago (an install shutting down) may have
      # ended without Steam: start it then, or it would be waited on forever
      environment_running || launch_gamebeyond
    done
    (( waited < 180 )) || die 'Steam did not start'
    # Steam needs a moment past process start before it accepts -applaunch.
    sleep 5
  else
    # its start placed these for every game; one since installed or updated
    place_layers_in_effect "$appid"
    sync_native_first
  fi

  # Split on whitespace only: arguments reach Steam as words, never through a
  # shell, so a stored option cannot run anything.
  local options=()
  read -r -a options <<<"$(launch_options "$appid")"
  run_gamebeyond_wine "$STEAM_EXE" -applaunch "$appid" ${options[@]+"${options[@]}"}
  printf 'Asked Steam to start app %s\n' "$appid"
}
# Arguments a game of your own starts with, split on spaces. Launchers take
# theirs from the catalogue, and Steam games from launch-options.
launch_arguments() {
  plutil -extract 'GameBeyond Launch Arguments' raw "$PLIST" 2>/dev/null || true
}

set_launch_arguments() {
  require_wrapper
  if (( $# )); then
    plutil -replace 'GameBeyond Launch Arguments' -string "$*" "$PLIST"
    printf '%s starts with: %s\n' "$ENV_ID" "$*"
  else
    plutil -remove 'GameBeyond Launch Arguments' "$PLIST" 2>/dev/null || true
    printf '%s starts with no arguments.\n' "$ENV_ID"
  fi
}

# A Rockstar game starts through its launcher, which signs in and then opens
# the title in the folder it is given. A launcher already running takes the
# request from the second invocation, as it does to restore its window.
play_title() {
  local folder="$1"
  require_wrapper
  [[ "$ENV_ID" == rockstar ]] || die 'play-title is for the Rockstar launcher'
  configure_client_launch "$ENV_ID"
  require_launch_executable
  prepare_rockstar_launch
  mount_remembered_disc
  launch_gamebeyond -launchTitleInFolder "$folder"
}

# Options a game starts with, such as -vulkan, kept per Steam app id in the
# environment's property list so they need neither Steam's own properties
# dialog nor a running Steam to set.
launch_options() {
  plutil -extract "GameBeyond Launch Options $1" raw "$PLIST" 2>/dev/null || true
}

set_launch_options() {
  local appid="$1"
  shift
  require_wrapper
  [[ "$appid" =~ ^[0-9]+$ ]] || die 'launch-options requires a numeric Steam app id'
  if (( $# )); then
    plutil -replace "GameBeyond Launch Options $appid" -string "$*" "$PLIST"
    printf 'App %s starts with: %s\n' "$appid" "$*"
  else
    plutil -remove "GameBeyond Launch Options $appid" "$PLIST" 2>/dev/null || true
    printf 'App %s starts with no extra options.\n' "$appid"
  fi
}

# Steam records one appmanifest per installed game; the fields needed here are
# flat quoted pairs.
list_games() {
  require_wrapper
  local manifest appid name
  shopt -s nullglob
  for manifest in "$STEAM_ROOT/steamapps"/appmanifest_*.acf; do
    appid=$(awk -F'"' '$2 == "appid" {print $4; exit}' "$manifest")
    name=$(awk -F'"' '$2 == "name" {print $4; exit}' "$manifest")
    [[ -n "$appid" && -n "$name" ]] && printf '%-10s %s\n' "$appid" "$name"
  done
  shopt -u nullglob
}
build_cef_fix() {
  if [[ -s "$PREBUILT_CEF_FIX" && ! "$CEF_FIX_SOURCE" -nt "$PREBUILT_CEF_FIX" ]]; then
    CEF_FIX_BINARY="$PREBUILT_CEF_FIX"
    return 0
  fi
  local compiler
  compiler=$(command -v x86_64-w64-mingw32-gcc || true)
  [[ -n "$compiler" ]] || die 'mingw-w64 is required; install it with: brew install mingw-w64'
  if [[ ! -f "$CEF_FIX_BINARY" || "$CEF_FIX_SOURCE" -nt "$CEF_FIX_BINARY" ]]; then
    mkdir -p "$(dirname "$CEF_FIX_BINARY")"
    "$compiler" -O2 -Wall -Wextra -Wpedantic -municode -DUNICODE -D_UNICODE \
      -static -lshell32 -mwindows -o "$CEF_FIX_BINARY" "$CEF_FIX_SOURCE"
  fi
}

build_rockstar_cef_fix() {
  if [[ -s "$PREBUILT_ROCKSTAR_CEF_FIX" &&
        ! "$ROCKSTAR_CEF_FIX_SOURCE" -nt "$PREBUILT_ROCKSTAR_CEF_FIX" ]]; then
    ROCKSTAR_CEF_FIX_BINARY="$PREBUILT_ROCKSTAR_CEF_FIX"
    return 0
  fi
  local compiler
  compiler=$(command -v x86_64-w64-mingw32-gcc || true)
  if [[ -z "$compiler" ]]; then
    printf 'warning: Rockstar sign-in repair is unavailable; reinstall GameBeyond or install mingw-w64\n' >&2
    return 1
  fi
  if [[ ! -f "$ROCKSTAR_CEF_FIX_BINARY" ||
        "$ROCKSTAR_CEF_FIX_SOURCE" -nt "$ROCKSTAR_CEF_FIX_BINARY" ]]; then
    mkdir -p "$(dirname "$ROCKSTAR_CEF_FIX_BINARY")"
    "$compiler" -O2 -Wall -Wextra -Wpedantic -municode -DUNICODE -D_UNICODE \
      -static -mwindows -o "$ROCKSTAR_CEF_FIX_BINARY" "$ROCKSTAR_CEF_FIX_SOURCE"
  fi
}

# Chromium 143 no longer permits the software WebGL fallback that Rockstar's
# Social Club UI selects after Wine's hardware compositor fails. Launcher.exe
# does not forward arbitrary Chromium switches to its helper, so wrap the
# helper itself and add the explicit opt-in to the real process. Rockstar can
# replace the helper during an update; running this before every launch makes
# the repair self-healing while preserving the vendor binary beside the shim.
# Whether Social Club lacks its repair, usually because Rockstar updated it.
rockstar_ui_needs_repair() {
  local target="$ROCKSTAR_CEF_ROOT/SocialClubHelper.exe" cef="$ROCKSTAR_CEF_ROOT/libcef.dll"
  [[ -f "$target" && -f "$cef" ]] || return 1
  build_rockstar_cef_fix 2>/dev/null || return 1
  ! cmp -s "$target" "$ROCKSTAR_CEF_FIX_BINARY" || ! LC_ALL=C grep -aq 'xse-gl' "$cef"
}

# A Rockstar game, as opposed to the launcher and its Social Club helpers.
rockstar_game_running() {
  local processes
  processes=$(ps -Ao args=)
  grep -i '^C:\\Program Files\\Rockstar Games\\' <<<"$processes" |
    grep -qiv '\\Launcher\\\|\\Social Club\\'
}

# Play while Rockstar still runs from before its own update used to skip the
# repair, which only rewrites files while stopped, and the launcher came up as
# Dock icons with no window. Restart it then, unless a game would go with it.
prepare_rockstar_launch() {
  if environment_running && rockstar_ui_needs_repair && ! rockstar_game_running; then
    printf 'Rockstar updated itself; restarting it to repair its sign-in window.\n'
    stop_environment
  fi
  prepare_rockstar_ui
}

prepare_rockstar_ui() {
  local target="$ROCKSTAR_CEF_ROOT/SocialClubHelper.exe"
  local real="$ROCKSTAR_CEF_ROOT/SocialClubHelper_real.exe"
  local cef="$ROCKSTAR_CEF_ROOT/libcef.dll"
  local cef_original="$ROCKSTAR_CEF_ROOT/libcef.dll.gamebeyond-original"
  local staged size helper_ready=0 cef_ready=0
  [[ -f "$target" && -f "$cef" ]] || return 0
  build_rockstar_cef_fix || return 0
  cmp -s "$target" "$ROCKSTAR_CEF_FIX_BINARY" && helper_ready=1
  if LC_ALL=C grep -aq 'xse-gl' "$cef"; then
    cef_ready=1
  elif ! LC_ALL=C grep -aq 'use-gl' "$cef"; then
    printf 'warning: Rockstar Chromium no longer has the expected graphics switch; leaving it unchanged\n' >&2
    return 0
  fi
  (( helper_ready == 0 || cef_ready == 0 )) || return 0
  if environment_running; then
    printf 'Rockstar updated Social Club while it was running; its sign-in repair will refresh after Stop.\n'
    return 0
  fi

  # Rockstar's CEF 143 injects a broken legacy GL choice before the helper can
  # override it. Rename that private switch token in the installed copy, exactly
  # as the current CrossOver workaround does, and keep the vendor DLL beside it.
  if (( cef_ready == 0 )); then
    staged="$cef_original.gamebeyond-new.$$"
    cp "$cef" "$staged"
    mv -f "$staged" "$cef_original"
    staged="$cef.gamebeyond-new.$$"
    cp "$cef" "$staged"
    perl -0777 -pi -e 's/use-gl/xse-gl/g' "$staged"
    if LC_ALL=C grep -aq 'use-gl' "$staged" ||
       ! LC_ALL=C grep -aq 'xse-gl' "$staged"; then
      rm -f "$staged"
      printf 'warning: Rockstar Chromium graphics-switch repair did not apply\n' >&2
      return 0
    fi
    mv -f "$staged" "$cef"
  fi

  # An unmarked large PE is Rockstar's helper. A small unmarked PE beside a
  # valid real copy is the wrapper shipped before it gained an embedded ID.
  if (( helper_ready == 0 )); then
    size=$(stat -f%z "$target")
    if LC_ALL=C grep -aq 'GAMEBEYOND_SOCIALCLUB_WRAPPER_' "$target" ||
       { (( size < 500000 )) && [[ -f "$real" ]]; }; then
      if [[ ! -f "$real" || "$(dd if="$real" bs=1 count=2 2>/dev/null)" != MZ ]]; then
        printf 'warning: Rockstar Social Club helper is incomplete; reinstall the launcher\n' >&2
        return 0
      fi
    elif [[ "$(dd if="$target" bs=1 count=2 2>/dev/null)" == MZ ]]; then
      staged="$real.gamebeyond-new.$$"
      cp "$target" "$staged"
      mv -f "$staged" "$real"
    else
      printf 'warning: Rockstar Social Club helper is incomplete; reinstall the launcher\n' >&2
      return 0
    fi
    staged="$target.gamebeyond-new.$$"
    cp "$ROCKSTAR_CEF_FIX_BINARY" "$staged"
    mv -f "$staged" "$target"
  fi
  printf 'Rockstar sign-in compatibility fix is ready.\n'
}

# GOG Galaxy is Qt WebEngine (Chromium) with its GPU in-process. On Wine its
# compositor aborts setting up GPU compositing (int3 in Qt6WebEngineCore on
# VizCompositorThread) seconds after the sign-in window opens, taking the client
# down. GOG overwrites QTWEBENGINE_CHROMIUM_FLAGS from its own setting, a map of
# switches in the global config, so the switches go there. Before every launch:
# GOG may rewrite the file.
GOG_CHROMIUM_SWITCHES='{"--disable-renderer-accessibility": "", "--disable-gpu": "", "--disable-gpu-compositing": ""}'

prepare_gog_ui() {
  local config="$WRAPPER/Contents/drive_c/ProgramData/GOG.com/Galaxy/config.json" staged
  mkdir -p "$(dirname "$config")"
  [[ -s "$config" ]] || printf '{}\n' > "$config"
  staged="$config.gamebeyond-new.$$"
  if ! /usr/bin/jq --argjson switches "$GOG_CHROMIUM_SWITCHES" \
      '.chromiumClientAppArguments = $switches' "$config" > "$staged"; then
    /bin/rm -f "$staged"
    printf 'warning: GOG Galaxy settings could not be read; its window may close on start\n' >&2
    return 0
  fi
  mv -f "$staged" "$config"
}

# Steam's installer leaves only a bootstrapper; its UI helpers arrive with the
# first run's self-update. Insisting on the fix then made the first launch of
# every new environment fail, so launching goes ahead and the fix lands on the
# next one. Only an explicit repair-ui still treats the absence as an error.
prepare_steam_ui() {
  if [[ ! -d "$CEF_ROOT" ]]; then
    printf 'Steam finishes installing on this first launch; the UI fix applies on the next.\n'
    return 0
  fi
  install_cef_fix
}
install_cef_fix() {
  require_wrapper
  [[ -d "$CEF_ROOT" ]] || die 'Steam is not installed yet'
  build_cef_fix

  local target real size installed=0
  while IFS= read -r -d '' target; do
    real="${target%/*}/steamwebhelper_real.exe"
    size=$(stat -f%z "$target")
    if (( size >= 500000 )); then
      cp "$target" "$real"
    elif [[ ! -f "$real" ]] || (( $(stat -f%z "$real") < 500000 )); then
      die "Valve's original Steam helper is unavailable beside: $target"
    fi
    cp "$CEF_FIX_BINARY" "$target"
    installed=$((installed + 1))
  done < <(find "$CEF_ROOT" -maxdepth 2 -type f -name steamwebhelper.exe -print0)
  (( installed > 0 )) || die 'no Steam CEF helpers were found'
  cp "$STEAM_CONFIG" "$STEAM_ROOT/steam.cfg"
  printf 'Installed Steam UI compatibility fix in %d helper directories.\n' "$installed"
}
