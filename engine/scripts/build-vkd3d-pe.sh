#!/usr/bin/env bash
# Reproducibly build the audited standalone vkd3d 1.18 for x86_64 PE
# (docs/source-audit.md §5).
#
#   scripts/build-vkd3d-pe.sh [options]
#
#     --arch LIST      64 (default). 32 is not part of this milestone.
#     --jobs N         parallel compile jobs (default: number of cores)
#     --preflight      check the toolchain and inputs, build nothing
#     --list           report inputs and output state, build nothing
#     -h, --help       this message
#
# Output: .build/renderer/vkd3d/x86_64-windows/*.dll plus the matching SDK
# under .build/renderer/vkd3d/sdk/x86_64-windows (+ SHA256SUMS, PROVENANCE)
#
# What this is, and what it is not. This builds the *standalone* vkd3d project
# in sources/crossover-26.3.0/vkd3d with its own autotools build system, which
# produces three separately versioned PE DLLs — libvkd3d-1.dll,
# libvkd3d-shader-1.dll and libvkd3d-utils-1.dll. Wine's bundled copy under
# wine/libs/vkd3d is also labelled 1.18 but is a materially different source
# snapshot. Wine archives it into wined3d.dll; d3d12.dll reaches the API through
# Wine's re-exports. Swapping one for the other therefore changes source,
# build flags, CRT, LTO, symbol visibility and module boundary together. Nothing
# here may be described as an isolated static-versus-shared A/B.
#
# Nothing from an installed CrossOver or GameBeyond product is read or copied.
# The only sources are the audited drop and this repository's own toolchain.
#
# Milestone 1 is x86_64 alone: it is the cheap proof that the standalone build
# can be driven reproducibly at all. i386 doubles the build for no extra
# information at this stage, so --arch 32 is refused by name rather than
# silently ignored.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1

BUILD="$ROOT/.build"
SRC="$ROOT/sources/crossover-26.3.0/vkd3d"
DROP_MANIFEST="$ROOT/checksums/manifest.json"
DEPS_MANIFEST="$ROOT/checksums/deps.json"
WORK="$BUILD/work/vkd3d-pe"
OUT="$BUILD/renderer/vkd3d"
LOGS="$BUILD/logs"
STAGE="$BUILD/stage"
PE_BIN="$BUILD/pe-bin"
WINE_BUILD="$BUILD/wine-build"
WIDL="$WINE_BUILD/tools/widl/widl"
WINEBUILD="$WINE_BUILD/tools/winebuild/winebuild"
# The SPIR-V headers vkd3d's configure demands are not in Vulkan-Headers. The
# audited drop carries two identical-revision copies; this one is taken because
# it belongs to SPIRV-Cross, so no input of the standalone build comes from
# Wine's bundled vkd3d — which is the very thing it will be compared against.
SPIRV_DIR="$ROOT/sources/crossover-26.3.0/moltenvk/External/SPIRV-Cross"
TARGET=x86_64-w64-mingw32
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
ARCHS=64
MODE=build

VKD3D_DLLS="libvkd3d-1 libvkd3d-shader-1 libvkd3d-utils-1"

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
              64) ARCHS=64 ;;
              32|32,64|64,32|both)
                die "milestone 1 builds x86_64 only; i386 standalone vkd3d is not enabled yet" ;;
              *) die "--arch takes 64" ;;
            esac ;;
    --jobs) shift; JOBS=${1:-4} ;;
    --preflight) MODE=preflight ;;
    --list) MODE=list ;;
    -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
case "$JOBS" in ''|*[!0-9]*|0) die "--jobs takes a positive integer" ;; esac

remove_generated_dir() {
  case "${1:-}" in
    "$BUILD/work/vkd3d-pe"|"$BUILD/renderer/vkd3d") rm -rf -- "$1" ;;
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

sha_of()  { shasum -a 256 "$1" | cut -d' ' -f1; }
dep_version() { python3 -c 'import json,sys
m=json.load(open(sys.argv[1]))
print(next(d["version"] for d in m["downloads"] if d["id"]==sys.argv[2]))' \
  "$DEPS_MANIFEST" "$1" 2>/dev/null; }

# bison >= 3: Apple ships 2.3, which cannot build vkd3d-shader's grammars.
bison_bin() {
  local prefix b v
  prefix=$(brew --prefix bison 2>/dev/null || true)
  for b in "$prefix/bin/bison" "$(command -v bison 2>/dev/null || true)"; do
    [ -n "$b" ] && [ -x "$b" ] || continue
    v=$("$b" --version 2>/dev/null | head -1 | sed -E 's/.* ([0-9]+)\..*/\1/')
    case "$v" in ''|[0-2]) ;; *) printf '%s\n' "$b"; return 0 ;; esac
  done
  return 1
}

