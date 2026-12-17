#!/bin/bash
# D3DMetal: on and off, DLSS, importing Apple's copy, and the defaults it brings.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'd3dmetal\n'
new_fixture
D3DM_SOURCE="$ROOT/D3DMetal/4.0-test"
ENGINE_LIB="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/lib"
# An updated Steam, which is when D3DMetal applies.
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
mkdir -p "$STEAM_DIR/bin/cef"
mkdir -p "$D3DM_SOURCE/external" "$D3DM_SOURCE/wine/x86_64-windows"
printf 'apple\n' > "$D3DM_SOURCE/external/libd3dshared.dylib"
mkdir -p "$ROOT/D3DMetal/3.0/wine" && printf 'old\n' > "$ROOT/D3DMetal/3.0/external.txt"
BEFORE=$(cd "$ENGINE_LIB" && find . -type f | sort | xargs shasum)
check "is off for a new environment" "off" "$(status_field d3dmetal)"
check "reports the copy that on would use" "4.0-test" "$(status_field d3dmetalAvailable)"
check "launch leaves Wine's own modules alone while off" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST=')"
check_true "refuses without a D3DMetal of the user's" \
  "$(mv "$ROOT/D3DMetal" "$ROOT/D3DMetal.hidden"; run d3dmetal on | grep -c 'error:';
     mv "$ROOT/D3DMetal.hidden" "$ROOT/D3DMetal")"
run d3dmetal on >/dev/null
# 3.0 has no libd3dshared, so it is not a usable copy whatever its version.
check "takes the newest usable copy" "4.0-test" "$(status_field d3dmetal)"
check "searches it ahead of the engine" "$D3DM_SOURCE/wine" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST=//p')"
check "loads Apple's libd3dshared" "$D3DM_SOURCE/external/libd3dshared.dylib" \
  "$(launch_env | sed -n 's/^CX_APPLEGPTK_LIBD3DSHARED_PATH=//p')"
check "selects the D3DMetal backend" "d3dmetal" \
  "$(launch_env | sed -n 's/^CX_ACTIVE_GRAPHICS_BACKEND=//p')"
check "excludes no program outside Rockstar" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
check "never writes into the engine" "$BEFORE" \
  "$(cd "$ENGINE_LIB" && find . -type f | sort | xargs shasum)"
# Steam's first-run updater hangs under D3DMetal; it has no bin/cef until then.
rm -rf "$STEAM_DIR/bin/cef"
check "is skipped until Steam has updated once" "0" \
  "$(launch_env | grep -c '^CX_ACTIVE_GRAPHICS_BACKEND=')"
mkdir -p "$STEAM_DIR/bin/cef"
check "and used once it has" "d3dmetal" \
  "$(launch_env | sed -n 's/^CX_ACTIVE_GRAPHICS_BACKEND=//p')"
# DLSS: Apple ships the piece as nvngx-on-metalfx; games load nvngx.
SYSTEM_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/system.reg"
check "DLSS is on for a new environment" "on" "$(status_field dlss)"
check "and not on offer from a copy without the piece" "false" "$(status_field dlssAvailable)"
check_true "which refuses to turn it on" "$(run dlss on | grep -c 'error:')"
mkdir -p "$D3DM_SOURCE/wine/x86_64-unix"
: > "$D3DM_SOURCE/wine/x86_64-windows/nvngx-on-metalfx.dll"
: > "$D3DM_SOURCE/wine/x86_64-unix/nvngx-on-metalfx.so"
check "is on offer once the copy has it" "true" "$(status_field dlssAvailable)"
printf '\n[Software\\\\Nvidia Corporation\\\\Global\\\\NGXCore] 1\n#time=1\n' >> "$SYSTEM_REG"
check "launch turns MetalFX on" "1" "$(launch_env | sed -n 's/^D3DM_ENABLE_METALFX=//p')"
# what every Wine start does just before it
point_dlss() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=steam bash -c \
    'source "$1"; prepare_gamebeyond_environment; point_dlss_at_metalfx' _ "$FIXTURE_REPO/bin/gamebeyond"
}
point_dlss
check "tells games where nvngx is, in the key already there" "1" \
  "$(grep -ic 'NGXCore\]' "$SYSTEM_REG")"
