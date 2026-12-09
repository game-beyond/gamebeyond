# .NET programs (Wine Mono): Wine's free stand-in for Microsoft's .NET.
#
# A launcher or game written for .NET (Batman: Arkham Asylum's, among many)
# cannot start without it, and Windows then says only "There is no Windows
# program configured to open this type of file". The version is the one this
# Wine asks for, and the checksum is the one Wine pins
# (dlls/mscoree/mscoree_private.h, dlls/appwiz.cpl/addons.c).
WINE_MONO_VERSION='10.4.1'
WINE_MONO_SHA256='071f4b2887e1c97a11d791ff3d65be9429eed6dec4c2708888bfd546ba358e23'
WINE_MONO_URL="https://dl.winehq.org/wine/wine-mono/$WINE_MONO_VERSION/wine-mono-$WINE_MONO_VERSION-x86.msi"
WINE_MONO_INSTALLER="$DATA_ROOT/Cache/wine-mono/wine-mono-$WINE_MONO_VERSION-x86.msi"

# Where Wine looks for it first: C:\windows\mono\mono-2.0.
dotnet_installed() {
  local runtime
  runtime="$(environment_prefix)/drive_c/windows/mono/mono-2.0/bin"
  [[ -f "$runtime/libmono-2.0-x86.dll" || -f "$runtime/mono-2.0.dll" ]]
}

ensure_wine_mono_installer() {
  local actual='' temporary="$WINE_MONO_INSTALLER.download"
  [[ ! -f "$WINE_MONO_INSTALLER" ]] || actual=$(shasum -a 256 "$WINE_MONO_INSTALLER" | awk '{print $1}')
  [[ "$actual" != "$WINE_MONO_SHA256" ]] || return 0
  mkdir -p "$(dirname "$WINE_MONO_INSTALLER")"
  printf 'Downloading Wine Mono %s...\n' "$WINE_MONO_VERSION"
  curl --fail --location --progress-bar --connect-timeout 20 --max-time 900 --proto '=https,file' --proto-redir '=https' --tlsv1.2 \
    "${GAMEBEYOND_WINE_MONO_URL:-$WINE_MONO_URL}" --output "$temporary" ||
    die 'could not download Wine Mono'
  actual=$(shasum -a 256 "$temporary" | awk '{print $1}')
  [[ "$actual" == "${GAMEBEYOND_WINE_MONO_SHA256:-$WINE_MONO_SHA256}" ]] ||
    { /bin/rm -f "$temporary"; die 'downloaded Wine Mono checksum is invalid'; }
  mv "$temporary" "$WINE_MONO_INSTALLER"
}

install_dotnet() {
  require_wrapper
  require_stopped
  if dotnet_installed; then
    printf '.NET programs can already run here.\n'
    return 0
  fi
  ensure_wine_mono_installer
  # a C:\ path: the environment may not see the Mac's folders
  local staged="$(environment_prefix)/drive_c/gamebeyond-wine-mono.msi"
  cp -c "$WINE_MONO_INSTALLER" "$staged" 2>/dev/null || cp "$WINE_MONO_INSTALLER" "$staged"
  printf 'Installing Wine Mono %s...\n' "$WINE_MONO_VERSION"
  run_gamebeyond_wine msiexec /i 'C:\gamebeyond-wine-mono.msi' /qn ||
    { /bin/rm -f "$staged"; die 'Wine Mono did not install'; }
  /bin/rm -f "$staged"
  run_gamebeyond_command "$GAMEBEYOND_ENGINE/bin/wineserver" -w || true
  dotnet_installed || die 'Wine Mono did not install'
  printf '.NET programs can now run here.\n'
}

# Every new environment starts with .NET. Offline, or should it fail, the
# environment is made all the same and Windows Extras adds it later.
add_dotnet_to_new_environment() {
  printf 'Adding .NET...\n'
  ( die() { printf '.NET was not added (%s); add it later from Windows Extras.\n' "$*"; exit 1; }
    install_dotnet ) || true
}
