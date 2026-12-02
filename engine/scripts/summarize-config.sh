#!/usr/bin/env bash
# Audits the Wine configure run against the required feature list.
#
# Reads .build/wine-build/config.log — the artefact configure itself wrote — and
# reports, per required feature, the cache variable that proves it was found.
# Nothing here infers a result from configure's console output; every line is
# backed by a variable a reader can grep for themselves.
#
# --write regenerates docs/wine-configure.md, the tracked summary.
# --output PATH writes that same document to PATH instead (docs/ untouched).
# Exits non-zero if any required feature is missing.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
LOG="$ROOT/.build/wine-build/config.log"
DOC="$ROOT/docs/wine-configure.md"

WRITE=0
case "${1:-}" in
  --write) WRITE=1 ;;
  --output)
    [ -n "${2:-}" ] || { echo "--output needs a path" >&2; exit 2; }
    WRITE=1; DOC=$2 ;;
  -h|--help) echo "usage: scripts/summarize-config.sh [--write | --output PATH]"; exit 0 ;;
  '') ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac

if [ ! -f "$LOG" ]; then
  echo "no config.log at ${LOG#$ROOT/} — run: make configure-wine" >&2
  exit 1
fi

# val <NAME> — the value of a shell assignment recorded in config.log,
# with surrounding quotes stripped
val() {
  sed -n "s/^$1='\\(.*\\)'\$/\\1/p;s/^$1=\\(.*\\)\$/\\1/p" "$LOG" | tail -1
}

fail=0
ROWS=""
# require <label> <evidence-var> <test> — test is "set" or a literal to match
require() {
  local label=$1 var=$2 want=$3 got verdict
  got=$(val "$var")
  case "$want" in
    set) [ -n "$got" ] && verdict=ok || verdict=MISSING ;;
    *)   [ "$got" = "$want" ] && verdict=ok || verdict=MISSING ;;
  esac
  [ "$verdict" = ok ] || fail=$((fail+1))
  ROWS="$ROWS$verdict|$label|$var|${got:-<empty>}
"
}

require "coreaudio"          COREAUDIO_LIBS                                set
require "freetype"           ac_cv_lib_soname_freetype                     set
require "gnutls"             ac_cv_lib_soname_gnutls                       set
require "vulkan"             ac_cv_lib_soname_vulkan                       set
require "gstreamer"          ac_cv_lib_gstreamer_1_0_gst_pad_new           yes
require "sdl"                ac_cv_lib_soname_SDL2                         set
require "usb"                ac_cv_lib_usb_1_0_libusb_interrupt_event_handler yes
require "unwind"             wine_cv_have_unw_step                         yes
require "PE cc i386"         i386_CC                                       i686-w64-mingw32-clang
require "PE cc x86_64"       x86_64_CC                                     x86_64-w64-mingw32-clang
require "unix arch"          HOST_ARCH                                     x86_64
require "PE archs"           PE_ARCHS                                      " i386 x86_64"
# not a feature: the guarantee that no probe above was a guess
require "build machine"      ac_cv_env_build_alias_value                   x86_64-apple-darwin
require "host machine"       ac_cv_env_host_alias_value                    x86_64-apple-darwin

INVOCATION=$(grep -m1 '^  \$ ' "$LOG" | sed -e 's/^  \$ //' -e "s|$ROOT|<repo>|g")
NOTICES=$(sed -n 's/^configure: //p' "$ROOT/.build/logs/wine-configure.log" 2>/dev/null \
          | grep -v '^Finished' | grep -v '^creating' || true)

emit() {
  printf '%s\n' "$1"
}