check_true "as a registry path" "$(grep -c '^"FullPath"="C:\\\\windows\\\\system32"$' "$SYSTEM_REG")"
REGISTRY_WRITTEN=$(stat -f '%i %Fm' "$SYSTEM_REG")
point_dlss
check "and writes it only once" "$REGISTRY_WRITTEN" "$(stat -f '%i %Fm' "$SYSTEM_REG")"
check_true "under the name games load" \
  "$([[ -e "$D3DM_SOURCE/wine/x86_64-windows/nvngx.dll" && -e "$D3DM_SOURCE/wine/x86_64-unix/nvngx.so" ]] && echo 1)"
run dlss off >/dev/null
check "turns off" "off" "$(status_field dlss)"
check "launch no longer turns MetalFX on" "0" "$(launch_env | grep -c '^D3DM_ENABLE_METALFX=')"
run dlss on >/dev/null
check "and back on" "on" "$(status_field dlss)"
check_true "rejects anything but on or off" "$(run dlss maybe | grep -c 'error:')"
mv "$D3DM_SOURCE" "$D3DM_SOURCE.gone"
check_true "launch refuses a copy that has gone missing" \
  "$(launch_env 2>&1 | grep -c 'error:')"
mv "$D3DM_SOURCE.gone" "$D3DM_SOURCE"
run d3dmetal off >/dev/null
check "turns off" "off" "$(status_field d3dmetal)"
check "launch no longer selects it" "0" "$(launch_env | grep -c '^CX_ACTIVE_GRAPHICS_BACKEND=')"
check_true "rejects anything but on or off" "$(run d3dmetal maybe | grep -c 'error:')"

printf 'd3dmetal import\n'
new_fixture
APPLE_COPY="$ROOT/download/redist/lib"
mkdir -p "$APPLE_COPY/external/D3DMetal.framework/Versions/A/Resources" "$APPLE_COPY/wine/x86_64-windows"
: > "$APPLE_COPY/external/libd3dshared.dylib"
: > "$APPLE_COPY/wine/x86_64-windows/d3d12.dll"
plutil -create xml1 "$APPLE_COPY/external/D3DMetal.framework/Versions/A/Resources/Info.plist"
plutil -insert CFBundleShortVersionString -string 3.0 \
  "$APPLE_COPY/external/D3DMetal.framework/Versions/A/Resources/Info.plist"
check "doctor reports no D3DMetal before one is added" "" \
  "$(run doctor --json | /usr/bin/jq -r .d3dmetal)"
check_true "adds a copy from a folder holding Apple's redist/lib" \
  "$(run d3dmetal-import "$ROOT/download" | grep -c 'D3DMetal 3.0 added')"
check_true "into a folder named for its version" \
  "$([[ -f "$ROOT/D3DMetal/3.0/external/libd3dshared.dylib" && -f "$ROOT/D3DMetal/3.0/wine/x86_64-windows/d3d12.dll" ]] && echo 1)"
check "which doctor then reports" "3.0" "$(run doctor --json | /usr/bin/jq -r .d3dmetal)"
check_true "says so when that version is already there" \
  "$(run d3dmetal-import "$ROOT/download" | grep -c 'already added')"
hdiutil create -quiet -srcfolder "$ROOT/download" -volname Evaluation "$ROOT/apple.dmg"
rm -rf "$ROOT/D3DMetal"
check_true "adds a copy from Apple's disk image" \
  "$(run d3dmetal-import "$ROOT/apple.dmg" | grep -c 'D3DMetal 3.0 added')"
