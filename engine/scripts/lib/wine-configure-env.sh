#!/usr/bin/env bash
# The single definition of this project's Wine configure invocation.
#
# Sourced, never executed. Two consumers must agree exactly:
#
#   scripts/configure-wine.sh          the canonical .build/wine-build tree
#   scripts/build-vkd3d-wine-overlay.sh  an isolated tree that differs ONLY in
#                                      its build/prefix paths and in
#                                      VKD3D_PE_CFLAGS / VKD3D_PE_LIBS
#
# Keeping the argument list and the environment in one place is what makes the
# second script's "same configuration except two variables" claim checkable
# rather than aspirational: scripts/self-test.sh diffs wine_configure_args
# against the command line the *recorded* config.log actually ran.

# wine_configure_args <prefix> — prints the configure arguments, one per line.
#
# --build is x86_64-apple-darwin even though `uname -m` says arm64. This is a
# claim about what this machine can *execute*, which is what autoconf's build
# type means, and it is true under Rosetta 2. Declaring arm64 makes configure
# demand --with-wine-tools and turns every run-time probe into a guess.
wine_configure_args() {
  local prefix=$1
  cat <<EOF
--host=x86_64-apple-darwin
--build=x86_64-apple-darwin
--prefix=$prefix
--enable-archs=i386,x86_64
--with-mingw=llvm-mingw
--disable-tests
--without-x
--without-wayland
--without-alsa
--without-oss
--without-pulse
--without-cups
--without-v4l2
--without-capi
--without-gphoto
--without-sane
--without-pcap
--with-coreaudio
--with-freetype
--with-gnutls
--with-gstreamer
--with-vulkan
--with-sdl
--with-usb
--with-unwind
EOF
}

# wine_configure_env <stage> <pe-bin> — exports the compiler, the staged-prefix
# search paths and the PE bootstrap-program overrides.
#
# Wine normally builds the service/bootstrap programs only for HOST_ARCH in a
# new-WoW64 build. That is enough for a win64 prefix, but a persisted
# #arch=win32 prefix must start 32-bit wineboot, services, rpcss and friends,
# so both PE architectures are built from our audited source.
#
# Nothing from /opt/homebrew reaches an include or link path: PKG_CONFIG_LIBDIR
# is pinned to the staged prefix and PKG_CONFIG_PATH is unset. Homebrew's bison
# is a build *tool* and is the only thing taken from it.
wine_configure_env() {
  local stage=$1 pe_bin=$2 bison_prefix

  bison_prefix=$(brew --prefix bison 2>/dev/null || true)
  [ -n "$bison_prefix" ] && [ -d "$bison_prefix/bin" ] && PATH="$bison_prefix/bin:$PATH"
  PATH="$pe_bin:$PATH"
  export PATH

  export CC="clang -arch x86_64"
  export CXX="clang++ -arch x86_64"
  export CPPFLAGS="-I$stage/include"
  export LDFLAGS="-L$stage/lib"
  export MACOSX_DEPLOYMENT_TARGET=11.0
  export PKG_CONFIG_LIBDIR="$stage/lib/pkgconfig:$stage/share/pkgconfig"
  unset PKG_CONFIG_PATH

  export enable_conhost=i386,x86_64
  export enable_plugplay=i386,x86_64
  export enable_rpcss=i386,x86_64
  export enable_services=i386,x86_64
  export enable_spoolsv=i386,x86_64
  export enable_termsv=i386,x86_64
  export enable_wineboot=i386,x86_64
  export enable_winemenubuilder=i386,x86_64
  export enable_wuauserv=i386,x86_64
}
