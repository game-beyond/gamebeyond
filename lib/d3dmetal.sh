# Apple's D3DMetal, for Direct3D 12 games our open renderers cannot run.
#
# Never shipped or downloaded by GameBeyond: the user copies the `redist/lib`
# folder of Apple's "Evaluation environment for Windows games" into
# $D3DMETAL_ROOT/<version>. Turning it on only records that version for the
# environment; launch then exports the engine's documented contract
# (docs/app-integration.md, "User-supplied D3DMetal"), which loads D3DMetal
# ahead of the engine's own modules without touching the engine or the prefix.
D3DMETAL_ROOT="$DATA_ROOT/D3DMetal"

# Sorts version folder names, oldest first. Betas come before their release,
# and "4.0-beta-3" and "4.0b4" are two ways of writing the same kind of thing.
sort_d3dmetal_versions() {
  local tab=$'\t'
  sed -E "s/^([0-9.]+)[- ]?b(eta)?[- ]?([0-9]+)\$/\\1${tab}0${tab}\\3${tab}&/; t
    s/^.*\$/&${tab}1${tab}0${tab}&/" | sort -t "$tab" -k1,1V -k2,2n -k3,3n | cut -f4-
}

# The newest version the user supplied.
d3dmetal_latest() {
  [[ -d "$D3DMETAL_ROOT" ]] || return 0
  find "$D3DMETAL_ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null |
    while IFS= read -r dir; do
      if [[ -f "$dir/external/libd3dshared.dylib" && -d "$dir/wine" ]]; then basename "$dir"; fi
    done | sort_d3dmetal_versions | tail -1
}

d3dmetal_version() {
  local version
  version=$(plutil -extract 'GameBeyond D3DMetal' raw "$PLIST" 2>/dev/null)
  printf '%s\n' "${version:-off}"
}

# The part of a copy that turns a game's DLSS into Apple's MetalFX upscaling
# and frame interpolation (D3DMetal 3 and newer).
d3dmetal_has_dlss() {
  [[ -n "$1" && -f "$D3DMETAL_ROOT/$1/wine/x86_64-windows/nvngx-on-metalfx.dll" ]]
}

# On unless switched off: a game without DLSS never asks for it.
dlss() {
  [[ "$(plutil -extract 'GameBeyond DLSS' raw "$PLIST" 2>/dev/null)" == off ]] &&
    printf 'off\n' || printf 'on\n'
}

# Where a game's DLSS looks for nvngx.dll. Written before Wine starts, since a
# running Wine keeps its registry in memory; never a reason not to start.
point_dlss_at_metalfx() {
  local registry
  [[ "${D3DM_ENABLE_METALFX:-}" == 1 ]] || return 0
  registry="$(environment_prefix)/system.reg"
  [[ -f "$registry" ]] || return 0
  ! awk 'tolower($0) ~ /^\[software\\\\nvidia corporation\\\\global\\\\ngxcore\]/ { inside = 1; next }
    /^\[/ { inside = 0 }
    inside && /^"FullPath"=/ { found = 1; exit }
    END { exit !found }' "$registry" || return 0
  ! server_running || return 0
  (set_reg_value system.reg 'Software\NVIDIA Corporation\Global\NGXCore' \
    FullPath 'C:\\windows\\system32') || true
}

# Whether turning it on would do anything: this environment's copy when it has
# one, the copy it would get otherwise.
dlss_available() {
  local version
  version=$(d3dmetal_version)
  [[ "$version" != off ]] || version=$(d3dmetal_latest)
  d3dmetal_has_dlss "$version" && printf 'true\n' || printf 'false\n'
}

set_dlss() {
  require_wrapper
  require_stopped
  case "$1" in
    on)
      [[ "$(dlss_available)" == true ]] ||
        die "DLSS needs Apple's D3DMetal 3 or newer in $D3DMETAL_ROOT"
      plutil -remove 'GameBeyond DLSS' "$PLIST" 2>/dev/null || true
      ;;
    off) plutil -replace 'GameBeyond DLSS' -string off "$PLIST" ;;
    *) die 'dlss must be on or off' ;;
  esac
  printf 'DLSS %s; restart the environment to apply it.\n' "$1"
}