vulkan_header_version() {
  sed -n 's/^#define VK_HEADER_VERSION \([0-9]*\).*/\1/p' \
    "$STAGE/include/vulkan/vulkan_core.h" 2>/dev/null | head -1
}

# ---------------------------------------------------------------- preflight --

BISON=''
preflight() {
  local t v

  for t in autoreconf automake aclocal perl make file shasum python3 strings sed flex; do
    command -v "$t" >/dev/null 2>&1 || die "missing build tool: $t"
  done
  command -v glibtoolize >/dev/null 2>&1 || command -v libtoolize >/dev/null 2>&1 \
    || die "missing build tool: libtoolize — brew install libtool"
  [ -f /opt/homebrew/share/aclocal/pkg.m4 ] || [ -f /usr/local/share/aclocal/pkg.m4 ] \
    || die "pkg.m4 not found — vkd3d's configure.ac calls PKG_PROG_PKG_CONFIG; brew install pkg-config"
  perl -MJSON -e 1 >/dev/null 2>&1 \
    || die "perl module JSON not found — vkd3d generates its SPIR-V grammar header with it"
  BISON=$(bison_bin) || die "bison >= 3 not found; Apple ships 2.3 — brew install bison"
  ok "host build tools (autotools, perl+JSON, $("$BISON" --version | head -1))"

  [ -f "$SRC/configure.ac" ] || die "audited vkd3d source is missing at sources/crossover-26.3.0/vkd3d"
  grep -q 'AC_INIT(\[vkd3d\],\[1.18\])' "$SRC/configure.ac" \
    || die "sources/crossover-26.3.0/vkd3d is not vkd3d 1.18"
  ok "audited standalone vkd3d 1.18 source"

  [ -x "$PE_BIN/$TARGET-clang" ] || die "run: ./scripts/setup-deps.sh llvm-mingw"
  for t in ar ranlib dlltool strip objdump; do
    [ -x "$PE_BIN/$TARGET-$t" ] || die "$PE_BIN/$TARGET-$t is missing — run: ./scripts/setup-deps.sh llvm-mingw"
  done
  OBJDUMP="$PE_BIN/$TARGET-objdump"
  ok "pinned llvm-mingw PE driver ($("$PE_BIN/$TARGET-clang" --version | head -1))"

  v=$(vulkan_header_version)
  case "$v" in ''|*[!0-9]*) die "no staged Vulkan headers at .build/stage/include/vulkan — run: make deps" ;; esac
  [ "$v" -ge 228 ] || die "staged Vulkan headers are VK_HEADER_VERSION $v; vkd3d 1.18 requires >= 228"
  ok "staged Vulkan headers (VK_HEADER_VERSION $v)"

  for t in spirv.h GLSL.std.450.h; do
    [ -f "$SPIRV_DIR/$t" ] || die "$SPIRV_DIR/$t is missing from the audited drop"
  done
  grep -q 'SpvCapabilityDemoteToHelperInvocationEXT' "$SPIRV_DIR/spirv.h" \
    || die "$SPIRV_DIR/spirv.h predates SpvCapabilityDemoteToHelperInvocationEXT; vkd3d 1.18 requires it"
  ok "SPIR-V headers from the audited drop (SPIRV-Cross copy, not Wine's vkd3d)"

  # vkd3d generates its headers with widl, and Wine's is the one this repo
  # builds. llvm-mingw ships a widl too; it is deliberately not used, so that
  # the IDL half of the build matches the Wine tree the result runs under.
  [ -x "$WIDL" ] || die "$WIDL is missing — run: make build-wine"
  v=$("$WIDL" -V 2>/dev/null | sed -n 's/.* version \(.*\)/\1/p' | head -1)
  [ -n "$v" ] || die "$WIDL did not report a version"
  ok "Wine-built widl ($v)"

  [ -x "$WINEBUILD" ] || die "$WINEBUILD is missing — run: make build-wine"
  ok "Wine-built winebuild (builtin marking)"
}

