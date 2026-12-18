#!/usr/bin/env bash
# Build the CodeWeavers-published MoltenVK 1.2.10 source with Apple Command
# Line Tools only. The upstream project uses xcodebuild, but the source itself
# needs only clang, CMake/Ninja for its static dependencies, and macOS SDK
# frameworks. All output stays under .build and the resulting ICD is staged.

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1
DROP="$ROOT/sources/crossover-26.3.0/MoltenVK"
BUILD="$ROOT/.build"
WORK="$BUILD/work"
OUT="$WORK/moltenvk-cli"
STAGE="$BUILD/stage"
GLSLANG="$WORK/moltenvk-glslang"
CEREAL="$WORK/moltenvk-cereal"
SPIRV_CROSS="$DROP/External/SPIRV-Cross"
JOBS=${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}

GLSLANG_REV=fa9c3deb49e035a8abcabe366f26aac010f6cbfb
CEREAL_REV=51cbda5f30e56c801c07fe3d3aba5d7fb9e6cca4
SPIRV_CROSS_REV=d52dc12d8237ad031137850b682b38201736206c

die() { printf '  FAIL %s\n' "$*" >&2; exit 1; }
note() { printf '  ..   %s\n' "$*"; }
ok() { printf '  ok   %s\n' "$*"; }

[ "$(uname -s)" = Darwin ] || die "macOS is required"
for tool in clang++ cmake ninja file nm otool python3; do
  command -v "$tool" >/dev/null || die "missing build tool: $tool"
done
[ -d "$DROP/MoltenVK/MoltenVK" ] || die "MoltenVK source drop is missing"
[ -f "$GLSLANG/CMakeLists.txt" ] || die "glslang source missing; run: ./scripts/setup-deps.sh moltenvk"
[ -f "$CEREAL/include/cereal/cereal.hpp" ] || die "cereal source missing; run: ./scripts/setup-deps.sh moltenvk"
[ -f "$STAGE/include/vulkan/vulkan.h" ] || die "Vulkan headers missing; run: ./scripts/setup-deps.sh vulkan-headers"

[ "$(tr -d '[:space:]' < "$DROP/ExternalRevisions/glslang_repo_revision")" = "$GLSLANG_REV" ] \
  || die "source-drop glslang revision changed"
[ "$(tr -d '[:space:]' < "$DROP/ExternalRevisions/cereal_repo_revision")" = "$CEREAL_REV" ] \
  || die "source-drop cereal revision changed"
[ "$(tr -d '[:space:]' < "$DROP/ExternalRevisions/SPIRV-Cross_repo_revision")" = "$SPIRV_CROSS_REV" ] \
  || die "source-drop SPIRV-Cross revision changed"

