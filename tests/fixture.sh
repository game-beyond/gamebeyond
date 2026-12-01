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
if [ "${1:-}" = reg ] && [ "${2:-}" = add ]; then
  exit 0
fi
# What an installer exits with, as `start /wait` passes it on.
if [ "${1:-}" = start ]; then
  exit "${GAMEBEYOND_TEST_START_STATUS:-0}"
fi
SH

  cat > "$source/bin/engine-renderer.sh" <<'SH'
#!/bin/sh
# Stand-in for GameBeyondEngine's real engine-renderer.sh: modelled on the
# same renderers.json descriptor and the same command surface, so tests
# exercise how the runtime actually talks to it rather than a hand-rolled
# imitation. Every invocation is recorded so a test can assert what the
# runtime asked for.
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
DESCRIPTOR="$ROOT/share/gamebeyond/renderers/renderers.json"
printf '%s\n' "$*" >> "${GAMEBEYOND_TEST_RENDERER_LOG:-/dev/null}"

die() { printf 'engine-renderer: %s\n' "$1" >&2; exit 2; }

CMD=${1:-}
[ $# -gt 0 ] && shift
API=""; RENDERER=""; PREFIX=""; JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    --api) shift; API=${1:-} ;;
    --renderer) shift; RENDERER=${1:-} ;;
    --prefix) shift; PREFIX=${1:-} ;;
    --json) JSON=1 ;;
  esac
  shift
done

case "$CMD" in
  capabilities) cat "$DESCRIPTOR" ;;
  list) [ "$JSON" = 1 ] && cat "$DESCRIPTOR" || printf 'engine: test\n' ;;
  env)
    [ -n "$API" ] || die 'env needs --api'
    DESCRIPTOR="$DESCRIPTOR" API="$API" RENDERER="$RENDERER" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["DESCRIPTOR"]))
api, renderer = os.environ["API"], os.environ["RENDERER"]
if not renderer:
    renderer = d["default_renderer"].get(api, "")
out = []
for r in d["renderers"]:
    if r["id"] != renderer:
        continue
    for c in r["apis"]:
        if c["api"] != api:
            continue
        frag = c.get("dll_overrides", "")
        if frag and frag not in out:
            out.append(frag)
print("WINEDLLOVERRIDES=%s" % ";".join(out))
PY
    ;;
  install)
    [ -n "$API" ] || die 'install needs --api'
    [ -n "$RENDERER" ] || die 'install needs --renderer'
    [ -n "$PREFIX" ] || die '--prefix is required'
    [ -d "$PREFIX/drive_c/windows" ] || die "not a Wine prefix: $PREFIX"
    DESCRIPTOR="$DESCRIPTOR" API="$API" RENDERER="$RENDERER" PREFIX="$PREFIX" python3 - <<'PY'
import json, os, sys
d = json.load(open(os.environ["DESCRIPTOR"]))
api, renderer, prefix = os.environ["API"], os.environ["RENDERER"], os.environ["PREFIX"]
try:
    win32_only = "#arch=win32" in open(os.path.join(prefix, "system.reg")).read().splitlines()
except OSError:
    win32_only = False
bitnesses = [32] if win32_only else [32, 64]
r = next((r for r in d["renderers"] if r["id"] == renderer), None)
if r is None:
    print("engine-renderer: unknown renderer: %s" % renderer, file=sys.stderr)
    sys.exit(2)
cells = [c for c in r["apis"] if c["api"] == api and c["bits"] in bitnesses]
supported = [c for c in cells if c.get("status") == "supported"]
if not supported:
    print("engine-renderer: %s cannot serve %s in this prefix:" % (renderer, api), file=sys.stderr)
    for c in cells:
        print("  %s-bit: %s" % (c["bits"], c.get("reason", "unavailable")), file=sys.stderr)
    sys.exit(1)
receipt_path = os.path.join(prefix, ".gamebeyond-renderer.json")
try:
    receipt = json.load(open(receipt_path))
except Exception:
    receipt = {"schema": 1, "entries": []}
