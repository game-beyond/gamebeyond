#!/bin/bash
# Throwaway fixtures for the runtime's tests.
#
# Never point the tests at real data: they rewrite property lists, edit
# prefixes and delete environments. `assert_isolated` in run-tests.sh refuses
# to continue unless the runtime resolves inside the fixture.

# A stand-in GameBeyondEngine artifact: enough of the real layout to pass
# validate_gamebeyond_engine, with `wine` and `wineserver` recording their
# arguments so a test can assert what the runtime asked the engine to do.
#
# make_engine_source DIRECTORY [ARTIFACT_NAME]
make_engine_source() {
  local source="$1" name="${2:-gamebeyond-engine-test}"
  mkdir -p "$source/bin" "$source/lib/wine/i386-windows" \
    "$source/lib/wine/x86_64-windows" "$source/lib/wine/x86_64-unix" \
    "$source/lib/gstreamer-1.0" "$source/share/wine" \
    "$source/share/vulkan/icd.d" "$source/licenses" \
    "$source/share/gamebeyond/renderers"

  cat > "$source/bin/wine" <<'SH'
#!/bin/sh
printf '%s|%s|%s|%s|%s|%s\n' "$WINEPREFIX" "$DYLD_LIBRARY_PATH" \
  "$VK_DRIVER_FILES" "$GST_PLUGIN_SYSTEM_PATH" "$WINEDLLOVERRIDES" "$*" \
  >> "${GAMEBEYOND_TEST_LOG:-/dev/null}"
[ -z "${NoDefaultCurrentDirectoryInExePath:-}" ] ||
  printf 'host-setting-leaked\n' >> "${GAMEBEYOND_TEST_LOG:-/dev/null}"
# Everything Wine was started with, for a test to compare.
[ -z "${GAMEBEYOND_TEST_ENV_LOG:-}" ] || env > "$GAMEBEYOND_TEST_ENV_LOG"
# The log above joins argv with spaces; this one keeps each argument's bounds.
for argument in "$@"; do printf '[%s]' "$argument"; done >> "${GAMEBEYOND_TEST_ARGV_LOG:-/dev/null}"
printf '\n' >> "${GAMEBEYOND_TEST_ARGV_LOG:-/dev/null}"
if [ "${1:-}" = wineboot ] && [ "${2:-}" = --init ]; then
  mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/Program Files (x86)"
  # A prefix seeded with #arch=win32 before its first boot (create-prefix.sh's
  # winxp32 profile) stays win32-only, i386 modules in system32. Real Wine
  # still creates an empty syswow64 there, and so does this: the marker, not
  # the directory, is what tells the two apart.
  mkdir -p "$WINEPREFIX/drive_c/windows/syswow64" "$WINEPREFIX/dosdevices"
  # Wine's own drive links: C: at the prefix, Z: at the whole filesystem.
  ln -sfn ../drive_c "$WINEPREFIX/dosdevices/c:"
  ln -sfn / "$WINEPREFIX/dosdevices/z:"
  if [ -f "$WINEPREFIX/system.reg" ] && grep -qx '#arch=win32' "$WINEPREFIX/system.reg" 2>/dev/null; then
    printf 'WINE REGISTRY Version 2\n\n#arch=win32\n' > "$WINEPREFIX/system.reg"
  else
    printf registry > "$WINEPREFIX/system.reg"
  fi
  printf 'WINE REGISTRY Version 2\n\n[Environment] 1788606174\n"TEMP"="C:\\\\temp"\n\n' \
    > "$WINEPREFIX/user.reg"
  printf registry > "$WINEPREFIX/userdef.reg"
  # Real Wine creates the profile and links its folders at the user's own.
  # home-access has to undo that, so the fixture has to do it.
  profile="$WINEPREFIX/drive_c/users/tester"
  mkdir -p "$profile" "$WINEPREFIX/drive_c/users/Public"
  for pair in Desktop:Desktop Documents:Documents Downloads:Downloads \
    Music:Music Pictures:Pictures Videos:Movies; do
    ln -sfn "$HOME/${pair#*:}" "$profile/${pair%%:*}"
  done
fi
# An engine update: Windows' own files and the hives rewritten by this
# engine, the profile folders linked at the Mac's again and Z: mapped again,
# as real Wine may do, and a failure when a test asks for one.
if [ "${1:-}" = wineboot ] && [ "${2:-}" = --update ]; then
  engine=$(sed -n 's/.*"name":"\([^"]*\)".*/\1/p' "$(dirname "$0")/../MANIFEST.json")
  printf 'updated by %s\n' "$engine" >> "$WINEPREFIX/system.reg"
  printf 'updated by %s\n' "$engine" >> "$WINEPREFIX/user.reg"
  printf '%s\n' "$engine" > "$WINEPREFIX/drive_c/windows/system32/engine.dll"
  printf '%s\n' "$engine" > "$WINEPREFIX/.update-timestamp"
  for profile in "$WINEPREFIX"/drive_c/users/*; do
    [ -d "$profile" ] && [ ! -L "$profile" ] && [ "${profile##*/}" != Public ] || continue
    for pair in Desktop:Desktop Documents:Documents; do
      rmdir "$profile/${pair%%:*}" 2>/dev/null && ln -sfn "$HOME/${pair#*:}" "$profile/${pair%%:*}"
    done
  done
  [ -e "$WINEPREFIX/dosdevices/z:" ] || ln -sfn / "$WINEPREFIX/dosdevices/z:"
  exit "${GAMEBEYOND_TEST_WINEBOOT_STATUS:-0}"