case "$OUT" in "$BUILD"/*) rm -rf -- "$OUT" ;; *) die "unsafe output path: $OUT" ;; esac
mkdir -p "$OUT/include" "$OUT/obj" "$OUT/logs" "$OUT/deps"
ln -s "$GLSLANG" "$OUT/deps/glslang"

# patched in copies, so the drop under sources/ stays as published
cp -Rc "$SPIRV_CROSS" "$OUT/spirv-cross-src"
SPIRV_CROSS="$OUT/spirv-cross-src"
patch -d "$SPIRV_CROSS" -p1 --forward --silent \
  <"$ROOT/patches/spirv-cross-d52dc12-alias-overlapping-sampler.patch" \
  || die "the SPIRV-Cross patch does not apply"
mkdir -p "$OUT/moltenvk-src"
cp -Rc "$DROP/MoltenVK" "$DROP/MoltenVKShaderConverter" "$DROP/Common" "$DROP/LICENSE" "$OUT/moltenvk-src/"
DROP="$OUT/moltenvk-src"
patch -d "$DROP" -p1 --forward --silent \
  <"$ROOT/patches/moltenvk-1.2.10-clear-failed-descriptor-set-offset.patch" \
  || die "the MoltenVK patch does not apply"

echo "GameBeyond Engine — source MoltenVK build"
echo "  source   sources/crossover-26.3.0/MoltenVK"
echo "  target   x86_64-apple-darwin"
echo "  builder  Apple Command Line Tools (no Xcode project)"

note "building pinned glslang static libraries"
cmake -S "$GLSLANG" -B "$OUT/glslang" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=x86_64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=10.15 \
  -DBUILD_SHARED_LIBS=OFF \
  -DENABLE_GLSLANG_BINARIES=OFF \
  -DENABLE_HLSL=OFF -DENABLE_OPT=OFF -DENABLE_SPVREMAPPER=OFF \
  >"$OUT/logs/glslang-configure.log" 2>&1
cmake --build "$OUT/glslang" --parallel "$JOBS" \
  >"$OUT/logs/glslang-build.log" 2>&1

note "building source-drop SPIRV-Cross static libraries"
cmake -S "$SPIRV_CROSS" -B "$OUT/spirv-cross" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=x86_64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=10.15 \
  '-DCMAKE_CXX_FLAGS=-DSPIRV_CROSS_NAMESPACE_OVERRIDE=MVK_spirv_cross' \
  -DSPIRV_CROSS_STATIC=ON -DSPIRV_CROSS_SHARED=OFF \
  -DSPIRV_CROSS_CLI=OFF -DSPIRV_CROSS_ENABLE_TESTS=OFF \
  -DSPIRV_CROSS_ENABLE_GLSL=ON -DSPIRV_CROSS_ENABLE_MSL=ON \
  -DSPIRV_CROSS_ENABLE_REFLECT=ON -DSPIRV_CROSS_ENABLE_HLSL=OFF \
  -DSPIRV_CROSS_ENABLE_CPP=OFF -DSPIRV_CROSS_ENABLE_C_API=OFF \
  >"$OUT/logs/spirv-cross-configure.log" 2>&1
cmake --build "$OUT/spirv-cross" --parallel "$JOBS" \
  >"$OUT/logs/spirv-cross-build.log" 2>&1

# The source export has no MoltenVK .git directory. Zero records that absence
# honestly; using this repository's unrelated Git revision would be misleading.
printf '%s\n' \
  '// Generated for the source-drop build; original MoltenVK Git metadata is unavailable.' \
  'static const char* mvkRevString = "0000000000000000000000000000000000000000";' \
  > "$OUT/include/mvkGitRevDerived.h"

includes=(
  "-I$OUT/include"
  "-I$STAGE/include"
  "-I$OUT/deps"
  "-I$DROP/MoltenVK/include"
  "-I$DROP/MoltenVK"
  "-I$DROP/Common"
  "-I$DROP/MoltenVKShaderConverter"
  "-I$SPIRV_CROSS"
  "-I$GLSLANG"
  "-I$CEREAL/include"
)
while IFS= read -r dir; do includes+=("-I$dir"); done \
  < <(find "$DROP/MoltenVK/MoltenVK" -type d -print | sort)

cflags=(
  -c -x objective-c++ -arch x86_64 -mmacosx-version-min=10.15
  -std=c++17 -O2 -fPIC -fblocks -fvisibility=hidden
  -Wno-unguarded-availability-new -Wno-vla-cxx-extension
  -Wno-switch -Wno-deprecated-declarations
  -DNDEBUG=1 -DMVK_EXCLUDE_SPIRV_TOOLS=1
  -DSPIRV_CROSS_NAMESPACE_OVERRIDE=MVK_spirv_cross
  -DMVK_FRAMEWORK_VERSION=1.2.10
)

# Objects are named after the source's basename, so two sources with the same
# leaf name in different directories would silently overwrite each other and
# link a dylib missing whatever the loser defined. Refuse instead.
compile_one() {
  local src=$1 name log
  name=$(basename "$src")
  if [ -e "$OUT/obj/$name.o" ]; then
    die "duplicate source basename '$name'; object naming would drop one of them"
  fi
  log="$OUT/logs/compile-$name.log"
  if ! /usr/bin/clang++ "${cflags[@]}" "${includes[@]}" "$src" \
       -o "$OUT/obj/$name.o" >"$log" 2>&1; then
    tail -40 "$log" >&2
    die "compiling $name; full log: ${log#$ROOT/}"
  fi
}

note "compiling MoltenVK and its shader converter"
while IFS= read -r -d '' src; do compile_one "$src"; done \
  < <(find "$DROP/MoltenVK/MoltenVK" -type f \
       \( -name '*.mm' -o -name '*.m' -o -name '*.cpp' \) -print0)
while IFS= read -r -d '' src; do compile_one "$src"; done \
  < <(find "$DROP/MoltenVKShaderConverter/MoltenVKShaderConverter" -maxdepth 1 -type f \
       \( -name '*.mm' -o -name '*.cpp' \) -print0)
compile_one "$DROP/Common/MVKOSExtensions.mm"

note "linking libMoltenVK.dylib"
/usr/bin/clang++ -dynamiclib -arch x86_64 -mmacosx-version-min=10.15 \
  -Wl,-install_name,@rpath/libMoltenVK.dylib -Wl,-dead_strip \
  -o "$OUT/libMoltenVK.dylib" "$OUT"/obj/*.o \
  -Wl,-force_load,"$OUT/spirv-cross/libspirv-cross-msl.a" \
  -Wl,-force_load,"$OUT/spirv-cross/libspirv-cross-glsl.a" \
  -Wl,-force_load,"$OUT/spirv-cross/libspirv-cross-reflect.a" \
  -Wl,-force_load,"$OUT/spirv-cross/libspirv-cross-core.a" \
  -Wl,-force_load,"$OUT/glslang/SPIRV/libSPIRV.a" \
  -Wl,-force_load,"$OUT/glslang/glslang/libglslang.a" \
  -Wl,-force_load,"$OUT/glslang/glslang/libMachineIndependent.a" \
  -Wl,-force_load,"$OUT/glslang/glslang/libGenericCodeGen.a" \
  -Wl,-force_load,"$OUT/glslang/glslang/OSDependent/Unix/libOSDependent.a" \
  -framework AppKit -framework CoreGraphics -framework Foundation \
  -framework IOKit -framework IOSurface -framework Metal -framework QuartzCore \
  >"$OUT/logs/link.log" 2>&1

[ "$(lipo -archs "$OUT/libMoltenVK.dylib")" = x86_64 ] \
  || die "MoltenVK output is not x86_64-only"
[ "$(otool -D "$OUT/libMoltenVK.dylib" | tail -1)" = '@rpath/libMoltenVK.dylib' ] \
  || die "MoltenVK install name is not relocatable"
nm -gU "$OUT/libMoltenVK.dylib" | grep -c ' _vkGetInstanceProcAddr$' >/dev/null \
  || die "MoltenVK output does not export vkGetInstanceProcAddr"
if otool -L "$OUT/libMoltenVK.dylib" | tail -n +2 \
     | grep -cE '/opt/homebrew|/usr/local|/Applications/CrossOver' >/dev/null; then
  die "MoltenVK output links a forbidden host/product path"
fi

mkdir -p "$STAGE/lib" "$STAGE/share/vulkan/icd.d" \
  "$STAGE/share/licenses/moltenvk" "$STAGE/share/licenses/moltenvk-glslang" \
  "$STAGE/share/licenses/moltenvk-spirv-cross" "$STAGE/share/licenses/moltenvk-cereal"
cp -p "$OUT/libMoltenVK.dylib" "$STAGE/lib/libMoltenVK.dylib"
cp -p "$DROP/LICENSE" "$STAGE/share/licenses/moltenvk/LICENSE"
cp -p "$GLSLANG/LICENSE.txt" "$STAGE/share/licenses/moltenvk-glslang/LICENSE.txt"
cp -p "$SPIRV_CROSS/LICENSE" "$STAGE/share/licenses/moltenvk-spirv-cross/LICENSE"
cp -p "$CEREAL/LICENSE" "$STAGE/share/licenses/moltenvk-cereal/LICENSE"
python3 - "$DROP/MoltenVK/icd/MoltenVK_icd.json" \
  "$STAGE/share/vulkan/icd.d/MoltenVK_icd.json" <<'PY'
import json, sys
src, out = sys.argv[1:]
with open(src) as f:
    manifest = json.load(f)
manifest["ICD"]["library_path"] = "../../../lib/libMoltenVK.dylib"
with open(out, "w") as f:
    json.dump(manifest, f, indent=4)
    f.write("\n")
PY

shasum -a 256 "$OUT/libMoltenVK.dylib" > "$OUT/SHA256SUMS"
ok "source-built MoltenVK staged ($(du -h "$OUT/libMoltenVK.dylib" | awk '{print $1}'))"
ok "geometryShader/shaderCullDistance compatibility source is included"
