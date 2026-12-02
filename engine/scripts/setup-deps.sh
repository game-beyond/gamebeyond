#!/usr/bin/env bash
# Builds the project-local x86_64 host dependencies Wine's configure needs.
#
# Everything downloaded is pinned by version and SHA-256 in checksums/deps.json;
# an archive that does not match its hash is never used. Everything built lands
# in the git-ignored staged prefix .build/stage, never in a system or Homebrew
# location.
#
# Architecture rule: the engine's unix side is x86_64
# Mach-O under Rosetta 2, so every library here is a cross build. The arm64
# Homebrew prefix supplies L0 *tools* only; PKG_CONFIG_LIBDIR is pinned to the
# staged prefix so no Homebrew .pc file is ever visible to a build, and
# -I/opt/homebrew or -L/opt/homebrew never enters a compile or link line.
#
# Idempotent: each component drops a stamp under .build/stamps and is skipped on
# re-run.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1

SRC="$ROOT/sources/crossover-26.3.0"
DEPS="$ROOT/.cache/deps"
BUILD="$ROOT/.build"
STAGE="$BUILD/stage"
WORK="$BUILD/work"
LOGS="$BUILD/logs"
STAMPS="$BUILD/stamps"
TOOLCHAINS="$ROOT/toolchains"
MANIFEST="$ROOT/checksums/deps.json"
MESON_PATHS="$BUILD/meson-cross-paths.txt"
PE_BIN="$BUILD/pe-bin"

LLVM_MINGW_VERSION=20260826
MINGW_DIR="$TOOLCHAINS/llvm-mingw-$LLVM_MINGW_VERSION"
GLSLANG_DIR="$TOOLCHAINS/glslang-11.7.0"
HOST_TOOLS="$BUILD/host-tools"

LLVM15_DIR="$TOOLCHAINS/llvm15-x86_64-darwin"

# every component, in dependency order
ALL_COMPONENTS="llvm-mingw glslang-validator libffi pcre2 proxy-libintl freetype glib gstreamer gmp nettle gnutls sdl2 libusb vulkan-headers vulkan-loader moltenvk"

# Buildable by name but not part of a plain `make deps`: llvm15-darwin is an
# hour of compilation and several gigabytes, and only scripts/build-dxmt.sh
# needs it. Nothing else in the engine links LLVM.
OPTIONAL_COMPONENTS="llvm15-darwin"

RED=''; YEL=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
say()  { printf '%s\n' "$*"; }
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
skip() { printf '  %s--%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 1; }
step() { printf '\n%s==>%s %s\n' "$GRN" "$OFF" "$1"; }

usage() {
  cat <<EOF
usage: scripts/setup-deps.sh [options] [component ...]

  --list          list components and their build state, then exit
  --fetch-only    download and verify pinned archives, build nothing
  --force         rebuild the named components even if already stamped
  --jobs N        parallel compile jobs (default: number of cores)
  -h, --help      this message

With no component names, every component is processed in dependency order:
  $ALL_COMPONENTS

Optional, built only when named:
  $OPTIONAL_COMPONENTS
EOF
}

JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
FORCE=0; FETCH_ONLY=0; LIST=0; WANTED=""
while [ $# -gt 0 ]; do
  case "$1" in
    --list) LIST=1 ;;
    --fetch-only) FETCH_ONLY=1 ;;
    --force) FORCE=1 ;;
    --jobs) shift; JOBS=${1:-4} ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; die "unknown option $1" ;;
    *) WANTED="$WANTED $1" ;;
  esac
  shift
done
[ -n "$WANTED" ] || WANTED="$ALL_COMPONENTS"

# ---------------------------------------------------------------- manifest --
. "$ROOT/scripts/lib/fetch-dep.sh"