check "and leaves the image unmounted" "0" "$(mount | grep -c gamebeyond-d3dmetal)"
rm -rf "$ROOT/D3DMetal"
hdiutil attach "$ROOT/apple.dmg" -readonly -nobrowse -quiet -mountpoint "$ROOT/opened"
check_true "adds a copy from an image the user has open already" \
  "$(run d3dmetal-import "$ROOT/apple.dmg" | grep -c 'D3DMetal 3.0 added')"
check_true "and leaves it open" "$([[ -d "$ROOT/opened/redist/lib" ]] && echo 1)"
hdiutil detach "$ROOT/opened" -force -quiet
# Apple's larger download holds that image inside another.
mkdir -p "$ROOT/outer"
cp "$ROOT/apple.dmg" "$ROOT/outer/Evaluation environment for Windows games 3.0.dmg"
hdiutil create -quiet -srcfolder "$ROOT/outer" -volname Toolkit "$ROOT/toolkit.dmg"
rm -rf "$ROOT/D3DMetal"
check_true "adds a copy from the image inside Apple's larger download" \
  "$(run d3dmetal-import "$ROOT/toolkit.dmg" | grep -c 'D3DMetal 3.0 added')"
check "and leaves neither image mounted" "0" "$(mount | grep -c gamebeyond-d3dmetal)"
# A Wine library folder also has external/ beside wine/, but no framework.
mkdir -p "$ROOT/winelib/lib/external" "$ROOT/winelib/lib/wine"
: > "$ROOT/winelib/lib/external/libd3dshared.dylib"
check_true "refuses a folder that only looks like a copy" \
  "$(run d3dmetal-import "$ROOT/winelib" 2>&1 | grep -c 'no D3DMetal in there')"
mkdir -p "$ROOT/empty"
check_true "refuses a folder with no D3DMetal in it" \
  "$(run d3dmetal-import "$ROOT/empty" 2>&1 | grep -c 'no D3DMetal in there')"
check "and leaves nothing half-copied" "0" \
  "$(find "$ROOT/D3DMetal" -maxdepth 1 -name '.importing-*' | grep -c .)"
check_true "installing Rosetta where it already is says so" \
  "$(run rosetta-install | grep -c 'already installed')"

printf 'd3dmetal versions\n'
new_fixture
for version in 3.0 4.0-beta-3 4.0b4 4.0b10 4.0; do
  mkdir -p "$ROOT/D3DMetal/$version/external" "$ROOT/D3DMetal/$version/wine"
  : > "$ROOT/D3DMetal/$version/external/libd3dshared.dylib"
done
check "a release is newer than its betas" "4.0" "$(run doctor --json | jq -r .d3dmetal)"
rm -rf "$ROOT/D3DMetal/4.0"
check "beta 10 is newer than beta 4" "4.0b10" "$(run doctor --json | jq -r .d3dmetal)"
rm -rf "$ROOT/D3DMetal/4.0b10"
check "however a beta's folder is spelled" "4.0b4" "$(run doctor --json | jq -r .d3dmetal)"
mv "$ROOT/D3DMetal/4.0b4" "$ROOT/D3DMetal/4.0 beta 4"
check "with spaces too" "4.0 beta 4" "$(run doctor --json | jq -r .d3dmetal)"

printf 'd3dmetal defaults\n'
new_fixture
mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run_env mygame new-env 'My Game' >/dev/null
check "a game of your own starts on D3DMetal when there is a copy" "4.0-test" \
  "$(run_env my-game status --json | jq -r .d3dmetal)"
# A native DXVK for 10/11 would override D3DMetal; Direct3D 9 is not D3DMetal's.
check "and keeps DXVK for Direct3D 9 only" '{"d3d9":"dxvk"}' \
  "$(run_env my-game status --json | jq -cS .activeRenderers)"
run remove-env steam >/dev/null
run create >/dev/null
check "Steam starts on D3DMetal when there is a copy" "4.0-test" "$(status_field d3dmetal)"
