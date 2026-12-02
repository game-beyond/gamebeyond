#!/usr/bin/env bash
# read-only host readiness check. reports what is present, what is missing,
# and the exact command to fix each gap. installs nothing, changes nothing.
set -uo pipefail

cd "$(dirname "$0")/.."

RED=''; YEL=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi

fail=0 warn=0

ok()   { printf '  %sok%s   %-26s %s\n'   "$GRN" "$OFF" "$1" "${2-}"; }
miss() { printf '  %sMISS%s %-26s %s\n'   "$RED" "$OFF" "$1" "${2-}"; fail=$((fail+1)); }
soft() { printf '  %swarn%s %-26s %s\n'   "$YEL" "$OFF" "$1" "${2-}"; warn=$((warn+1)); }
note() { printf '       %s%s%s\n' "$DIM" "$1" "$OFF"; }
head_() { printf '\n%s\n' "$1"; }

# required <name> <fix-hint> [alt-name ...]
required() {
  local name=$1 hint=$2; shift 2
  local n
  for n in "$name" "$@"; do
    if p=$(command -v "$n" 2>/dev/null); then ok "$name" "$p"; return; fi
  done
  miss "$name" "$hint"
}
optional() {
  local name=$1 hint=$2; shift 2
  local n
  for n in "$name" "$@"; do
    if p=$(command -v "$n" 2>/dev/null); then ok "$name" "$p"; return; fi
  done
  soft "$name" "$hint"
}

echo "GameBeyond Engine — host check (read-only)"

head_ "platform"
os=$(sw_vers -productVersion 2>/dev/null || echo unknown)
arch=$(uname -m)
case "$(uname -s)" in
  Darwin) ok "os" "macOS $os ($(sw_vers -buildVersion 2>/dev/null))" ;;
  *)      miss "os" "macOS required; this is $(uname -s)" ;;
esac
case "$arch" in
  arm64) ok "arch" "$arch host, x86_64 engine target" ;;
  x86_64) ok "arch" "$arch host, x86_64 engine target" ;;
  *)     soft "arch" "$arch — project builds an x86_64 engine; see docs/building.md" ;;
esac
# the engine's unix side is x86_64, so cross-built
# libraries and build-time generators have to run under Rosetta on arm64.
if [ "$arch" = "arm64" ]; then
  if arch -x86_64 /usr/bin/true >/dev/null 2>&1; then
    ok "rosetta 2" "x86_64 processes run"
  else
    miss "rosetta 2" "run: softwareupdate --install-rosetta --agree-to-license"
  fi
fi
case "${os%%.*}" in
  ''|unknown) ;;
  *) [ "${os%%.*}" -ge 26 ] 2>/dev/null && ok "os version" "$os" \
       || soft "os version" "$os — designed against macOS 26+" ;;
esac

head_ "disk"
avail_kb=$(df -k . | awk 'NR==2 {print $4}')
avail_gb=$(( avail_kb / 1024 / 1024 ))
if [ "$avail_gb" -ge 40 ]; then ok "free space" "${avail_gb}G"
elif [ "$avail_gb" -ge 20 ]; then soft "free space" "${avail_gb}G — 40G recommended (source 0.8G + build tree)"
else miss "free space" "${avail_gb}G — need at least 20G"; fi

head_ "host toolchain"
if xcode-select -p >/dev/null 2>&1; then
  ok "xcode CLT" "$(xcode-select -p)"
else
  miss "xcode CLT" "run: xcode-select --install"
fi
if command -v clang >/dev/null 2>&1; then
  ok "clang" "$(clang --version 2>/dev/null | head -1)"
else
  miss "clang" "run: xcode-select --install"
fi
if [ -d "$(xcrun --show-sdk-path 2>/dev/null)" ]; then
  ok "macOS SDK" "$(xcrun --show-sdk-path)"
else
  miss "macOS SDK" "run: xcode-select --install"
fi
# only DXMT needs it; Xcode 26 ships `metal` as a stub until the component is installed
metal_probe=$(mktemp -d "${TMPDIR:-/tmp}/gbe-metal.XXXXXX")
printf 'kernel void k() {}\n' >"$metal_probe/probe.metal"
if xcrun --sdk macosx metal -c "$metal_probe/probe.metal" -o "$metal_probe/probe.air" >/dev/null 2>&1; then
  ok "metal toolchain" "$(xcrun --sdk macosx -f metal)"
else
  soft "metal toolchain" "DXMT cannot build — run: xcodebuild -downloadComponent MetalToolchain"
fi
rm -rf "$metal_probe"