# DXR is Apple's default from M3 on; set so M1/M2 games that require it start.
# Rosetta then advertises AVX, for games that check cpuid before using it.
d3dmetal_environment() {
  local version source
  version=$(d3dmetal_version)
  [[ "$version" != off ]] || return 0
  # Steam's bootstrapper hangs before its first update with D3DMetal loaded;
  # Steam's UI itself runs fine afterwards (it does not render through it).
  if [[ -f "$STEAM_ROOT/steam.exe" && ! -d "$STEAM_ROOT/bin/cef" ]]; then
    printf 'Steam has not updated yet; starting it without D3DMetal this once.\n' >&2
    return 0
  fi
  source="$D3DMETAL_ROOT/$version"
  [[ -f "$source/external/libd3dshared.dylib" ]] ||
    die "D3DMetal $version is missing from $D3DMETAL_ROOT; turn it off or copy it back"
  export GAMEBEYOND_DLLPATH_FIRST="$source/wine"
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$source/external/libd3dshared.dylib"
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export D3DM_SUPPORT_DXR=1 ROSETTA_ADVERTISE_AVX=1
  if [[ "$(dlss)" == on ]] && d3dmetal_has_dlss "$version"; then
    # games load nvngx.dll; Apple ships it under another name (CrossOver renames it)
    [[ -e "$source/wine/x86_64-windows/nvngx.dll" ]] ||
      ln -s nvngx-on-metalfx.dll "$source/wine/x86_64-windows/nvngx.dll" 2>/dev/null || true
    [[ -e "$source/wine/x86_64-unix/nvngx.so" ]] ||
      ln -s nvngx-on-metalfx.so "$source/wine/x86_64-unix/nvngx.so" 2>/dev/null || true
    export D3DM_ENABLE_METALFX=1
  fi
  # Rockstar's launcher hangs at startup with D3DMetal's dxgi; its games keep it
  if [[ "$ENV_ID" == rockstar ]]; then
    export GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=launcher.exe
  fi
}

set_d3dmetal() {
  local version
  require_wrapper
  require_stopped
  case "$1" in
    on)
      version=$(d3dmetal_latest)
      [[ -n "$version" ]] ||
        die "no D3DMetal found: copy redist/lib from Apple's \"Evaluation environment for Windows games\" to $D3DMETAL_ROOT/<version>"
      plutil -replace 'GameBeyond D3DMetal' -string "$version" "$PLIST"
      printf 'D3DMetal %s is on for this environment.\n' "$version"
      ;;
    off)
      plutil -remove 'GameBeyond D3DMetal' "$PLIST" 2>/dev/null || true
      printf 'D3DMetal is off.\n'
      ;;
    *) die 'd3dmetal must be on or off' ;;
  esac
}

# The version Apple gave a copy, such as "3.0" or "4.0b3".
d3dmetal_copy_version() {
  plutil -extract CFBundleShortVersionString raw \
    "$1/external/D3DMetal.framework/Versions/A/Resources/Info.plist" 2>/dev/null
}

# The folder under FOLDER holding external/ and wine/: Apple's redist/lib.
d3dmetal_find_copy() {
  local library
  library=$(find "$1" -maxdepth 5 -type f -name libd3dshared.dylib -path '*/external/*' 2>/dev/null | head -1)
  [[ -n "$library" ]] || return 1
  library=$(dirname "$(dirname "$library")")
  [[ -d "$library/wine" ]] || return 1
  printf '%s\n' "$library"
}

