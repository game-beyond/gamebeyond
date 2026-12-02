#!/usr/bin/env bash
# Reproducibly build upstream DXMT v0.74 for i386 and x86_64 PE plus its
# x86_64 unix half.
#
#   scripts/build-dxmt.sh [options]
#
#     --arch LIST      32,64 (default: both; 64 is built first — see below)
#     --jobs N         parallel compile jobs (default: number of cores)
#     --preflight      check the toolchain and inputs, build nothing
#     -h, --help       this message
#
# Output: .build/renderer/dxmt/{i386,x86_64}-windows/*.dll
#         .build/renderer/dxmt/x86_64-unix/winemetal.so
#
# The version is pinned at upstream tag v0.74 because that is the version the
# audited CrossOver 26.3 payload reports (docs/source-audit.md §4), so anything
# measured against it is the same code. The GitHub tag archive omits submodule
# contents, so include/native/directx is fetched separately at the exact commit
# dxmt pins; both are SHA-256 pinned in checksums/deps.json.
#
# DXMT is D3D10 and D3D11 only. It has no D3D9 and no D3D12 front end.
#
# Two halves, and why the order matters:
#
#   * the PE half (d3d11, d3d10core, dxgi, winemetal.dll) is cross-compiled
#     with the pinned llvm-mingw, for both bitnesses;
#   * the unix half (winemetal.so) is native x86_64 Mach-O and contains
#     airconv, which translates DXBC to AIR. Upstream builds it only for
#     64-bit hosts, so a 32-bit application's winemetal.dll is a thunk into
#     the 64-bit unix library through Wine's WoW64 path. 64-bit is therefore
#     built first: it is what produces the .so that 32-bit needs.
#
# AIR is LLVM 15 bitcode, so airconv links a static LLVM of exactly major 15,
# built x86_64 by scripts/setup-deps.sh llvm15-darwin. The arm64 Homebrew LLVM
# on this host is the wrong version and the wrong architecture, and is never
# used.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)

BUILD="$ROOT/.build"
DEPS="$ROOT/.cache/deps"
MANIFEST="$ROOT/checksums/deps.json"
WORK="$BUILD/work/dxmt"
OUT="$BUILD/renderer/dxmt"
LOGS="$BUILD/logs"
PE_BIN="$BUILD/pe-bin"
WINE_BUILD="$BUILD/wine-build"
LLVM15_DIR="$ROOT/toolchains/llvm15-x86_64-darwin"
PATCHES="dxmt-0.74-explicit-functional-include.patch dxmt-0.74-explicit-iterator-include.patch
         dxmt-0.74-metal-toolchain-27-atomic-flags.patch"
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
ARCHS="64 32"
PREFLIGHT_ONLY=0

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
say()  { printf '%s\n' "$*"; }
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
note() { printf '  %s..%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 1; }
step() { printf '\n%s==>%s %s\n' "$GRN" "$OFF" "$1"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --arch) shift
            case "${1:-}" in
              32) ARCHS=32 ;;
              64) ARCHS=64 ;;
              32,64|64,32|both) ARCHS="64 32" ;;
              *) die "--arch takes 32, 64 or 32,64" ;;
            esac ;;
    --jobs) shift; JOBS=${1:-4} ;;
    --preflight) PREFLIGHT_ONLY=1 ;;
    -h|--help) sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
case "$JOBS" in ''|*[!0-9]*|0) die "--jobs takes a positive integer" ;; esac
[ "$ARCHS" != 32 ] || die "--arch 32 cannot stand alone: its PE thunk requires the 64-bit unix half; use --arch 32,64"

. "$ROOT/scripts/lib/fetch-dep.sh"

remove_generated_dir() {
  case "${1:-}" in
    "$BUILD/work/dxmt"|"$BUILD/renderer/dxmt") rm -rf -- "$1" ;;
    *) die "refusing to remove unexpected path: ${1:-<empty>}" ;;
  esac
}

# run <id> <command...> — logs to .build/logs/<id>.log, fails loudly
run() {
  local id=$1; shift
  mkdir -p "$LOGS"
  if ! "$@" >>"$LOGS/$id.log" 2>&1; then
    printf '  %sFAIL%s %s — last 40 log lines:\n' "$RED" "$OFF" "$id" >&2
    tail -40 "$LOGS/$id.log" | sed 's/^/       /' >&2
    printf '       full log: .build/logs/%s.log\n' "$id" >&2
    exit 1
  fi
}

# ---------------------------------------------------------------- preflight --