head_ "package manager"
if command -v brew >/dev/null 2>&1; then
  ok "homebrew" "$(command -v brew)"
  note "used for build tools only — never for libraries linked into the artifact"
else
  miss "homebrew" "install from https://brew.sh (needed for meson/ninja/cmake/mingw)"
fi

head_ "build tools"
required bison    "brew install bison  (and prepend its bin to PATH)"
required flex     "brew install flex"
required make     "ships with Xcode CLT"
required pkg-config "brew install pkgconf" pkgconf
required perl     "ships with macOS"
required python3  "ships with Xcode CLT"
required git      "ships with Xcode CLT"
required curl     "ships with macOS"
required tar      "ships with macOS"
required shasum   "ships with macOS"
required meson    "brew install meson    — glib, gstreamer, freetype"
required ninja    "brew install ninja    — meson backend"
required cmake    "brew install cmake    — Vulkan loader and headers"
optional autoconf "brew install autoconf — only if regenerating configure (we do not)"
optional automake "brew install automake — autotools components"
optional libtool  "brew install libtool  — autotools components" glibtool

# bison version: wine's widl/wrc and gnutls need bison >= 3, Apple ships 2.3.
# our scripts prepend $(brew --prefix bison)/bin themselves, so what matters is
# whether a bison >= 3 exists on this host, not which one PATH resolves first.
bison3=""
for b in "$(brew --prefix bison 2>/dev/null)/bin/bison" "$(command -v bison 2>/dev/null)"; do
  [ -x "$b" ] || continue
  bv=$("$b" --version 2>/dev/null | head -1 | sed 's/.*) //')
  case "${bv%%.*}" in ''|1|2) ;; *) bison3="$b $bv"; break ;; esac
done
if [ -n "$bison3" ]; then
  ok "bison >= 3" "$bison3"
  note "Apple's /usr/bin/bison is 2.3; setup-deps.sh and configure-wine.sh prepend the newer one"
else
  miss "bison >= 3" "run: brew install bison"
fi

