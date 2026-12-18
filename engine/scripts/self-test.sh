#!/usr/bin/env bash
# asserts the repo's scripts work when invoked directly from any working
# directory, not only from the repository root. read-only: scratch files go to
# a temporary directory.
set -uo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd -P)
. "$ROOT/scripts/lib/contamination-scan.sh"

fail=0
work=$(mktemp -d "${TMPDIR:-/tmp}/gbe-selftest.XXXXXX")
trap 'rm -rf "$work"' EXIT

ok()   { printf '  ok   %s\n' "$1"; }
bad()  { printf '  FAIL %s\n' "$1"; fail=$((fail+1)); }
skip() { printf '  --   %s\n' "$1"; }

echo "GameBeyond Engine — script self-test"

echo
echo "bash 3.2 syntax"
for s in "$ROOT"/scripts/*.sh; do
  if /bin/bash -n "$s" 2>"$work/err"; then ok "${s#$ROOT/}"
  else bad "${s#$ROOT/} — $(cat "$work/err")"; fi
done

# run <script> <cwd> <outfile>; records exit status on the first line
run() {
  ( cd "$2" && NO_COLOR=1 "$1" >"$3" 2>&1; echo "exit=$?" >>"$3" )
}

# Host free space can legitimately move between the three invocations (and did
# when another isolated test created a prefix concurrently). Keep asserting
# that check-host reports it, but exclude the numeric snapshot from the
# cwd-independence comparison.
stable_output() {
  case "$1" in
    check-host.sh) sed -E 's/(free space[[:space:]]+)[0-9]+G/\1<dynamic>/' "$2" ;;
    *) cat "$2" ;;
  esac
}

echo
echo "cwd independence"
for s in check-host.sh verify-source.sh; do
  run "$ROOT/scripts/$s" "$ROOT" "$work/$s.root"
  run "$ROOT/scripts/$s" /tmp   "$work/$s.tmp"
  run "$ROOT/scripts/$s" /      "$work/$s.slash"

  status=$(tail -1 "$work/$s.root")
  if [ "$status" = "exit=0" ]; then ok "$s from repo root ($status)"
  else bad "$s from repo root ($status)"; fi

  if [ "$s" != check-host.sh ] || \
     { grep -qE 'free space[[:space:]]+[0-9]+G' "$work/$s.root" && \
       grep -qE 'free space[[:space:]]+[0-9]+G' "$work/$s.tmp" && \
       grep -qE 'free space[[:space:]]+[0-9]+G' "$work/$s.slash"; }; then :
  else
    bad "check-host.sh did not report numeric free space in every cwd"
  fi

  if diff -q <(stable_output "$s" "$work/$s.root") \
             <(stable_output "$s" "$work/$s.tmp") >/dev/null; then
    ok "$s from /tmp is stable-output identical"
  else
    bad "$s from /tmp differs:"
    diff <(stable_output "$s" "$work/$s.root") \
         <(stable_output "$s" "$work/$s.tmp") | sed 's/^/       /'
  fi

  if diff -q <(stable_output "$s" "$work/$s.root") \
             <(stable_output "$s" "$work/$s.slash") >/dev/null; then
    ok "$s from / is stable-output identical"
  else
    bad "$s from / differs:"
    diff <(stable_output "$s" "$work/$s.root") \
         <(stable_output "$s" "$work/$s.slash") | sed 's/^/       /'
  fi
done

# setup-deps.sh --list is read-only, so it must be cwd independent too
i=0
for d in "$ROOT" /tmp /; do
  i=$((i+1))
  ( cd "$d" && NO_COLOR=1 "$ROOT/scripts/setup-deps.sh" --list >"$work/deps.$i" 2>&1 )
done
if diff -q "$work/deps.1" "$work/deps.2" >/dev/null && diff -q "$work/deps.1" "$work/deps.3" >/dev/null; then
  ok "setup-deps.sh --list is byte-identical from /, /tmp and the repo root"
else
  bad "setup-deps.sh --list differs by cwd"
fi

echo
echo "tracked build config"
for f in config/meson-cross-x86_64-macos.txt config/meson-cross-dxvk-win32.txt \
         config/meson-cross-dxvk-win64.txt config/cmake-toolchain-x86_64-macos.cmake \
         checksums/deps.json patches/glib-2.78-gdbus-codegen-drop-distutils.patch \
         scripts/lib/vulkan-probe.c scripts/lib/artifact-manifest.py \
         scripts/lib/package-artifact.sh scripts/create-prefix.sh scripts/build-dxvk.sh \
         config/meson-cross-dxmt-win32.txt config/meson-cross-dxmt-win64.txt \
         config/meson-native-dxmt-x86_64-macos.txt scripts/build-dxmt.sh \
         scripts/build-vkd3d-pe.sh \
         scripts/lib/fetch-dep.sh scripts/lib/contamination-scan.sh scripts/package.sh \
         scripts/scrub-build-paths.sh scripts/lib/build-paths.py scripts/lib/build-path-map.sh \
         patches/dxmt-0.81-explicit-functional-include.patch \
         patches/dxvk-1.10.3-explicit-algorithm-include.patch \
         patches/dxvk-1.10.3-moltenvk-descriptor-pool-sizes.patch \
         patches/spirv-cross-d52dc12-alias-overlapping-sampler.patch \
         patches/moltenvk-1.2.10-clear-failed-descriptor-set-offset.patch \
         patches/wine-11.0-drop-hardcoded-username.patch \
         scripts/lib/apply-wine-patches.sh VERSION; do
  [ -f "$ROOT/$f" ] && ok "$f present" || bad "$f missing"
done
if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$ROOT/checksums/deps.json" >/dev/null 2>&1; then
  ok "checksums/deps.json parses"
else
  bad "checksums/deps.json is not valid JSON"
fi
if python3 - "$ROOT/checksums/deps.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
rows = [d for d in m["from_source_drop"] if d.get("id") == "vkd3d"]
assert len(rows) == 1
assert rows[0]["version"] == "1.18" and rows[0]["path"] == "vkd3d"
assert "linkage-only" in rows[0]["not_the_same_as_wine_bundled"]
PY
then
  ok "standalone vkd3d source/build distinction is recorded once"
else
  bad "checksums/deps.json lacks the standalone vkd3d build record"
fi
echo
echo "MoltenVK shader conversion"
"$ROOT/tests/msl/run.sh" >"$work/msl" 2>&1
case $? in
  0) ok "tests/msl shaders convert to MSL that Metal compiles ($(grep -c '^ok' "$work/msl"))" ;;
  3) skip "tests/msl not run: $(tail -1 "$work/msl")" ;;
  *) bad "tests/msl: $(grep -m1 FAIL "$work/msl")" ;;
esac

echo
echo "product identity"
#
# The engine must not ship CrossOver's branding: not as the Windows user name a
# fresh prefix is created under, and not in the artifact's name. The source
# drop's provenance is a separate thing and has to survive both (MANIFEST.json
# source_drop, licenses/, docs/source-audit.md) — it is checked, not removed.
version=$(tr -d '[:space:]' <"$ROOT/VERSION" 2>/dev/null)
if printf '%s' "$version" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'; then
  ok "VERSION is a release version ($version)"
else
  bad "VERSION is not a usable release version: '${version:-<empty>}'"
fi
case "$version" in
  *cx*|*crossover*) bad "VERSION carries CrossOver branding" ;;
  *) ok "VERSION carries no CrossOver branding" ;;
esac
if grep -q 'NAME="gamebeyond-engine-\$ENGINE_VERSION"' "$ROOT/scripts/build-wine.sh" &&
   ! grep -q 'NAME=.*-cx\$DROP_VERSION' "$ROOT/scripts/build-wine.sh"; then
  ok "build-wine.sh names the artifact from VERSION, not from the drop version"
else
  bad "build-wine.sh still derives the artifact name from the CrossOver drop version"
fi
if grep -q 'DROP_VERSION=' "$ROOT/scripts/build-wine.sh" &&
   grep -q 'package_artifact .*"\$DROP_VERSION"' "$ROOT/scripts/build-wine.sh"; then
  ok "build-wine.sh still records the drop version as artifact provenance"
else
  bad "build-wine.sh no longer passes the drop version into the manifest"
fi
if grep -q '"${WINEUSERNAME:=gamebeyond}"' "$ROOT/scripts/lib/package-artifact.sh" &&
   grep -q 'export WINEUSERNAME' "$ROOT/scripts/lib/package-artifact.sh"; then
  ok "the packaged engine-env.sh shim pins WINEUSERNAME=gamebeyond"
else
  bad "the engine-env.sh shim does not pin the Windows user name"
fi
if grep -q 'export WINEUSERNAME="\$WINDOWS_USER"' "$ROOT/scripts/create-prefix.sh" &&
   grep -q 'drive_c/users/crossover' "$ROOT/scripts/create-prefix.sh"; then
  ok "create-prefix.sh creates under gamebeyond and rejects a crossover profile"
else
  bad "create-prefix.sh does not pin or assert the prefix's Windows user name"
fi

# The patch itself, against the extracted drop. Applying it is configure's job;
# here it only has to be provable that it still fits the pinned source.
wine_tree="$ROOT/sources/crossover-26.3.0/wine"
if [ ! -d "$wine_tree/dlls" ]; then
  skip "Wine identity patch not checked — no extracted source drop"
else
  if NO_COLOR=1 "$ROOT/scripts/lib/apply-wine-patches.sh" --check >"$work/wine-patches" 2>&1 ||
     grep -q 'not applied' "$work/wine-patches"; then
    ok "patches/wine-11.0-drop-hardcoded-username.patch fits the pinned drop"
  else
    bad "the tracked Wine patches no longer fit the drop:"
    sed 's/^/       /' "$work/wine-patches"
  fi
  # Only meaningful once the patch is applied; before that the literals are the
  # drop's own and the check would report a failure the build has not made yet.
  if grep -q 'already applied' "$work/wine-patches"; then
    hits=$(grep -rln 'CrossOver Hack 12735' "$wine_tree/dlls/advapi32" \
             "$wine_tree/dlls/shell32" 2>/dev/null || true)
    if [ -z "$hits" ]; then
      ok "no hardcoded CrossOver user name left in the patched Wine tree"
    else
      bad "CrossOver Hack 12735 survives in:"; printf '       %s\n' $hits
    fi
  else
    skip "patched-tree user-name check skipped — run: make configure-wine"
  fi
fi

for place in "$ROOT" /tmp /; do
  label=$(printf '%s' "$place" | tr '/' '_' | sed 's/^_*$/root/')
  (cd "$place" && NO_COLOR=1 "$ROOT/scripts/build-vkd3d-pe.sh" --list) \
    >"$work/vkd3d-list.$label" 2>&1
done
if diff -q "$work/vkd3d-list.root" "$work/vkd3d-list._tmp" >/dev/null &&
   diff -q "$work/vkd3d-list.root" "$work/vkd3d-list.$(printf '%s' "$ROOT" | tr '/' '_')" >/dev/null; then
  ok "build-vkd3d-pe.sh --list is cwd independent"
else
  bad "build-vkd3d-pe.sh --list changes with cwd"
fi
for place in "$ROOT" /tmp /; do
  label=$(printf '%s' "$place" | tr '/' '_' | sed 's/^_*$/root/')
  (cd "$place" && NO_COLOR=1 "$ROOT/scripts/build-vkd3d-pe.sh" --preflight) \
    >"$work/vkd3d-preflight.$label" 2>&1
done
if diff -q "$work/vkd3d-preflight.root" "$work/vkd3d-preflight._tmp" >/dev/null &&
   diff -q "$work/vkd3d-preflight.root" "$work/vkd3d-preflight.$(printf '%s' "$ROOT" | tr '/' '_')" >/dev/null; then
  ok "build-vkd3d-pe.sh --preflight is cwd independent"
else
  bad "build-vkd3d-pe.sh --preflight changes with cwd"
fi
if NO_COLOR=1 "$ROOT/scripts/build-vkd3d-pe.sh" --arch 32 --preflight \
     >"$work/vkd3d-32" 2>&1; then
  bad "build-vkd3d-pe.sh accepted i386 before that milestone is implemented"
elif grep -q 'i386 standalone vkd3d is not enabled yet' "$work/vkd3d-32"; then
  ok "build-vkd3d-pe.sh refuses the unimplemented i386 milestone"
else
  bad "build-vkd3d-pe.sh refused i386 for the wrong reason"
fi
if grep -q '/Applications/CrossOver' "$ROOT/scripts/build-vkd3d-pe.sh"; then
  bad "build-vkd3d-pe.sh names an installed proprietary product"
elif grep -q 'cp -a "\$SRC" "\$WORK/src"' "$ROOT/scripts/build-vkd3d-pe.sh" &&
     grep -q 'refusing to remove unexpected path' "$ROOT/scripts/build-vkd3d-pe.sh"; then
  ok "build-vkd3d-pe.sh builds from a copy and bounds destructive cleanup"
else
  bad "build-vkd3d-pe.sh lacks its source-copy or cleanup boundary"
fi
VKD3D_PE_OUT="$ROOT/.build/renderer/vkd3d"
if [ ! -f "$VKD3D_PE_OUT/SHA256SUMS" ]; then
  skip "standalone vkd3d PE output not built — run: make build-vkd3d-pe"
else
  names=$(cd "$VKD3D_PE_OUT/x86_64-windows" && find . -maxdepth 1 -type f -name '*.dll' -print | LC_ALL=C sort | tr '\n' ' ')
  if [ "$names" = "./libvkd3d-1.dll ./libvkd3d-shader-1.dll ./libvkd3d-utils-1.dll " ] &&
     (cd "$VKD3D_PE_OUT" && shasum -a 256 -c SHA256SUMS >/dev/null) &&
     grep -q '^differs_from_wine_bundled: yes' "$VKD3D_PE_OUT/PROVENANCE.txt" &&
     grep -q '^builtin_marked: yes' "$VKD3D_PE_OUT/PROVENANCE.txt" &&
     grep -q '^sdk_scope: x86_64 only' "$VKD3D_PE_OUT/PROVENANCE.txt" &&
     [ "$(find "$VKD3D_PE_OUT/sdk/x86_64-windows/include/vkd3d" -maxdepth 1 -type f -name '*.h' | wc -l | tr -d ' ')" -eq 15 ] &&
     [ "$(find "$VKD3D_PE_OUT/sdk/x86_64-windows/lib" -maxdepth 1 -type f -name '*.dll.a' | wc -l | tr -d ' ')" -eq 3 ] &&
     [ -s "$VKD3D_PE_OUT/LICENSE" ]; then
    ok "standalone vkd3d PE output and x86_64 SDK match their provenance contract"
  else
    bad "standalone vkd3d PE output violates its provenance contract"
  fi
fi

overlay_script="$ROOT/scripts/build-vkd3d-wine-overlay.sh"
if [ -x "$overlay_script" ] &&
   "$overlay_script" --help | grep -q -- '--preflight' &&
   (cd / && NO_COLOR=1 "$overlay_script" --list >/dev/null) &&
   (cd /tmp && NO_COLOR=1 "$overlay_script" --preflight >/dev/null); then
  ok "external-vkd3d Wine overlay has cwd-independent list and preflight modes"
else
  bad "external-vkd3d Wine overlay list/preflight contract failed"
fi
if "$overlay_script" --arch 32 >/dev/null 2>&1; then
  bad "external-vkd3d Wine overlay accepted the unavailable i386 SDK"
else
  ok "external-vkd3d Wine overlay refuses i386 before compilation"
fi
if grep -q 'wine-vkd3d-overlay' "$overlay_script" &&
   grep -q 'EXPERIMENT-MANIFEST.json' "$overlay_script" &&
   grep -q 'libs/vkd3d/x86_64-windows/libvkd3d.a' "$overlay_script" &&
   ! grep -q '/Applications/CrossOver.app' "$overlay_script"; then
  ok "alternate Wine build is isolated, exact-diff recorded and bundled-vkd3d guarded"
else
  bad "alternate Wine build lacks an isolation, manifest or contamination guard"
fi
# the checked-in cross file must not carry this machine's paths
if grep -qE '/Users/|/opt/homebrew' "$ROOT/config/meson-cross-x86_64-macos.txt"; then
  bad "meson cross file contains an absolute host path — it is not portable"
else
  ok "meson cross file is path-free"
fi
if grep -q "cpu_family = 'x86_64'" "$ROOT/config/meson-cross-x86_64-macos.txt"; then
  ok "meson cross file targets x86_64"
else
  bad "meson cross file does not pin cpu_family = x86_64"
fi
if grep -q "CMAKE_OSX_ARCHITECTURES x86_64" "$ROOT/config/cmake-toolchain-x86_64-macos.cmake"; then
  ok "cmake toolchain targets x86_64"
else
  bad "cmake toolchain does not pin CMAKE_OSX_ARCHITECTURES"
fi
if python3 "$ROOT/scripts/lib/check-deps-json.py" "$ROOT/checksums/deps.json" >"$work/pins" 2>&1; then
  ok "every pinned download has an https url, a sha256 and a size"
else
  bad "checksums/deps.json: $(cat "$work/pins")"
fi

echo
echo "PE cross-compiler"
PE_BIN="$ROOT/.build/pe-bin"
if [ ! -d "$PE_BIN" ]; then
  skip "not built yet — run: make deps"
elif [ -e "$PE_BIN/clang" ]; then
  bad ".build/pe-bin exposes a plain clang; it would shadow Apple clang on PATH"
else
  ok ".build/pe-bin exposes PE drivers only"
  cat > "$work/pe.c" <<'PECODE'
#include <windows.h>
BOOL WINAPI DllMain(HINSTANCE h, DWORD r, LPVOID v) { (void)h; (void)r; (void)v; return TRUE; }
int __stdcall probe(int x) { return x + 1; }
PECODE
  # each PE target must really produce a PE image of the right machine type
  for pair in "i686-w64-mingw32-clang:80386" "x86_64-w64-mingw32-clang:x86-64"; do
    cc=${pair%%:*}; want=${pair##*:}
    if [ ! -x "$PE_BIN/$cc" ]; then
      bad "$cc missing from .build/pe-bin"
      continue
    fi
    if "$PE_BIN/$cc" -shared -o "$work/pe-$want.dll" "$work/pe.c" >"$work/pe.err" 2>&1; then
      desc=$(file -b "$work/pe-$want.dll")
      case "$desc" in
        *"$want"*) ok "$cc builds a DLL — $desc" ;;
        *) bad "$cc produced the wrong image: $desc" ;;
      esac
    else
      bad "$cc failed to build a DLL — $(tail -3 "$work/pe.err" | tr '\n' ' ')"
    fi
  done
fi

echo
echo "staged x86_64 dependencies"
STAGE="$ROOT/.build/stage"
if [ ! -d "$STAGE/lib" ]; then
  skip "not built yet — run: make deps"
else
  n=0; wrong=""
  for f in "$STAGE"/lib/*.dylib "$STAGE"/lib/*.a; do
    [ -e "$f" ] || continue
    n=$((n+1))
    a=$(lipo -archs "$f" 2>/dev/null)
    [ "$a" = "x86_64" ] || wrong="$wrong ${f#$STAGE/lib/}($a)"
  done
  if [ "$n" -eq 0 ]; then bad "no staged libraries found"
  elif [ -z "$wrong" ]; then ok "$n staged libraries, every one x86_64 and nothing else"
  else bad "not x86_64:$wrong"; fi

  leaks=""
  for f in "$STAGE"/lib/*.dylib; do
    [ -e "$f" ] || continue
    hit=$(otool -L "$f" 2>/dev/null | tail -n +2 \
          | grep -E '/opt/homebrew|/usr/local|/Applications/CrossOver' || true)
    [ -z "$hit" ] || leaks="$leaks ${f#$STAGE/lib/}"
  done
  if [ -z "$leaks" ]; then
    ok "otool -L: no /opt/homebrew, /usr/local or CrossOver path in any staged dylib"
  else
    bad "host library leaked into:$leaks"
  fi

  if find "$STAGE/lib" -name '*.dylib' -exec lipo -archs {} \; 2>/dev/null | grep -c arm64 >/dev/null; then
    bad "an arm64 slice is present in the staged prefix"
  else
    ok "no arm64 slice anywhere in the staged prefix"
  fi
fi

echo
echo "staged vulkan ICD"
ICD="$STAGE/share/vulkan/icd.d/MoltenVK_icd.json"
if [ ! -f "$STAGE/lib/libMoltenVK.dylib" ]; then
  skip "MoltenVK not staged yet — run: make deps"
else
  a=$(lipo -archs "$STAGE/lib/libMoltenVK.dylib" 2>/dev/null)
  [ "$a" = "x86_64" ] && ok "libMoltenVK.dylib is x86_64 and nothing else" \
                      || bad "libMoltenVK.dylib is '$a', expected x86_64"
  n=$(otool -D "$STAGE/lib/libMoltenVK.dylib" | tail -1)
  [ "$n" = "@rpath/libMoltenVK.dylib" ] && ok "libMoltenVK.dylib install name is $n" \
                                        || bad "libMoltenVK.dylib install name is '$n'"
  # grep -c, not grep -q: -q exits on the first match, and pipefail then
  # reports the SIGPIPEd producer's status instead of the match. With nm's
  # 2500-line output that turns a passing check into an intermittent FAIL.
  nm -gU "$STAGE/lib/libMoltenVK.dylib" 2>/dev/null | grep -c ' _vkGetInstanceProcAddr$' >/dev/null \
    && ok "libMoltenVK.dylib exports vkGetInstanceProcAddr" \
    || bad "libMoltenVK.dylib does not export vkGetInstanceProcAddr"
  [ -s "$STAGE/share/licenses/moltenvk/LICENSE" ] \
    && ok "MoltenVK licence staged alongside it" \
    || bad "MoltenVK LICENSE is missing from the staged prefix"
  # the ICD manifest has to resolve from its own directory, or the artifact
  # stops being relocatable the moment it is moved
  if [ -f "$ICD" ]; then
    lp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["ICD"]["library_path"])' "$ICD" 2>/dev/null)
    case "$lp" in
      /*) bad "ICD library_path is absolute: $lp" ;;
      "") bad "ICD manifest has no library_path" ;;
      *)  [ -f "$(dirname "$ICD")/$lp" ] \
            && ok "ICD library_path resolves from the manifest: $lp" \
            || bad "ICD library_path does not resolve: $lp" ;;
    esac
  else
    bad "$ICD missing — run: make deps"
  fi
  # the whole point of the ICD: a real device, not a loaded library
  if NO_COLOR=1 "$ROOT/scripts/vulkan-probe.sh" >"$work/vk" 2>&1; then
    ok "vulkan-probe: $(grep -m1 '^  \[0\]' "$work/vk" | sed 's/^ *//')"
  else
    bad "vulkan-probe failed:"; tail -4 "$work/vk" | sed 's/^/       /'
  fi