fi
if [ "${1:-}" = reg ] && [ "${2:-}" = add ]; then
  case "$*" in
    *WineDbg*ShowCrashDialog*) printf '\n[Software\\\\Wine\\\\WineDbg] 1\n"ShowCrashDialog"=dword:00000000\n' >> "$WINEPREFIX/user.reg" ;;
  esac
  exit 0
fi
# The last file imported, as text, for a test to read; C: is the prefix's drive_c.
if [ "${1:-}" = reg ] && [ "${2:-}" = import ]; then
  file="$WINEPREFIX/drive_c$(printf '%s' "$3" | sed 's/^[Cc]://; s|\\|/|g')"
  iconv -f UTF-16 -t UTF-8 "$file" | tr -d '\r' > "$WINEPREFIX/last-import.reg"
  exit "${GAMEBEYOND_TEST_REG_STATUS:-0}"
fi
# Wine Mono's installer puts its runtime where Wine looks for it.
if [ "${1:-}" = msiexec ]; then
  [ "${GAMEBEYOND_TEST_MSIEXEC_STATUS:-0}" = 0 ] || exit "$GAMEBEYOND_TEST_MSIEXEC_STATUS"
  mkdir -p "$WINEPREFIX/drive_c/windows/mono/mono-2.0/bin"
  : > "$WINEPREFIX/drive_c/windows/mono/mono-2.0/bin/libmono-2.0-x86.dll"
  exit 0
fi
# What an installer exits with, as `start /wait` passes it on.
if [ "${1:-}" = start ]; then
  exit "${GAMEBEYOND_TEST_START_STATUS:-0}"
fi
SH

  cat > "$source/bin/wineserver" <<'SH'
#!/bin/sh
printf '%s|wineserver %s\n' "$WINEPREFIX" "$*" >> "${GAMEBEYOND_TEST_LOG:-/dev/null}"
case "${1:-}" in
  --serve)
    printf '%s\n' "$$" > "$GAMEBEYOND_TEST_SERVER_PID"
    trap 'exit 0' TERM
    while :; do sleep 1; done
    ;;
  -k)
    if [ -n "${GAMEBEYOND_TEST_SERVER_PID:-}" ] && [ -s "$GAMEBEYOND_TEST_SERVER_PID" ]; then
      kill "$(cat "$GAMEBEYOND_TEST_SERVER_PID")" 2>/dev/null || true
    fi
    ;;
esac
SH

  # The runtime sources this in a subshell before every engine invocation; the
  # tests assert those variables reach the engine.
  cat > "$source/bin/engine-env.sh" <<'SH'