head_ "PE cross-compiler (MinGW)"
# llvm-mingw, vendored and pinned. see docs/building.md.
LLVM_MINGW_VERSION=$(python3 -c 'import json,sys
m=json.load(open("checksums/deps.json"))
print(next(d["version"] for d in m["downloads"] if d["id"]=="llvm-mingw"))' 2>/dev/null || echo "")
MINGW_DIR="toolchains/llvm-mingw-$LLVM_MINGW_VERSION"
if [ -n "$LLVM_MINGW_VERSION" ]; then
  ok "pinned version" "llvm-mingw $LLVM_MINGW_VERSION (checksums/deps.json)"
else
  miss "pinned version" "checksums/deps.json has no llvm-mingw entry"
fi
for cc in x86_64-w64-mingw32-clang i686-w64-mingw32-clang; do
  if [ -x "$MINGW_DIR/bin/$cc" ]; then
    ok "$cc" "$MINGW_DIR/bin/$cc"
  else
    miss "$cc" "run: make deps  (extracts the pinned llvm-mingw into $MINGW_DIR)"
  fi
done
if [ -d .build/pe-bin ]; then
  if [ -e .build/pe-bin/clang ]; then
    miss "pe-bin isolation" ".build/pe-bin contains a plain 'clang' — it would shadow Apple clang"
  else
    ok "pe-bin isolation" "$(ls .build/pe-bin 2>/dev/null | wc -l | tr -d ' ') PE drivers, no host clang"
  fi
else
  soft "pe-bin" "not built yet — run: make deps"
fi

head_ "staged x86_64 dependencies"
STAGE=.build/stage
if [ ! -d "$STAGE/lib/pkgconfig" ]; then
  miss "staged prefix" "not built — run: make deps"
else
  # every module Wine's configure needs from pkg-config
  for m in freetype2 gnutls glib-2.0 gstreamer-1.0 gstreamer-video-1.0 \
           gstreamer-audio-1.0 gstreamer-tag-1.0 sdl2 libusb-1.0; do
    if v=$(PKG_CONFIG_LIBDIR="$PWD/$STAGE/lib/pkgconfig:$PWD/$STAGE/share/pkgconfig" \
           pkg-config --modversion "$m" 2>/dev/null); then
      ok "$m" "$v"
    else
      miss "$m" "run: make deps"
    fi
  done
  # the vulkan loader has no .pc file; wine links it by soname
  if [ -f "$STAGE/lib/libvulkan.1.dylib" ]; then
    ok "libvulkan" "$STAGE/lib/libvulkan.1.dylib"
  else
    miss "libvulkan" "run: make deps"
  fi
  # the loader is only half a Vulkan stack; without an ICD it enumerates nothing
  if [ -f "$STAGE/lib/libMoltenVK.dylib" ]; then
    ok "libMoltenVK (ICD)" "$STAGE/lib/libMoltenVK.dylib"
  else
    miss "libMoltenVK (ICD)" "run: make deps"
  fi
  if [ -f "$STAGE/share/vulkan/icd.d/MoltenVK_icd.json" ]; then
    ok "ICD manifest" "share/vulkan/icd.d/MoltenVK_icd.json"
  else
    miss "ICD manifest" "run: make deps"
  fi
  note "prove the pair enumerates a device: make vulkan-probe"

  # architecture and contamination, asserted rather than assumed
  wrong_arch=$(for f in "$STAGE"/lib/*.dylib "$STAGE"/lib/*.a; do
                 [ -e "$f" ] || continue
                 a=$(lipo -archs "$f" 2>/dev/null)
                 [ "$a" = "x86_64" ] || echo "$f ($a)"
               done)
  n_libs=$(ls "$STAGE"/lib/*.dylib "$STAGE"/lib/*.a 2>/dev/null | wc -l | tr -d ' ')
  if [ -z "$wrong_arch" ]; then ok "arch sweep" "$n_libs staged libraries, all x86_64"
  else miss "arch sweep" "not x86_64:"; printf '       %s\n' $wrong_arch; fi

  leaks=$(for f in "$STAGE"/lib/*.dylib; do
            [ -e "$f" ] || continue
            otool -L "$f" 2>/dev/null | tail -n +2 \
              | grep -E '/opt/homebrew|/usr/local|/Applications/CrossOver' \
              | sed "s|^|${f#$STAGE/lib/} |"
          done)
  if [ -z "$leaks" ]; then ok "link paths" "no /opt/homebrew, /usr/local or CrossOver references"
  else miss "link paths" "host library leaked into a staged dylib:"; printf '       %s\n' "$leaks"; fi
fi

head_ "wine configure state"
if [ -f .build/wine-build/config.log ]; then
  ha=$(sed -n "s/^HOST_ARCH='\\(.*\\)'$/\\1/p" .build/wine-build/config.log | tail -1)
  pa=$(sed -n "s/^PE_ARCHS='\\(.*\\)'$/\\1/p" .build/wine-build/config.log | tail -1)
  [ "$ha" = x86_64 ] && ok "HOST_ARCH" "$ha" || miss "HOST_ARCH" "'$ha' — expected x86_64"
  case "$pa" in
    *i386*x86_64*) ok "PE_ARCHS" "$pa" ;;
    *) miss "PE_ARCHS" "'$pa' — expected i386 and x86_64" ;;
  esac
  note "full audit: make config-summary"
else
  soft "config.log" "wine not configured yet — run: make configure-wine"
fi

head_ "project state"
[ -f checksums/manifest.json ] && ok "manifest" "checksums/manifest.json" \
  || miss "manifest" "checksums/manifest.json is missing — repo is incomplete"
if [ -d sources/crossover-26.3.0/wine ]; then
  ok "source tree" "sources/crossover-26.3.0 ($(cat sources/crossover-26.3.0/wine/VERSION 2>/dev/null))"
else
  soft "source tree" "not extracted — run: make verify-source (see docs/source-audit.md)"
fi

head_ "contamination guard"
if git -C . rev-parse --git-dir >/dev/null 2>&1; then
  hits=$(git -C . ls-files -- '*CrossOver*' '*crossover*' '*cxbottle*' '*D3DMetal*' '*libd3dshared*' 2>/dev/null | grep -v '^docs/' | grep -v '^checksums/' || true)
  if [ -z "$hits" ]; then ok "tracked files" "no CrossOver product artefacts tracked"
  else miss "tracked files" "CrossOver artefacts tracked in git:"; printf '       %s\n' $hits; fi
else
  soft "tracked files" "not a git repository — contamination guard skipped"
fi

head_ "summary"
if [ "$fail" -gt 0 ]; then
  printf '  %s%d blocking issue(s)%s, %d warning(s)\n' "$RED" "$fail" "$OFF" "$warn"
  echo "  fix the MISS lines above, then re-run: make check-host"
  exit 1
fi
if [ "$warn" -gt 0 ]; then
  printf '  %sno blocking issues%s — %d warning(s)\n' "$GRN" "$OFF" "$warn"
else
  printf '  %sall checks passed%s — host is ready to build the engine\n' "$GRN" "$OFF"
fi
exit 0