fi

echo
echo "build-machine paths"
# a fake checkout path as a narrow and a wide string in a Mach-O and a PE, an
# executable that must still run, and a path in code that must be refused
fake=/Users/someone/Sites/checkout
paths="$work/paths-artifact"
mkdir -p "$paths/bin"
cat > "$work/paths.c" <<'PATHSCODE'
#include <stddef.h>
__attribute__((used)) const char narrow_path[] = FAKE "/source.c";
__attribute__((used)) const wchar_t wide_path[] = LFAKE L"/share";
int main(void) { return narrow_path[0] == '/' && wide_path[0] == '/' ? 0 : 1; }
PATHSCODE
if clang -arch x86_64 -DFAKE="\"$fake\"" -DLFAKE="L\"$fake\"" -o "$paths/bin/tool" "$work/paths.c" \
     && { [ ! -x "$PE_BIN/x86_64-w64-mingw32-clang" ] ||
          "$PE_BIN/x86_64-w64-mingw32-clang" -DFAKE="\"$fake\"" -DLFAKE="L\"$fake\"" \
            -o "$paths/bin/tool.exe" "$work/paths.c"; }; then
  python3 "$ROOT/scripts/lib/build-paths.py" scan "$paths" /elsewhere/root >/dev/null \
    && bad "the scan misses another machine's /Users path" \
    || ok "the scan reports any /Users path, not only this checkout's"
  if "$ROOT/scripts/scrub-build-paths.sh" "$paths" --build-root "$fake" >"$work/scrub" 2>&1 \
     && codesign -v "$paths/bin/tool" 2>/dev/null && "$paths/bin/tool" \
     && python3 "$ROOT/scripts/lib/build-paths.py" scan "$paths" "$fake" >/dev/null; then
    ok "scrub-build-paths.sh clears narrow and wide paths; the binary is signed and runs"
  else
    bad "scrub-build-paths.sh: $(tail -2 "$work/scrub" | tr '\n' ' ')"
  fi
  mkdir "$work/paths-code"
  printf '.text\n.globl _main\n_main: ret\n.asciz "%s"\n' "$fake" > "$work/code.s"
  clang -arch x86_64 -o "$work/paths-code/tool" "$work/code.s" 2>"$work/code.err" \
    || bad "could not build the path-in-code fixture: $(head -1 "$work/code.err")"
  if "$ROOT/scripts/scrub-build-paths.sh" "$work/paths-code" --build-root "$fake" >/dev/null 2>&1; then
    bad "scrub-build-paths.sh edited a path inside an executable section"
  else
    ok "scrub-build-paths.sh refuses a path inside an executable section"
  fi
  # a universal binary is not parsed or re-signed, so it must not be edited
  mkdir "$work/paths-fat"
  if clang -arch x86_64 -arch arm64 -DFAKE="\"$fake\"" -DLFAKE="L\"$fake\"" \
       -o "$work/paths-fat/tool" "$work/paths.c" 2>/dev/null; then
    if "$ROOT/scripts/scrub-build-paths.sh" "$work/paths-fat" --build-root "$fake" >/dev/null 2>&1; then
      bad "scrub-build-paths.sh edited a universal binary it cannot re-sign"
    else
      ok "scrub-build-paths.sh refuses a path in a universal binary"
    fi
  else
    bad "could not build the universal-binary fixture"
  fi
  # unparsed or broken formats are refused by name; a scrubbed file is renamed into place
  mkdir "$work/paths-odd" "$work/paths-text"
  printf '!<arch>\n%s/object.o\n' "$fake" > "$work/paths-odd/lib.a"
  if "$ROOT/scripts/scrub-build-paths.sh" "$work/paths-odd" --build-root "$fake" >/dev/null 2>&1; then
    bad "scrub-build-paths.sh edited a static archive it does not parse"
  else
    ok "scrub-build-paths.sh refuses a path in a static archive"
  fi
  rm -f "$work/paths-odd/lib.a"
  { printf 'MZ'; head -c 58 /dev/zero; printf '\377\377\000\000%s' "$fake"; } > "$work/paths-odd/cut.dll"
  python3 "$ROOT/scripts/lib/build-paths.py" scrub "$work/paths-odd" "$fake" >/dev/null 2>"$work/paths-odd.err"
  if [ $? = 1 ] && grep -q "truncated or malformed binary .*cut.dll" "$work/paths-odd.err"; then
    ok "build-paths.py names a truncated PE instead of failing with a traceback"
  else
    bad "build-paths.py mishandled a truncated PE: $(tail -1 "$work/paths-odd.err")"
  fi
  printf 'prefix=%s/lib\n' "$fake" > "$work/paths-text/x.pc"; chmod 640 "$work/paths-text/x.pc"
  inode=$(stat -f %i "$work/paths-text/x.pc")
  if "$ROOT/scripts/scrub-build-paths.sh" "$work/paths-text" --build-root "$fake" >/dev/null 2>&1 \
     && [ "$(stat -f '%Lp' "$work/paths-text/x.pc")" = 640 ] && [ "$(stat -f %i "$work/paths-text/x.pc")" != "$inode" ] \
     && [ "$(ls -A "$work/paths-text")" = x.pc ]; then
    ok "scrub-build-paths.sh writes beside each file and renames it into place, keeping its mode"
  else
    bad "scrub-build-paths.sh did not replace the file atomically"
  fi
  path_map="$ROOT/scripts/lib/build-path-map.sh"
  if ( ROOT="/tmp/with space"; . "$path_map" ) 2>/dev/null; then
    bad "build-path-map.sh accepted a checkout path with a space"
  elif ( ROOT=/tmp/plain; . "$path_map" && [ -n "$CCC_OVERRIDE_OPTIONS" ] ); then
    ok "build-path-map.sh refuses a checkout path with a space and maps a plain one"
  else
    bad "build-path-map.sh refused a plain checkout path"
  fi
else
  bad "could not build the path fixtures"
fi

echo
echo "packaged artifact"
art="${GBE_ARTIFACT:-$ROOT/artifacts/gamebeyond-engine-$version/}"  # override to test a candidate in place
[ -d "$art" ] || art=""
if [ -z "$art" ]; then
  skip "not built yet — run: make build-wine"
elif NO_COLOR=1 "$ROOT/scripts/verify-artifact.sh" "$art" >"$work/art" 2>&1; then
  ok "verify-artifact.sh: every contract condition passes"
else
  bad "verify-artifact.sh reports a contract failure:"
  grep 'FAIL' "$work/art" | sed 's/^/       /'
fi
if [ -n "$art" ] && [ -f "$art/lib/wine/i386-windows/wineboot.exe" ] && \
   file "$art/lib/wine/i386-windows/wineboot.exe" | grep -q 'Intel 80386'; then
  ok "artifact carries the i386 wineboot needed for clean winxp32 prefixes"
elif [ -n "$art" ]; then
  bad "artifact lacks an i386 wineboot for clean winxp32 prefixes"
fi

echo
echo "smoke test (static)"
# static only: scripts/smoke-test.sh --build-only compiles the test PEs and
# checks their machine types, and deliberately creates no prefix and opens no
# window, so `make test` stays non-destructive and headless. The runtime half
# is `make smoke-test`.
for f in tests/pe/console.c tests/pe/gui.c tests/pe/largeblock.c tests/pe/inseng.c scripts/smoke-test.sh; do
  [ -f "$ROOT/$f" ] && ok "$f present" || bad "$f missing"
done
if [ ! -d "$ROOT/.build/pe-bin" ]; then
  skip "PE toolchain not built yet — run: make deps"
elif [ -z "$art" ]; then
  skip "no artifact yet — run: make build-wine"
elif NO_COLOR=1 "$ROOT/scripts/smoke-test.sh" "$art" --build-only >"$work/smoke" 2>&1; then
  ok "smoke-test.sh --build-only: test PEs build reproducibly for i386 and x86_64"
else
  bad "smoke-test.sh --build-only failed:"
  grep -E 'FAIL|failure' "$work/smoke" | sed 's/^/       /'
fi

echo
echo "graphics validation (static)"
for f in tests/pe/gfxprobe.h tests/pe/vkprobe.c tests/pe/d3d9probe.c \
         tests/pe/d3d9samplers.c scripts/d3d9-sampler-probe.sh \
         tests/pe/d3d10probe.c tests/pe/d3d11probe.c tests/pe/d3d12probe.c \
         tests/pe/gfxworkload.hlsl tests/pe/gfxshaders.h tests/pe/shadergen.c \
         scripts/gen-probe-shaders.sh scripts/lib/emit-probe-shaders.py \
         scripts/lib/check-probe-shaders.py \
         scripts/gpu-bench.sh scripts/nfsmw-gate.sh \
         scripts/lib/aggregate-bench.py scripts/lib/engine-clone.sh \
         scripts/lib/renderer-layers.sh scripts/lib/trace-census.py \
         tests/fixtures/aggregate-bench.tsv tests/fixtures/trace-census.log; do
  [ -f "$ROOT/$f" ] && ok "$f present" || bad "$f missing"
done

# Exercise clone safety against tiny synthetic trees only. This proves the
# path/marker/deny guards and cleanup without reading or copying an installed
# product during the static test suite.
. "$ROOT/scripts/lib/engine-clone.sh"
clone_runtime="$work/clone-runtime"
clone_source="$work/fake-engine"
clone_payload="$work/fake-payload"
clone_id=selftest
clone_dest=$(engine_clone_path "$clone_runtime" ref-gb dxvk "$clone_id")
mkdir -p "$clone_source/bin" "$clone_source/lib/wine/i386-windows" \
         "$clone_payload" "$clone_runtime"
printf '#!/bin/sh\n' > "$clone_source/bin/wine"
chmod +x "$clone_source/bin/wine"
printf old > "$clone_source/lib/wine/i386-windows/d3d11.dll"
printf new > "$clone_payload/d3d11.dll"
engine_clone_create "$clone_source" "$clone_dest" "$clone_runtime" "$clone_id" \
  > "$work/clone-create"
if [ ! -s "$work/clone-create" ] && [ -f "$clone_dest/$GBE_CLONE_MARKER" ] && \
   [ -n "$GBE_CLONE_METHOD" ]; then
  ok "engine-clone.sh creates only a marked run-scoped clone"
else
  bad "engine-clone.sh could not create the synthetic disposable clone"
fi
clone_reason=$(engine_clone_install_dll "$clone_dest" "$clone_payload" \
  i386-windows d3d11 "$clone_runtime" "$clone_id")
if [ -z "$clone_reason" ] && \
   [ "$(cat "$clone_dest/lib/wine/i386-windows/d3d11.dll")" = new ]; then
  ok "engine-clone.sh installs an allow-listed DLL only inside the clone"
else
  bad "engine-clone.sh synthetic payload install failed: $clone_reason"
fi
if engine_clone_install_dll "$clone_dest" "$clone_payload" i386-windows \
     d3dmetal "$clone_runtime" "$clone_id" | grep -q 'non-redistributable'; then
  ok "engine-clone.sh refuses proprietary renderer names"
else
  bad "engine-clone.sh accepted a proprietary renderer name"
fi
deny_source="$work/denied-engine"
cp -R "$clone_source" "$deny_source"
printf proprietary > "$deny_source/lib/wine/i386-windows/d3dmetal.dll"
deny_dest=$(engine_clone_path "$clone_runtime" ref-gb d9vk "$clone_id")
if engine_clone_create "$deny_source" "$deny_dest" "$clone_runtime" "$clone_id" \
     | grep -q 'non-redistributable' && [ ! -e "$deny_dest" ]; then
  ok "engine-clone.sh refuses a source carrying proprietary renderer names"