preflight() {
  local t major archs

  for t in meson ninja xxd patch file shasum lipo otool nm python3; do
    command -v "$t" >/dev/null 2>&1 || die "missing build tool: $t"
  done
  for t in $PATCHES; do
    [ -f "$ROOT/patches/$t" ] || die "missing patches/$t"
  done

  [ -x "$PE_BIN/i686-w64-mingw32-gcc" ]   || die "run: ./scripts/setup-deps.sh llvm-mingw"
  [ -x "$PE_BIN/x86_64-w64-mingw32-gcc" ] || die "run: ./scripts/setup-deps.sh llvm-mingw"
  ok "pinned llvm-mingw PE drivers"

  # The Metal shader compiler. DXMT compiles four .metal sources to AIR at
  # build time (airconv's tessellation/msad/samplepos helpers and dxmt's own
  # command shaders) through `xcrun -sdk macosx metal`. That compiler ships
  # with Xcode's Metal toolchain, not with the Command Line Tools, so this is
  # checked up front rather than three minutes into a compile.
  if ! xcrun --sdk macosx -f metal >/dev/null 2>&1; then
    die "the Metal shader compiler is not installed on this host.

       DXMT's meson.build compiles src/airconv/shaders/*.metal and
       src/dxmt/dxmt_command.metal with 'xcrun -sdk macosx metal', and embeds
       the resulting AIR in the renderer. There is no source-built substitute:
       Apple ships no open Metal front end, and shipping prebuilt AIR would
       break the from-source rule this project builds under.

       This host has Command Line Tools only ($(xcode-select -p)).
       The compiler comes with Xcode, or with Xcode's separately downloaded
       Metal toolchain component. Until one is present DXMT cannot be built
       here; see docs/building.md."
  fi
  # Xcode 26 ships `metal` as a stub until the Metal Toolchain component is
  # downloaded, so finding it proves nothing: compile a trivial shader.
  t=$(mktemp -d)
  printf 'kernel void k() {}\n' >"$t/probe.metal"
  if ! xcrun --sdk macosx metal -c "$t/probe.metal" -o "$t/probe.air" >/dev/null 2>&1; then
    rm -rf -- "$t"
    die "the Metal shader compiler is present but cannot compile.
       Xcode installs it without its toolchain; fetch that with:
         xcodebuild -downloadComponent MetalToolchain"
  fi
  rm -rf -- "$t"
  ok "Metal shader compiler ($(xcrun --sdk macosx -f metal))"

  [ -d "$LLVM15_DIR" ] || die "LLVM 15 is not built — run: ./scripts/setup-deps.sh llvm15-darwin"
  [ -f "$LLVM15_DIR/LICENSE.TXT" ] || die "LLVM 15 licence is missing — rebuild: make build-llvm15"
  major=$(sed -n 's/^#define LLVM_VERSION_MAJOR \([0-9]*\).*/\1/p' \
            "$LLVM15_DIR/include/llvm/Config/llvm-config.h" 2>/dev/null)
  [ "$major" = 15 ] || die "toolchains/llvm15-x86_64-darwin reports LLVM major '${major:-none}'; DXMT requires exactly 15"
  archs=$(lipo -archs "$LLVM15_DIR/lib/libLLVMCore.a" 2>/dev/null)
  [ "$archs" = x86_64 ] || die "the staged LLVM is '$archs', but the engine's unix side is x86_64"
  ok "LLVM 15 ($archs, no code-generation backend)"

  # winemetal.so links directly against this build tree's winemac.so and
  # ntdll.so, and the PE half links winecrt0/ntdll/dbghelp import libraries
  # from it. An installed engine would work too, but the build tree is what
  # this repo produces and keeps.
  for t in dlls/winemac.drv/winemac.so dlls/ntdll/ntdll.so tools/winebuild/winebuild; do
    [ -e "$WINE_BUILD/$t" ] || die "$WINE_BUILD/$t is missing — run: make build-wine"
  done
  for t in x86_64-windows i386-windows; do
    [ -f "$WINE_BUILD/dlls/ntdll/$t/libntdll.a" ] \
      || die "$WINE_BUILD/dlls/ntdll/$t/libntdll.a is missing — run: make build-wine"
  done
  archs=$(lipo -archs "$WINE_BUILD/dlls/winemac.drv/winemac.so" 2>/dev/null)
  [ "$archs" = x86_64 ] || die "winemac.so is '$archs', expected x86_64"
  ok "Wine build tree (winemac.so, ntdll.so, winebuild)"
}

# ------------------------------------------------------------------ sources --