#!/bin/sh
_test_root=$(cd "$(dirname "${BASH_SOURCE:-$0}")/.." && pwd -P)
export DYLD_LIBRARY_PATH="$_test_root/lib"
export VK_DRIVER_FILES="$_test_root/share/vulkan/icd.d/test.json"
export GST_PLUGIN_SYSTEM_PATH="$_test_root/lib/gstreamer-1.0"
unset _test_root
SH

  chmod +x "$source/bin/wine" "$source/bin/wineserver"
  printf '{"schema":1,"name":"%s","wine_version":"11.0","target":{"wine_arch_dirs":["i386-windows","x86_64-windows","x86_64-unix"]}}\n' \
    "$name" > "$source/MANIFEST.json"
  printf 'wine-inf' > "$source/share/wine/wine.inf"
  printf 'license' > "$source/licenses/wine-LICENSE"
  make_renderer_descriptor "$source"
}

# Modelled on GameBeyondEngine's real renderers.json: a builtin default per
# API, a payload renderer (dxvk) that covers the same three APIs, and two
# genuinely unavailable cells (32-bit D3D12, and DXVK's D3D12) so a test can
# assert an unavailable cell is rejected with its own reason rather than
# omitted or accepted.
make_renderer_descriptor() {
  local source="$1"
  cat > "$source/share/gamebeyond/renderers/renderers.json" <<'JSON'
{
  "schema": 1,
  "engine": "gamebeyond-engine-test",
  "default_renderer": {"d3d9": "wined3d", "d3d10": "wined3d", "d3d11": "wined3d", "d3d12": "vkd3d"},
  "env_contract": {"do_not_override": ["CX_ACTIVE_GRAPHICS_BACKEND"]},
  "renderers": [
    {
      "id": "wined3d", "name": "WineD3D", "kind": "builtin",
      "apis": [
        {"api": "d3d9", "bits": 32, "status": "supported", "dlls": [], "dll_overrides": ""},
        {"api": "d3d9", "bits": 64, "status": "supported", "dlls": [], "dll_overrides": ""},
        {"api": "d3d10", "bits": 32, "status": "supported", "dlls": [], "dll_overrides": ""},
        {"api": "d3d10", "bits": 64, "status": "supported", "dlls": [], "dll_overrides": ""},
        {"api": "d3d11", "bits": 32, "status": "supported", "dlls": [], "dll_overrides": ""},
        {"api": "d3d11", "bits": 64, "status": "supported", "dlls": [], "dll_overrides": ""}
      ]
    },
    {
      "id": "vkd3d", "name": "vkd3d", "kind": "builtin",
      "apis": [
        {"api": "d3d12", "bits": 32, "status": "unavailable",
         "reason": "no 32-bit Direct3D 12 runtime exists"},
        {"api": "d3d12", "bits": 64, "status": "supported", "dlls": [], "dll_overrides": "",
         "known_issues": "p99 frame time slightly worse than the reference stack"}
      ]
    },
    {
      "id": "dxvk", "name": "DXVK", "kind": "payload", "payload": "share/gamebeyond/renderers/dxvk",
      "apis": [
        {"api": "d3d9", "bits": 32, "status": "supported",
         "dlls": ["d3d9"], "dll_overrides": "d3d9=n"},
        {"api": "d3d9", "bits": 64, "status": "supported",
         "dlls": ["d3d9"], "dll_overrides": "d3d9=n"},
        {"api": "d3d10", "bits": 32, "status": "supported",
         "dlls": ["d3d10", "d3d10core", "d3d11", "dxgi"],
         "dll_overrides": "d3d10,d3d10core,d3d11,dxgi=n"},
        {"api": "d3d10", "bits": 64, "status": "supported",
         "dlls": ["d3d10", "d3d10core", "d3d11", "dxgi"],
         "dll_overrides": "d3d10,d3d10core,d3d11,dxgi=n"},
        {"api": "d3d11", "bits": 32, "status": "supported",
         "dlls": ["d3d11", "d3d10core", "dxgi"], "dll_overrides": "d3d11,d3d10core,dxgi=n",
         "known_issues": "minor stutter observed on 32-bit"},
        {"api": "d3d11", "bits": 64, "status": "supported",
         "dlls": ["d3d11", "d3d10core", "dxgi"], "dll_overrides": "d3d11,d3d10core,dxgi=n"},
        {"api": "d3d12", "bits": 32, "status": "unavailable",
         "reason": "no 32-bit Direct3D 12 runtime exists"},
        {"api": "d3d12", "bits": 64, "status": "unavailable",
         "reason": "this artifact carries no DXVK Direct3D 12 payload"}
      ]
    }
  ]
}
JSON
  make_renderer_payload "$source" dxvk d3d9 d3d10 d3d10core d3d11 dxgi
}