# --------------------------------------------------------------------- list --

list_inputs() {
  local v
  say "inputs"
  [ -f "$SRC/configure.ac" ] && ok "vkd3d source  sources/crossover-26.3.0/vkd3d" \
    || note "vkd3d source  missing"
  [ -x "$PE_BIN/$TARGET-clang" ] && ok "PE driver     $TARGET-clang" \
    || note "PE driver     missing — ./scripts/setup-deps.sh llvm-mingw"
  v=$(vulkan_header_version)
  [ -n "$v" ] && ok "Vulkan hdrs   VK_HEADER_VERSION $v" \
    || note "Vulkan hdrs   missing — make deps"
  [ -f "$SPIRV_DIR/spirv.h" ] && ok "SPIR-V hdrs   audited drop (SPIRV-Cross)" \
    || note "SPIR-V hdrs   missing"
  [ -x "$WIDL" ] && ok "widl          ${WIDL#$ROOT/}" || note "widl          missing — make build-wine"
  [ -x "$WINEBUILD" ] && ok "winebuild     ${WINEBUILD#$ROOT/}" || note "winebuild     missing — make build-wine"
  say ""
  say "output  .build/renderer/vkd3d/x86_64-windows"
  if [ -f "$OUT/SHA256SUMS" ]; then
    ok "built ($(grep -c 'x86_64-windows/.*\.dll' "$OUT/SHA256SUMS" | tr -d ' ') DLLs)"
  else
    note "not built"
  fi
}

# ------------------------------------------------------------------ sources --

assemble_source() {
  remove_generated_dir "$WORK"
  mkdir -p "$WORK/include/vulkan"
  cp -a "$SRC" "$WORK/src" || die "cannot copy the audited vkd3d source"
  # One include root holding exactly the headers this build is allowed to see:
  # the staged Vulkan headers plus the drop's SPIR-V pair, at the paths
  # configure.ac probes for.
  cp -a "$STAGE/include/vulkan/." "$WORK/include/vulkan/" || die "cannot stage the Vulkan headers"
  [ -d "$STAGE/include/vk_video" ] && cp -a "$STAGE/include/vk_video" "$WORK/include/"
  cp "$SPIRV_DIR/spirv.h" "$SPIRV_DIR/GLSL.std.450.h" "$WORK/include/vulkan/" \
    || die "cannot stage the SPIR-V headers"
  ok "source and headers assembled under .build/work/vkd3d-pe"
}

bootstrap() {
  local libtoolize
  libtoolize=$(command -v glibtoolize 2>/dev/null || command -v libtoolize)
  rm -f "$LOGS/vkd3d-pe-bootstrap.log"
  run vkd3d-pe-bootstrap env \
    PATH="$(dirname "$BISON"):$PATH" \
    LIBTOOLIZE="$libtoolize" \
    ACLOCAL_PATH="/opt/homebrew/share/aclocal:/usr/local/share/aclocal${ACLOCAL_PATH:+:$ACLOCAL_PATH}" \
    sh -c "cd '$WORK/src' && ./autogen.sh"
  [ -x "$WORK/src/configure" ] || die "autogen.sh produced no configure script"
  ok "bootstrapped (autoreconf)"
}

# -------------------------------------------------------------------- build --

configure_build() {
  local install="$WORK/install64"
  mkdir -p "$WORK/build64"
  rm -f "$LOGS/vkd3d-pe-configure.log"
  # Every off switch below is explicit, with one forced exception. The host
  # integrations (ncurses, OpenGL, xcb) belong to the native demos and the
  # shader-runner console, none of which exists in a PE renderer; SPIRV-Tools
  # would add an unpinned link input. Defaults are not relied on: a default
  # that changes upstream would change what we ship without changing this file.
  #
  # Metal is the exception, and not by choice. vkd3d 1.18's configure.ac puts
  # AM_CONDITIONAL([am__fastdepOBJC], [false]) *inside* the Metal probe's
  # failure branch, so --without-metal skips the probe and leaves that
  # conditional undefined — configure then aborts with
  #   error: conditional "am__fastdepOBJC" was never defined
  # and no build is possible. The probe must therefore be allowed to run. It
  # preprocesses #include <Metal/Metal.h> with the *PE* compiler, which has no
  # macOS frameworks on its include path, so it resolves to no on this target.
  # That outcome is asserted below rather than assumed, in the summary and in
  # config.h alike, so a Metal-enabled build would fail here rather than ship.
  run vkd3d-pe-configure env \
    PATH="$PE_BIN:$(dirname "$BISON"):$PATH" \
    sh -c "cd '$WORK/build64' && ../src/configure \
      --host=$TARGET \
      --prefix='$install' \
      --disable-static --enable-shared \
      --disable-tests --disable-demos --disable-doxygen-doc \
      --without-ncurses --without-opengl --without-xcb \
      --without-spirv-tools \
      CC='$PE_BIN/$TARGET-clang' \
      WIDL='$WIDL' \
      BISON='$BISON' \
      SONAME_LIBVULKAN=vulkan-1.dll \
      CPPFLAGS='-I$WORK/include' \
      LDFLAGS='-Wl,--no-insert-timestamp'"
  ok "configured for $TARGET"
}

