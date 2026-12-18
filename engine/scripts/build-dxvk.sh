#!/usr/bin/env bash
# Reproducibly build the audited DXVK 1.10.3 source for i386 and x86_64 PE.
# Output: .build/renderer/dxvk/{i386,x86_64}-windows/*.dll

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1
SRC="$ROOT/sources/crossover-26.3.0/dxvk"
BUILD="$ROOT/.build"
WORK="$BUILD/work/dxvk"
OUT="$BUILD/renderer/dxvk"
TOOLS="$BUILD/host-tools"
PE_BIN="$BUILD/pe-bin"
PATCHES="dxvk-1.10.3-explicit-algorithm-include.patch dxvk-1.10.3-moltenvk-descriptor-pool-sizes.patch"
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)

die() { printf 'build-dxvk: %s\n' "$1" >&2; exit 1; }
ok()  { printf '  ok   %s\n' "$1"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --jobs) shift; JOBS=${1:-4} ;;
    -h|--help) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done

[ -f "$SRC/meson.build" ] || die "audited DXVK source is missing"
grep -q "version : 'v1.10.3'" "$SRC/meson.build" || die "DXVK source is not v1.10.3"
for patch_name in $PATCHES; do
  [ -f "$ROOT/patches/$patch_name" ] || die "patches/$patch_name is missing"
done
[ -x "$TOOLS/glslangValidator" ] || die "run: ./scripts/setup-deps.sh glslang-validator"
[ -x "$PE_BIN/i686-w64-mingw32-clang++" ] || die "run: ./scripts/setup-deps.sh llvm-mingw"
[ -x "$PE_BIN/x86_64-w64-mingw32-clang++" ] || die "run: ./scripts/setup-deps.sh llvm-mingw"
for tool in meson ninja patch file shasum; do
  command -v "$tool" >/dev/null 2>&1 || die "missing build tool: $tool"
done
export PATH="$TOOLS:$PE_BIN:$PATH"

remove_generated_dir() {
  case "${1:-}" in
    "$BUILD/work/dxvk"|"$BUILD/renderer/dxvk") rm -rf -- "$1" ;;
    *) die "refusing to remove unexpected path: ${1:-<empty>}" ;;
  esac
}

remove_generated_dir "$WORK"
remove_generated_dir "$OUT"
mkdir -p "$WORK" "$OUT/i386-windows" "$OUT/x86_64-windows"
cp -a "$SRC" "$WORK/src"
for patch_name in $PATCHES; do
  patch -d "$WORK/src" -p1 --forward <"$ROOT/patches/$patch_name" || die "patches/$patch_name does not apply"
done

build_arch() {
  local bits=$1 cross=$2 arch=$3 builddir="$WORK/build$1" install="$WORK/install$1"
  meson setup "$builddir" "$WORK/src" \
    --cross-file "$ROOT/config/$cross" \
    --buildtype release --prefix "$install" -Denable_tests=false \
    >"$BUILD/logs/dxvk$bits-configure.log" 2>&1 \
    || die "$bits-bit Meson configure failed; see .build/logs/dxvk$bits-configure.log"
  ninja -C "$builddir" -j "$JOBS" >"$BUILD/logs/dxvk$bits-build.log" 2>&1 \
    || die "$bits-bit build failed; see .build/logs/dxvk$bits-build.log"
  meson install -C "$builddir" >"$BUILD/logs/dxvk$bits-install.log" 2>&1 \
    || die "$bits-bit install failed; see .build/logs/dxvk$bits-install.log"
  cp "$install"/bin/*.dll "$OUT/$arch/" || die "$bits-bit DLL staging failed"
  ok "$bits-bit DXVK ($(find "$OUT/$arch" -name '*.dll' | wc -l | tr -d ' ') DLLs)"
}

mkdir -p "$BUILD/logs"
build_arch 32 meson-cross-dxvk-win32.txt i386-windows
build_arch 64 meson-cross-dxvk-win64.txt x86_64-windows
cp "$SRC/LICENSE" "$OUT/LICENSE"

for arch in i386 x86_64; do
  dir="$OUT/$arch-windows"
  expected='PE32 executable'
  [ "$arch" = x86_64 ] && expected='PE32+ executable'
  for dll in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do
    [ -f "$dir/$dll.dll" ] || die "$arch output is missing $dll.dll"
    file "$dir/$dll.dll" | grep -Fq "$expected" || die "$dir/$dll.dll has the wrong architecture"
    head -c 512 "$dir/$dll.dll" | strings | grep -c 'Wine builtin DLL' >/dev/null \
      && die "$dir/$dll.dll is builtin-marked; native prefix installation would fail"
    # A non-zero PE TimeDateStamp means the link embedded the wall clock and the
    # output is not reproducible. The cross files pass -Wl,--no-insert-timestamp;
    # this proves it took effect rather than trusting that it did.
    ts=$(python3 -c 'import struct,sys
f=open(sys.argv[1],"rb").read()
pe=struct.unpack_from("<I",f,0x3c)[0]
print(struct.unpack_from("<I",f,pe+8)[0])' "$dir/$dll.dll")
    [ "$ts" = 0 ] || die "$dir/$dll.dll has PE TimeDateStamp=$ts; the build is not reproducible"
  done
done

( cd "$OUT" && shasum -a 256 i386-windows/*.dll x86_64-windows/*.dll LICENSE ) >"$OUT/SHA256SUMS"
ok "renderer staged at .build/renderer/dxvk"