# Tiny stand-in DLLs, distinct per renderer, architecture and name, with the
# SHA256SUMS the renderer tool checks every copy against.
#
# make_renderer_payload ENGINE RENDERER DLL...
make_renderer_payload() {
  local payload="$1/share/gamebeyond/renderers/$2" architecture dll
  shift 2
  for architecture in i386-windows x86_64-windows; do
    mkdir -p "$payload/$architecture"
    for dll in "$@"; do
      printf '%s %s %s\n' "${payload##*/}" "$architecture" "$dll" > "$payload/$architecture/$dll.dll"
    done
  done
  (cd "$payload" && shasum -a 256 */*.dll > SHA256SUMS)
}

# Adds to an engine's descriptor DXMT, a payload for Direct3D 10 and 11 that
# shares their DLLs as DXVK does, and "eleven", which serves Direct3D 11 only:
# moving Direct3D 11 onto it cannot take Direct3D 10 along.
#
# add_shared_renderers ENGINE
add_shared_renderers() {
  local descriptor="$1/share/gamebeyond/renderers/renderers.json"
  /usr/bin/jq '
    def cell($api; $bits; $overrides):
      {api: $api, bits: $bits, status: "supported", dlls: ["d3d10core", "d3d11", "dxgi"], dll_overrides: $overrides};
    .renderers += [
      {id: "dxmt", name: "DXMT", kind: "payload", payload: "share/gamebeyond/renderers/dxmt",
       apis: [("d3d10", "d3d11") as $api | (32, 64) as $bits | cell($api; $bits; "d3d10core,d3d11,dxgi=n")]},
      {id: "eleven", name: "Eleven", kind: "payload", payload: "share/gamebeyond/renderers/eleven",
       apis: ([(32, 64) as $bits | cell("d3d11"; $bits; "d3d11=n")]
              + [(32, 64) as $bits | {api: "d3d10", bits: $bits, status: "unavailable", reason: "no Direct3D 10"}])}]
  ' "$descriptor" > "$descriptor.new" && mv "$descriptor.new" "$descriptor"
  make_renderer_payload "$1" dxmt d3d10core d3d11 dxgi
  make_renderer_payload "$1" eleven d3d10core d3d11 dxgi
}

# A data root with an engine staged and a Steam environment created by the
# runtime itself, so the tests exercise what `create` really produces rather
# than a hand-written imitation of it.
#
# make_fixture DATA_ROOT
make_fixture() {
  local root="$1" steam
  mkdir -p "$root/compat"
  make_engine_source "$root/engine-source"
  GAMEBEYOND_ROOT="$root" GAMEBEYOND_DATA="$root" \
    "$FIXTURE_REPO/bin/gamebeyond" engine-stage "$root/engine-source" >/dev/null
  GAMEBEYOND_ROOT="$root" GAMEBEYOND_DATA="$root" \
    "$FIXTURE_REPO/bin/gamebeyond" create >/dev/null

  # A client counts as installed only when its own executable is present, so
  # the fixture needs Steam's, not merely its directory.
  steam="$root/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
  mkdir -p "$steam"
  : > "$steam/steam.exe"
  : > "$steam/Steam.exe"
}

# Valve's helper layout plus this repository's shim, for the Steam CEF repair
# that runs before a Steam launch.
#
# make_steam_cef DATA_ROOT
make_steam_cef() {
  local root="$1" cef
  cef="$root/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/bin/cef/cef.win64"
  mkdir -p "$cef" "$root/compat"
  dd if=/dev/zero bs=1024 count=600 of="$cef/steamwebhelper.exe" 2>/dev/null
  cp "$FIXTURE_REPO/compat/steam.cfg" "$root/compat/steam.cfg"
  printf 'shim\n' > "$root/compat/steamwebhelper-wrapper.exe"
  : > "$root/compat/steamwebhelper-wrapper.c"
}

# Rockstar's installed Social Club helper plus the repository shim. The large
# file stands in for the vendor executable; the tiny file is recognisably our
# wrapper, matching the distinction the runtime uses after launcher updates.
#
# make_rockstar_cef DATA_ROOT
make_rockstar_cef() {
  local root="$1" social launcher
  social="$root/Environments/rockstar.app/Contents/drive_c/Program Files/Rockstar Games/Social Club"
  launcher="$root/Environments/rockstar.app/Contents/drive_c/Program Files/Rockstar Games/Launcher"
  mkdir -p "$social" "$launcher" "$root/compat"
  dd if=/dev/zero bs=1024 count=600 of="$social/SocialClubHelper.exe" 2>/dev/null
  printf 'MZvendor-v1' | dd of="$social/SocialClubHelper.exe" conv=notrunc 2>/dev/null
  printf 'MZ Chromium switches: use-gl use-angle\n' > "$social/libcef.dll"
  : > "$launcher/Launcher.exe"
  # The source must not look newer than the prebuilt helper, or the runtime
  # compiles it instead; written in the same second, that was a coin toss.
  : > "$root/compat/socialclubhelper-wrapper.c"
  touch -t 200001010000 "$root/compat/socialclubhelper-wrapper.c"
  printf 'rockstar shim\nGAMEBEYOND_SOCIALCLUB_WRAPPER_V1\n' \
    > "$root/compat/socialclubhelper-wrapper.exe"
}

# An environment as an earlier version left it: a wrapper bundle with its own
# launcher and engine, and none of ours. Both executables fail loudly, so a
# test proves the runtime never runs them rather than merely assuming it.
#
# make_legacy_environment DATA_ROOT ID [NAME]
make_legacy_environment() {
  local root="$1" id="$2" name="${3:-}" wrapper plist
  wrapper="$root/Environments/$id.app"
  plist="$wrapper/Contents/Info.plist"
  mkdir -p "$wrapper/Contents/MacOS" "$wrapper/Contents/SharedSupport/wine/bin" \
    "$wrapper/Contents/SharedSupport/prefix/drive_c" \
    "$wrapper/Contents/Frameworks/renderer/d9vk/wine"
  ln -sfn SharedSupport/prefix/drive_c "$wrapper/Contents/drive_c"
  printf '#!/bin/sh\nprintf "LEGACY LAUNCHER RAN\\n" >&2\nexit 97\n' \
    > "$wrapper/Contents/MacOS/Sikarugir"
  printf '#!/bin/sh\nprintf "LEGACY WINE RAN\\n" >&2\nexit 97\n' \
    > "$wrapper/Contents/SharedSupport/wine/bin/wine"
  cp "$wrapper/Contents/SharedSupport/wine/bin/wine" \
    "$wrapper/Contents/SharedSupport/wine/bin/wineserver"
  chmod +x "$wrapper/Contents/MacOS/Sikarugir" \
    "$wrapper/Contents/SharedSupport/wine/bin/wine" \
    "$wrapper/Contents/SharedSupport/wine/bin/wineserver"
  printf 'Legacy Wine\n' > "$wrapper/Contents/SharedSupport/wine/version"

  plutil -create xml1 "$plist"
  plutil -insert CFBundleName -string GameBeyond "$plist"
  plutil -insert 'GameBeyond Runner' -string sikarugir "$plist"
  plutil -insert D3DMETAL -integer 1 "$plist"
  plutil -insert D9VK -integer 1 "$plist"
  plutil -insert 'Program Name and Path' -string '/windows/explorer.exe' "$plist"
  [[ -z "$name" ]] || plutil -insert 'GameBeyond Name' -string "$name" "$plist"
}

# The smallest Windows executable carrying an icon: a PE32 header and one
# .rsrc section holding an RT_GROUP_ICON naming one RT_ICON, whose image is
# IMAGE (any bytes; pe-icon.pl copies them, it does not decode them). Nothing
# here runs, so there is no code.
#
# make_icon_exe PATH [IMAGE]
make_icon_exe() {
  perl -e '
    my ($path, $image) = @ARGV;
    my ($rva, $raw) = (0x1000, 0x200);
    # (id, offset, is_directory) entries, sorted by id as Windows lays them out
    sub directory {
      my $table = pack("V V v v v v", 0, 0, 0, 0, 0, scalar @_);
      $table .= pack("V V", $_->[0], $_->[1] | ($_->[2] ? 0x80000000 : 0)) for @_;
      return $table;
    }
    my $group = pack("v v v", 0, 1, 1) . pack("C C C C v v V v", 16, 16, 0, 0, 1, 32, length $image, 1);
    # Root, the two type directories, their name and language levels, then the
    # data entries and the data. Every directory here holds one entry: 24 bytes.
    my ($root_size, $level) = (16 + 2 * 8, 24);
    my ($icon_type, $group_type) = ($root_size, $root_size + $level);
    my ($icon_name, $group_name) = ($group_type + $level, $group_type + 2 * $level);
    my ($icon_entry, $group_entry) = ($group_type + 3 * $level, $group_type + 3 * $level + 16);
    my $icon_data = $group_entry + 16;
    my $group_data = $icon_data + length $image;
    my $tree = directory([3, $icon_type, 1], [14, $group_type, 1]);
    $tree .= directory([1, $icon_name, 1]) . directory([1, $group_name, 1]);
    $tree .= directory([0x409, $icon_entry, 0]) . directory([0x409, $group_entry, 0]);
    $tree .= pack("V V V V", $rva + $icon_data, length $image, 0, 0);
    $tree .= pack("V V V V", $rva + $group_data, length $group, 0, 0);
    $tree .= $image . $group;
    my $section = $tree . ("\0" x ((0x200 - length($tree) % 0x200) % 0x200));
    my $pe = 0x40;
    my $optional = pack("v C C V V V V V V", 0x10B, 0, 0, 0, 0, 0, 0, 0, 0);
    $optional .= "\0" x (0x60 - length $optional);
    my @directories = map { [0, 0] } 1 .. 16;
    $directories[2] = [$rva, length $tree];
    $optional .= join "", map { pack("V V", @$_) } @directories;
    my $header = "MZ" . ("\0" x (0x3C - 2)) . pack("V", $pe);
    $header .= "PE\0\0" . pack("v v V V V v v", 0x14C, 1, 0, 0, 0, length $optional, 0x102);
    $header .= $optional;
    $header .= pack("a8 V V V V V V v v V", ".rsrc", length $tree, $rva, length $section, $raw, 0, 0, 0, 0, 0x40000040);
    open(my $out, ">:raw", $path) or die "$path: $!\n";
    print $out $header . ("\0" x ($raw - length $header)) . $section;
  ' "$1" "${2:-icon-image}"
}

# The smallest Windows program naming its imports: a PE32 header and one
# section holding the import table and the names. --dotnet adds a CLR header;
# --size pads the file to that many bytes, for the largest-program choice.
#
# make_importing_exe PATH [--dotnet] [--size BYTES] [DLL...]
make_importing_exe() {
  perl -e '
    my $path = shift;
    my ($dotnet, $size) = (0, 0);
    while (@ARGV && $ARGV[0] =~ /^--/) {
      my $flag = shift;
      $dotnet = 1 if $flag eq "--dotnet";
      $size = shift if $flag eq "--size";
    }
    my ($rva, $raw) = (0x1000, 0x200);
    my $table_size = 20 * (@ARGV + 1);
    my ($table, $names) = ("", "");
    for my $dll (@ARGV) {
      $table .= pack("V V V V V", 0, 0, 0, $rva + $table_size + length $names, 0);
      $names .= "$dll\0";
    }
    $table .= "\0" x 20;
    my $data = $table . $names;
    my $section = $data . ("\0" x ((0x200 - length($data) % 0x200) % 0x200));
    my $optional = pack("v", 0x10B) . ("\0" x (0x5C - 2)) . pack("V", 16);
    my @directories = map { [0, 0] } 1 .. 16;
    $directories[1] = [$rva, $table_size] if @ARGV;
    $directories[14] = [$rva, 72] if $dotnet;
    $optional .= join "", map { pack("V V", @$_) } @directories;
    my $header = "MZ" . ("\0" x (0x3C - 2)) . pack("V", 0x40);
    $header .= "PE\0\0" . pack("v v V V V v v", 0x14C, 1, 0, 0, 0, length $optional, 0x102);
    $header .= $optional;
    $header .= pack("a8 V V V V V V v v V", ".rdata", length $section, $rva, length $section, $raw, 0, 0, 0, 0, 0x40000040);
    my $file = $header . ("\0" x ($raw - length $header)) . $section;
    $file .= "\0" x ($size - length $file) if $size > length $file;
    open(my $out, ">:raw", $path) or die "$path: $!\n";
    print $out $file;
  ' "$@"
}