# d3dmetal-import PATH: Apple's downloaded disk image, or a folder holding its
# redist/lib. Copies the user's own copy into place; nothing is downloaded.
# Disk images this import has open, innermost last; closed however it ends.
D3DMETAL_MOUNTS=()
detach_d3dmetal_images() {
  local index
  for (( index = ${#D3DMETAL_MOUNTS[@]} - 1; index >= 0; index-- )); do
    hdiutil detach "${D3DMETAL_MOUNTS[index]}" -force -quiet 2>/dev/null
    rmdir "${D3DMETAL_MOUNTS[index]}" 2>/dev/null
  done
  return 0
}

# Where IMAGE is already open, as after a double click in Finder; macOS does
# not open it a second time.
d3dmetal_image_opened_at() {
  local image mounted
  while IFS=$'\t' read -r image mounted; do
    [[ "$image" -ef "$1" ]] || continue
    printf '%s\n' "$mounted"
    return 0
  done < <(hdiutil info -plist 2>/dev/null | plutil -extract images json -o - - 2>/dev/null |
    /usr/bin/jq -r '.[] | ."image-path" as $image | ."system-entities"[]? |
      ."mount-point" // empty | "\($image)\t\(.)"')
  return 1
}

# Opens IMAGE read-only out of sight; D3DMETAL_MOUNTED is where. One the user
# has open is read there, and stays open.
open_d3dmetal_image() {
  D3DMETAL_MOUNTED=$(d3dmetal_image_opened_at "$1") && return 0
  D3DMETAL_MOUNTED=$(mktemp -d "${TMPDIR:-/tmp}/gamebeyond-d3dmetal.XXXXXX")
  D3DMETAL_MOUNTS+=("$D3DMETAL_MOUNTED")
  on_exit detach_d3dmetal_images
  hdiutil attach "$1" -readonly -nobrowse -quiet -mountpoint "$D3DMETAL_MOUNTED"
}

import_d3dmetal() {
  local source="$1" copy='' inner version target staging
  [[ -e "$source" ]] || die "not found: $source"
  if [[ -f "$source" ]]; then
    open_d3dmetal_image "$source" || die 'that file is not a disk image that can be opened'
    source="$D3DMETAL_MOUNTED"
  fi
  copy=$(d3dmetal_find_copy "$source") || copy=''
  if [[ -z "$copy" ]]; then
    # Apple's larger "Game Porting Toolkit" download holds the image inside it.
    inner=$(find "$source" -maxdepth 2 -type f -name 'Evaluation environment*.dmg' 2>/dev/null | head -1)
    if [[ -n "$inner" ]] && open_d3dmetal_image "$inner"; then
      copy=$(d3dmetal_find_copy "$D3DMETAL_MOUNTED") || copy=''
    fi
  fi
  [[ -n "$copy" && -d "$copy/external/D3DMetal.framework" ]] ||
    die "no D3DMetal in there: choose Apple's \"Evaluation environment for Windows games\" download"
  version=$(d3dmetal_copy_version "$copy")
  [[ "$version" =~ ^[0-9][0-9A-Za-z.-]*$ ]] || die 'that D3DMetal copy does not say its version'
  target="$D3DMETAL_ROOT/$version"
  if [[ -f "$target/external/libd3dshared.dylib" && -d "$target/wine" ]]; then
    printf 'D3DMetal %s is already added.\n' "$version"
    return 0
  fi
  staging="$D3DMETAL_ROOT/.importing-$$"
  mkdir -p "$D3DMETAL_ROOT"
  /bin/rm -rf "$staging" "$target"
  printf 'Copying D3DMetal %s...\n' "$version"
  if ! ditto "$copy/external" "$staging/external" || ! ditto "$copy/wine" "$staging/wine"; then
    /bin/rm -rf "$staging"
    die 'could not copy D3DMetal'
  fi
  # a browser download is quarantined, and the mark would follow the copy
  xattr -dr com.apple.quarantine "$staging" 2>/dev/null || true
  mv "$staging" "$target"
  printf 'D3DMetal %s added. Games added from now on use it.\n' "$version"
}