# The configure summary is the only place vkd3d states what it turned off. A
# missing widl or a quietly re-enabled option would still produce a build, so
# the summary is asserted rather than read by a human.
assert_configuration() {
  local log="$LOGS/vkd3d-pe-configure.log" want
  grep -q '^  widl: ' "$log" || die "configure printed no widl line; the summary format changed"
  grep -Fqx "  widl: $WIDL" "$log" \
    || die "configure did not take our Wine-built widl: $(grep -m1 '^  widl:' "$log")"
  for want in "Have Metal: no" "Have ncurses: no" "Have OpenGL: no" \
              "Have SPIRV-Tools: no" "Have xcb: no" \
              "Building demos: no" "Building tests: no" "Building documentation: no"; do
    grep -q "^  $want\$" "$log" || die "configure summary is not '$want' — see .build/logs/vkd3d-pe-configure.log"
  done
  grep -q '^#define SONAME_LIBVULKAN "vulkan-1.dll"' "$WORK/build64/include/config.h" \
    || die "config.h does not name vulkan-1.dll as the Vulkan soname"
  for want in HAVE_METAL HAVE_NCURSES HAVE_OPENGL HAVE_SPIRV_TOOLS HAVE_XCB; do
    grep -q "^#define $want " "$WORK/build64/include/config.h" \
      && die "config.h defines $want; a host integration was not disabled"
  done
  ok "configuration asserted: our widl, no tests, no demos, no host integrations"
}

compile() {
  rm -f "$LOGS/vkd3d-pe-build.log" "$LOGS/vkd3d-pe-install.log"
  run vkd3d-pe-build env PATH="$PE_BIN:$(dirname "$BISON"):$PATH" \
    make -C "$WORK/build64" -j "$JOBS"
  run vkd3d-pe-install env PATH="$PE_BIN:$(dirname "$BISON"):$PATH" \
    make -C "$WORK/build64" install
  ok "built and installed into .build/work/vkd3d-pe/install64"
}