def supported_cells(renderer_object, wanted):
    return [c for c in renderer_object["apis"]
            if c["api"] == wanted and c["bits"] in bitnesses and c.get("status") == "supported"]
def fragment(cells):
    frags = []
    for c in cells:
        frag = c.get("dll_overrides", "")
        if frag and frag not in frags:
            frags.append(frag)
    return ";".join(frags)
# Direct3D 10 and 11 share DLLs, as in the real engine: a payload selected
# for one of them moves to whatever is selected for the other, or nothing
# changes. GAMEBEYOND_TEST_RENDERER_SINGLE_LINE prints as engines before that.
kinds = {x["id"]: x["kind"] for x in d["renderers"]}
moved = []
for other in {"d3d10": ["d3d11"], "d3d11": ["d3d10"]}.get(api, []):
    current = next((e for e in receipt.get("entries", []) if e["api"] == other), None)
    if current is None or current["renderer"] == renderer or kinds.get(current["renderer"]) != "payload":
        continue
    cells_other = supported_cells(r, other)
    if not cells_other:
        print("engine-renderer: %s shares DLLs with %s, which is selected as %s here, and %s cannot serve %s; nothing was changed"
              % (api, other, current["renderer"], renderer, other), file=sys.stderr)
        sys.exit(1)
    moved.append((other, cells_other))
changed = [api] + [other for other, _ in moved]
receipt["entries"] = [e for e in receipt.get("entries", []) if e["api"] not in changed]
for name, cells in [(api, supported)] + moved:
    receipt["entries"].append({
        "renderer": renderer, "api": name,
        "bits": sorted(c["bits"] for c in cells),
        "kind": r["kind"], "files": [],
    })
with open(receipt_path, "w") as f:
    json.dump(receipt, f)
print("WINEDLLOVERRIDES=%s" % fragment(supported))
if not os.environ.get("GAMEBEYOND_TEST_RENDERER_SINGLE_LINE"):
    for other, cells in moved:
        print("WINEDLLOVERRIDES_%s=%s" % (other, fragment(cells)))
PY
    ;;
  remove)
    [ -n "$PREFIX" ] || die '--prefix is required'
    RECEIPT="$PREFIX/.gamebeyond-renderer.json" API="$API" python3 - <<'PY'
import json, os
path, api = os.environ["RECEIPT"], os.environ["API"]
try:
    doc = json.load(open(path))
except Exception:
    doc = {"schema": 1, "entries": []}
# its partner in the shared Direct3D 10/11 unit goes back to builtin with it
unit = {"d3d10": ["d3d10", "d3d11"], "d3d11": ["d3d10", "d3d11"]}.get(api, [api])
dropped = [e["api"] for e in doc.get("entries", []) if not api or e["api"] in unit]
doc["entries"] = [e for e in doc.get("entries", []) if e["api"] not in dropped]
with open(path, "w") as f:
    json.dump(doc, f)
print("WINEDLLOVERRIDES=")
if not os.environ.get("GAMEBEYOND_TEST_RENDERER_SINGLE_LINE"):
    for other in dropped:
        if other != api:
            print("WINEDLLOVERRIDES_%s=" % other)
PY
    ;;
  status)
    [ -n "$PREFIX" ] || die '--prefix is required'
    if [ "$JSON" = 1 ]; then
      DESCRIPTOR="$DESCRIPTOR" RECEIPT="$PREFIX/.gamebeyond-renderer.json" python3 - <<'PY'
import json, os
d = json.load(open(os.environ["DESCRIPTOR"]))
try:
    doc = json.load(open(os.environ["RECEIPT"]))
except Exception:
    doc = {"entries": []}
out = {"engine": d["engine"], "selected": dict(d["default_renderer"]),
       "verified": {a: True for a in d["default_renderer"]}}
for e in doc.get("entries", []):
    out["selected"][e["api"]] = e["renderer"]
    out["verified"][e["api"]] = True
print(json.dumps(out))
PY
    else
      printf 'status: test\n'
    fi
    ;;
  *) die "unknown command: $CMD" ;;