else
  bad "engine-clone.sh cloned a source carrying a proprietary renderer"
fi
outside_dest="$work/not-a-run-scoped-clone"
if engine_clone_create "$clone_source" "$outside_dest" "$clone_runtime" "$clone_id" \
     | grep -q 'not a run-scoped disposable path' && [ ! -e "$outside_dest" ]; then
  ok "engine-clone.sh refuses an out-of-scope clone destination"
else
  bad "engine-clone.sh accepted an out-of-scope clone destination"
fi
if engine_clone_remove "$work" "$clone_runtime" "$clone_id" 2>/dev/null; then
  bad "engine-clone.sh cleanup accepted a broad unmarked path"
elif engine_clone_remove "$clone_dest" "$clone_runtime" "$clone_id" && \
     [ ! -e "$clone_dest" ]; then
  ok "engine-clone.sh removes only its marked run-scoped clone"
else
  bad "engine-clone.sh refused its own marked clone"
fi
# A stale marked clone belongs to a run that is over, so --reap must accept it
# without the current run's id -- and must still refuse everything else.
stale_runtime="$work/reap-runtime"
stale_clone=$(engine_clone_path "$stale_runtime" ref-gb dxvk 19700101-000000-1)
mkdir -p "$stale_clone" "$stale_runtime/gbe-bench-engine-unmarked-look-alike"
: > "$stale_clone/$GBE_CLONE_MARKER"
if ! engine_clone_reapable "$stale_clone" "$stale_runtime"; then
  bad "engine-clone.sh will not reap a marked clone from a finished run"
elif engine_clone_reapable "$stale_runtime/gbe-bench-engine-unmarked-look-alike" \
       "$stale_runtime"; then
  bad "engine-clone.sh would reap an unmarked look-alike"
elif engine_clone_reapable "$stale_runtime" "$stale_runtime"; then
  bad "engine-clone.sh would reap the runtime directory itself"
elif engine_clone_reap "$stale_clone" "$stale_runtime" && [ ! -e "$stale_clone" ]; then
  ok "engine-clone.sh reaps only a marked stale clone, not a look-alike"
else
  bad "engine-clone.sh refused to reap its own marked stale clone"
fi

# The layer-composition rule, driven against synthetic payload directories.
# GameBeyond's DXVK ships d3d10core and d3d11 and no d3d10.dll, which makes its
# D3D10 cell a builtin front end over a foreign core -- not that layer's D3D10
# path, and so an n/a with a reason rather than a failure charged to DXVK.
. "$ROOT/scripts/lib/renderer-layers.sh"
partial_payload="$work/payload-partial"
full_payload="$work/payload-full"
dxmt_payload="$work/payload-dxmt"
mkdir -p "$partial_payload" "$full_payload" "$dxmt_payload"
for d in d3d10core d3d11; do : > "$partial_payload/$d.dll"; done
for d in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do : > "$full_payload/$d.dll"; done
for d in d3d10core d3d11 dxgi; do : > "$dxmt_payload/$d.dll"; done
entry_missing=0
for a in d3d9 d3d10 d3d11 d3d12; do
  [ -n "$(api_entry_dll "$a")" ] || entry_missing=$((entry_missing+1))
done
if [ "$entry_missing" -ne 0 ]; then
  bad "renderer-layers.sh names no entry-point DLL for $entry_missing of four APIs"
elif [ -z "$(layer_entry_reason dxvk d3d10 "$partial_payload")" ]; then
  bad "renderer-layers.sh accepts a D3D10 cell from a payload with no d3d10.dll"
elif [ -n "$(layer_entry_reason dxvk d3d11 "$partial_payload")" ]; then
  bad "renderer-layers.sh rejects a D3D11 cell the payload can actually serve"
elif [ -n "$(layer_entry_reason dxvk d3d10 "$full_payload")" ]; then
  bad "renderer-layers.sh rejects a D3D10 cell from a complete payload"
elif [ -n "$(layer_entry_reason dxmt d3d10 "$dxmt_payload")" ]; then
  bad "renderer-layers.sh rejects DXMT's supported Wine-front-end D3D10 composition"
elif [ -n "$(layer_entry_reason dxvk d3d12 "$partial_payload")" ]; then
  bad "renderer-layers.sh invents a reason for an API the payload does not cover at all"
else
  ok "renderer-layers.sh refuses a cell whose layer ships no entry-point DLL"
fi
if [ "$(dir_dlls "$partial_payload" d3d11)" = "d3d11 d3d10core" ]; then
  ok "renderer-layers.sh installs the intersection of the API and the payload"
else
  bad "renderer-layers.sh: dir_dlls does not intersect the API with the payload"
fi
if grep -q 'entry_reason=\$(layer_entry_reason' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh records a missing entry point as n/a before installing"
else
  bad "gpu-bench.sh installs a layer without checking its entry-point DLL"
fi

# A builtin-marked payload loaded from an engine clone is indistinguishable by
# name from the builtin it displaced, so the run has to ask the renderer.
if grep -q 'DXVK_LOG_LEVEL=info DXVK_LOG_PATH=none' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q "grep -m1 -oE '(DXVK|D9VK)" "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh records the renderer's own version as proof of what loaded"
else
  bad "gpu-bench.sh takes the module name as proof of which renderer ran"
fi

if grep -q 'prepare_engine "\$stack" "\$layer" > "\$prepare_file"' \
     "$ROOT/scripts/gpu-bench.sh" &&
   ! grep -q 'reason=\$(prepare_engine' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh preserves clone bookkeeping outside command substitution"
else
  bad "gpu-bench.sh loses clone bookkeeping in a command substitution"
fi
if [ ! -d "$ROOT/.build/pe-bin" ]; then
  skip "graphics probes not built — run: make deps"
elif NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" --build-only >"$work/gpu-build" 2>&1; then
  ok "gpu-bench.sh --build-only: all nine probe PEs build"
else
  bad "gpu-bench.sh --build-only failed:"
  tail -8 "$work/gpu-build" | sed 's/^/       /'
fi
# The checked-in shader bytecode has to be auditable without building Wine:
# this recomputes every digest from the header's own hex and re-hashes the HLSL.
if python3 "$ROOT/scripts/lib/check-probe-shaders.py" "$ROOT" >"$work/shaders" 2>&1; then
  sed 's/^ *ok   /  ok   /' "$work/shaders"
else
  bad "check-probe-shaders.py failed:"
  sed 's/^/       /' "$work/shaders"
fi

# the DXMT pin and the version the docs name must agree
dxmt_pin=$(python3 -c 'import json,sys
m=json.load(open(sys.argv[1]))
print(next(d["version"] for d in m["downloads"] if d["id"]=="dxmt-source"))' \
  "$ROOT/checksums/deps.json" 2>/dev/null)
if [ -n "$dxmt_pin" ] && grep -q "pins DXMT at \`$dxmt_pin\`" "$ROOT/docs/source-audit.md" \
   && grep -q "| DXMT (D3D10/11 over Metal) | $dxmt_pin |" "$ROOT/README.md"; then
  ok "DXMT pinned at $dxmt_pin, as docs/source-audit.md and README.md say"
else
  bad "DXMT pin '$dxmt_pin' does not match docs/source-audit.md or README.md"
fi
llvm_pin=$(python3 -c 'import json,sys
m=json.load(open(sys.argv[1]))
print(next(d["version"] for d in m["downloads"] if d["id"]=="llvm15-source"))' \
  "$ROOT/checksums/deps.json" 2>/dev/null)
case "$llvm_pin" in
  15.*) ok "airconv LLVM pinned at $llvm_pin — AIR is LLVM 15 bitcode" ;;
  *) bad "LLVM pin '$llvm_pin' is not a 15.x release; DXMT requires exactly major 15" ;;
esac

# The DXMT build config must be as path-free as every other tracked cross file.
for f in config/meson-cross-dxmt-win32.txt config/meson-cross-dxmt-win64.txt \
         config/meson-native-dxmt-x86_64-macos.txt; do
  if grep -qE '/Users/|/opt/homebrew' "$ROOT/$f"; then
    bad "$f contains an absolute host path — it is not portable"
  else
    ok "$f is path-free"
  fi
done

# build-dxmt.sh --preflight installs nothing and must reach the same verdict
# from any directory. On a host without the Metal shader compiler it fails, and
# saying so is the point: the M5 DXMT cells stay honestly untested.
i=0
for d in "$ROOT" /tmp /; do
  i=$((i+1))
  ( cd "$d" && NO_COLOR=1 "$ROOT/scripts/build-dxmt.sh" --preflight >"$work/dxmt.$i" 2>&1 )
  printf '%s\n' "$?" >> "$work/dxmt.rc"
done
if diff -q "$work/dxmt.1" "$work/dxmt.2" >/dev/null && diff -q "$work/dxmt.1" "$work/dxmt.3" >/dev/null; then
  ok "build-dxmt.sh --preflight is identical from /, /tmp and the repo root"
else
  bad "build-dxmt.sh --preflight differs by cwd"
fi
if [ -f "$ROOT/.build/renderer/dxmt/SHA256SUMS" ]; then
  ok "DXMT renderer payload is built"
elif grep -q 'Metal shader compiler is not installed' "$work/dxmt.1"; then
  skip "DXMT unbuilt: no Metal shader compiler on this host"
else
  skip "DXMT unbuilt: $(grep -m1 FAIL "$work/dxmt.1" | sed 's/^ *FAIL *//')"
fi

# gfxshaders.h is generated; a hand-edit there would silently change what every
# shaded cell measured, so the marker is asserted rather than trusted.
if head -1 "$ROOT/tests/pe/gfxshaders.h" | grep -q 'GENERATED FILE'; then
  ok "gfxshaders.h carries its generated-file marker"
else
  bad "gfxshaders.h lost its generated-file marker"
fi