stage_output() {
  local dll found staged lib headers
  mkdir -p "$OUT/x86_64-windows"
  found=0
  for dll in $VKD3D_DLLS; do
    if [ -f "$WORK/install64/bin/$dll.dll" ]; then
      cp "$WORK/install64/bin/$dll.dll" "$OUT/x86_64-windows/$dll.dll" \
        || die "cannot stage $dll.dll"
      found=$((found+1))
    else
      die "the build produced no $dll.dll — see .build/logs/vkd3d-pe-build.log"
    fi
  done
  [ "$found" -eq 3 ] || die "expected 3 vkd3d DLLs, staged $found"
  # The install prefix also holds vkd3d-compiler.exe and vkd3d-dxbc.exe, which
  # are host-side developer programs and not part of a renderer payload. The
  # staged directory is therefore asserted to hold exactly the three DLLs, so
  # a wider copy or a new upstream library cannot arrive unnoticed.
  staged=$(cd "$OUT/x86_64-windows" && ls -A | LC_ALL=C sort | tr '\n' ' ')
  [ "$staged" = "libvkd3d-1.dll libvkd3d-shader-1.dll libvkd3d-utils-1.dll " ] \
    || die "staged output is not exactly the three intended DLLs: $staged"
  cp "$SRC/LICENSE" "$OUT/LICENSE" || die "cannot stage the vkd3d LICENSE"
  [ -s "$OUT/LICENSE" ] || die "the staged vkd3d LICENSE is empty"

  # Wine's external-vkd3d configure probe and wined3d link need the generated
  # headers and import libraries. Keep them in a separate SDK directory so the
  # runtime payload remains exactly three DLLs. This milestone is x86_64-only;
  # consumers must not use these import libraries for an i386 module.
  mkdir -p "$OUT/sdk/x86_64-windows/include" "$OUT/sdk/x86_64-windows/lib"
  cp -a "$WORK/install64/include/vkd3d" "$OUT/sdk/x86_64-windows/include/" \
    || die "cannot stage the generated vkd3d headers"
  for lib in libvkd3d.dll.a libvkd3d-shader.dll.a libvkd3d-utils.dll.a; do
    cp "$WORK/install64/lib/$lib" "$OUT/sdk/x86_64-windows/lib/$lib" \
      || die "cannot stage $lib"
  done
  staged=$(cd "$OUT/sdk/x86_64-windows/lib" && ls -A | LC_ALL=C sort | tr '\n' ' ')
  [ "$staged" = "libvkd3d-shader.dll.a libvkd3d-utils.dll.a libvkd3d.dll.a " ] \
    || die "SDK library output is not exactly the three intended import libraries: $staged"
  headers=$(find "$OUT/sdk/x86_64-windows/include/vkd3d" -maxdepth 1 -type f -name '*.h' | wc -l | tr -d ' ')
  [ "$headers" -eq 15 ] || die "SDK has $headers headers; expected the 15 generated vkd3d headers"
  ok "staged $found PE DLLs, x86_64 SDK, and the upstream LICENSE"
}

# ------------------------------------------------------------------- verify --

pe_timestamp() {
  python3 -c 'import struct,sys
f=open(sys.argv[1],"rb").read()
pe=struct.unpack_from("<I",f,0x3c)[0]
print(struct.unpack_from("<I",f,pe+8)[0])' "$1"
}

builtin_marked() { head -c 512 "$1" | strings | grep -q 'Wine builtin DLL'; }

mark_builtin() {
  local dll
  for dll in $VKD3D_DLLS; do
    "$WINEBUILD" --builtin "$OUT/x86_64-windows/$dll.dll" \
      || die "winebuild --builtin failed on $dll.dll"
    builtin_marked "$OUT/x86_64-windows/$dll.dll" \
      || die "$dll.dll is still not builtin-marked after winebuild --builtin"
  done
  ok "builtin-marked with our own winebuild"
}

verify_pe() {
  local dll path ts
  for dll in $VKD3D_DLLS; do
    path="$OUT/x86_64-windows/$dll.dll"
    file "$path" | grep -Fq 'PE32+ executable' || die "$dll.dll is not a PE32+ image"
    file "$path" | grep -Fq 'x86-64' || die "$dll.dll is not x86-64"
    ts=$(pe_timestamp "$path")
    [ "$ts" = 0 ] || die "$dll.dll has PE TimeDateStamp=$ts; the build is not reproducible"
    [ -s "$path" ] || die "$dll.dll is empty"
  done
  ok "PE32+ x86-64, zero timestamps, builtin-marked"
}

# The three DLLs must be the vkd3d API, not merely three well-formed PE files.
# Exports are checked by identity, and the import set is closed: each DLL may
# name only its two siblings, the UCRT stub DLLs, KERNEL32 and ole32. That last
# list is the ucrt claim in PROVENANCE.txt made falsifiable — a msvcrt.dll
# import, or a stray libwinpthread/libgcc runtime, fails here instead of
# becoming a silent difference against Wine's bundled vkd3d.
OBJDUMP=""

exports_of() {
  "$OBJDUMP" -p "$1" | sed -n '/Ordinal      RVA  Name/,/^$/p' \
    | sed -n 's/^ *[0-9][0-9]* *0x[0-9a-f]* *//p'
}
imports_of() { "$OBJDUMP" -p "$1" | sed -n 's/^[[:space:]]*DLL Name: //p'; }
export_dll_name() { "$OBJDUMP" -p "$1" | sed -n 's/^ DLL name: //p' | head -1; }