assemble_source() {
  local dxmt hdrs
  dxmt=$(fetch dxmt-source) || exit 1
  hdrs=$(fetch dxmt-directx-headers) || exit 1
  remove_generated_dir "$WORK"
  mkdir -p "$WORK/src"
  tar xzf "$dxmt" -C "$WORK/src" --strip-components=1 || die "cannot unpack the DXMT archive"
  grep -q "3Shain/dxmt" "$WORK/src/configure.sh" || die "the unpacked tree is not DXMT"
  mkdir -p "$WORK/src/include/native/directx"
  tar xzf "$hdrs" -C "$WORK/src/include/native/directx" --strip-components=1 \
    || die "cannot unpack the DirectX headers submodule"
  [ -f "$WORK/src/include/native/directx/d3d11.h" ] \
    || die "the submodule tarball did not provide include/native/directx/d3d11.h"
  for t in $PATCHES; do
    patch -d "$WORK/src" -p1 --forward <"$ROOT/patches/$t" \
      || die "the DXMT patch $t failed"
  done
  ok "DXMT v0.74 source assembled with its pinned submodule and patches"
}

# -------------------------------------------------------------------- build --

# build_arch <32|64>
build_arch() {
  local bits=$1 cross arch sysdir builddir install
  if [ "$bits" = 32 ]; then cross=meson-cross-dxmt-win32.txt; arch=i386; sysdir=syswow64
  else                      cross=meson-cross-dxmt-win64.txt; arch=x86_64; sysdir=system32; fi
  builddir="$WORK/build$bits"; install="$WORK/install$bits"

  # explicit flags rather than lib/build-path-map.sh: this build also runs
  # Apple's metal compiler, which is a clang and would receive them too.
  case "$ROOT" in
    *[[:space:]\'\"]*) die "the checkout path holds a space or a quote, which compiler flags cannot carry" ;;
  esac
  { printf '[built-in options]\n'
    for t in c cpp objc objcpp; do
      printf "%s_args = ['-ffile-prefix-map=%s=.', '-fno-file-reproducible']\n" "$t" "$ROOT"
    done
  } >"$WORK/path-map.txt"

  rm -f "$LOGS/dxmt$bits-configure.log" "$LOGS/dxmt$bits-build.log" "$LOGS/dxmt$bits-install.log"
  # -Dwine_builtin_dll=false is what makes this payload installable the
  # ordinary way. A builtin-marked DLL cannot be loaded from a prefix's
  # system32 with a native override, which is exactly why neither product's
  # shipped renderer can be selected in the M5 matrix (§4).
  run "dxmt$bits-configure" \
    env PATH="$PE_BIN:$PATH" \
    meson setup "$builddir" "$WORK/src" \
      --cross-file "$ROOT/config/$cross" --cross-file "$WORK/path-map.txt" \
      --native-file "$ROOT/config/meson-native-dxmt-x86_64-macos.txt" \
      --native-file "$WORK/path-map.txt" \
      --buildtype release --prefix "$install" \
      -Dnative_llvm_path="$LLVM15_DIR" \
      -Dwine_build_path="$WINE_BUILD" \
      -Dwine_builtin_dll=false \
      -Denable_nvapi=false -Denable_nvngx=false -Denable_tests=false
  run "dxmt$bits-build"   env PATH="$PE_BIN:$PATH" ninja -C "$builddir" -j "$JOBS"
  run "dxmt$bits-install" env PATH="$PE_BIN:$PATH" meson install -C "$builddir"

  mkdir -p "$OUT/$arch-windows"
  cp "$install/$sysdir"/*.dll "$OUT/$arch-windows/" 2>/dev/null \
    || die "$bits-bit build produced no DLL in $install/$sysdir"
  # winemetal.dll is installed to the builtin directory whatever
  # wine_builtin_dll says, because upstream always runs `winebuild --builtin`
  # over it: it is a Wine unix-library thunk, not an application-visible DLL,
  # and it is loaded from the engine's dll path rather than from a prefix.
  cp "$install/$arch-windows/winemetal.dll" "$OUT/$arch-windows/winemetal.dll" \
    || die "$bits-bit build produced no winemetal.dll"
  if [ "$bits" = 64 ]; then
    mkdir -p "$OUT/x86_64-unix"
    cp "$install/x86_64-unix/winemetal.so" "$OUT/x86_64-unix/winemetal.so" \
      || die "the 64-bit build produced no winemetal.so"
  fi
  ok "$bits-bit DXMT ($(find "$OUT/$arch-windows" -name '*.dll' | wc -l | tr -d ' ') DLLs)"
}

# ------------------------------------------------------------------- verify --

# pe_timestamp <file> — a non-zero PE TimeDateStamp means the link embedded the
# wall clock and the output is not reproducible.
pe_timestamp() {
  python3 -c 'import struct,sys
f=open(sys.argv[1],"rb").read()
pe=struct.unpack_from("<I",f,0x3c)[0]
print(struct.unpack_from("<I",f,pe+8)[0])' "$1"
}

builtin_marked() { head -c 512 "$1" | strings | grep -q 'Wine builtin DLL'; }

verify_pe() {
  local bits=$1 arch expected dir dll ts
  arch=x86_64; expected='PE32+ executable'
  [ "$bits" = 32 ] && { arch=i386; expected='PE32 executable'; }
  dir="$OUT/$arch-windows"

  for dll in d3d11 d3d10core dxgi winemetal; do
    [ -f "$dir/$dll.dll" ] || die "$arch output is missing $dll.dll"
    file "$dir/$dll.dll" | grep -Fq "$expected" || die "$dir/$dll.dll has the wrong architecture"
    ts=$(pe_timestamp "$dir/$dll.dll")
    [ "$ts" = 0 ] || die "$dir/$dll.dll has PE TimeDateStamp=$ts; the build is not reproducible"
  done
  # The application-visible front ends must NOT be builtin-marked, or a native
  # override in a scratch prefix fails with c0000135. winemetal.dll must be,
  # because Wine only binds a unix library to a builtin image.
  for dll in d3d11 d3d10core dxgi; do
    builtin_marked "$dir/$dll.dll" \
      && die "$dir/$dll.dll is builtin-marked; a native prefix installation would fail"
  done
  builtin_marked "$dir/winemetal.dll" \
    || die "$dir/winemetal.dll is not builtin-marked; Wine would not bind its unix library"
  ok "$arch PE payload: $expected, zero timestamps, correct builtin marking"
}

verify_unix() {
  local so="$OUT/x86_64-unix/winemetal.so" archs name
  [ -f "$so" ] || die "winemetal.so was not staged"
  archs=$(lipo -archs "$so")
  [ "$archs" = x86_64 ] || die "winemetal.so is '$archs', expected x86_64 alone"
  name=$(otool -D "$so" | tail -1)
  [ "$name" = "@rpath/winemetal.so" ] \
    || die "winemetal.so install name is '$name', expected @rpath/winemetal.so"
  if otool -L "$so" | tail -n +2 \
       | grep -qE '/opt/homebrew|/usr/local|/Applications/CrossOver|D3DMetal|libd3dshared'; then
    die "winemetal.so links a host, Homebrew or reference-product path"
  fi
  nm -gU "$so" 2>/dev/null | grep -q '___wine_unix_call_funcs' \
    || die "winemetal.so does not export __wine_unix_call_funcs"
  ok "winemetal.so: x86_64, @rpath install name, no host or product linkage"
}

# --------------------------------------------------------------------- main --

say "GameBeyond Engine — DXMT v0.74 renderer"
say "  source  upstream 3Shain/dxmt v0.74 (pinned in checksums/deps.json)"
say "  scope   D3D10 and D3D11 only; no D3D9, no D3D12"
say "  output  .build/renderer/dxmt"

step "preflight"
preflight
if [ "$PREFLIGHT_ONLY" -eq 1 ]; then
  say ""
  say "preflight only: nothing was built"
  exit 0
fi

step "sources"
assemble_source

remove_generated_dir "$OUT"
mkdir -p "$OUT" "$LOGS"
for bits in $ARCHS; do
  step "${bits}-bit"
  build_arch "$bits"
done

step "verify"
for bits in $ARCHS; do verify_pe "$bits"; done
case " $ARCHS " in *" 64 "*) verify_unix ;; *) note "winemetal.so not verified: 64-bit was not built" ;; esac

cp "$WORK/src/LICENSE" "$OUT/LICENSE" || die "cannot stage the DXMT LICENSE"
cp "$WORK/src/include/native/directx/COPYING.MinGW-w64.txt" "$OUT/LICENSE.mingw-directx-headers" \
  || die "cannot stage the DirectX headers licence"
cp "$LLVM15_DIR/LICENSE.TXT" "$OUT/LICENSE.llvm" || die "cannot stage the statically linked LLVM licence"
( cd "$OUT" && shasum -a 256 */*.dll */*.so LICENSE LICENSE.mingw-directx-headers LICENSE.llvm ) >"$OUT/SHA256SUMS"
ok "renderer staged at .build/renderer/dxmt"
