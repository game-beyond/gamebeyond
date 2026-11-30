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
  ID="$1" python3 - "$(graphics_payloads)/renderers.json" <<'PYTHON' 2>/dev/null
import json, os, sys
with open(sys.argv[1]) as source:
    renderers = json.load(source)["renderers"]
sys.exit(0 if any(r["id"] == os.environ["ID"] and r.get("kind") == "payload" for r in renderers) else 1)
PYTHON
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

# appid|choice for every game with a choice of its own.
game_graphics_choices() {
  PLIST="$PLIST" python3 - <<'PYTHON'
import os, plistlib
with open(os.environ["PLIST"], "rb") as source:
    values = plistlib.load(source)
prefix = "GameBeyond Graphics "
for key in sorted(values):
    if key.startswith(prefix) and key[len(prefix):].isdigit():
        print(key[len(prefix):] + "|" + str(values[key]))
PYTHON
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
  local folder="$1" choice="$2"
  FOLDER="$folder" CHOICE="$choice" PAYLOADS="$(graphics_payloads)" python3 - <<'PYTHON' ||
import json, os, shutil, struct, sys

folder, choice, payloads = (os.environ[k] for k in ("FOLDER", "CHOICE", "PAYLOADS"))
receipt_path = os.path.join(folder, ".gamebeyond-graphics.json")

try:
    with open(receipt_path) as source:
        placed = json.load(source)
except (OSError, ValueError):
    placed = []
for path in placed:
    if os.path.isfile(path):
        os.remove(path)
if os.path.exists(receipt_path):
    os.remove(receipt_path)
if choice not in ("dxvk", "dxmt"):
    sys.exit(0)

def bitness(path):
    try:
        with open(path, "rb") as program:
            header = program.read(0x40)
            program.seek(struct.unpack_from("<I", header, 0x3C)[0] + 4)
            machine = struct.unpack("<H", program.read(2))[0]
    except (OSError, struct.error):
        return None
    return {0x8664: "x86_64-windows", 0x014C: "i386-windows"}.get(machine)

with open(os.path.join(payloads, "renderers.json")) as source:
    renderer = next(r for r in json.load(source)["renderers"] if r["id"] == choice)
names = sorted({dll for cell in renderer["apis"] for dll in cell.get("dlls", [])})

folders = {}
for directory, subdirectories, files in os.walk(folder):
    depth = directory[len(folder):].count(os.sep)
    if depth >= 6:
        subdirectories[:] = []
    for name in files:
        if name.lower().endswith(".exe"):
            arch = bitness(os.path.join(directory, name))
            if arch:
                folders.setdefault(directory, set()).add(arch)

copies = []
for directory, archs in sorted(folders.items()):
    arch = "x86_64-windows" if "x86_64-windows" in archs else "i386-windows"
    source = os.path.join(payloads, choice, arch)
    present = {name.lower() for name in os.listdir(directory)}
    for name in names:
        if not os.path.isfile(os.path.join(source, name + ".dll")):
            continue
        if name + ".dll" in present:
            sys.exit(3)
        copies.append((os.path.join(source, name + ".dll"), os.path.join(directory, name + ".dll")))

if not copies:
    sys.exit(3)
for source, target in copies:
    shutil.copyfile(source, target)
placed = [target for _, target in copies]
with open(receipt_path, "w") as target:
    json.dump(placed, target)
PYTHON
    die "could not place $choice beside this game: it has no program we can serve, or it ships these DLLs itself"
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
  ENVIRONMENT_CHOICE="$(environment_graphics_choice)" \
    ENVIRONMENT_EFFECTIVE="$(environment_graphics_effective)" \
    ENVIRONMENT_AVAILABLE="$(environment_graphics_available)" \
    GAME_AVAILABLE="$(game_graphics_available)" \
    GAMES="$(game_graphics_choices)" python3 - <<'PYTHON'
import json, os
lines = lambda name: [line for line in os.environ[name].splitlines() if line]
print(json.dumps({
    "environment": {
        "choice": os.environ["ENVIRONMENT_CHOICE"],
        "effective": os.environ["ENVIRONMENT_EFFECTIVE"],
        "available": lines("ENVIRONMENT_AVAILABLE"),
    },
    "games": {a: {"choice": c} for a, c in (line.split("|", 1) for line in lines("GAMES"))},
    "gameAvailable": lines("GAME_AVAILABLE"),
}))
PYTHON
}

print_graphics() {
  local appid choice
  printf 'environment  %s (automatic means %s)\n' \
    "$(environment_graphics_choice)" "$(environment_graphics_effective)"
  while IFS='|' read -r appid choice; do
    printf 'game %-8s %s\n' "$appid" "$choice"
  done < <(game_graphics_choices)
}