# Remove only generated directories owned by this project. Several callers
# rebuild by deleting their destination first, so a non-empty check alone is
# not enough protection against a future variable mistake.
remove_generated_dir() {
  local dest=${1:-}
  case "$dest" in
    "$BUILD"/*|"$TOOLCHAINS"/*) rm -rf -- "$dest" ;;
    *) die "refusing to remove path outside generated roots: ${dest:-<empty>}" ;;
  esac
}

# unpack <archive> <destdir> [strip]
unpack() {
  local archive=$1 dest=$2 strip=${3:-1}
  remove_generated_dir "$dest"
  mkdir -p "$dest"
  case "$archive" in
    *.tar.xz)  tar xJf "$archive" -C "$dest" --strip-components="$strip" ;;
    *.tar.bz2) tar xjf "$archive" -C "$dest" --strip-components="$strip" ;;
    *.tar.gz)  tar xzf "$archive" -C "$dest" --strip-components="$strip" ;;
    *.tar)     tar xf  "$archive" -C "$dest" --strip-components="$strip" ;;
    *.zip)     unzip -q "$archive" -d "$dest" ;;
    *) die "unknown archive type: $archive" ;;
  esac
}

# copy_from_drop <relpath> <destdir> — sources/ stays pristine, so builds that
# write into their own source tree (nettle's .bootstrap) work on the copy.
copy_from_drop() {
  local rel=$1 dest=$2
  [ -d "$SRC/$rel" ] || die "$SRC/$rel missing — run: make verify-source"
  remove_generated_dir "$dest"
  mkdir -p "$(dirname "$dest")"
  cp -a "$SRC/$rel" "$dest"
}

# apply_patch <patchfile> <srcdir> — patches the working copy only
apply_patch() {
  local patch=$1 dir=$2
  [ -f "$ROOT/patches/$patch" ] || die "missing patches/$patch"
  ( cd "$dir" && patch -p1 --forward --silent < "$ROOT/patches/$patch" ) \
    || die "failed to apply patches/$patch in $dir"
}

# scrub <dir> — remove a generated build directory
scrub() { remove_generated_dir "${1:-}"; }

stamped() { [ -f "$STAMPS/$1.done" ]; }
stamp()   { mkdir -p "$STAMPS"; date -u +%Y-%m-%dT%H:%M:%SZ > "$STAMPS/$1.done"; }
unstamp() { rm -f -- "$STAMPS/$1.done"; }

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

# --------------------------------------------------------- cross environment --
setup_env() {
  # L0 tools: keg-only bison (Wine and gnutls need bison >= 3, Apple ships 2.3)
  local bison_prefix
  bison_prefix=$(brew --prefix bison 2>/dev/null || true)
  [ -n "$bison_prefix" ] && [ -d "$bison_prefix/bin" ] && PATH="$bison_prefix/bin:$PATH"
  # only the PE drivers, never the whole llvm-mingw bin: it also ships a plain
  # `clang` that targets Windows, and putting it ahead of Apple clang makes
  # every host link fail with "library 'System' not found".
  make_pe_bin
  [ -d "$PE_BIN" ] && PATH="$PE_BIN:$PATH"
  export PATH

  export CC="clang -arch x86_64"
  export CXX="clang++ -arch x86_64"
  export OBJC="clang -arch x86_64"
  export CPPFLAGS="-I$STAGE/include"
  export LDFLAGS="-L$STAGE/lib"
  export MACOSX_DEPLOYMENT_TARGET=11.0

  # the anti-contamination lever: LIBDIR (not PATH) *replaces* pkg-config's
  # default search path, so /opt/homebrew/lib/pkgconfig is unreachable.
  export PKG_CONFIG_LIBDIR="$STAGE/lib/pkgconfig:$STAGE/share/pkgconfig"
  unset PKG_CONFIG_PATH

  # --build is x86_64-apple-darwin, not `uname -m`: autoconf's build type means
  # the machine that runs what the build produces, and Rosetta 2 runs x86_64
  # Mach-O here. Declaring arm64 makes every AC_RUN_IFELSE a guess — gnutls
  # alone answers several probes with "guessing no" that way — which is the
  # failure mode the M2 gate calls out. preflight() proves Rosetta first.
  CONFIGURE_HOST=--host=x86_64-apple-darwin
  CONFIGURE_BUILD=--build=x86_64-apple-darwin
}

# a PATH-safe view of llvm-mingw: only the <cpu>-w64-mingw32-* drivers, so the
# toolchain's own host clang/lld can never shadow Apple's.
make_pe_bin() {
  [ -d "$MINGW_DIR/bin" ] || return 0
  local f
  remove_generated_dir "$PE_BIN"
  mkdir -p "$PE_BIN"
  for f in "$MINGW_DIR"/bin/*-w64-mingw32-*; do
    [ -e "$f" ] || continue
    ln -sf "$f" "$PE_BIN/$(basename "$f")"
  done
}

# a generated companion to the tracked, path-free meson cross file
write_meson_paths() {
  mkdir -p "$BUILD"
  cat > "$MESON_PATHS" <<EOF
# GENERATED by scripts/setup-deps.sh — do not edit, do not commit.
# Injects this checkout's staged prefix into the tracked, path-free cross file
# config/meson-cross-x86_64-macos.txt. meson merges multiple --cross-file args.
[properties]
pkg_config_libdir = ['$STAGE/lib/pkgconfig', '$STAGE/share/pkgconfig']

[built-in options]
c_args      = ['-I$STAGE/include']
cpp_args    = ['-I$STAGE/include']
objc_args   = ['-I$STAGE/include']
objcpp_args = ['-I$STAGE/include']
c_link_args      = ['-L$STAGE/lib']
cpp_link_args    = ['-L$STAGE/lib']
objc_link_args   = ['-L$STAGE/lib']
objcpp_link_args = ['-L$STAGE/lib']
EOF
}

meson_setup() {  # meson_setup <builddir> <srcdir> [options...]
  local b=$1 s=$2; shift 2
  meson setup "$b" "$s" \
    --cross-file "$ROOT/config/meson-cross-x86_64-macos.txt" \
    --cross-file "$MESON_PATHS" \
    --prefix "$STAGE" \
    --libdir lib \
    --buildtype release \
    --wrap-mode nodownload \
    "$@"
}

preflight() {
  [ "$(uname -s)" = "Darwin" ] || die "macOS required"
  if [ "$(uname -m)" = "arm64" ]; then
    arch -x86_64 /usr/bin/true >/dev/null 2>&1 \
      || die "Rosetta 2 missing — x86_64 build probes cannot run.
       run: softwareupdate --install-rosetta --agree-to-license"
  fi
  local t avail_gb
  for t in meson ninja cmake pkg-config python3 curl shasum unzip; do
    command -v "$t" >/dev/null 2>&1 || die "missing L0 tool '$t' — run: make check-host"
  done
  avail_gb=$(( $(df -k "$ROOT" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
  [ "$avail_gb" -ge 15 ] || die "only ${avail_gb}G free; keep at least 15G headroom"
  # create the staged lib/include up front: an absent -L path is a linker
  # warning that autoconf probes sometimes read as a hard failure.
  mkdir -p "$STAGE/lib" "$STAGE/include" "$WORK" "$LOGS" "$STAMPS" "$DEPS" "$TOOLCHAINS"
}

# ------------------------------------------------------------- components ----

build_llvm_mingw() {
  local a; a=$(fetch llvm-mingw) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$MINGW_DIR" 1
  [ -x "$MINGW_DIR/bin/x86_64-w64-mingw32-clang" ] || die "llvm-mingw extract looks wrong"
  [ -x "$MINGW_DIR/bin/i686-w64-mingw32-clang" ]   || die "llvm-mingw has no i686 driver"
  make_pe_bin
  PATH="$PE_BIN:$PATH"; export PATH
}

build_glslang_validator() {
  local a; a=$(fetch glslang-validator) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$GLSLANG_DIR" 0
  [ -x "$GLSLANG_DIR/bin/glslangValidator" ] || die "glslang archive has no executable"
  file "$GLSLANG_DIR/bin/glslangValidator" | grep -q 'Mach-O 64-bit executable x86_64' \
    || die "glslangValidator is not x86_64 Mach-O"
  mkdir -p "$HOST_TOOLS"
  ln -sf "$GLSLANG_DIR/bin/glslangValidator" "$HOST_TOOLS/glslangValidator"
  "$HOST_TOOLS/glslangValidator" --version >"$LOGS/glslang-validator.log" 2>&1 \
    || die "glslangValidator cannot run under Rosetta"
}

build_libffi() {
  local a; a=$(fetch libffi) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/libffi"
  ( cd "$WORK/libffi" \
    && run libffi ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --disable-shared --enable-static --with-pic --disable-docs \
    && run libffi make -j"$JOBS" \
    && run libffi make install ) || exit 1
}

build_pcre2() {
  local a; a=$(fetch pcre2) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/pcre2"
  ( cd "$WORK/pcre2" \
    && run pcre2 ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --disable-shared --enable-static --with-pic \
         --enable-unicode --enable-jit \
    && run pcre2 make -j"$JOBS" \
    && run pcre2 make install ) || exit 1
}

build_proxy_libintl() {
  local a; a=$(fetch proxy-libintl) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/proxy-libintl"
  scrub "$WORK/proxy-libintl-build"
  run proxy-libintl meson_setup "$WORK/proxy-libintl-build" "$WORK/proxy-libintl" \
      --default-library static
  run proxy-libintl ninja -C "$WORK/proxy-libintl-build" -j "$JOBS"
  run proxy-libintl ninja -C "$WORK/proxy-libintl-build" install
}

build_freetype() {
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  copy_from_drop freetype "$WORK/freetype"
  scrub "$WORK/freetype-build"
  # meson, not the autotools path: the drop ships freetype as a git export whose
  # subprojects/dlg submodule is empty, and builds/toplevel.mk copies dlg
  # unconditionally, so `./configure && make` dies in copy_submodule. The meson
  # build only touches dlg when debug logging is on, which it is not.
  run freetype meson_setup "$WORK/freetype-build" "$WORK/freetype" \
      --default-library shared \
      -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dpng=disabled \
      -Dzlib=system -Dtests=disabled
  run freetype ninja -C "$WORK/freetype-build" -j "$JOBS"
  run freetype ninja -C "$WORK/freetype-build" install
}

build_glib() {
  local a; a=$(fetch gvdb) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  copy_from_drop glib "$WORK/glib"
  # the drop leaves subprojects/gvdb an empty submodule; drop in the exact
  # commit glib/subprojects/gvdb.wrap pins.
  unpack "$a" "$WORK/glib/subprojects/gvdb"
  apply_patch glib-2.78-gdbus-codegen-drop-distutils.patch "$WORK/glib"
  scrub "$WORK/glib-build"
  run glib meson_setup "$WORK/glib-build" "$WORK/glib" \
      --default-library shared \
      -Dtests=false -Dinstalled_tests=false -Dman=false -Dgtk_doc=false \
      -Dlibmount=disabled -Dselinux=disabled -Dnls=enabled \
      -Dglib_debug=disabled -Dsysprof=disabled -Dlibelf=disabled
  run glib ninja -C "$WORK/glib-build" -j "$JOBS"
  run glib ninja -C "$WORK/glib-build" install
}

build_gstreamer() {
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  copy_from_drop gstreamer "$WORK/gstreamer"
  scrub "$WORK/gstreamer-build"
  # build-tools-source=system is load-bearing, not tidiness: the default
  # 'subproject' makes gstreamer's macos-bison-binary wrap download an
  # unpinned bison binary at configure time, straight past --wrap-mode
  # nodownload. We supply bison >= 3 from Homebrew (L0) instead.
  #
  # only what Wine's configure asks for: gstreamer-1.0 plus the video, audio and
  # tag libraries out of gst-plugins-base. Everything else off — the 1.24.4
  # monorepo is mostly irrelevant to winegstreamer.
  run gstreamer meson_setup "$WORK/gstreamer-build" "$WORK/gstreamer" \
      --default-library shared \
      -Dbuild-tools-source=system -Dorc-source=system \
      -Dgood=disabled -Dbad=disabled -Dugly=disabled -Dlibav=disabled \
      -Ddevtools=disabled -Dges=disabled -Drtsp_server=disabled \
      -Dvaapi=disabled -Dsharp=disabled -Dpython=disabled -Drs=disabled \
      -Dgpl=disabled -Dorc=disabled -Dexamples=disabled -Dtests=disabled \
      -Dgst-examples=disabled -Dqt5=disabled -Dqt6=disabled \
      -Dintrospection=disabled -Ddoc=disabled -Dtools=disabled \
      -Dgstreamer:tests=disabled -Dgstreamer:examples=disabled \
      -Dgst-plugins-base:tests=disabled -Dgst-plugins-base:examples=disabled \
      -Dgst-plugins-base:gl=disabled -Dgst-plugins-base:introspection=disabled
  run gstreamer ninja -C "$WORK/gstreamer-build" -j "$JOBS"
  run gstreamer ninja -C "$WORK/gstreamer-build" install
}

build_gmp() {
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  copy_from_drop gnutls/gmp "$WORK/gmp"
  ( cd "$WORK/gmp" \
    && run gmp ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --enable-shared --disable-static --with-pic \
    && run gmp make -j"$JOBS" \
    && run gmp make install ) || exit 1
}

build_nettle() {
  local a; a=$(fetch nettle) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  # upstream tarball, not the drop: the drop's gnutls/nettle is a git export
  # with no top-level Makefile.in, so config.status cannot finish. The two
  # trees have no differing file — see checksums/deps.json, id "nettle".
  unpack "$a" "$WORK/nettle"
  ( cd "$WORK/nettle" \
    && run nettle ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --enable-shared --disable-static --disable-documentation \
         --with-lib-path="$STAGE/lib" --with-include-path="$STAGE/include" \
    && run nettle make -j"$JOBS" \
    && run nettle make install ) || exit 1
}

build_gnutls() {
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  # --disable-gost is required, not cosmetic: gnutls 3.8.3's bundled
  # gost/hmac-gost.h redefines struct hmac_streebog512_ctx, which nettle 3.10
  # also defines, so lib/nettle/mac.c and prf.c fail to compile. Upstream
  # gnutls fixed the collision in 3.8.4. GOST is not used by schannel.
  copy_from_drop gnutls/gnutls "$WORK/gnutls"
  # the drop's m4/hooks.m4 has had upstream's PKG_CHECK_MODULES(NETTLE,...)
  # removed, and its AC_CHECK_LIB fallbacks pass an action-if-found, which
  # suppresses autoconf's implicit LIBS="-lnettle $LIBS". NETTLE_LIBS/
  # HOGWEED_LIBS then stay empty and libgnutls links with no -lnettle at all.
  # They are declared AC_ARG_VARs, so setting them is the supported route, not
  # a way around a failed probe. Each must stay a single word: gnutls tests
  # them with unquoted `test x$NETTLE_LIBS = x`, which dies with "too many
  # arguments" the moment the value contains a space. The -L comes from LDFLAGS.
  ( cd "$WORK/gnutls" \
    && export NETTLE_CFLAGS="-I$STAGE/include" NETTLE_LIBS=-lnettle \
    && export HOGWEED_CFLAGS="-I$STAGE/include" HOGWEED_LIBS=-lhogweed \
    && export GMP_CFLAGS="-I$STAGE/include" GMP_LIBS=-lgmp \
    && run gnutls ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --enable-shared --disable-static \
         --with-included-libtasn1 --with-included-unistring \
         --without-p11-kit --without-idn --without-tpm --without-tpm2 \
         --without-zlib --without-brotli --without-zstd \
         --disable-doc --disable-tests --disable-tools --disable-cxx \
         --disable-guile --disable-nls --disable-full-test-suite \
         --disable-libdane --disable-gcc-warnings --disable-gost \
    && run gnutls make -j"$JOBS" \
    && run gnutls make install ) || exit 1
}

build_sdl2() {
  local a; a=$(fetch sdl2) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/sdl2"
  ( cd "$WORK/sdl2" \
    && run sdl2 ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --enable-shared --disable-static --without-x \
    && run sdl2 make -j"$JOBS" \
    && run sdl2 make install ) || exit 1
}

build_libusb() {
  local a; a=$(fetch libusb) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/libusb"
  ( cd "$WORK/libusb" \
    && run libusb ./configure $CONFIGURE_HOST $CONFIGURE_BUILD --prefix="$STAGE" \
         --enable-shared --disable-static \
    && run libusb make -j"$JOBS" \
    && run libusb make install ) || exit 1
}

build_vulkan_headers() {
  local a; a=$(fetch vulkan-headers) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/vulkan-headers"
  scrub "$WORK/vulkan-headers-build"
  run vulkan-headers cmake -S "$WORK/vulkan-headers" -B "$WORK/vulkan-headers-build" \
      -G Ninja -DCMAKE_INSTALL_PREFIX="$STAGE" \
      -DCMAKE_TOOLCHAIN_FILE="$ROOT/config/cmake-toolchain-x86_64-macos.cmake"
  run vulkan-headers cmake --install "$WORK/vulkan-headers-build"
}

build_vulkan_loader() {
  local a; a=$(fetch vulkan-loader) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/vulkan-loader"
  scrub "$WORK/vulkan-loader-build"
  run vulkan-loader cmake -S "$WORK/vulkan-loader" -B "$WORK/vulkan-loader-build" \
      -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$STAGE" \
      -DCMAKE_TOOLCHAIN_FILE="$ROOT/config/cmake-toolchain-x86_64-macos.cmake" \
      -DVULKAN_HEADERS_INSTALL_DIR="$STAGE" \
      -DBUILD_TESTS=OFF -DBUILD_WSI_XCB_SUPPORT=OFF \
      -DBUILD_WSI_XLIB_SUPPORT=OFF -DBUILD_WSI_WAYLAND_SUPPORT=OFF
  run vulkan-loader cmake --build "$WORK/vulkan-loader-build" -j "$JOBS"
  run vulkan-loader cmake --install "$WORK/vulkan-loader-build"
}

# Build the CodeWeavers-published Apache-2.0 source rather than the official
# prebuilt. The source contains DXVK compatibility work absent from Khronos'
# 1.2.10-rc2 binary (geometryShader and shaderCullDistance). Its Xcode project
# cannot run with Command Line Tools alone, so build-moltenvk.sh expresses the
# same clang/framework link directly and keeps every output project-local.
build_moltenvk() {
  local ga ca dylib icd
  ga=$(fetch moltenvk-glslang-source) || exit 1
  ca=$(fetch moltenvk-cereal-source) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$ga" "$WORK/moltenvk-glslang" 1
  unpack "$ca" "$WORK/moltenvk-cereal" 1
  run moltenvk "$ROOT/scripts/build-moltenvk.sh"
  dylib="$STAGE/lib/libMoltenVK.dylib"
  icd="$STAGE/share/vulkan/icd.d/MoltenVK_icd.json"
  check_moltenvk "$dylib" "$icd"
}

# icd_library_path <icd-json> — the library_path field, as written
icd_library_path() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["ICD"]["library_path"])' "$1"
}

# check_moltenvk <dylib> <icd-json> — assert every claim the ICD rests on
check_moltenvk() {
  local dylib=$1 icd=$2 archs name
  archs=$(lipo -archs "$dylib" 2>/dev/null)
  [ "$archs" = "x86_64" ] || die "staged libMoltenVK.dylib is '$archs', expected x86_64 alone"
  name=$(otool -D "$dylib" | tail -1)
  [ "$name" = "@rpath/libMoltenVK.dylib" ] \
    || die "staged libMoltenVK.dylib install name is '$name', expected @rpath/libMoltenVK.dylib"
  nm -gU "$dylib" 2>/dev/null | grep -c ' _vkGetInstanceProcAddr$' >/dev/null \
    || die "staged libMoltenVK.dylib does not export vkGetInstanceProcAddr"
  if otool -L "$dylib" | tail -n +2 | grep -cE '/opt/homebrew|/usr/local|/Applications/CrossOver' >/dev/null; then
    die "staged libMoltenVK.dylib links a host path"
  fi
  [ -s "$STAGE/share/licenses/moltenvk/LICENSE" ] || die "MoltenVK LICENSE was not staged"
  [ -f "$icd" ] || die "MoltenVK ICD manifest was not written"
  [ -f "$(dirname "$icd")/$(icd_library_path "$icd")" ] \
    || die "the ICD manifest's library_path does not resolve from its own directory"
}

# DXMT's airconv turns DXBC into AIR, and AIR *is* LLVM 15 bitcode, so upstream
# pins the major version exactly. It links the static libLLVM*.a into the
# x86_64 unix half of the renderer, which is why the arm64 Homebrew LLVM on this
# host is wrong twice over — wrong version and wrong architecture. Built here
# with no code-generation backend, matching dxmt v0.74's own configure.sh:
# airconv constructs IR and writes bitcode, and never emits machine code.
build_llvm15_darwin() {
  local a; a=$(fetch llvm15-source) || exit 1
  [ "$FETCH_ONLY" -eq 1 ] && return 0
  unpack "$a" "$WORK/llvm15" 1
  [ -f "$WORK/llvm15/llvm/CMakeLists.txt" ] || die "llvm-project archive layout is unexpected"
  scrub "$WORK/llvm15-build"
  remove_generated_dir "$LLVM15_DIR"
  # CC/CXX carry "-arch x86_64" as a compiler *argument*, which CMake mis-splits,
  # and CPPFLAGS/LDFLAGS point at the staged prefix, which LLVM must not see.
  # CMAKE_OSX_ARCHITECTURES is the supported way to say the same thing.
  run llvm15-darwin env -u CC -u CXX -u OBJC -u CPPFLAGS -u LDFLAGS \
    cmake -S "$WORK/llvm15/llvm" -B "$WORK/llvm15-build" -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$LLVM15_DIR" \
      -DCMAKE_OSX_ARCHITECTURES=x86_64 \
      -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
      -DLLVM_HOST_TRIPLE=x86_64-apple-darwin \
      -DLLVM_TARGETS_TO_BUILD= \
      -DLLVM_BUILD_TOOLS=Off \
      -DLLVM_ENABLE_ASSERTIONS=On \
      -DLLVM_INCLUDE_TESTS=Off -DLLVM_INCLUDE_EXAMPLES=Off -DLLVM_INCLUDE_BENCHMARKS=Off \
      -DLLVM_APPEND_VC_REV=Off \
      -DLLVM_ENABLE_ZSTD=Off -DLLVM_ENABLE_ZLIB=Off \
      -DLLVM_ENABLE_LIBXML2=Off -DLLVM_ENABLE_TERMINFO=Off -DLLVM_ENABLE_LIBEDIT=Off \
      -DLLVM_VERSION_PRINTER_SHOW_HOST_TARGET_INFO=Off
  run llvm15-darwin ninja -C "$WORK/llvm15-build" -j "$JOBS"
  run llvm15-darwin ninja -C "$WORK/llvm15-build" install
  cp "$WORK/llvm15/llvm/LICENSE.TXT" "$LLVM15_DIR/LICENSE.TXT" \
    || die "could not stage the LLVM licence"
  check_llvm15 "$LLVM15_DIR"
}

# check_llvm15 <prefix> — version and architecture, from the artefact itself
check_llvm15() {
  local prefix=$1 major archs
  [ -f "$prefix/include/llvm/Config/llvm-config.h" ] || die "LLVM headers were not installed"
  major=$(sed -n 's/^#define LLVM_VERSION_MAJOR \([0-9]*\).*/\1/p' \
            "$prefix/include/llvm/Config/llvm-config.h")
  [ "$major" = 15 ] || die "installed LLVM reports major $major, DXMT requires exactly 15"
  [ -f "$prefix/lib/libLLVMBitWriter.a" ] || die "libLLVMBitWriter.a is missing"
  [ -f "$prefix/lib/libLLVMCore.a" ] || die "libLLVMCore.a is missing"
  [ -f "$prefix/LICENSE.TXT" ] || die "LLVM LICENSE.TXT is missing"
  archs=$(lipo -archs "$prefix/lib/libLLVMCore.a" 2>/dev/null)
  [ "$archs" = "x86_64" ] || die "libLLVMCore.a is '$archs', expected x86_64 alone"
}

