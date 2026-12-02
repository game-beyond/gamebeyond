#!/usr/bin/env bash
# Sourced by every build script that compiles C or C++, with ROOT set: makes
# clang write paths relative to the checkout into debug info and __FILE__.
#
# CCC_OVERRIDE_OPTIONS is read by every clang driver, so this one line covers
# Apple clang and llvm-mingw under autotools, meson and cmake alike, without
# touching the recorded configure arguments. "#" silences it, "^" prepends.
# -fno-file-reproducible keeps / separators in __FILE__ for Windows targets.
#
# It does not reach install paths compiled in through configure (--prefix), nor
# the linker's object-file list; scripts/scrub-build-paths.sh does.
# CCC_OVERRIDE_OPTIONS splits on spaces and has no quoting, so such a root is refused
case "$ROOT" in
  *[[:space:]\'\"]*)
    printf 'the checkout path "%s" holds a space or a quote, which compiler flags cannot carry; move the checkout\n' "$ROOT" >&2
    return 1 ;;
esac
export CCC_OVERRIDE_OPTIONS="#^-ffile-prefix-map=$ROOT=. ^-fno-file-reproducible"