# The probes must not reach a compiler at run time. Loading d3dcompiler or
# calling D3DCompile from a probe would put a compile inside a timed section.
# Matched on the call, not the name, so a comment saying so does not trip it.
compiler_use=$(grep -lE 'LoadLibrary[AW]?\("d3dcompiler|\bD3DCompile2?\(' \
  "$ROOT"/tests/pe/*probe.c 2>/dev/null | tr '\n' ' ')
if [ -n "$compiler_use" ]; then
  bad "a probe calls a shader compiler at run time: $compiler_use"
else
  ok "no probe compiles a shader at run time"
fi

# Every D3D probe now runs the shaded workload. One that refused --draws while
# still shipping the shaded contract would measure the clear loop under a
# shaded cell's label, so the refusal helper is asserted gone, not just unused.
clearonly=$(grep -l 'gfx_require_clear_workload' "$ROOT"/tests/pe/*probe.c \
            "$ROOT/tests/pe/gfxprobe.h" 2>/dev/null |
            xargs -r -n1 basename | tr '\n' ' ' | sed 's/ $//')
if [ -z "$clearonly" ]; then
  ok "no probe refuses the shaded workload"
else
  bad "these still refuse the shaded workload: $clearonly"
fi

# D3D10 and D3D11 must run the same SM4 blobs; a private variant table in one
# of them would make the two cells incomparable while both said "shaded".
if grep -q 'gbe_ps_pick(gbe_ps_sm4' "$ROOT/tests/pe/d3d10probe.c" &&
   grep -q 'gbe_ps_pick(gbe_ps_sm4' "$ROOT/tests/pe/d3d11probe.c" &&
   grep -q 'gbe_vs_sm4' "$ROOT/tests/pe/d3d10probe.c"; then
  ok "d3d10 and d3d11 probes share the checked-in vs_4_0/ps_4_0 bytecode"
else
  bad "d3d10 and d3d11 probes no longer share the SM4 bytecode"
fi

# D3D12 accepts nothing below shader model 5.0, so it runs the SM5 blobs built
# from the same HLSL -- not a re-targeted or separately written shader.
if grep -q 'gbe_ps_pick(gbe_ps_sm5' "$ROOT/tests/pe/d3d12probe.c" &&
   grep -q 'gbe_vs_sm5' "$ROOT/tests/pe/d3d12probe.c" &&
   grep -q 'vs_5_0' "$ROOT/tests/pe/shadergen.c" &&
   grep -q 'ps_5_0' "$ROOT/tests/pe/shadergen.c"; then
  ok "d3d12 probe runs the checked-in vs_5_0/ps_5_0 bytecode from the same HLSL"
else
  bad "d3d12 probe no longer runs the generated SM5 bytecode"
fi

# Every shaded probe must stop the clock on GPU completion, and must not accept
# anything but S_OK from the wait -- a query that errors out mid-loop would
# otherwise be reported as a fast frame.
for probe in d3d9probe.c d3d10probe.c d3d11probe.c; do
  if grep -q 'query_hr != S_OK' "$ROOT/tests/pe/$probe"; then
    ok "$probe fails the run on a non-S_OK event-query result"
  else
    bad "$probe does not require S_OK from its event query"
  fi
done

# D3D12's anchor is a fence rather than an event query, and each of its three
# steps has to fail the run: a fence that never advances would otherwise
# produce the fastest frames in the matrix.
if grep -q 'fence Signal hr=' "$ROOT/tests/pe/d3d12probe.c" &&
   grep -q 'fence SetEventOnCompletion hr=' "$ROOT/tests/pe/d3d12probe.c" &&
   grep -q 'waited != WAIT_OBJECT_0' "$ROOT/tests/pe/d3d12probe.c" &&
   grep -q 'GetCompletedValue reported device removal' "$ROOT/tests/pe/d3d12probe.c" &&
   grep -q 'fence did not reach' "$ROOT/tests/pe/d3d12probe.c"; then
  ok "d3d12probe.c fails on fence signal, wait and device-removal paths"
else
  bad "d3d12probe.c does not fail the run on every fence failure path"
fi

# --offscreen without --draws would measure an empty offscreen target.
if NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" --offscreen --build-only >"$work/gpu-off" 2>&1; then
  bad "gpu-bench.sh accepted --offscreen without --draws"
elif grep -q 'offscreen needs --draws' "$work/gpu-off"; then
  ok "gpu-bench.sh rejects --offscreen without a workload to render"
else
  bad "gpu-bench.sh --offscreen guard failed unexpectedly"
fi

# --trace: an untimed call census. Each guard
# below exists because its absence yields a plausible wrong answer rather than
# an error -- above all an unknown channel, which Wine accepts and ignores, so a
# typo would read as "the two stacks make identical calls".
trace_guard() {
  local desc=$1; shift
  local want=$1; shift
  if NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" "$@" --build-only >"$work/trace-guard" 2>&1; then
    bad "gpu-bench.sh accepted $desc"
  elif grep -q "$want" "$work/trace-guard"; then
    ok "gpu-bench.sh refuses $desc"
  else
    bad "gpu-bench.sh refused $desc for the wrong reason: $(tail -1 "$work/trace-guard")"
  fi
}
trace_guard "a --trace channel that does not exist" "unknown channel" \
  --trace nosuchchannel --offscreen --draws 16
trace_guard "--trace +relay" "not a narrow channel" \
  --trace relay --offscreen --draws 16
trace_guard "--trace without --offscreen" "requires --offscreen" \
  --trace d3d11 --draws 16
trace_guard "--trace without a workload" "offscreen needs --draws" \
  --trace d3d11 --offscreen
trace_guard "--trace with multiple repeats" "requires --repeats 1" \
  --trace d3d11 --offscreen --draws 16 --repeats 2
trace_guard "--trace-frames with HI below LO" "HI must exceed LO" \
  --trace d3d11 --offscreen --draws 16 --trace-frames 12,4
trace_guard "--trace-frames past the census cap" "unreviewable log" \
  --trace d3d11 --offscreen --draws 16 --trace-frames 4,200

# The isolated MoltenVK A/B must not accept an alternate from the repository:
# that would make it possible to stage a proprietary driver into tracked state.
if NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" --moltenvk-ab "$ROOT/README.md" \
     --build-only >"$work/mvk-ab-guard" 2>&1; then
  bad "gpu-bench.sh accepted an in-repository MoltenVK A/B input"
elif grep -q 'refuses a repository path' "$work/mvk-ab-guard"; then
  ok "gpu-bench.sh keeps the alternate MoltenVK external to the repository"
else
  bad "gpu-bench.sh MoltenVK A/B guard failed unexpectedly"
fi
ln -s "$ROOT/README.md" "$work/external-mvk-link"
if NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" --moltenvk-ab "$work/external-mvk-link" \
     --build-only >"$work/mvk-ab-symlink-guard" 2>&1; then
  bad "gpu-bench.sh accepted an external symlink into the repository"
elif grep -q 'refuses a repository path' "$work/mvk-ab-symlink-guard"; then
  ok "gpu-bench.sh resolves MoltenVK symlinks before enforcing the repository boundary"
else
  bad "gpu-bench.sh rejected the MoltenVK symlink for the wrong reason"
fi
if grep -q 'CELLS="d3d11:32:wined3d"' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'READY_DIR/\$stack\.\$MOLTENVK_AB_CELL_DOT' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh keeps the historical A/B default and follows one explicit cell"
else
  bad "gpu-bench.sh hard-codes an A/B readiness cell or lost its default"
fi
if [ -f "$STAGE/lib/libMoltenVK.dylib" ]; then
  cp -p "$STAGE/lib/libMoltenVK.dylib" "$work/external-mvk.dylib"
  if NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" --moltenvk-ab "$work/external-mvk.dylib" \
       --cells d3d11:32:wined3d,d3d12:64:vkd3d-mvk --build-only \
       >"$work/mvk-ab-multicell" 2>&1; then
    bad "gpu-bench.sh accepted multiple cells for one MoltenVK A/B"
  elif grep -q 'takes a single --cells value' "$work/mvk-ab-multicell"; then
    ok "gpu-bench.sh refuses multiple cells for one MoltenVK A/B"
  else
    bad "gpu-bench.sh refused multi-cell A/B for the wrong reason"
  fi
else
  skip "multi-cell MoltenVK A/B guard: source-built dylib is not staged"
fi

if NO_COLOR=1 "$ROOT/scripts/gpu-bench.sh" --vkd3d-ab "$work" --build-only \
     >"$work/vkd3d-ab-path" 2>&1; then
  bad "gpu-bench.sh accepted a vkd3d overlay outside .build/runtime"
elif grep -q 'canonical run-scoped path' "$work/vkd3d-ab-path"; then
  ok "gpu-bench.sh accepts only a canonical run-scoped vkd3d overlay"
else
  bad "gpu-bench.sh refused an out-of-scope vkd3d overlay for the wrong reason"
fi
if grep -q 'ours-alt-vkd3d:d3d12.*evidence_frames=2000' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'lsof did not map.*from the verified overlay' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'current tree diff escaped manifest' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh requires exact mapped modules from an unchanged vkd3d overlay"
else
  bad "gpu-bench.sh lacks positive vkd3d overlay identity or mapping evidence"
fi

# Scratch cleanup must exist before the directory is created, cover early
# exits, and be included in SIGKILL recovery. These are structural invariants;
# exercising them must not require a proprietary driver fixture.
ab_trap_line=$(grep -n '^trap cleanup_moltenvk_ab EXIT' "$ROOT/scripts/gpu-bench.sh" | head -1 | cut -d: -f1)
ab_mkdir_line=$(grep -n 'mkdir -p "\$MOLTENVK_AB_DIR"' "$ROOT/scripts/gpu-bench.sh" | head -1 | cut -d: -f1)
if [ -n "$ab_trap_line" ] && [ -n "$ab_mkdir_line" ] &&
   [ "$ab_trap_line" -lt "$ab_mkdir_line" ] &&
   grep -q 'gbe-bench-moltenvk-\*' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q '\.gbe-bench-moltenvk' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh cleans and reaps run-owned MoltenVK scratch"
else
  bad "gpu-bench.sh can leak MoltenVK A/B scratch"
fi

# The A/B report requires successful, repeat-matched arms and reports a paired
# exact randomisation p-value. Build its tiny fixture here so no driver binary
# (or output derived from one) can accidentally become a tracked fixture.
abdir="$work/moltenvk-ab"
mkdir -p "$abdir"; : > "$abdir/moltenvk-ab.provenance"
printf 'cell=d3d12:64:vkd3d-mvk\nbaseline=/tmp/ours-mvk\nalternate=/tmp/alt-mvk\n' > "$abdir/moltenvk-ab.provenance"
printf '/tmp/ours-mvk\n' > "$abdir/ours.d3d12.64.vkd3d-mvk.modules.moltenvk"
printf '/tmp/alt-mvk\n' > "$abdir/ours-alt-mvk.d3d12.64.vkd3d-mvk.modules.moltenvk"
printf 'stack\tapi\tbits\tlayer\trepeat\tstatus\tschema\tworkload\tdraws\tpixel_iters\ttarget\tgpu_anchor\tp50_ms\tp99_ms\tframes\tload_mean\tload_max\n' > "$abdir/summary.tsv"
for rep in 1 2 3; do
  printf 'ours\td3d12\t64\tvkd3d-mvk\t%s\tok\t2\tshaded\t16\t16\toffscreen\tfence\t1.000\t2.000\t3000\t2.0\t2.5\n' "$rep" >> "$abdir/summary.tsv"
  printf 'ours-alt-mvk\td3d12\t64\tvkd3d-mvk\t%s\tok\t2\tshaded\t16\t16\toffscreen\tfence\t0.900\t1.800\t3000\t2.1\t2.6\n' "$rep" >> "$abdir/summary.tsv"
done
if python3 "$ROOT/scripts/lib/compare-moltenvk-ab.py" "$abdir" > "$work/mvk-ab-report" 2>&1 &&
   grep -q 'repeats   3, matched' "$work/mvk-ab-report" &&
   grep -q 'alternate -10.00%' "$work/mvk-ab-report" &&
   grep -q 'load mean baseline median 2.00' "$work/mvk-ab-report"; then
  ok "compare-moltenvk-ab.py validates and compares repeat-matched arms"
else
  bad "compare-moltenvk-ab.py did not produce the expected paired report"
fi

# A targeted ours/CrossOver rerun needs the same paired treatment without the
# A/B-only provenance marker. Exercise settings, lead rotation, exact driver
# evidence and the exact sign-flip result on a synthetic three-pair run.
pairdir="$work/d3d12-stack-pair"
mkdir -p "$pairdir"
printf 'stack\tapi\tbits\tlayer\trepeat\tstatus\tschema\tworkload\tdraws\tpixel_iters\ttarget\tgpu_anchor\tfirst_frame_ms\tp50_ms\tp99_ms\tsubmit_mean_ms\twait_mean_ms\tload_mean\tload_max\tframes\n' > "$pairdir/summary.tsv"
for rep in 1 2 3; do
  if [ $((rep % 2)) -eq 1 ]; then order="ours ref-cx"; else order="ref-cx ours"; fi
  for arm in $order; do
    if [ "$arm" = ours ]; then values='10.0\t1.0\t2.0\t0.06\t0.90\t2.0\t2.5';
    else values='12.0\t1.1\t1.8\t0.02\t1.00\t2.1\t2.6'; fi
    printf '%s\td3d12\t64\tvkd3d-mvk\t%s\tok\t2\tshaded\t16\t16\toffscreen\tfence\t%b\t3000\n' \
      "$arm" "$rep" "$values" >> "$pairdir/summary.tsv"
  done
done
for arm in ours ref-cx; do
  mkdir -p "$pairdir/$arm-engine/bin"
  printf 'wine=%s/%s-engine/bin/%s\n' "$pairdir" "$arm" \
    "$([ "$arm" = ours ] && echo wine || echo wineloader)" \
    > "$pairdir/$arm.d3d12.64.vkd3d-mvk.1.cmd"
done
printf 'direct-moltenvk:%s/ours-engine/lib/libMoltenVK.dylib\n' "$pairdir" \
  > "$pairdir/ours.d3d12.64.vkd3d-mvk.modules.vulkan"
printf 'direct-moltenvk:lsof:%s/ref-cx-engine/lib64/libMoltenVK.dylib\n' "$pairdir" \
  > "$pairdir/ref-cx.d3d12.64.vkd3d-mvk.modules.vulkan"
if python3 "$ROOT/scripts/lib/compare-d3d12-stacks.py" "$pairdir" \
     > "$work/d3d12-stack-report" 2>&1 &&
   grep -q 'repeats   3, matched' "$work/d3d12-stack-report" &&
   grep -q 'ours -9.09%' "$work/d3d12-stack-report" &&
   grep -q 'better 3/3' "$work/d3d12-stack-report"; then
  ok "compare-d3d12-stacks.py validates a rotated paired stack run"
else
  bad "compare-d3d12-stacks.py did not produce the expected paired report"
fi

module_body=$(sed -n '/^module_evidence() {/,/^}/p' "$ROOT/scripts/gpu-bench.sh")
module_shutdown_line=$(echo "$module_body" | grep -n 'shutdown_stack.*||' | head -1 | cut -d: -f1)
module_wait_line=$(echo "$module_body" | grep -n 'wait "\$pid"' | head -1 | cut -d: -f1)
if sed -n '/^shutdown_stack() {/,/^}/p' "$ROOT/scripts/gpu-bench.sh" | grep -q '"\$server" -w' &&
   [ -n "$module_shutdown_line" ] && [ -n "$module_wait_line" ] &&
   [ "$module_shutdown_line" -lt "$module_wait_line" ] &&
   echo "$module_body" | grep -q 'kill -KILL "\$pid"'; then
  ok "gpu-bench.sh quiesces module evidence before timing"
else
  bad "gpu-bench.sh can leave module-evidence processes beside timed runs"
fi
eval "$(sed -n '/^verify_vulkan_selection() {/,/^}/p' "$ROOT/scripts/gpu-bench.sh")"
OURS_ART="$work/ours-artifact"
REF_GB_ENV="$work/gamebeyond-reference"
vulkan_log="$work/vulkan-selection"
printf '%s\n' \
  'err:vulkan:vulkan_init_once Using libMoltenVK.dylib' \
  "dyld[1]: < $OURS_ART/lib/libMoltenVK.dylib" > "$vulkan_log.log"
if verify_vulkan_selection ours vkd3d-mvk "$vulkan_log" &&
   grep -q '^direct-moltenvk:' "$vulkan_log.vulkan"; then
  ok "gpu-bench.sh accepts positive direct-MoltenVK hook and dyld evidence"
else
  bad "gpu-bench.sh rejected positive direct-MoltenVK evidence"
fi
MOLTENVK_AB="$work/external-mvk.dylib"
printf '%s\n' \
  'err:vulkan:vulkan_init_once Using libMoltenVK.dylib' \
  "dyld[1]: < $MOLTENVK_AB" > "$vulkan_log.log"
if verify_vulkan_selection ours-alt-mvk vkd3d-mvk "$vulkan_log" &&
   grep -F "direct-moltenvk:$MOLTENVK_AB" "$vulkan_log.vulkan" >/dev/null; then
  ok "gpu-bench.sh attributes the alternate D3D12 MoltenVK arm exactly"
else
  bad "gpu-bench.sh rejected alternate D3D12 MoltenVK evidence"
fi
VKD3D_AB="$work/vkd3d-overlay"
printf '%s\n' \
  'err:vulkan:vulkan_init_once Using libMoltenVK.dylib' \
  "dyld[1]: < $VKD3D_AB/lib/libMoltenVK.dylib" > "$vulkan_log.log"
if verify_vulkan_selection ours-alt-vkd3d vkd3d-mvk "$vulkan_log" &&
   grep -F "direct-moltenvk:$VKD3D_AB/lib/libMoltenVK.dylib" "$vulkan_log.vulkan" >/dev/null; then
  ok "gpu-bench.sh attributes the external-vkd3d arm's MoltenVK exactly"
else
  bad "gpu-bench.sh rejected external-vkd3d MoltenVK evidence"
fi
printf '%s\n' \
  'err:vulkan:vulkan_init_once Using libMoltenVK.dylib' \
  "dyld[1]: < $OURS_ART/lib/libMoltenVK.dylib" > "$vulkan_log.log"
if verify_vulkan_selection ours vkd3d "$vulkan_log"; then
  bad "gpu-bench.sh relabelled direct MoltenVK as the Khronos-loader route"
else
  ok "gpu-bench.sh refuses a D3D12 Vulkan route whose evidence names another backend"
fi
printf 'dyld[2]: < %s/Frameworks/moltenvkcx/libMoltenVK.dylib\n' \
  "$REF_GB_ENV" > "$vulkan_log.log"
if verify_vulkan_selection ref-gb vkd3d-mvk "$vulkan_log" &&
   ! verify_vulkan_selection ref-gb vkd3d "$vulkan_log"; then
  ok "gpu-bench.sh records the reference engine's fixed MoltenVK route only once"
else
  bad "gpu-bench.sh can duplicate the fixed reference route under two labels"
fi
printf 'n%s/lib64/libMoltenVK.dylib\n' "$ROOT/crossover-reference" > "$vulkan_log.lsof"
CX_ROOT="$ROOT/crossover-reference"
if verify_vulkan_selection ref-cx vkd3d-mvk "$vulkan_log" &&
   ! verify_vulkan_selection ref-cx vkd3d "$vulkan_log" &&
   grep -q 'ref-cx:d3d12.*evidence_frames=2000' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'evidence_sample_attempts=300' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'lsof -Fn -p "\$image_process"' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'kill "\$ACTIVE_IMAGE_PID"' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh proves CrossOver's D3D12 library despite hardened dyld tracing"
else
  bad "gpu-bench.sh lacks exact CrossOver D3D12 host-library evidence"
fi
default_cells=$(sed -n '/^DEFAULT_CELLS=/,/^\[ -n "\$CELLS"/p' "$ROOT/scripts/gpu-bench.sh")
if echo "$default_cells" | grep -q 'd3d12:64:vkd3d-mvk' &&
   ! echo "$default_cells" | grep -q 'd3d12:64:vkd3d '; then
  ok "gpu-bench.sh keeps the known-unusable Khronos-loader route diagnostic-only"
else
  bad "gpu-bench.sh default gate contains an intentionally unpassable D3D12 cell"
fi
mv "$abdir/ours-alt-mvk.d3d12.64.vkd3d-mvk.modules.moltenvk" "$work/alt-selection"
if python3 "$ROOT/scripts/lib/compare-moltenvk-ab.py" "$abdir" >/dev/null 2>&1; then
  bad "compare-moltenvk-ab.py accepted a missing driver-selection record"
else
  ok "compare-moltenvk-ab.py requires both driver-selection records"
fi
mv "$work/alt-selection" "$abdir/ours-alt-mvk.d3d12.64.vkd3d-mvk.modules.moltenvk"
tail -1 "$abdir/summary.tsv" >> "$abdir/summary.tsv"
if python3 "$ROOT/scripts/lib/compare-moltenvk-ab.py" "$abdir" >/dev/null 2>&1; then
  bad "compare-moltenvk-ab.py accepted a duplicate arm/repeat row"
else
  ok "compare-moltenvk-ab.py rejects duplicate arm/repeat rows"
fi

vab="$work/vkd3d-ab"
mkdir -p "$vab"
printf '%s\n' \
  'mode=vkd3d-ab' \
  'cell=d3d12:64:vkd3d-mvk' \
  'baseline=/tmp/ours-engine' \
  'alternate=/tmp/alt-engine' \
  'causal-limit=source snapshot, linkage topology and build flags change together' \
  > "$vab/vkd3d-ab.provenance"
printf 'direct-moltenvk:/tmp/ours-engine/lib/libMoltenVK.dylib\n' \
  > "$vab/ours.d3d12.64.vkd3d-mvk.modules.vulkan"
printf 'direct-moltenvk:/tmp/alt-engine/lib/libMoltenVK.dylib\n' \
  > "$vab/ours-alt-vkd3d.d3d12.64.vkd3d-mvk.modules.vulkan"
for dll in wined3d.dll libvkd3d-1.dll libvkd3d-shader-1.dll libvkd3d-utils-1.dll; do
  printf '/tmp/alt-engine/lib/wine/x86_64-windows/%s\n' "$dll"
done > "$vab/ours-alt-vkd3d.d3d12.64.vkd3d-mvk.modules.vkd3d"
printf 'stack\tapi\tbits\tlayer\trepeat\tstatus\tschema\tworkload\tdraws\tpixel_iters\ttarget\tgpu_anchor\tfirst_frame_ms\tframes\tmean_ms\tp50_ms\tp99_ms\tworst1_ms\tsubmit_mean_ms\twait_mean_ms\tcpu_s\tpeak_rss_mb\tgpu_util_max\tgpu_util_mean\tload_max\tload_mean\n' > "$vab/summary.tsv"
for rep in 1 2 3; do
  printf 'ours\td3d12\t64\tvkd3d-mvk\t%s\tok\t2\tshaded\t16\t16\toffscreen\tfence\t20.0\t3000\t1.1\t1.0\t2.0\t2.2\t0.2\t0.8\t1\t50\t40\t20\t2.5\t2.0\n' "$rep" >> "$vab/summary.tsv"
  printf 'ours-alt-vkd3d\td3d12\t64\tvkd3d-mvk\t%s\tok\t2\tshaded\t16\t16\toffscreen\tfence\t18.0\t3000\t1.0\t0.9\t1.8\t2.0\t0.1\t0.9\t1\t50\t40\t20\t2.6\t2.1\n' "$rep" >> "$vab/summary.tsv"
done
if python3 "$ROOT/scripts/lib/compare-vkd3d-ab.py" "$vab" > "$work/vkd3d-ab-report" 2>&1 &&
   grep -q 'repeats   3, matched' "$work/vkd3d-ab-report" &&
   grep -q 'source snapshot, linkage topology' "$work/vkd3d-ab-report" &&
   grep -q 'p50_ms.*alternate -10.00%' "$work/vkd3d-ab-report"; then
  ok "compare-vkd3d-ab.py validates identity and repeat-matched metrics"
else
  bad "compare-vkd3d-ab.py did not produce the expected paired report"
fi
mv "$vab/ours-alt-vkd3d.d3d12.64.vkd3d-mvk.modules.vkd3d" "$work/vkd3d-mapping"
if python3 "$ROOT/scripts/lib/compare-vkd3d-ab.py" "$vab" >/dev/null 2>&1; then
  bad "compare-vkd3d-ab.py accepted a missing alternate mapping record"
else
  ok "compare-vkd3d-ab.py requires the four mapped overlay DLLs"
fi
mv "$work/vkd3d-mapping" "$vab/ours-alt-vkd3d.d3d12.64.vkd3d-mvk.modules.vkd3d"

# trace-census.py, run against the fixture. Normalization makes raw logs useful
# for manual inspection; the census itself intentionally groups by call identity
# and ignores arguments.
tc="$ROOT/scripts/lib/trace-census.py"
if python3 "$tc" normalize "$ROOT/tests/fixtures/trace-census.log" >"$work/tc.norm" 2>&1; then
  distinct=$(grep -c 'd3d11_device_context_Draw' "$work/tc.norm")
  collapsed=$(grep 'd3d11_device_context_Draw' "$work/tc.norm" | sort -u | wc -l | tr -d ' ')
  if [ "$distinct" = 3 ] && [ "$collapsed" = 1 ]; then
    ok "trace-census.py normalizes three pointer-differing calls to one line"
  else
    bad "trace-census.py left nondeterministic fields in place ($distinct lines, $collapsed distinct)"
  fi
  if grep -q 'no wine debug prefix' "$work/tc.norm"; then
    bad "trace-census.py treated a non-trace line as a call"
  else
    ok "trace-census.py ignores output that is not a debug-channel line"
  fi
else
  bad "trace-census.py normalize failed: $(cat "$work/tc.norm")"
fi
# The per-frame rate is a difference of two censuses, which is the only way to
# get a per-frame number out of a log with no frame marker in it.
python3 "$tc" census "$ROOT/tests/fixtures/trace-census.log" > "$work/tc.lo"
awk 'BEGIN{FS=OFS="\t"} NR==1{print;next} $3=="d3d11_device_context_Draw"{$4=19} {print}' \
  "$work/tc.lo" > "$work/tc.hi"
python3 "$tc" perframe "$work/tc.lo" "$work/tc.hi" 4 12 > "$work/tc.pf" 2>"$work/tc.pf.err"
rate=$(awk -F'\t' '$3=="d3d11_device_context_Draw"{print $6}' "$work/tc.pf")
if [ "$rate" = "2.0000" ]; then
  ok "trace-census.py differences two censuses into calls per frame"
else
  bad "trace-census.py per-frame rate is $rate, expected 2.0000 ((19-3)/(12-4))"
fi
if python3 "$tc" perframe "$work/tc.lo" "$work/tc.hi" 12 4 >/dev/null 2>&1; then
  bad "trace-census.py accepted a frame span that is zero or negative"
else
  ok "trace-census.py refuses a non-positive frame span"
fi
python3 "$tc" compare "$work/tc.pf" "$work/tc.pf" --labels a,b >"$work/tc.cmp" 2>"$work/tc.cmp.err"
if grep -q '^compare: 0 of' "$work/tc.cmp.err"; then
  ok "trace-census.py reports no differing call site when comparing a run to itself"
else
  bad "trace-census.py found differences between a census and itself"
fi

# The allowlist must name channels that are real in the audited source, or the
# guard above protects a typo it cannot detect. wined3d's channel is `d3d`.
wine_src="$ROOT/sources/crossover-26.3.0/wine"
if [ ! -d "$wine_src/dlls" ]; then
  skip "--trace channel allowlist not checked — no extracted Wine source"
else
  allowed=$(sed -n '/^TRACE_CHANNELS_ALLOWED="/,/"$/p' "$ROOT/scripts/gpu-bench.sh" \
              | sed 's/TRACE_CHANNELS_ALLOWED="//; s/"$//')
  real=$(grep -rhoE 'WINE_(DEFAULT|DECLARE)_DEBUG_CHANNEL\([a-z0-9_]+\)' "$wine_src/dlls" \
           2>/dev/null | sed -E 's/.*\((.*)\)/\1/' | sort -u)
  unreal=""
  for ch in $allowed; do
    echo "$real" | grep -qx "$ch" || unreal="$unreal $ch"
  done
  if [ -n "$allowed" ] && [ -z "$unreal" ]; then
    ok "--trace allowlist names only debug channels the Wine source declares"
  else
    bad "--trace allowlist names channels that trace nothing:$unreal"
  fi
  if echo "$allowed" | grep -qw wined3d; then
    bad "--trace allowlist offers 'wined3d', which is not a channel (it is 'd3d')"
  else
    ok "--trace allowlist does not offer the non-existent 'wined3d' channel"
  fi
fi

# A traced run is untimed by construction: no /usr/bin/time, no summary row.
trace_body=$(sed -n '/^trace_once() {/,/^summarize_run() {/p' "$ROOT/scripts/gpu-bench.sh" | sed '$d')
if grep -q 'trace_once "\$stack"' "$ROOT/scripts/gpu-bench.sh" &&
   ! echo "$trace_body" | grep -q 'exec /usr/bin/time' &&
   ! echo "$trace_body" | grep -q 'summarize_run\|SUMMARY'; then
  ok "gpu-bench.sh --trace runs are untimed and write no summary row"
else
  bad "gpu-bench.sh --trace can produce a timing row measured under WINEDEBUG"
fi
# The census differences two runs, so fixed work should be stable in both. The
# first run in a cold prefix is not, hence the discarded and validated warm-up.
if echo "$trace_body" | grep -q 'base.warmup.stdout' &&
   echo "$trace_body" | grep -q '\[ "\$rc" -ne 0 \].*probe: done'; then
  ok "gpu-bench.sh --trace validates and discards a warm-up before differencing"
else
  bad "gpu-bench.sh --trace does not validate a discarded warm-up before differencing"
fi
if echo "$trace_body" | grep -q 'waited.*-ge 360' &&
   echo "$trace_body" | grep -q 'kill -TERM.*trace_pid'; then
  ok "gpu-bench.sh --trace has an external Wine-startup watchdog"
else
  bad "gpu-bench.sh --trace can hang before the probe's internal watchdog starts"
fi
if echo "$trace_body" | grep -q 'selected channels emitted no calls' &&
   echo "$trace_body" | grep -q 'no positive per-frame call sites'; then
  ok "gpu-bench.sh --trace refuses empty and non-actionable censuses"
else
  bad "gpu-bench.sh --trace can report equality from an inactive channel"
fi

# Every summary row must be as wide as the header, n/a rows included.
if grep -q 'NA_COLUMNS=' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh pads n/a rows to the summary header width"
else
  bad "gpu-bench.sh n/a rows are not tied to the summary header width"
fi

# Tail telemetry. A p99 verdict that cannot be traced back to individual slow
# frames is unreviewable, so the frame row must carry an absolute completion
# stamp and the summary must name the outliers. Asserted on the emitting code
# in gfxprobe.h, which every probe shares.
if grep -q 'printf("frame,%d,%\.4f,%\.4f,%\.4f,%\.4f\\n"' "$ROOT/tests/pe/gfxprobe.h" &&
   grep -q 'gfx_stamp\[i\]);' "$ROOT/tests/pe/gfxprobe.h" &&
   grep -q 'QueryPerformanceCounter' "$ROOT/tests/pe/gfxprobe.h"; then
  ok "gfxprobe.h stamps every frame row with its absolute QPC completion time"
else
  bad "gfxprobe.h frame rows lost the absolute QPC completion stamp"
fi
if grep -q 'hitch_threshold = sorted\[n / 2\] \* 5\.0;' "$ROOT/tests/pe/gfxprobe.h" &&
   grep -q 'probe: hitch5x frame=' "$ROOT/tests/pe/gfxprobe.h" &&
   grep -q 'probe: hitch5x-count=%d threshold-ms=' "$ROOT/tests/pe/gfxprobe.h"; then
  ok "gfxprobe.h reports 5x-p50 hitches individually and as a count"
else
  bad "gfxprobe.h hitch telemetry is missing or no longer relative to the run"
fi
# A hitch scan that started at frame 0 would report the warm-up ramp as tail
# hitches, and one that used a fixed millisecond threshold would mean something
# different on every cell. Both are asserted, not assumed.
if grep -q 'for (i = warmup; i < count; i++) {' "$ROOT/tests/pe/gfxprobe.h"; then
  ok "gfxprobe.h scans for hitches only after the warm-up frames"
else
  bad "gfxprobe.h hitch scan includes warm-up frames"
fi
# p50 and p99 do not share one index formula; the emitted line has to say so
# or a reader will check the p99 rule against the p50 number and find it wrong.
if grep -q 'convention=p50:floor(n/2),p99:floor((n-1)\*0\.99),no-interpolation' \
     "$ROOT/tests/pe/gfxprobe.h"; then
  ok "gfxprobe.h states the percentile index rule for p50 and p99 separately"
else
  bad "gfxprobe.h percentile convention line does not describe both percentiles"
fi

# Timing order. Running every ref-cx repeat, then every ref-gb, then every ours
# would confound a stack with elapsed wall time and thermal state, so the drive
# loop must rotate which stack goes first on each repeat and must still visit
# all three.
# Counting the arms is not enough: three arms that all start with the same
# stack would satisfy a count and still measure ours last every time. The first
# stack of each arm therefore has to be a different one.
# The rotation is also checked by running it, for every stack subset a caller
# can ask for: a rotation hard-coded to three names is balanced only when all
# three are selected, and a two-stack run -- the shape a targeted re-measurement
# of one disputed cell takes -- would silently give one stack two leads in
# three.
rot_bad=""
# The real function, lifted out of the script and run here -- not a
# re-implementation of it, which would pass while the script stayed broken.
eval "$(sed -n '/^rotate_stacks() {/,/^}/p' "$ROOT/scripts/gpu-bench.sh")"
for sel in "ours,ref-cx,ref-gb" "ours,ref-cx" "ref-cx,ours" "ours"; do
  SELECTED_STACKS=$(echo "$sel" | tr ',' ' ')
  STACK_COUNT=$(echo $SELECTED_STACKS | wc -w | tr -d ' ')
  leads=""; members_ok=1; rep=1
  while [ "$rep" -le $((STACK_COUNT * 4)) ]; do
    order=$(rotate_stacks "$rep")
    leads="$leads$(echo $order | awk '{print $1}')\n"
    [ "$(echo $order | tr ' ' '\n' | sort | tr '\n' ' ')" = \
      "$(echo $SELECTED_STACKS | tr ' ' '\n' | sort | tr '\n' ' ')" ] || members_ok=0
    rep=$((rep + 1))
  done
  counts=$(printf "$leads" | grep -c . >/dev/null; printf "$leads" | sort | uniq -c |
           awk '{print $1}' | sort -u | wc -l | tr -d ' ')
  distinct=$(printf "$leads" | sort -u | grep -c .)
  # every selected stack leads, and all of them lead the same number of times
  [ "$counts" -eq 1 ] && [ "$distinct" -eq "$STACK_COUNT" ] && [ "$members_ok" -eq 1 ] ||
    rot_bad="$rot_bad $sel"
done
unset SELECTED_STACKS STACK_COUNT
if grep -q 'shift_by=$(((rep - 1) % STACK_COUNT))' "$ROOT/scripts/gpu-bench.sh" &&
   ! grep -q 'case $(((rep - 1) % 3)) in' "$ROOT/scripts/gpu-bench.sh" &&
   [ -z "$rot_bad" ]; then
  ok "gpu-bench.sh rotates over the selected stacks, each leading equally often"
else
  bad "gpu-bench.sh stack rotation is not balanced over the selected stacks:$rot_bad"
fi
# Host CPU demand is recorded per run. Without it an upper-tail difference
# cannot be separated from a background burst on the measuring machine.
if grep -q 'sysctl -n vm.loadavg' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'load_max\\tload_mean' "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh records host load alongside each timed run"
else
  bad "gpu-bench.sh times runs without recording what else the host was doing"
fi
if grep -q 'D3DMetal is Apple-proprietary; no in-place selection method has produced module evidence' \
     "$ROOT/scripts/gpu-bench.sh" &&
   ! grep -q 'CX_APPLEGPTK_LIBD3DSHARED_PATH=' "$ROOT/scripts/gpu-bench.sh" &&
   grep -A2 '^gpu-bench:' "$ROOT/Makefile" | grep -q -- '--draws 16.*--offscreen'; then
  ok "gpu-bench.sh refuses unproven D3DMetal attribution and make gpu-bench is gate-quality"
else
  bad "D3DMetal can be misattributed or the gate-quality make target is not wired"
fi
# Every cell is prepared before any cell is timed; a per-stack setup pass
# interleaved with timing would put prefix creation inside the measurement.
if grep -q 'READY_DIR=' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q '\[ -f "\$READY_DIR/\$stack\.\$api\.\$bits\.\$layer" \] || continue' \
     "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh times only cells prepared in the earlier setup pass"
else
  bad "gpu-bench.sh timing loop is not gated on the setup pass"
fi

# SIP strips DYLD_* through /usr/bin/time, so both variables must be restored
# after it and immediately before Wine. Forwarding one unconditionally would
# hand every other stack an *empty* dyld search list, which is not the same as
# an absent one -- hence the emptiness guard is asserted too.
timed_exec=$(grep -n 'exec /usr/bin/time -l env' "$ROOT/scripts/gpu-bench.sh")
if [ -n "$timed_exec" ] &&
   grep -q 'dyld_env\[\${#dyld_env\[@\]}\]="DYLD_LIBRARY_PATH=' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'dyld_env\[\${#dyld_env\[@\]}\]="DYLD_FALLBACK_LIBRARY_PATH=' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'exec /usr/bin/time -l env \${dyld_env\[@\]+"\${dyld_env\[@\]}"}' \
     "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh restores both DYLD paths after /usr/bin/time"
else
  bad "gpu-bench.sh does not re-inject the DYLD environment past SIP"
fi
if grep -qE 'env .*DYLD_[A-Z_]*="\$\{DYLD_[A-Z_]*:-\}"' "$ROOT/scripts/gpu-bench.sh"; then
  bad "gpu-bench.sh forwards an empty DYLD path, blanking dyld's defaults"
else
  ok "gpu-bench.sh forwards a DYLD path only when the stack actually set one"
fi
if grep -q 'GetProcessTimes(GetCurrentProcess()' "$ROOT/tests/pe/gfxprobe.h" &&
   grep -q 'GetProcessMemoryInfo(GetCurrentProcess()' "$ROOT/tests/pe/gfxprobe.h" &&
   grep -q -- '-lpsapi' "$ROOT/scripts/lib/build-probes.sh" &&
   grep -q 'while ! grep.*probe:.*done.*FAIL' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q '"\$server" -f --persistent' "$ROOT/scripts/gpu-bench.sh" &&
   grep -q 'resource-accounting=probe-win32+wineserver-time-fg-v1' \
     "$ROOT/scripts/gpu-bench.sh"; then
  ok "gpu-bench.sh accounts the tagged PE and exact-prefix foreground wineserver"
else
  bad "gpu-bench.sh resource accounting can fall back to a launcher or unrelated server"
fi

# The aggregator turns a run into the M5 gate verdict, so its arithmetic is
# asserted against a fixture whose right answers are known by construction:
# three repeats whose p50 mean (1.8333) is deliberately not any measured value,
# a reference that failed, a reference on another API, and an n/a cell.
agg="$ROOT/scripts/lib/aggregate-bench.py"
fixture="$work/agg-run"
mkdir -p "$fixture"
cp "$ROOT/tests/fixtures/aggregate-bench.tsv" "$fixture/summary.tsv" 2>/dev/null
if [ ! -f "$fixture/summary.tsv" ]; then
  bad "tests/fixtures/aggregate-bench.tsv missing"
else
  awk 'BEGIN {FS=OFS="\t"}
       NR==1 {print $0,"wineserver_cpu_s","wineserver_peak_rss_mb","resource_accounting"; next}
       $6=="ok" {print $0,"0.25","18.5","probe-win32+wineserver-time-fg-v1"; next}
       {print $0,"-","-","-"}' "$fixture/summary.tsv" > "$work/fixture-resources.tsv"
  mv "$work/fixture-resources.tsv" "$fixture/summary.tsv"
  # cwd independence: the same verdict from / as from the repository root
  ( cd / && python3 "$agg" "$fixture" >"$work/agg-root" 2>&1 ); echo "exit=$?" >>"$work/agg-root"
  ( cd "$ROOT" && python3 "$agg" "$fixture" >"$work/agg-repo" 2>&1 ); echo "exit=$?" >>"$work/agg-repo"
  if diff -q "$work/agg-root" "$work/agg-repo" >/dev/null; then
    ok "aggregate-bench.py is cwd independent"
  else
    bad "aggregate-bench.py output depends on the working directory"
  fi
  # median of 1.0 / 3.0 / 1.5 is the measured 1.5, never the 1.8333 mean
  if grep -qE '^  ours *d3d9/64/wined3d *3 *1\.5000' "$work/agg-root"; then
    ok "aggregate-bench.py reports metric medians, not means of runs"
  else
    bad "aggregate-bench.py did not calculate the median p50:"
    grep 'd3d9/64' "$work/agg-root" | sed 's/^/       /'
  fi
  # The p50-median repeat has p99=10, while the three p99 values have median 4.
  # The report must aggregate p99 itself instead of inheriting the p50 run.
  if grep -qE '^  ours *d3d9/64/wined3d *3 *1\.5000 *4\.0000' "$work/agg-root"; then
    ok "aggregate-bench.py calculates p99 independently from p50"
  else
    bad "aggregate-bench.py let the p50-selected run decide p99"
  fi
  if grep -qE '^  ours *d3d9/64/wined3d *3 *50\.0000 +50\.0000-50\.0000' \
       "$work/agg-root"; then
    ok "aggregate-bench.py surfaces first-frame latency and spread"
  else
    bad "aggregate-bench.py collected but did not report first-frame latency"
  fi
  cp "$fixture/summary.tsv" "$work/resources.tsv"
  python3 "$agg" "$work/resources.tsv" >"$work/agg-resources" 2>&1
  resources_rc=$?
  if [ "$resources_rc" -le 1 ] &&
     grep -q '^resources — exact tagged PE and exact-prefix foreground wineserver' \
       "$work/agg-resources"; then
    ok "aggregate-bench.py validates and reports exact-process resource accounting"
  else
    bad "aggregate-bench.py did not report the complete resource schema"
  fi
  cp "$ROOT/tests/fixtures/aggregate-bench.tsv" "$work/resources-partial.tsv"
  if python3 "$agg" "$work/resources-partial.tsv" >"$work/agg-resources-partial" 2>&1; then
    bad "aggregate-bench.py accepted a legacy summary without exact resources"
  elif grep -q 'lacks column(s):.*wineserver_cpu_s' "$work/agg-resources-partial"; then
    ok "aggregate-bench.py refuses the legacy launcher-accounted schema"
  else
    bad "aggregate-bench.py rejected the legacy schema for the wrong reason"
  fi
  awk 'BEGIN {FS=OFS="\t"} NR==2 {$NF="launcher-time"} {print}' \
    "$work/resources.tsv" > "$work/resources-wrong-method.tsv"
  if python3 "$agg" "$work/resources-wrong-method.tsv" >"$work/agg-resources-method" 2>&1; then
    bad "aggregate-bench.py accepted launcher-only resource accounting"
  elif grep -q 'unknown resource accounting' "$work/agg-resources-method"; then
    ok "aggregate-bench.py refuses a misleading resource-accounting method"
  else
    bad "aggregate-bench.py rejected the resource method for the wrong reason"
  fi
  # a failed or n/a cell keeps its status and acquires no number
  if grep -q 'fail:D3D10CreateDeviceAndSwapChain_hr=0x80004005' "$work/agg-root" \
     && ! grep -E '^  ref-gb *d3d10/64/wined3d' "$work/agg-root" | grep -qE '[0-9]\.[0-9]'; then
    ok "aggregate-bench.py keeps failed cells failed"
  else
    bad "aggregate-bench.py turned a failed cell into a result"
  fi
  if grep -q 'n/a:dxmt_needs_apples_metal_shader_compiler' "$work/agg-root"; then
    ok "aggregate-bench.py carries n/a cells through with their reason"
  else
    bad "aggregate-bench.py dropped or numbered an n/a cell"
  fi
  # the only reference that rendered d3d10/64 is on another API in the fixture,
  # so that cell must be uncompared rather than compared across APIs
  if grep -q 'd3d10/64/wined3d *no reference rendered this cell' "$work/agg-root"; then
    ok "aggregate-bench.py refuses to compare across APIs or against a failure"
  else
    bad "aggregate-bench.py compared a cell with no eligible reference"
  fi
  awk -F'\t' 'NR==1 || ($2=="d3d10" && $4!="dxmt")' \
    "$fixture/summary.tsv" > "$work/uncompared.tsv"
  if python3 "$agg" "$work/uncompared.tsv" >"$work/agg-uncompared" 2>&1 &&
     grep -q 'no reference rendered this cell' "$work/agg-uncompared"; then
    ok "aggregate-bench.py treats a successful cell without a legal comparand as informational"
  else
    bad "aggregate-bench.py makes the gate unreachable for a permanently uncompared cell"
  fi
  awk -F'\t' 'NR==1 || ($1=="ours" && $4=="dxmt")' \
    "$fixture/summary.tsv" > "$work/blocked-layer.tsv"
  if python3 "$agg" "$work/blocked-layer.tsv" >"$work/agg-blocked-layer" 2>&1; then
    bad "aggregate-bench.py passed an applicable ours layer that was blocked"
  elif grep -q 'n/a:dxmt_needs_apples_metal_shader_compiler' \
       "$work/agg-blocked-layer"; then
    ok "aggregate-bench.py keeps a blocked shippable ours layer non-passing"
  else
    bad "aggregate-bench.py lost the blocked shippable layer reason"
  fi
  awk 'BEGIN {FS=OFS="\t"}
       NR==1 {print; next}
       $1=="ours" && $4=="dxmt" {$2="d3d11"; $3="64"; $4="d3dmetal";
         $6="n/a:d3dmetal_is_proprietary"; print}' \
    "$fixture/summary.tsv" > "$work/non-applicable.tsv"
  if python3 "$agg" "$work/non-applicable.tsv" >"$work/agg-non-applicable" 2>&1 &&
     grep -q 'n/a:d3dmetal_is_proprietary' \
       "$work/agg-non-applicable"; then
    ok "aggregate-bench.py treats only the proprietary ours cell as non-applicable"
  else
    bad "aggregate-bench.py made the explicitly non-applicable D3DMetal cell fail"
  fi
  # §5.6 is a conjunction: 5% slower passes the median clause, a worse p99 does
  # not pass the p99 clause, and the cell as a whole must fail
  if grep -qE '^  FAIL d3d11/64/wined3d .*\[fails: p99\]' "$work/agg-root"; then
    ok "aggregate-bench.py fails a cell that is inside 10% but worse on p99"
  else
    bad "aggregate-bench.py did not apply the p99 half of the comparison policy"
  fi
  if grep -qE '^  FAIL d3d11/32/wined3d .*\[fails: median, p99\]' "$work/agg-root"; then
    ok "aggregate-bench.py fails a cell past the 10% median policy"
  else
    bad "aggregate-bench.py did not apply the 10% half of the comparison policy"
  fi
  # Five repeats, deliberately shuffled: p50s 1/5/2/4/3 have median 3.0 and
  # p99s 9/1/7/3/20 have median 7.0, and the run holding the median p50 is the
  # one holding the *worst* p99 (20.0). Both numbers therefore prove the
  # aggregation is per metric and survives a repeat count above three.
  if grep -qE '^  ours *d3d9/32/wined3d *5 *3\.0000 *7\.0000' "$work/agg-root"; then
    ok "aggregate-bench.py medians five repeats per metric, not by run"
  else
    bad "aggregate-bench.py mis-aggregated a five-repeat cell:"
    grep 'd3d9/32' "$work/agg-root" | sed 's/^/       /'
  fi
  # The conjunction has to be able to pass, or "fail" would carry no
  # information: equal median and a better p99 is a pass on both clauses.
  if grep -qE '^  ok +d3d9/32/wined3d .*no worse' "$work/agg-root"; then
    ok "aggregate-bench.py passes a cell that meets both clauses"
  else
    bad "aggregate-bench.py failed a cell that meets both clauses"
  fi
  if grep -q 'exit=1' "$work/agg-root"; then
    ok "aggregate-bench.py exits non-zero when a cell fails the gate"
  else
    bad "aggregate-bench.py exited 0 with a failing cell"
  fi
  awk 'BEGIN {FS=OFS="\t"} $6=="ok" {$8="clear"; $9=0} {print}' \
    "$fixture/summary.tsv" > "$work/clear-workload.tsv"
  if python3 "$agg" "$work/clear-workload.tsv" >"$work/agg-clear" 2>&1; then
    bad "aggregate-bench.py accepted a clear-only compatibility loop as gate evidence"
  elif grep -q 'compatibility workload, not gate evidence' "$work/agg-clear"; then
    ok "aggregate-bench.py refuses a clear-only workload at the gate"
  else
    bad "aggregate-bench.py rejected the clear-only workload for the wrong reason"
  fi
  # GPU completion is part of the workload identity. A submit-only reference
  # must never be accepted as the comparand for an event-query measurement.
  awk 'BEGIN { FS=OFS="\t" }
       $1=="ref-cx" && $2=="d3d9" && $3=="64" && $4=="wined3d" {$12="submit-only"}
       { print }' "$fixture/summary.tsv" > "$work/anchor-mismatch.tsv"
  if python3 "$agg" "$work/anchor-mismatch.tsv" >"$work/agg-anchor" 2>&1; then
    bad "aggregate-bench.py accepted a submit-only row as gate evidence"
  elif grep -q 'has no GPU-completion anchor' "$work/agg-anchor"; then
    ok "aggregate-bench.py refuses a submit-only timing row at the gate"
  else
    bad "aggregate-bench.py rejected submit-only timing for the wrong reason"
  fi
  # A failed repeat cannot be discarded while successful siblings are used to
  # manufacture a passing cell. Mixed outcomes make the gate incomplete.
  awk 'BEGIN { FS=OFS="\t" }
       $1=="ours" && $2=="d3d9" && $3=="64" && $5=="2" {$6="fail:device_lost"}
       { print }' "$fixture/summary.tsv" > "$work/partial.tsv"
  if python3 "$agg" "$work/partial.tsv" >"$work/agg-partial" 2>&1; then
    bad "aggregate-bench.py passed a cell with a failed repeat"
  elif grep -q 'partial:' "$work/agg-partial"; then
    ok "aggregate-bench.py keeps mixed success/failure cells non-passing"
  else
    bad "aggregate-bench.py did not explain a partial cell"
  fi
  # A --trace run is untimed and runs under WINEDEBUG. Aggregating it would
  # turn the cost of tracing into a gate table.
  mkdir -p "$work/tracerun"
  cp "$fixture/summary.tsv" "$work/tracerun/summary.tsv"
  echo "trace" > "$work/tracerun/TRACE-ONLY"
  if python3 "$agg" "$work/tracerun" >"$work/agg-trace" 2>&1; then
    bad "aggregate-bench.py aggregated a --trace run into a gate table"
  elif grep -q 'not timing evidence' "$work/agg-trace"; then
    ok "aggregate-bench.py refuses a --trace run directory"
  else
    bad "aggregate-bench.py refused the trace run for the wrong reason"
  fi

  # a summary that is not one must be refused, not partially parsed
  printf 'not\ta\tsummary\n' > "$work/bogus.tsv"
  if python3 "$agg" "$work/bogus.tsv" >"$work/agg-bogus" 2>&1; then
    bad "aggregate-bench.py accepted a file that is not a summary.tsv"
  else
    ok "aggregate-bench.py refuses a file that is not a gpu-bench summary"
  fi
fi

if NO_COLOR=1 "$ROOT/scripts/nfsmw-gate.sh" --seconds 1 >"$work/nfsmw-guard" 2>&1; then
  bad "nfsmw-gate.sh opened without --launch-visible-game acknowledgement"
elif grep -q 'refusing to open a fullscreen game' "$work/nfsmw-guard"; then
  ok "nfsmw-gate.sh refuses accidental visible launch"
else
  bad "nfsmw-gate.sh launch guard failed unexpectedly"
fi
if grep -q 'gbe-smoke' "$work/smoke" 2>/dev/null; then
  bad "smoke-test.sh --build-only touched a scratch prefix"
else
  ok "smoke-test.sh --build-only created no prefix and opened no window"
fi

echo
echo "renderer selection contract (static)"
#
# The descriptor, the shipped selector and the gate are what GameBeyond builds
# its renderer UI on, so all three are driven here against synthetic trees:
# no prefix is booted, no window is opened and no artifact is required.
for f in scripts/lib/renderer-descriptor.py scripts/artifact/engine-renderer.sh \
         scripts/renderer-gate.sh scripts/lib/build-probes.sh; do
  [ -f "$ROOT/$f" ] && ok "$f present" || bad "$f missing"
done

( . "$ROOT/scripts/lib/renderer-layers.sh"

  [ "$(layer_kind wined3d)" = builtin ] && [ "$(layer_kind vkd3d)" = builtin ] && \
  [ "$(layer_kind dxvk)" = payload ] && [ "$(layer_kind dxmt)" = payload ] \
    && ok "renderer-layers.sh classifies builtin and payload layers" \
    || bad "renderer-layers.sh misclassified a layer kind"

  [ "$(layer_apis vkd3d)" = d3d12 ] && [ "$(layer_apis dxvk)" = "d3d9 d3d10 d3d11" ] \
    && ok "renderer-layers.sh names each layer's APIs" \
    || bad "renderer-layers.sh named the wrong APIs for a layer"

  # A builtin layer overrides nothing: asking Wine for a native d3d12 it does
  # not ship would fail the load rather than fall back.
  [ -z "$(layer_overrides vkd3d d3d12 "$work/nonexistent")" ] \
    && ok "renderer-layers.sh emits no override for a builtin layer" \
    || bad "renderer-layers.sh emitted an override for a builtin layer"

  # The override string must be driven by what the payload actually ships.
  pay="$work/fake-dxvk"
  mkdir -p "$pay"
  for d in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do printf x > "$pay/$d.dll"; done
  [ "$(layer_overrides dxvk d3d11 "$pay")" = "d3d11,d3d10core,dxgi=n" ] \
    && ok "renderer-layers.sh builds the d3d11 override from the payload" \
    || bad "renderer-layers.sh built the wrong d3d11 override: $(layer_overrides dxvk d3d11 "$pay")"

  rm -f "$pay/dxgi.dll"
  case "$(layer_overrides dxvk d3d11 "$pay")" in
    *dxgi*) bad "renderer-layers.sh named a DLL the payload does not ship" ;;
    *)      ok "renderer-layers.sh never names a DLL the payload lacks" ;;
  esac

  # Under new-WoW64 a win64 prefix keeps 32-bit modules in syswow64. Getting
  # this backwards installs a renderer where nothing will ever load it.
  pfx="$work/fake-prefix"
  mkdir -p "$pfx/drive_c/windows/system32" "$pfx/drive_c/windows/syswow64"
  [ "$(prefix_system_dir "$pfx" 32)" = "$pfx/drive_c/windows/syswow64" ] && \
  [ "$(prefix_system_dir "$pfx" 64)" = "$pfx/drive_c/windows/system32" ] \
    && ok "renderer-layers.sh maps bitness to the right system directory" \
    || bad "renderer-layers.sh mapped bitness to the wrong system directory"

  win32="$work/fake-prefix32"
  mkdir -p "$win32/drive_c/windows/system32"
  [ "$(prefix_system_dir "$win32" 32)" = "$win32/drive_c/windows/system32" ] \
    && ok "renderer-layers.sh keeps i386 in system32 for a win32-only prefix" \
    || bad "renderer-layers.sh looked for syswow64 in a win32-only prefix"

  # Wine creates an empty syswow64 even in a winxp32 prefix; the #arch marker,
  # not the directory, decides.
  mkdir -p "$win32/drive_c/windows/syswow64"
  printf 'WINE REGISTRY Version 2\n\n#arch=win32\n' > "$win32/system.reg"
  [ "$(prefix_system_dir "$win32" 32)" = "$win32/drive_c/windows/system32" ] \
    && ok "renderer-layers.sh ignores the empty syswow64 of a marked win32 prefix" \
    || bad "renderer-layers.sh sent i386 modules to syswow64 in a win32 prefix"

  printf 'MZ......Wine builtin DLL padding padding\n' > "$work/marked.dll"
  printf 'MZ......no marker here at all padding\n'    > "$work/unmarked.dll"
  pe_has_builtin_marker "$work/marked.dll" && \
  ! pe_has_builtin_marker "$work/unmarked.dll" \
    && ok "renderer-layers.sh detects the Wine builtin marker" \
    || bad "renderer-layers.sh misread the Wine builtin marker"

  # The compile the benchmark and the gate share must stay one answer.
  . "$ROOT/scripts/lib/build-probes.sh"
  [ "$(probe_cc /bin 32)" = /bin/i686-w64-mingw32-clang ] && \
  [ "$(probe_cc /bin 64)" = /bin/x86_64-w64-mingw32-clang ] && \
  [ "$(probe_libs d3d12)" = "-ldxgi -ldxguid -luuid" ] && \
  [ -z "$(probe_libs d3d9)" ] \
    && ok "build-probes.sh names one toolchain and link line per probe" \
    || bad "build-probes.sh named the wrong compiler or link line"
) || bad "renderer-layers.sh could not be sourced"

# The descriptor generator, against a synthetic artifact rather than the real
# one, so each verdict can be provoked deliberately.
synth="$work/synth-artifact"
mkdir -p "$synth/lib/wine/i386-windows" "$synth/lib/wine/x86_64-windows" \
         "$synth/share/gamebeyond/renderers/dxvk/i386-windows" \
         "$synth/share/gamebeyond/renderers/dxvk/x86_64-windows"
for arch in i386-windows x86_64-windows; do
  for d in d3d9 d3d10 d3d11 d3d12; do printf 'MZ builtin: Wine builtin DLL\n' \
    > "$synth/lib/wine/$arch/$d.dll"; done
  for d in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do printf 'MZ native\n' \
    > "$synth/share/gamebeyond/renderers/dxvk/$arch/$d.dll"; done
done
# One deliberate defect: the 32-bit payload's d3d9 is builtin-marked, which is
# the one thing that makes a native override fail at launch instead of loading.
printf 'MZ Wine builtin DLL\n' > "$synth/share/gamebeyond/renderers/dxvk/i386-windows/d3d9.dll"

if python3 "$ROOT/scripts/lib/renderer-descriptor.py" "$synth" "$ROOT" \
     synth-engine 11.0 >"$work/desc-gen" 2>&1; then
  ok "renderer-descriptor.py writes a descriptor for a synthetic artifact"
  synth_desc="$synth/share/gamebeyond/renderers/renderers.json"
  verdict() {
    python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(next(c["status"] for r in d["renderers"] if r["id"]==sys.argv[2]
           for c in r["apis"] if c["api"]==sys.argv[3] and str(c["bits"])==sys.argv[4]))' \
      "$synth_desc" "$1" "$2" "$3"
  }
  [ "$(verdict dxvk d3d9 32)" = unavailable ] \
    && ok "renderer-descriptor.py refuses a builtin-marked payload as native" \
    || bad "renderer-descriptor.py declared a builtin-marked payload supported"
  [ "$(verdict dxvk d3d9 64)" = supported ] \
    && ok "renderer-descriptor.py keeps the unaffected bitness supported" \
    || bad "renderer-descriptor.py disqualified a sound payload cell"
  [ "$(verdict vkd3d d3d12 64)" = supported ] && [ "$(verdict vkd3d d3d12 32)" = unavailable ] \
    && ok "renderer-descriptor.py declares D3D12 at 64-bit only" \
    || bad "renderer-descriptor.py got the D3D12 bitness wrong"
  [ "$(verdict dxmt d3d11 64)" = unavailable ] \
    && ok "renderer-descriptor.py never claims an unstaged renderer" \
    || bad "renderer-descriptor.py claimed a renderer with no payload"
  # Every unavailable cell has to carry its reason: the app shows it to a user.
  if python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
bad=[(r["id"],c["api"],c["bits"]) for r in d["renderers"] for c in r["apis"]
     if c["status"]!="supported" and not c.get("reason")]
sys.exit(1 if bad else 0)' "$synth_desc"; then
    ok "renderer-descriptor.py gives every unavailable cell a reason"
  else
    bad "renderer-descriptor.py left an unavailable cell without a reason"
  fi
else
  bad "renderer-descriptor.py failed on a synthetic artifact"
  sed 's/^/       /' "$work/desc-gen" | head -5
fi

# The shipped selector, driven end to end against that synthetic artifact and a
# synthetic prefix. This is the exact file the artifact carries.
if [ -f "$synth/share/gamebeyond/renderers/renderers.json" ]; then
  mkdir -p "$synth/bin"
  cp -p "$ROOT/scripts/artifact/engine-renderer.sh" "$synth/bin/"
  tool="$synth/bin/engine-renderer.sh"
  spfx="$work/synth-prefix"
  mkdir -p "$spfx/drive_c/windows/system32" "$spfx/drive_c/windows/syswow64"
  printf 'the-prefix-had-this-before\n' > "$spfx/drive_c/windows/system32/d3d11.dll"

  [ "$( ( cd / && "$tool" env --api d3d11 --renderer dxvk ) )" \
      = "WINEDLLOVERRIDES=d3d11,d3d10core,dxgi=n" ] \
    && ok "engine-renderer.sh emits the d3d11 override from any cwd" \
    || bad "engine-renderer.sh emitted the wrong d3d11 override"

  if "$tool" install --api d3d11 --renderer dxvk --prefix "$spfx" >"$work/sel-install" 2>&1 \
     && [ "$(cat "$spfx/drive_c/windows/system32/d3d11.dll")" = "MZ native" ] \
     && [ -f "$spfx/drive_c/windows/syswow64/dxgi.dll" ]; then
    ok "engine-renderer.sh installs both bitnesses into the right directories"
  else
    bad "engine-renderer.sh install did not land where it should"
    sed 's/^/       /' "$work/sel-install" | head -5
  fi

  # Selecting a builtin renderer for the same API has to undo the payload.
  if "$tool" install --api d3d11 --renderer wined3d --prefix "$spfx" >/dev/null 2>&1 \
     && [ "$(cat "$spfx/drive_c/windows/system32/d3d11.dll")" = "the-prefix-had-this-before" ] \
     && [ ! -f "$spfx/drive_c/windows/syswow64/dxgi.dll" ]; then
    ok "engine-renderer.sh restores what it displaced when the renderer changes"
  else
    bad "engine-renderer.sh left residue after switching back to a builtin"
  fi

  # A winxp32 prefix carries Wine's empty syswow64 too. Only the #arch marker
  # says it hosts no 64-bit modules; a 64-bit payload must not replace the
  # 32-bit one in its system32.
  xpfx="$work/synth-prefix-winxp32"
  mkdir -p "$xpfx/drive_c/windows/system32" "$xpfx/drive_c/windows/syswow64"
  printf 'WINE REGISTRY Version 2\n\n#arch=win32\n' > "$xpfx/system.reg"
  if "$tool" install --api d3d11 --renderer dxvk --prefix "$xpfx" >"$work/sel-xp" 2>&1 \
     && grep -q '32-bit' "$work/sel-xp" && ! grep -q '64-bit' "$work/sel-xp" \
     && [ -f "$xpfx/drive_c/windows/system32/dxgi.dll" ] \
     && [ ! -f "$xpfx/drive_c/windows/syswow64/dxgi.dll" ]; then
    ok "engine-renderer.sh installs only i386 modules, into system32, for winxp32"
  else
    bad "engine-renderer.sh treated a winxp32 prefix as 64-bit"
    sed 's/^/       /' "$work/sel-xp" | head -5
  fi

  # D3D10's set includes D3D11's files. Selecting both and removing both must
  # leave the builtins in place: the first removal restores them and consumes
  # the backups, and the second must not then delete what it finds.
  opfx="$work/synth-prefix-overlap"
  mkdir -p "$opfx/drive_c/windows/system32" "$opfx/drive_c/windows/syswow64"
  for d in d3d10 d3d10_1 d3d10core d3d11 dxgi; do
    printf 'builtin %s\n' "$d" > "$opfx/drive_c/windows/system32/$d.dll"
  done
  "$tool" install --api d3d10 --renderer dxvk --prefix "$opfx" >/dev/null 2>&1
  "$tool" install --api d3d11 --renderer dxvk --prefix "$opfx" >/dev/null 2>&1
  "$tool" remove --prefix "$opfx" --api d3d11 >/dev/null 2>&1
  "$tool" remove --prefix "$opfx" --api d3d10 >/dev/null 2>&1
  overlap_ok=1
  for d in d3d10 d3d10_1 d3d10core d3d11 dxgi; do
    [ "$(cat "$opfx/drive_c/windows/system32/$d.dll" 2>/dev/null)" = "builtin $d" ] || overlap_ok=0
  done
  [ -z "$(ls "$opfx/drive_c/windows/system32" | grep gbe-displaced)" ] || overlap_ok=0
  if [ "$overlap_ok" = 1 ]; then
    ok "engine-renderer.sh keeps every builtin after overlapping cells are removed"
  else
    bad "engine-renderer.sh lost or left files after overlapping D3D10/D3D11 removal"
    ls "$opfx/drive_c/windows/system32" | sed 's/^/       /'
  fi

  "$tool" install --api d3d9 --renderer dxvk --prefix "$spfx" >/dev/null 2>&1
  if "$tool" status --prefix "$spfx" --json 2>/dev/null \
       | python3 -c 'import json,sys
s=json.load(sys.stdin)
sys.exit(0 if s["selected"]["d3d9"]=="dxvk" and s["selected"]["d3d12"]=="vkd3d"
           and s["verified"]["d3d9"] else 1)'; then
    ok "engine-renderer.sh reports selection and verifies it by hash"
  else
    bad "engine-renderer.sh status did not report the selection it made"
  fi

  printf 'tampered\n' >> "$spfx/drive_c/windows/system32/d3d9.dll"
  if "$tool" status --prefix "$spfx" --json 2>/dev/null \
       | python3 -c 'import json,sys; sys.exit(0 if not json.load(sys.stdin)["verified"]["d3d9"] else 1)'; then
    ok "engine-renderer.sh notices an installed renderer that changed underneath it"
  else
    bad "engine-renderer.sh reported a tampered payload as verified"
  fi

  if "$tool" remove --prefix "$spfx" >/dev/null 2>&1 \
     && [ ! -f "$spfx/drive_c/windows/system32/d3d9.dll" ] \
     && [ ! -f "$spfx/drive_c/windows/syswow64/d3d9.dll" ]; then
    ok "engine-renderer.sh removes every renderer it installed"
  else
    bad "engine-renderer.sh remove left an installed renderer behind"
  fi

  # An unavailable cell must be refused with its reason rather than half-done.
  if "$tool" install --api d3d11 --renderer dxmt --prefix "$spfx" >"$work/sel-dxmt" 2>&1; then
    bad "engine-renderer.sh installed a renderer this artifact does not carry"
  elif grep -q 'carries no dxmt payload' "$work/sel-dxmt"; then
    ok "engine-renderer.sh refuses an unavailable renderer and says why"
  else
    bad "engine-renderer.sh refused DXMT without giving the descriptor's reason"
  fi

  if "$tool" install --api d3d12 --renderer vkd3d --prefix "$work/not-a-prefix" \
       >"$work/sel-nopfx" 2>&1; then
    bad "engine-renderer.sh accepted a directory that is not a Wine prefix"
  else
    ok "engine-renderer.sh refuses a path that is not a Wine prefix"
  fi

  # every change is all-or-nothing and stays inside the prefix
  sel_prefix() {
    mkdir -p "$1/drive_c/windows/system32" "$1/drive_c/windows/syswow64"
    for d in d3d9 d3d11 dxgi; do
      printf 'original %s\n' "$d" > "$1/drive_c/windows/system32/$d.dll"
      printf 'original %s\n' "$d" > "$1/drive_c/windows/syswow64/$d.dll"
    done
  }
  sel_tree() {
    ( cd "$1" && find . -print | grep -v '^\./\.gamebeyond-renderer\.lock$' | LC_ALL=C sort | while IFS= read -r f; do
        if [ -f "$f" ]; then echo "$f $(shasum -a 256 < "$f" | cut -c1-16)"; else echo "$f"; fi
      done )
  }
  sel_tree_no_receipt() { sel_tree "$1" | grep -v '^\./\.gamebeyond-renderer\.json '; }
  shim="$work/sel-shim"; mkdir -p "$shim"
  printf '#!/bin/bash\n[ -n "${SHIM_BROKEN_SHASUM:-}" ] && exit 1\nexec /usr/bin/shasum "$@"\n' > "$shim/shasum"
  printf '#!/bin/bash\nn=$(( $(cat "$SHIM_STATE/cp" 2>/dev/null || echo 0) + 1 )); echo $n > "$SHIM_STATE/cp"\n[ "$n" = "${SHIM_FAIL_CP:-0}" ] && { head -c 7 "$1" > "$2"; exit 1; }\nexec /bin/cp "$@"\n' > "$shim/cp"
  printf '#!/bin/bash\nn=$(( $(cat "$SHIM_STATE/mv" 2>/dev/null || echo 0) + 1 )); echo $n > "$SHIM_STATE/mv"\n[ "$n" = "${SHIM_SLOW_MV:-0}" ] && { touch "$SHIM_STATE/paused"; sleep 2; }\nexec /bin/mv "$@"\n' > "$shim/mv"
  chmod 755 "$shim"/*

  # a prefix path with a newline once split the receipt and deleted outside it
  npfx="$work/sel-nl/victim
x"
  sel_prefix "$npfx"; printf 'keep\n' > "$work/sel-nl/victim"; fresh=$(sel_tree "$npfx")
  "$tool" install --api d3d9 --renderer dxvk --prefix "$npfx" >/dev/null 2>&1
  "$tool" remove --prefix "$npfx" >/dev/null 2>&1
  if [ -f "$work/sel-nl/victim" ] && [ "$(sel_tree_no_receipt "$npfx")" = "$fresh" ]; then
    ok "engine-renderer.sh handles a prefix path with a newline and stays inside it"
  else
    bad "engine-renderer.sh acted outside a prefix whose path holds a newline"
  fi

  cpfx="$work/sel-crafted"; sel_prefix "$cpfx"; printf 'keep\n' > "$work/victim.dll"
  printf '{"schema":2,"entries":[{"renderer":"dxvk","api":"d3d9","bits":[64],"kind":"payload","files":[{"bits":64,"path":"../victim.dll","sha256":"","displaced":false}]}]}\n' \
    > "$cpfx/.gamebeyond-renderer.json"
  if "$tool" remove --prefix "$cpfx" >/dev/null 2>"$work/sel-crafted.err" && [ -f "$work/victim.dll" ] \
     && grep -q "ignoring 1 receipt path" "$work/sel-crafted.err"; then
    ok "engine-renderer.sh ignores, with a warning, a receipt path outside the prefix"
  else
    bad "engine-renderer.sh acted on a receipt path outside the prefix"
  fi

  # a copied prefix acts on its own files only
  apfx="$work/sel-copy/one"; sel_prefix "$apfx"; fresh=$(sel_tree "$apfx")
  "$tool" install --api d3d11 --renderer dxvk --prefix "$apfx" >/dev/null 2>&1
  cp -Rp "$apfx" "$work/sel-copy/two"
  original=$(cd "$work/sel-copy" && sel_tree one)
  "$tool" remove --prefix "$work/sel-copy/two" >/dev/null 2>&1
  if [ "$(cd "$work/sel-copy" && sel_tree one)" = "$original" ] \
     && [ "$(sel_tree_no_receipt "$work/sel-copy/two")" = "$fresh" ]; then
    ok "engine-renderer.sh in a copied prefix changes only the copy"
  else
    bad "engine-renderer.sh in a copied prefix touched the original or left the copy dirty"
  fi

  # D3D10 and D3D11 share DLLs, so they change together and every line says so
  "$tool" install --api d3d10 --renderer dxvk --prefix "$apfx/" >"$work/sel-unit.out" 2>&1
  "$tool" remove --api d3d10 --prefix "$apfx//" >>"$work/sel-unit.out" 2>&1
  if grep -qx '  d3d11 → dxvk as well: it shares DLLs with d3d10' "$work/sel-unit.out" \
     && grep -qx 'WINEDLLOVERRIDES_d3d11=d3d11,d3d10core,dxgi=n' "$work/sel-unit.out" \
     && grep -qx '  d3d11: removed dxvk, restored builtin' "$work/sel-unit.out" \
     && grep -qx 'WINEDLLOVERRIDES_d3d11=' "$work/sel-unit.out" \
     && [ "$(sel_tree_no_receipt "$apfx")" = "$fresh" ]; then
    ok "engine-renderer.sh moves D3D10 and D3D11 together and reports each, also with --prefix ending in / or //"
  else
    bad "engine-renderer.sh let D3D10 and D3D11 diverge or misreported it"
  fi

  # failures leave the prefix exactly as it was, previous selection included
  rpfx="$work/sel-readonly"; sel_prefix "$rpfx"
  "$tool" install --api d3d11 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1
  before=$(sel_tree "$rpfx")
  chmod 555 "$rpfx/drive_c/windows/system32"
  "$tool" install --api d3d11 --renderer wined3d --prefix "$rpfx" >/dev/null 2>&1; status_readonly=$?
  chmod 755 "$rpfx/drive_c/windows/system32"
  chmod 555 "$rpfx"
  "$tool" install --api d3d9 --renderer dxvk --prefix "$rpfx" >"$work/sel-ro-out" 2>/dev/null; status_root=$?
  chmod 755 "$rpfx"
  if [ "$status_readonly" != 0 ] && [ "$status_root" != 0 ] && [ "$(sel_tree "$rpfx")" = "$before" ] \
     && ! grep -q WINEDLLOVERRIDES "$work/sel-ro-out"; then
    ok "engine-renderer.sh fails cleanly on read-only directories and changes nothing"
  else
    bad "engine-renderer.sh reported success or changed the prefix on a read-only directory"
  fi

  mkdir -p "$work/sel-state1"
  SHIM_STATE="$work/sel-state1" SHIM_FAIL_CP=2 PATH="$shim:$PATH" \
    "$tool" install --api d3d10 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1; status_copy=$?
  if [ "$status_copy" != 0 ] && [ "$(sel_tree "$rpfx")" = "$before" ]; then
    ok "engine-renderer.sh rolls back a copy that fails part way (disk full)"
  else
    bad "engine-renderer.sh left a half-done install after a failed copy"
  fi

  SHIM_BROKEN_SHASUM=1 PATH="$shim:$PATH" "$tool" install --api d3d9 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1
  status_hash=$?
  verified=$(SHIM_BROKEN_SHASUM=1 PATH="$shim:$PATH" "$tool" status --prefix "$rpfx" --json | /usr/bin/jq .verified.d3d11)
  if [ "$status_hash" != 0 ] && [ "$verified" = false ] && [ "$(sel_tree "$rpfx")" = "$before" ]; then
    ok "engine-renderer.sh treats a failed or empty hash as a failure"
  else
    bad "engine-renderer.sh trusted an empty hash"
  fi

  mkdir -p "$work/sel-state2"
  set -m
  SHIM_STATE="$work/sel-state2" SHIM_SLOW_MV=4 PATH="$shim:$PATH" \
    "$tool" install --api d3d10 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1 &
  install_pid=$!
  set +m
  tries=0
  while [ ! -e "$work/sel-state2/paused" ] && [ "$tries" -lt 100 ]; do sleep 0.1; tries=$((tries + 1)); done
  kill -INT -- "-$install_pid" 2>/dev/null; wait "$install_pid"; status_signal=$?
  if [ -e "$work/sel-state2/paused" ] && [ "$status_signal" != 0 ] && [ "$(sel_tree "$rpfx")" = "$before" ]; then
    ok "engine-renderer.sh rolls back an install interrupted with Ctrl-C"
  else
    bad "engine-renderer.sh left a half-done install after Ctrl-C (exit $status_signal)"
  fi

  for signal in TERM HUP; do
    rm -f "$work/sel-state2/mv" "$work/sel-state2/paused"
    set -m
    SHIM_STATE="$work/sel-state2" SHIM_SLOW_MV=3 PATH="$shim:$PATH" \
      "$tool" install --api d3d10 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1 &
    install_pid=$!
    set +m
    tries=0
    while [ ! -e "$work/sel-state2/paused" ] && [ "$tries" -lt 100 ]; do sleep 0.1; tries=$((tries + 1)); done
    kill -"$signal" -- "-$install_pid" 2>/dev/null; wait "$install_pid"; status_signal=$?
    if [ "$status_signal" != 0 ] && [ "$(sel_tree "$rpfx")" = "$before" ]; then
      ok "engine-renderer.sh rolls back an install interrupted with SIG$signal"
    else
      bad "engine-renderer.sh left a half-done install after SIG$signal (exit $status_signal)"
    fi
  done

  # a change killed outright: the next run puts back what it moved aside, so no
  # DLL is missing; status may say unverified but never falsely verified
  rm -f "$work/sel-state2/mv" "$work/sel-state2/paused"
  set -m
  SHIM_STATE="$work/sel-state2" SHIM_SLOW_MV=4 PATH="$shim:$PATH" \
    "$tool" install --api d3d10 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1 &
  install_pid=$!
  set +m
  tries=0
  while [ ! -e "$work/sel-state2/paused" ] && [ "$tries" -lt 100 ]; do sleep 0.1; tries=$((tries + 1)); done
  kill -KILL -- "-$install_pid" 2>/dev/null; wait "$install_pid" 2>/dev/null
  "$tool" remove --api d3d12 --prefix "$rpfx" >/dev/null 2>&1
  killed_ok=1
  for dll in $(printf '%s\n' "$before" | awk '$1 ~ /\.dll$/ {print $1}'); do
    [ -e "$rpfx/$dll" ] || killed_ok=0
  done
  [ -z "$(find "$rpfx" -name '.gbe-*' ! -name '*.gbe-displaced')" ] || killed_ok=0
  "$tool" status --prefix "$rpfx" --json >/dev/null || killed_ok=0
  if [ "$killed_ok" = 1 ]; then
    ok "engine-renderer.sh leaves no DLL missing and no temporary file after a run killed outright"
  else
    bad "engine-renderer.sh lost a DLL or left temporary files after a run killed outright"
  fi

  # two runs at once: one waits for the other, both are recorded
  lpfx="$work/sel-lock"; sel_prefix "$lpfx"
  "$tool" install --api d3d9 --renderer dxvk --prefix "$lpfx" >/dev/null 2>&1 & first_pid=$!
  "$tool" install --api d3d11 --renderer dxvk --prefix "$lpfx" >/dev/null 2>&1 & second_pid=$!
  wait "$first_pid"; first_status=$?; wait "$second_pid"; second_status=$?
  if [ "$first_status$second_status" = 00 ] \
     && "$tool" status --prefix "$lpfx" --json | /usr/bin/jq -e '.selected.d3d9 == "dxvk" and .selected.d3d11 == "dxvk" and ([.verified[]] | all)' >/dev/null; then
    ok "engine-renderer.sh serialises two runs on one prefix; both are recorded"
  else
    bad "engine-renderer.sh lost a selection to a concurrent run"
  fi

  # an api installed over another's files leaves that one verified
  "$tool" install --api d3d10 --renderer dxvk --prefix "$lpfx" >/dev/null 2>&1
  if "$tool" status --prefix "$lpfx" --json | /usr/bin/jq -e '.verified.d3d10 and .verified.d3d11' >/dev/null; then
    ok "engine-renderer.sh keeps D3D11 verified after installing D3D10 over its files"
  else
    bad "engine-renderer.sh broke D3D11 by installing D3D10 over its files"
  fi

  # an entry for a renderer this engine lacks blocks nothing
  upfx="$work/sel-unknown"; sel_prefix "$upfx"; fresh=$(sel_tree "$upfx")
  "$tool" install --api d3d11 --renderer dxvk --prefix "$upfx" >/dev/null 2>&1
  "$tool" install --api d3d9 --renderer dxvk --prefix "$upfx" >/dev/null 2>&1
  /usr/bin/jq '.entries += [.entries[] | select(.api == "d3d11") | .api = "d3d10" | .renderer = "gone"
               | .files |= map(.sha256 = ("0" * 64))]' "$upfx/.gamebeyond-renderer.json" > "$work/sel-unknown.json" \
    && mv "$work/sel-unknown.json" "$upfx/.gamebeyond-renderer.json"
  "$tool" remove --api d3d11 --prefix "$upfx" >/dev/null 2>"$work/sel-unknown.err"; status_unknown=$?
  "$tool" remove --api d3d9 --prefix "$upfx" >/dev/null 2>>"$work/sel-unknown.err"
  if [ "$status_unknown" = 0 ] && ! grep -q 'line [0-9]\|jq: error' "$work/sel-unknown.err" \
     && [ "$(sel_tree_no_receipt "$upfx")" = "$fresh" ]; then
    ok "engine-renderer.sh removes an unknown renderer's entry with the api it shares files with"
  else
    bad "engine-renderer.sh mishandled a receipt entry for a renderer this engine lacks"
  fi

  # a receipt of another schema is refused, with the way out, and changes nothing
  spfx2="$work/sel-schema"; sel_prefix "$spfx2"
  printf '{"schema":1,"entries":[]}\n' > "$spfx2/.gamebeyond-renderer.json"; before=$(sel_tree "$spfx2")
  if ! "$tool" install --api d3d9 --renderer dxvk --prefix "$spfx2" >/dev/null 2>"$work/sel-schema.err" \
     && grep -q "choose the graphics setting again" "$work/sel-schema.err" && [ "$(sel_tree "$spfx2")" = "$before" ]; then
    ok "engine-renderer.sh refuses a receipt of another schema and says what to do"
  else
    bad "engine-renderer.sh acted on a receipt of another schema"
  fi

  # a receipt that is not one document of the expected shape blocks every
  # change; reset puts back every backup and deletes the payloads
  "$tool" install --api d3d9 --renderer dxvk --prefix "$rpfx" >/dev/null 2>&1
  printf '{"schema":2,"entries":[]}\n{"schema":2,"entries":[]}\n' > "$rpfx/.gamebeyond-renderer.json"
  if ! "$tool" remove --prefix "$rpfx" >/dev/null 2>"$work/sel-two.err" && grep -q "reset --prefix" "$work/sel-two.err" \
     && "$tool" reset --prefix "$rpfx" >"$work/sel-reset.out" 2>&1 \
     && grep -q '^  restored drive_c/windows/system32/d3d9.dll$' "$work/sel-reset.out" \
     && [ "$(cat "$rpfx/drive_c/windows/system32/d3d9.dll")" = "original d3d9" ] \
     && [ -z "$(find "$rpfx" -name '*.gbe-displaced' -o -name '.gamebeyond-renderer.json')" ]; then
    ok "engine-renderer.sh refuses a malformed receipt and reset restores the prefix"
  else
    bad "engine-renderer.sh mishandled a malformed receipt or reset"
  fi

  # the lock is a regular file in the prefix and nothing else
  kpfx="$work/sel-lockfile"; sel_prefix "$kpfx"; ln -s "$work/sel-lock-target" "$kpfx/.gamebeyond-renderer.lock"
  if ! "$tool" install --api d3d9 --renderer dxvk --prefix "$kpfx" >/dev/null 2>&1 && [ ! -e "$work/sel-lock-target" ]; then
    ok "engine-renderer.sh refuses a lock that is a symlink"
  else
    bad "engine-renderer.sh followed a symlinked lock"
  fi
fi

# The artifact must ship the selector this repository tests, not a stale copy.
art_tool="${art:+$art/bin/engine-renderer.sh}"
if [ -f "$art_tool" ]; then
  if cmp -s "$art_tool" "$ROOT/scripts/artifact/engine-renderer.sh"; then
    ok "the packaged bin/engine-renderer.sh is the tested source, byte for byte"
  else
    bad "the packaged bin/engine-renderer.sh differs from scripts/artifact/ — repackage"
  fi
else
  skip "no packaged artifact to compare the selector against"
fi

if [ -z "$art" ]; then
  skip "renderer-gate.sh --list needs a packaged artifact"
elif NO_COLOR=1 "$ROOT/scripts/renderer-gate.sh" --artifact "$art" --list >"$work/rgate-list" 2>&1; then
  ok "renderer-gate.sh lists the artifact's declared cells without running them"
else
  bad "renderer-gate.sh --list failed"
  sed 's/^/       /' "$work/rgate-list" | head -5
fi

echo
echo "orphaned run processes"
# A finished run's Wine processes hold their prefix open and show only C:\...
# as a command line; reaping must find them by working directory and owner.
. "$ROOT/scripts/lib/orphans.sh"
sh -c 'exit 0' & dead_owner=$!; wait "$dead_owner"
mkdir -p "$work/runtime/gbe-test-x-$dead_owner" "$work/runtime/gbe-test-x-$$"
(cd "$work/runtime/gbe-test-x-$dead_owner" && exec sleep 30) & orphan=$!; disown "$orphan"
(cd "$work/runtime/gbe-test-x-$$" && exec sleep 30) & live=$!
sleep 0.3
runtime_real=$(cd "$work/runtime" && pwd -P)
holders=$(orphan_holders "$runtime_real" gbe-test-)
if [ "$holders" = "$orphan" ]; then ok "finds a process left inside a finished run's path"
else bad "orphan_holders returned [$holders], expected [$orphan]"; fi
killed=$(reap_orphans "$runtime_real" gbe-test-)
if [ "$killed" = 1 ] && ! kill -0 "$orphan" 2>/dev/null && kill -0 "$live" 2>/dev/null; then
  ok "kills it and leaves a live run's process alone"
else bad "reap_orphans killed $killed; orphan or live run handled wrongly"; fi
kill "$orphan" "$live" 2>/dev/null; wait "$live" 2>/dev/null

echo
echo "wine configure"
if [ ! -f "$ROOT/.build/wine-build/config.log" ]; then
  skip "not configured yet — run: make configure-wine"
else
  ( . "$ROOT/scripts/lib/wine-configure-env.sh"
    wine_configure_args "$ROOT/.build/engine-prefix" ) > "$work/wine-configure-expected"
  python3 - "$ROOT/.build/wine-build/config.log" > "$work/wine-configure-recorded" <<'PY'
import shlex, sys
for line in open(sys.argv[1]):
    if line.startswith("  $ ") and "configure " in line:
        words = shlex.split(line[4:].strip())
        index = next(i for i, word in enumerate(words) if word.endswith("/configure"))
        print("\n".join(words[index + 1:]))
        break
else:
    raise SystemExit("no configure command in config.log")
PY
  if diff -q "$work/wine-configure-expected" "$work/wine-configure-recorded" >/dev/null; then
    ok "shared Wine configure arguments match the recorded production invocation"
  else
    bad "shared Wine configure arguments drifted from the recorded production invocation"
  fi
  if NO_COLOR=1 "$ROOT/scripts/summarize-config.sh" >"$work/summary" 2>&1; then
    ok "summarize-config.sh: every required feature present"
  else
    bad "summarize-config.sh reports a missing required feature:"
    grep 'MISSING\|failed' "$work/summary" | sed 's/^/       /'
  fi
  if [ -f "$ROOT/docs/wine-configure.md" ]; then
    # generate into a scratch file and compare; the tracked file is not written
    NO_COLOR=1 "$ROOT/scripts/summarize-config.sh" --output "$work/wc.new" >/dev/null 2>&1
    if diff -q "$ROOT/docs/wine-configure.md" "$work/wc.new" >/dev/null; then
      ok "docs/wine-configure.md matches the current config.log"
    else
      bad "docs/wine-configure.md is stale — run: make config-summary"
    fi
  else
    bad "docs/wine-configure.md missing — run: make config-summary"
  fi
fi

echo
echo "repository hygiene"
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  git -C "$ROOT" diff --check -- . >"$work/wsp" 2>&1
  if [ ! -s "$work/wsp" ]; then
    ok "git diff --check: no whitespace errors"
  else
    bad "git diff --check reports:"; sed 's/^/       /' "$work/wsp"
  fi
  # A test input that git ignores passes here and fails on a fresh clone. The
  # `*.log` rule caught tests/fixtures/trace-census.log exactly that way.
  ignored_fixture=""
  for f in "$ROOT"/tests/fixtures/*; do
    [ -f "$f" ] || continue
    git -C "$ROOT" check-ignore -q "$f" 2>/dev/null &&
      ignored_fixture="$ignored_fixture ${f#$ROOT/}"
  done
  if [ -z "$ignored_fixture" ]; then
    ok "every tests/fixtures file is committable, not swallowed by .gitignore"
  else
    bad "test fixture is git-ignored and would be missing from a clone:$ignored_fixture"
  fi
  tracked_junk=$(git -C "$ROOT" ls-files -- '.build/*' 'toolchains/*' 'sources/*' '.cache/*' 'artifacts/*' 2>/dev/null)
  if [ -z "$tracked_junk" ]; then
    ok "no build output, toolchain or source tree is tracked"
  else
    bad "generated content is tracked:"; printf '       %s\n' $tracked_junk
  fi
  # the trailing slash marks a folder, so this holds while the folder is absent
  for d in .build toolchains .cache sources artifacts; do
    if git -C "$ROOT" check-ignore -q "$d/" 2>/dev/null; then
      ok "$d/ is git-ignored"
    else
      bad "$d/ is not git-ignored"
    fi
  done
  # engine/ sits inside the app repository; nothing tracked may reach out of it
  outside=$(git -C "$ROOT" grep -nE '(^|[^./])\.\./(app|bin|lib)/|ROOT\}?/\.\./' -- . ':!scripts/self-test.sh' 2>/dev/null)
  if [ -z "$outside" ]; then ok "no tracked file refers outside the engine folder"
  else bad "tracked files refer outside the engine folder:"; printf '       %s\n' "$outside"; fi
  hits=$(gbe_scan_git "$ROOT" "$GBE_CONTAM_GLOBS" || true)
  if [ -z "$hits" ]; then ok "no CrossOver product artefact is tracked"
  else bad "CrossOver artefacts tracked:"; printf '       %s\n' $hits; fi

  # docs/source-audit.md §6 ship-list: legitimate under sources/ (git-ignored),
  # never tracked or shipped.
  hits=$(gbe_scan_git "$ROOT" "$GBE_SHIPLIST_GLOBS" || true)
  if [ -z "$hits" ]; then ok "no ship-list component (cabextract/Ghostscript/po4a/busybox) is tracked"
  else bad "ship-list component tracked:"; printf '       %s\n' $hits; fi
else
  skip "not a git repository"
fi

echo
echo "patches"
# every patch must be well-formed: macOS patch tolerates a miscounted hunk that
# git apply and GNU patch reject
for patch_file in "$ROOT"/patches/*; do
  [ -f "$patch_file" ] || continue
  if git apply --stat "$patch_file" >/dev/null 2>"$work/patch-parse.err"; then
    ok "patches/$(basename "$patch_file") is well-formed"
  else
    bad "patches/$(basename "$patch_file") is malformed: $(head -1 "$work/patch-parse.err")"
  fi
done

echo
echo "summary"
if [ "$fail" -gt 0 ]; then
  printf '  %d failure(s)\n' "$fail"
  exit 1
fi
echo "  all checks passed"
exit 0