esac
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

  chmod +x "$source/bin/wine" "$source/bin/wineserver" "$source/bin/engine-renderer.sh"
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
  "install": {"tool": "bin/engine-renderer.sh"},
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
      "id": "dxvk", "name": "DXVK", "kind": "payload",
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
}

# Adds to an engine's descriptor DXMT, a payload for Direct3D 10 and 11 that
# shares their DLLs as DXVK does, and "eleven", which serves Direct3D 11 only:
# moving Direct3D 11 onto it cannot take Direct3D 10 along.
#
# add_shared_renderers ENGINE
add_shared_renderers() {
  python3 - "$1/share/gamebeyond/renderers/renderers.json" <<'PY'
import json, sys
path = sys.argv[1]
descriptor = json.load(open(path))
def cell(api, bits, overrides):
    return {"api": api, "bits": bits, "status": "supported",
            "dlls": ["d3d10core", "d3d11", "dxgi"], "dll_overrides": overrides}
descriptor["renderers"] += [
    {"id": "dxmt", "name": "DXMT", "kind": "payload",
     "apis": [cell(api, bits, "d3d10core,d3d11,dxgi=n") for api in ("d3d10", "d3d11") for bits in (32, 64)]},
    {"id": "eleven", "name": "Eleven", "kind": "payload",
     "apis": [cell("d3d11", bits, "d3d11=n") for bits in (32, 64)]
             + [{"api": "d3d10", "bits": bits, "status": "unavailable", "reason": "no Direct3D 10"} for bits in (32, 64)]},
]
json.dump(descriptor, open(path, "w"))
PY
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
  python3 - "$1" "${2:-icon-image}" <<'PY'
import struct, sys

path, image = sys.argv[1], sys.argv[2].encode()
RVA, RAW = 0x1000, 0x200

def directory(entries):
    # (id, offset, is_directory), sorted by id as Windows lays them out.
    table = struct.pack("<IIHHHH", 0, 0, 0, 0, 0, len(entries))
    for ident, offset, is_dir in entries:
        table += struct.pack("<II", ident, offset | (0x80000000 if is_dir else 0))
    return table

group = struct.pack("<HHH", 0, 1, 1) + struct.pack("<BBBBHHIH", 16, 16, 0, 0, 1, 32, len(image), 1)
# Root, the two type directories, their name and language levels, then the
# data entries and the data. Every directory here holds one entry: 24 bytes.
root_size, level = 16 + 2 * 8, 24
icon_type, group_type = root_size, root_size + level
icon_name, group_name = group_type + level, group_type + 2 * level
icon_entry, group_entry = group_type + 3 * level, group_type + 3 * level + 16
icon_data = group_entry + 16
group_data = icon_data + len(image)
tree = directory([(3, icon_type, True), (14, group_type, True)])
tree += directory([(1, icon_name, True)]) + directory([(1, group_name, True)])
tree += directory([(0x409, icon_entry, False)]) + directory([(0x409, group_entry, False)])
tree += struct.pack("<IIII", RVA + icon_data, len(image), 0, 0)
tree += struct.pack("<IIII", RVA + group_data, len(group), 0, 0)
tree += image + group
section = tree + b"\0" * (-len(tree) % 0x200)

pe = 0x40
optional = struct.pack("<HBBIIIIII", 0x10B, 0, 0, 0, 0, 0, 0, 0, 0)
optional += b"\0" * (0x60 - len(optional))
directories = [(0, 0)] * 16
directories[2] = (RVA, len(tree))
optional += b"".join(struct.pack("<II", *entry) for entry in directories)
header = b"MZ" + b"\0" * (0x3C - 2) + struct.pack("<I", pe)
header += b"PE\0\0" + struct.pack("<HHIIIHH", 0x14C, 1, 0, 0, 0, len(optional), 0x102)
header += optional
header += struct.pack("<8sIIIIIIHHI", b".rsrc", len(tree), RVA, len(section), RAW, 0, 0, 0, 0, 0x40000040)
with open(path, "wb") as out:
    out.write(header + b"\0" * (RAW - len(header)) + section)
PY
}