# dll -> the exports that must be present, and the siblings it must import
sentinel_exports() {
  case "$1" in
    libvkd3d-1)        echo "vkd3d_create_device vkd3d_create_instance vkd3d_serialize_root_signature" ;;
    libvkd3d-shader-1) echo "vkd3d_shader_compile vkd3d_shader_get_version vkd3d_shader_parse_dxbc" ;;
    libvkd3d-utils-1)  echo "D3D12CreateDevice D3D12SerializeRootSignature D3DCompile" ;;
  esac
}
sibling_imports() {
  case "$1" in
    libvkd3d-1)        echo "libvkd3d-shader-1.dll" ;;
    libvkd3d-shader-1) echo "" ;;
    libvkd3d-utils-1)  echo "libvkd3d-1.dll libvkd3d-shader-1.dll" ;;
  esac
}

verify_symbols() {
  local dll path sym imp want got n
  for dll in $VKD3D_DLLS; do
    path="$OUT/x86_64-windows/$dll.dll"

    got=$(export_dll_name "$path")
    [ "$got" = "$dll.dll" ] \
      || die "$dll.dll declares export DLL name '$got'; the module identity does not match the file"

    n=$(exports_of "$path" | grep -c .)
    [ "$n" -ge 20 ] || die "$dll.dll exports only $n names; the version script or -fvisibility=hidden ate the API"
    for sym in $(sentinel_exports "$dll"); do
      exports_of "$path" | grep -Fqx "$sym" || die "$dll.dll does not export $sym"
    done

    for want in $(sibling_imports "$dll"); do
      imports_of "$path" | grep -Fqx "$want" \
        || die "$dll.dll does not import $want; the three DLLs are not linked as upstream builds them"
    done

    while read -r imp; do
      [ -n "$imp" ] || continue
      case "$imp" in
        libvkd3d-1.dll|libvkd3d-shader-1.dll|libvkd3d-utils-1.dll) ;;
        api-ms-win-crt-*.dll|KERNEL32.dll|ole32.dll) ;;
        msvcrt.dll) die "$dll.dll imports msvcrt.dll; this build must be ucrt-only" ;;
        *) die "$dll.dll imports an unexpected module: $imp" ;;
      esac
    done <<EOF