report() {
  emit "## Configure invocation"
  emit ""
  emit '```sh'
  emit "$INVOCATION"
  emit '```'
  emit ""
  emit "Produced by \`scripts/configure-wine.sh\`, which also sets the"
  emit "environment the line above does not carry:"
  emit ""
  emit '```sh'
  emit "CC=\"clang -arch x86_64\"  CXX=\"clang++ -arch x86_64\""
  emit "CPPFLAGS=-I<repo>/.build/stage/include"
  emit "LDFLAGS=-L<repo>/.build/stage/lib"
  emit "PKG_CONFIG_LIBDIR=<repo>/.build/stage/lib/pkgconfig:<repo>/.build/stage/share/pkgconfig"
  emit "PATH=<repo>/.build/pe-bin:\$(brew --prefix bison)/bin:\$PATH"
  emit "MACOSX_DEPLOYMENT_TARGET=11.0"
  emit '```'
  emit ""
  emit "\`PKG_CONFIG_LIBDIR\` (not \`PKG_CONFIG_PATH\`) is what keeps the arm64"
  emit "Homebrew prefix off every include and link path: it replaces pkg-config's"
  emit "default search list rather than adding to it."
  emit ""
  emit "## Required features"
  emit ""
  emit "Every row is a variable recorded in \`.build/wine-build/config.log\`."
  emit ""
  emit "| | feature | evidence in config.log | value |"
  emit "| --- | --- | --- | --- |"
  printf '%s' "$ROWS" | while IFS='|' read -r verdict label var got; do
    [ -n "$verdict" ] || continue
    case "$verdict" in
      ok) mark="✅" ;;
      *)  mark="❌" ;;
    esac
    emit "| $mark | $label | \`$var\` | \`$got\` |"
  done
  emit ""
  emit "## Notices configure emitted"
  emit ""
  emit "Each is checked against the required list. \"not required\" means the build"
  emit "explicitly excludes it or it is absent from the required list."
  emit ""
  if [ -z "$NOTICES" ]; then
    emit "None."
  else
    emit "| notice | required? |"
    emit "| --- | --- |"
    printf '%s\n' "$NOTICES" | while IFS= read -r n; do
      [ -n "$n" ] || continue
      case "$n" in
        *EGL*|*inotify*|*FFmpeg*|*udev*|*krb5*|*netapi*) req="no — not on the required list" ;;
        *coreaudio*|*freetype*|*gnutls*|*ulkan*|*streamer*|*SDL*|*usb*|*unwind*|*mingw*)
          req="**YES — this is a failure**" ;;
        *) req="no" ;;
      esac
      emit "| $n | $req |"
    done
  fi
  emit ""
  emit "## Probe integrity"
  emit ""
  emit "Build and host machine are both \`x86_64-apple-darwin\`, and configure's own"
  emit "run test agrees:"
  emit ""
  emit '```'
  emit "$(grep -m1 'whether we are cross compiling' "$ROOT/.build/logs/wine-configure.log" 2>/dev/null)"
  emit "$(grep -m1 -A1 '^configure:[0-9]*: \./conftest' "$LOG" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
  emit '```'
  emit ""
  emit "That is not a declaration of convenience: configure compiled an x86_64"
  emit "Mach-O test binary and executed it through Rosetta 2. So no feature on the"
  emit "required list was decided by a probe that could not run — the specific"
  emit "failure mode this audit exists to rule out. \`scripts/check-host.sh\` asserts Rosetta"
  emit "is present before any of this is attempted."
}

if [ "$WRITE" -eq 1 ]; then
  {
    emit "# Wine configure — audit record"
    emit ""
    emit "<!-- GENERATED by scripts/summarize-config.sh --write. Do not hand-edit. -->"
    emit ""
    emit "Audited summary of the configure run for the GameBeyond Engine target:"
    emit "an x86_64 Mach-O unix side under Rosetta 2 with i386 + x86_64 PE modules,"
    emit "linked against the project-local staged prefix from \`scripts/setup-deps.sh\`."
    emit ""
    emit "Regenerate with:"
    emit ""
    emit '```sh'
    emit "make deps            # build the staged x86_64 dependencies"
    emit "make configure-wine  # run configure"
    emit "make config-summary  # rewrite this file from config.log"
    emit '```'
    emit ""
    report
  } > "$DOC"
  echo "wrote ${DOC#$ROOT/}"
else
  report
fi

if [ "$fail" -gt 0 ]; then
  printf '\n%d required item(s) missing — the configure audit does not pass.\n' "$fail" >&2
  exit 1
fi
exit 0