# ------------------------------------------------------------------ driver ---

component_fn() { printf 'build_%s\n' "$(printf '%s' "$1" | tr '-' '_')"; }

list_component() {
  if stamped "$1"; then
    printf '  %sbuilt%s    %-16s %s\n' "$GRN" "$OFF" "$1" "$(cat "$STAMPS/$1.done")"
  else
    printf '  %spending%s  %s\n' "$YEL" "$OFF" "$1"
  fi
}

if [ "$LIST" -eq 1 ]; then
  say "components (dependency order):"
  for c in $ALL_COMPONENTS; do list_component "$c"; done
  say ""
  say "optional (built only when named):"
  for c in $OPTIONAL_COMPONENTS; do list_component "$c"; done
  exit 0
fi

say "GameBeyond Engine — host dependency setup"
say "  target  x86_64-apple-darwin (unix side), i386+x86_64 PE"
say "  stage   .build/stage"
say "  pins    checksums/deps.json"

preflight
setup_env
write_meson_paths

for c in $WANTED; do
  case " $ALL_COMPONENTS $OPTIONAL_COMPONENTS " in *" $c "*) ;; *) die "unknown component '$c'";; esac
  [ "$FORCE" -eq 1 ] && unstamp "$c"
  if [ "$FETCH_ONLY" -eq 0 ] && stamped "$c"; then
    skip "$c (already built — pass --force to rebuild)"
    continue
  fi
  step "$c"
  rm -f -- "$LOGS/$c.log"
  "$(component_fn "$c")"
  if [ "$FETCH_ONLY" -eq 1 ]; then
    ok "$c archive verified"
  else
    stamp "$c"
    ok "$c"
  fi
done

if [ "$FETCH_ONLY" -eq 1 ]; then
  say ""
  say "all requested archives downloaded and SHA-256 verified"
  exit 0
fi

say ""
say "done. verify with: make check-host"