$(imports_of "$path")
EOF
  done
  for path in "$OUT"/sdk/x86_64-windows/lib/*.dll.a; do
    "$OBJDUMP" -f "$path" | grep -c 'file format pe-x86-64' >/dev/null \
      || die "${path#$OUT/} is not an x86_64 PE import library"
  done
  for path in vkd3d.h vkd3d_shader.h vkd3d_utils.h; do
    [ -s "$OUT/sdk/x86_64-windows/include/vkd3d/$path" ] \
      || die "SDK is missing generated header $path"
  done
  ok "exports and imports asserted: vkd3d API present, ucrt-only, no foreign module"
  ok "SDK import libraries and generated headers are x86_64-ready"
}

# ------------------------------------------------------------ provenance --

emit_provenance() {
  local digest drop lto cflags vk clang_v mingw_v widl_v dll
  # A digest over exactly the inputs that are compiled, so a change to the
  # source tree invalidates the recorded identity even though the drop archive
  # hash cannot.
  digest=$( ( cd "$SRC" && find include libs m4 configure.ac Makefile.am autogen.sh -type f \
              | LC_ALL=C sort | tr '\n' '\0' | xargs -0 shasum -a 256 ) | shasum -a 256 | cut -d' ' -f1 )
  drop=$(python3 -c 'import json,sys
m=json.load(open(sys.argv[1]))
print(next(a["sha256"] for a in m["artifacts"] if a["id"]==sys.argv[2]))' \
    "$DROP_MANIFEST" crossover-sources-26.3.0 2>/dev/null)
  [ -n "$drop" ] || die "checksums/manifest.json does not pin crossover-sources-26.3.0"
  cflags=$(sed -n 's/^VKD3D_CFLAGS = //p' "$WORK/build64/Makefile" | head -1)
  case "$cflags" in
    *-flto*) lto="enabled ($(printf '%s\n' "$cflags" | tr ' ' '\n' | grep -m1 -- '-flto'))" ;;
    *) lto="disabled (the compiler rejected -flto=auto in VKD3D_CHECK_CFLAGS)" ;;
  esac
  vk=$(vulkan_header_version)
  clang_v=$("$PE_BIN/$TARGET-clang" --version | head -1)
  mingw_v=$(dep_version llvm-mingw)
  widl_v=$("$WIDL" -V 2>/dev/null | sed -n 's/.* version \(.*\)/\1/p' | head -1)

  {
    echo "component: vkd3d (standalone autotools build)"
    echo "version: 1.18"
    echo "source_tree: sources/crossover-26.3.0/vkd3d"
    echo "source_drop_sha256: $drop"
    echo "source_input_digest_sha256: $digest"
    echo "differs_from_wine_bundled: yes — wine/libs/vkd3d is a distinct source snapshot"
    echo "  also labelled 1.18. Wine archives it into wined3d.dll; d3d12.dll reaches"
    echo "  that API through Wine's re-exports. This build produces three shared PE"
    echo "  DLLs. Source, build flags, CRT, LTO and linkage all move together, so this"
    echo "  must not be reported as a linkage-only difference."
    echo "arch: x86_64 (PE32+)"
    echo "target_triplet: $TARGET"
    echo "toolchain: llvm-mingw $mingw_v ($clang_v)"
    echo "crt: ucrt (llvm-mingw ucrt distribution; no msvcrt fallback)"
    echo "lto: $lto"
    echo "vkd3d_cflags: $cflags"
    echo "ldflags: -Wl,--no-insert-timestamp"
    echo "vulkan_headers: .build/stage/include (VK_HEADER_VERSION $vk, vulkan-headers $(dep_version vulkan-headers))"
    echo "spirv_header: ${SPIRV_DIR#$ROOT/}/spirv.h sha256=$(sha_of "$SPIRV_DIR/spirv.h")"
    echo "glsl450_header: ${SPIRV_DIR#$ROOT/}/GLSL.std.450.h sha256=$(sha_of "$SPIRV_DIR/GLSL.std.450.h")"
    echo "soname_libvulkan: vulkan-1.dll (declared, not probed: a PE cross build cannot dlopen the host loader)"
    echo "widl: Wine $widl_v (.build/wine-build/tools/widl/widl)"
    echo "winebuild: .build/wine-build/tools/winebuild/winebuild --builtin"
    echo "disabled: tests, demos, documentation, Metal, ncurses, OpenGL, xcb, SPIRV-Tools"
    echo "pe_timedatestamp: 0 (asserted per DLL)"
    echo "builtin_marked: yes (asserted per DLL)"
    for dll in $VKD3D_DLLS; do
      echo "output: x86_64-windows/$dll.dll sha256=$(sha_of "$OUT/x86_64-windows/$dll.dll") exports=$(exports_of "$OUT/x86_64-windows/$dll.dll" | grep -c .) imports=$(imports_of "$OUT/x86_64-windows/$dll.dll" | tr '\n' ',' | sed 's/,$//')"
    done
    echo "sdk: sdk/x86_64-windows — 15 generated headers, 3 x86_64 PE import libraries"
    echo "sdk_scope: x86_64 only; never use these import libraries for i386 Wine modules"
  } >"$OUT/PROVENANCE.txt"

  ( cd "$OUT" && find x86_64-windows sdk/x86_64-windows -type f | LC_ALL=C sort \
      | tr '\n' '\0' | xargs -0 shasum -a 256; \
    shasum -a 256 LICENSE PROVENANCE.txt ) >"$OUT/SHA256SUMS" \
    || die "cannot write SHA256SUMS"
  ok "provenance and checksums written"
}

# --------------------------------------------------------------------- main --

say "GameBeyond Engine — standalone vkd3d 1.18 for PE"
say "  source  sources/crossover-26.3.0/vkd3d (audited drop, standalone autotools build)"
say "  scope   x86_64 only; not Wine's bundled libs/vkd3d — see the header of this script"
say "  output  .build/renderer/vkd3d"

if [ "$MODE" = list ]; then
  say ""
  list_inputs
  exit 0
fi

step "preflight"
preflight
if [ "$MODE" = preflight ]; then
  say ""
  say "preflight only: nothing was built"
  exit 0
fi

step "sources"
assemble_source
bootstrap

step "x86_64"
remove_generated_dir "$OUT"
mkdir -p "$OUT" "$LOGS"
configure_build
assert_configuration
compile
stage_output

step "verify"
mark_builtin
verify_pe
verify_symbols
emit_provenance
ok "standalone vkd3d staged at .build/renderer/vkd3d"
