# Assembles the M3 artifact. Sourced by scripts/build-wine.sh; defines
# package_artifact <prefix> <stage> <dest> <wine-version> <drop-version>.
#
# The artifact must be relocatable, so nothing in it may keep an absolute
# build-host path. Wine's `make install` leaves several: the libtool-built
# staged dylibs carry their build prefix as their install name, and everything
# linking them records that same absolute path. Those are rewritten here with
# install_name_tool, then re-checked from the artifact's own location by
# scripts/verify-artifact.sh — a rewrite that is not proved to resolve is not a
# repair.

# mach_o_files <dir> — every Mach-O file in the tree, one per line.
# `file` column-aligns its descriptions when handed several paths at once, so
# the separator is one-or-more spaces, not one.
mach_o_files() {
  find "$1" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0 \
    | xargs -0 file 2>/dev/null \
    | sed -n 's/^\(.*\):[[:space:]][[:space:]]*Mach-O .*$/\1/p'
}

# rpath_of <file> — the LC_RPATH entries already recorded in a binary
rpath_of() {
  otool -l "$1" 2>/dev/null | awk '/LC_RPATH/{f=1} f&&/ path /{print $2; f=0}'
}

# add_rpath <file> <path> — idempotent; install_name_tool warns on a duplicate
add_rpath() {
  rpath_of "$1" | grep -qxF "$2" && return 0
  install_name_tool -add_rpath "$2" "$1" 2>/dev/null
}

# needed_libs <file> — the dylibs a Mach-O links, minus the header and its own
# id. otool -L reports a dylib's install name as its first entry; counting that
# as a dependency makes every library look like it depends on itself.
needed_libs() {
  local self; self=$(otool -D "$1" 2>/dev/null | tail -n +2 | head -1)
  otool -L "$1" 2>/dev/null | tail -n +2 | awk '{print $1}' \
    | while IFS= read -r lib; do [ "$lib" = "$self" ] || printf '%s\n' "$lib"; done
}

# copy_dependency_closure <dest> <stage> — pull in every staged dylib the tree
# actually links, transitively, and nothing it does not.
copy_dependency_closure() {
  local dest=$1 stage=$2 f lib base changed=1
  mkdir -p "$dest/lib"
  while [ "$changed" -eq 1 ]; do
    changed=0
    for f in $(mach_o_files "$dest"); do
      for lib in $(needed_libs "$f"); do
        case "$lib" in
          "$stage"/lib/gstreamer-1.0/*) continue ;;   # already placed as plugins
          "$stage"/*)   base=$(basename "$lib") ;;
          @rpath/*)     base=${lib#@rpath/}; lib="$stage/lib/$base" ;;
          *)            continue ;;
        esac
        [ -e "$dest/lib/$base" ] && continue
        [ -f "$lib" ] || continue
        cp -pL "$lib" "$dest/lib/$base"
        chmod u+w "$dest/lib/$base"
        changed=1
      done
    done
  done
}

# relink <dest> <stage> <prefix> — every absolute build-host reference becomes
# @rpath/<leafname>, and every consumer gains an rpath that reaches lib/.
relink() {
  local dest=$1 stage=$2 prefix=$3 f lib base rel depth up id rp
  for f in $(mach_o_files "$dest"); do
    chmod u+w "$f"
    id=$(otool -D "$f" 2>/dev/null | tail -n +2 | head -1)
    case "$id" in
      "$stage"/*|"$prefix"/*) install_name_tool -id "@rpath/$(basename "$id")" "$f" 2>/dev/null ;;
    esac
    for lib in $(needed_libs "$f"); do
      case "$lib" in
        "$stage"/*|"$prefix"/*)
          base=$(basename "$lib")
          install_name_tool -change "$lib" "@rpath/$base" "$f" 2>/dev/null ;;
      esac
    done
    # A build-host LC_RPATH is a leaked absolute path even when no load command
    # uses it — winegstreamer.so carries one from the staged prefix.
    for rp in $(rpath_of "$f"); do
      case "$rp" in
        "$stage"/*|"$prefix"/*) install_name_tool -delete_rpath "$rp" "$f" 2>/dev/null ;;
      esac
    done
    # @rpath has to reach <artifact>/lib from wherever this file sits, expressed
    # relative to the file itself so the tree can be moved anywhere.
    rel=${f#$dest/}
    depth=$(printf '%s' "${rel%/*}" | awk -F/ '{print NF}')
    up=''
    while [ "$depth" -gt 0 ]; do up="../$up"; depth=$((depth - 1)); done
    add_rpath "$f" "@loader_path/${up}lib"
  done
}

# rewrite_icd_json <upstream> <out> <library_path>
rewrite_icd_json() {
  python3 - "$1" "$2" "$3" <<'ICDPY'
import json, sys
src, out, libpath = sys.argv[1:4]
m = json.load(open(src))
m["ICD"]["library_path"] = libpath
with open(out, "w") as f:
    json.dump(m, f, indent=4)
    f.write("\n")
ICDPY
}

# stage_vulkan <dest> <stage> — the loader, the ICD and its manifest
#
# Nothing in the Wine tree links libvulkan: dlls/win32u/vulkan.c dlopens it by
# bare soname. No dependency walk can find it, so it is copied by name, under
# both the soname Wine asks for and the real file behind it.
stage_vulkan() {
  local dest=$1 stage=$2 real
  mkdir -p "$dest/share/vulkan/icd.d" "$dest/lib"
  real=$(basename "$(readlink "$stage/lib/libvulkan.1.dylib" 2>/dev/null)")
  [ -n "$real" ] || real=libvulkan.1.dylib
  cp -p "$stage/lib/$real" "$dest/lib/$real"
  chmod u+w "$dest/lib/$real"
  [ "$real" = libvulkan.1.dylib ] || ln -sf "$real" "$dest/lib/libvulkan.1.dylib"

  cp -p "$stage/lib/libMoltenVK.dylib" "$dest/lib/libMoltenVK.dylib"
  chmod u+w "$dest/lib/libMoltenVK.dylib"
  rewrite_icd_json "$stage/share/vulkan/icd.d/MoltenVK_icd.json" \
                   "$dest/share/vulkan/icd.d/MoltenVK_icd.json" \
                   ../../../lib/libMoltenVK.dylib
}

# resign <dest> — install-name and packaging changes invalidate existing code
# signatures. An ad-hoc signature is what every Wine binary here already needs
# on Apple silicon, so every Mach-O we stage is signed uniformly.
resign() {
  local dest=$1 f failed=""
  for f in $(mach_o_files "$dest"); do
    codesign --force --sign - --timestamp=none "$f" >/dev/null 2>&1 || failed="$failed ${f#$dest/}"
  done
  if [ -n "$failed" ]; then
    printf '  FAIL could not ad-hoc sign:%s\n' "$failed" >&2
    return 1
  fi
}

# stage_sonames <dest> <stage> <wine-builddir>
#
# Wine reaches most of its host libraries by dlopen'ing a soname recorded at
# configure time, not by linking them: config.h has one SONAME_LIB* per
# library. Nothing in the tree references them, so the dependency closure
# cannot find them, and without this the artifact silently ships no freetype,
# no gnutls and no SDL2 — each of which fails at runtime, not at packaging.
stage_sonames() {
  local dest=$1 stage=$2 builddir=$3 soname missing=""
  for soname in $(sed -n 's/^#define SONAME_[A-Z0-9_]* "\(.*\)"$/\1/p' \
                      "$builddir/include/config.h" | sort -u); do
    [ -e "$dest/lib/$soname" ] && continue
    if [ -e "$stage/lib/$soname" ]; then
      cp -pL "$stage/lib/$soname" "$dest/lib/$soname"
      chmod u+w "$dest/lib/$soname"
    else
      # a soname configure recorded from a system library, not ours
      missing="$missing $soname"
    fi
  done
  [ -n "$missing" ] && printf '  %s   dlopened from the system, not bundled:%s\n' "--" "$missing"
  return 0
}

# stage_licences <dest> <root> — verbatim upstream licences, from the exact
# trees that were built, not from a retyped copy. Missing one is a failure: the
# LGPL obligation is on the binary we ship, so a gap here is a compliance gap.
stage_licences() {
  local dest=$1 root=$2 pair name path missing=""
  local drop="$root/sources/crossover-26.3.0" work="$root/.build/work"
  mkdir -p "$dest/licenses"

  for pair in "wine:$drop/wine/LICENSE" \
              "wine-COPYING.LIB:$drop/wine/COPYING.LIB" \
              "freetype:$work/freetype/LICENSE.TXT" \
              "glib:$work/glib/COPYING" \
              "gvdb:$work/glib/subprojects/gvdb/COPYING" \
              "gmp:$work/gmp/COPYING.LESSERv3" \
              "gnutls:$work/gnutls/LICENSE" \
              "gstreamer:$work/gstreamer/LICENSE" \
              "libffi:$work/libffi/LICENSE" \
              "libusb:$work/libusb/COPYING" \
              "nettle:$work/nettle/COPYING.LESSERv3" \
              "pcre2:$work/pcre2/LICENCE" \
              "proxy-libintl:$work/proxy-libintl/COPYING" \
              "sdl2:$work/sdl2/LICENSE.txt" \
              "vulkan-headers:$work/vulkan-headers/LICENSE.md" \
              "vulkan-loader:$work/vulkan-loader/LICENSE.txt" \
              "moltenvk:$drop/MoltenVK/LICENSE" \
              "moltenvk-glslang:$work/moltenvk-glslang/LICENSE.txt" \
              "moltenvk-spirv-cross:$drop/MoltenVK/External/SPIRV-Cross/LICENSE" \
              "moltenvk-cereal:$work/moltenvk-cereal/LICENSE" \
              "dxvk:$drop/dxvk/LICENSE" \
              "vkd3d:$drop/wine/libs/vkd3d/COPYING"; do
    name=${pair%%:*}; path=${pair#*:}
    if [ -f "$path" ]; then
      cp -p "$path" "$dest/licenses/$name-LICENSE"
    else
      missing="$missing $name"
    fi
  done

  if [ -n "$missing" ]; then
    printf '  FAIL licence file missing for:%s\n' "$missing" >&2
    printf '       the work trees under .build/work are where they live; re-run: make deps\n' >&2
    return 1
  fi
}

# DXVK is an optional per-environment renderer, not a Wine builtin. Keep its
# native DLLs in a payload directory for GameBeyond to install/remove from a
# prefix; never overwrite the artifact's builtin Wine modules.
stage_renderers() {
  local dest=$1 root=$2 src="$root/.build/renderer/dxvk" arch dll
  [ -f "$src/SHA256SUMS" ] || {
    printf '  FAIL DXVK renderer is not built — run: make build-dxvk\n' >&2
    return 1
  }
  mkdir -p "$dest/share/gamebeyond/renderers"
  cp -a "$src" "$dest/share/gamebeyond/renderers/dxvk"
  for arch in i386-windows x86_64-windows; do
    for dll in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do
      [ -f "$dest/share/gamebeyond/renderers/dxvk/$arch/$dll.dll" ] || {
        printf '  FAIL staged DXVK %s is missing %s.dll\n' "$arch" "$dll" >&2
        return 1
      }
    done
  done

  stage_dxmt "$dest" "$root" || return 1
}

# DXMT is staged only when it has been built. It is not built on a host without
# the Metal shader compiler (scripts/build-dxmt.sh preflight explains why), and
# an artifact must not claim a renderer it does not carry, so absence is left
# to the manifest rather than failing the package.
stage_dxmt() {
  local dest=$1 root=$2 src="$root/.build/renderer/dxmt" arch dll
  [ -f "$src/SHA256SUMS" ] || return 0
  mkdir -p "$dest/share/gamebeyond/renderers" "$dest/licenses"
  cp -a "$src" "$dest/share/gamebeyond/renderers/dxmt"
  for arch in i386-windows x86_64-windows; do
    for dll in d3d10core d3d11 dxgi winemetal; do
      [ -f "$dest/share/gamebeyond/renderers/dxmt/$arch/$dll.dll" ] || {
        printf '  FAIL staged DXMT %s is missing %s.dll\n' "$arch" "$dll" >&2
        return 1
      }
    done
  done
  # One unix library serves both bitnesses: 32-bit has no unix half of its own
  # and thunks into this one through WoW64.
  [ -f "$dest/share/gamebeyond/renderers/dxmt/x86_64-unix/winemetal.so" ] || {
    printf '  FAIL staged DXMT is missing x86_64-unix/winemetal.so\n' >&2
    return 1
  }
  # winemetal is a Wine builtin: Wine binds a unix library only to a builtin
  # image, and winemetal.so links winemac.so and ntdll.so through
  # @loader_path. So it lives in the engine's own lib/wine beside them, where
  # it is inert until DXMT's front ends are installed into a prefix; only those
  # front ends stay in the per-prefix payload.
  for arch in i386-windows x86_64-windows; do
    mv "$dest/share/gamebeyond/renderers/dxmt/$arch/winemetal.dll" \
       "$dest/lib/wine/$arch/winemetal.dll" || return 1
  done
  mv "$dest/share/gamebeyond/renderers/dxmt/x86_64-unix/winemetal.so" \
     "$dest/lib/wine/x86_64-unix/winemetal.so" || return 1
  rmdir "$dest/share/gamebeyond/renderers/dxmt/x86_64-unix" || return 1
  ( cd "$dest/share/gamebeyond/renderers/dxmt" &&
      shasum -a 256 */*.dll LICENSE COPYING.LIB LICENSE.OLD LICENSE.mingw-directx-headers LICENSE.llvm >SHA256SUMS ) \
    || return 1
  cp -p "$src/LICENSE" "$dest/licenses/dxmt-LICENSE" || return 1
  cp -p "$src/COPYING.LIB" "$dest/licenses/dxmt-COPYING.LIB" || return 1
  cp -p "$src/LICENSE.OLD" "$dest/licenses/dxmt-mit-LICENSE" || return 1
  cp -p "$src/LICENSE.mingw-directx-headers" "$dest/licenses/dxmt-directx-headers-LICENSE" || return 1
  cp -p "$src/LICENSE.llvm" "$dest/licenses/dxmt-llvm-LICENSE" || return 1
}

# stage_renderer_tool <dest> <root> — the supported renderer selector.
#
# Shipped verbatim from scripts/artifact/ rather than generated here, so the
# tool the artifact carries is the same text the self-test drives. It reads the
# descriptor written next to it and holds no renderer rules of its own.
stage_renderer_tool() {
  local dest=$1 root=$2 src="$root/scripts/artifact/engine-renderer.sh"
  [ -f "$src" ] || { printf '  FAIL missing %s\n' "${src#$root/}" >&2; return 1; }
  cp -p "$src" "$dest/bin/engine-renderer.sh" || return 1
  chmod +x "$dest/bin/engine-renderer.sh"
}

# write_env_shim <dest> — how a caller reaches the Vulkan stack in this tree
write_env_shim() {
  local dest=$1
  cat > "$dest/bin/engine-env.sh" <<'SHIM'
#!/bin/sh
# Source this before invoking bin/wine to give the engine its Vulkan stack.
#
# Wine dlopens the Vulkan loader by bare soname ("libvulkan.1.dylib" — see
# dlls/win32u/vulkan.c), so dyld has to be told where this artifact's copy is;
# @rpath does not apply to a dlopen of a leaf name. The Khronos loader then
# finds the Metal driver through an ICD manifest, which is not on any of its
# default search paths either, because this artifact is relocatable.
#
# Both paths are derived from this file's own location, so the artifact can be
# moved anywhere. Nothing the caller has already set is overridden.

# BASH_SOURCE names a sourced file under bash/sh; zsh temporarily sets $0 to
# the sourced file. Falling back to $0 therefore covers both shells used by the
# macOS build and launcher without baking an absolute path into the artifact.
_gbe_source=${BASH_SOURCE:-$0}
_gbe_root=$(cd "$(dirname "$_gbe_source")/.." 2>/dev/null && pwd -P)

DYLD_LIBRARY_PATH="$_gbe_root/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
export DYLD_LIBRARY_PATH

: "${VK_DRIVER_FILES:=$_gbe_root/share/vulkan/icd.d/MoltenVK_icd.json}"
: "${VK_ICD_FILENAMES:=$VK_DRIVER_FILES}"
export VK_DRIVER_FILES VK_ICD_FILENAMES

# A conforming Khronos loader hides a portability ICD from any caller that does
# not request VK_KHR_portability_enumeration. DXVK 1.10.x predates that
# extension and Wine's vkd3d does not ask for it either, so through the loader
# both see no device at all. The audited Wine source carries CodeWeavers'
# explicit library-selection hook; default it to the artifact's own MoltenVK,
# which is the configuration every renderer here was validated on.
#
# CX_ACTIVE_GRAPHICS_BACKEND is the *name of that hook's gate*, not the name of
# the renderer you selected: dlls/win32u/vulkan.c honours CX_LIBVULKAN only
# while this variable reads "wined3d" or, for a user-supplied D3DMetal that
# other renderers must keep working beside, "d3dmetal". Setting it to "dxvk" or "vkd3d"
# to record a choice silently falls back to the Khronos loader and the device
# disappears. Select a renderer with bin/engine-renderer.sh and leave this
# alone. `:` still preserves a deliberate override for diagnostics.
: "${CX_LIBVULKAN:=libMoltenVK.dylib}"
: "${CX_ACTIVE_GRAPHICS_BACKEND:=wined3d}"
export CX_LIBVULKAN CX_ACTIVE_GRAPHICS_BACKEND

# The Windows-side user name, and therefore C:\users\<name> and everything
# %USERPROFILE% expands to. The audited drop hardcoded "crossover";
# patches/wine-11.0-drop-hardcoded-username.patch removes that and makes ntdll
# keep a WINEUSERNAME the caller exported, so this one value has to be set on
# every run — at prefix creation and afterwards — or an existing prefix's
# profile directory stops matching the running identity.
: "${WINEUSERNAME:=gamebeyond}"
export WINEUSERNAME

if [ -d "$_gbe_root/lib/gstreamer-1.0" ]; then
  : "${GST_PLUGIN_SYSTEM_PATH:=$_gbe_root/lib/gstreamer-1.0}"
  export GST_PLUGIN_SYSTEM_PATH
fi

unset _gbe_source _gbe_root
SHIM
  chmod +x "$dest/bin/engine-env.sh"
}

package_artifact() {
  local prefix=$1 stage=$2 dest=$3 wine_version=$4 drop_version=$5 builddir=$6
  local root; root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

  case "$dest" in
    "$root/artifacts/"*) rm -rf -- "$dest" ;;
    *) printf '  FAIL refusing to remove a path outside artifacts/: %s\n' "$dest" >&2; return 1 ;;
  esac
  mkdir -p "$dest"

  cp -a "$prefix/bin" "$dest/bin"
  cp -a "$prefix/lib" "$dest/lib"
  cp -a "$prefix/share" "$dest/share"

  # GStreamer's plugins are dlopened by winegstreamer, so they belong in the
  # tree even though nothing links them.
  if [ -d "$stage/lib/gstreamer-1.0" ]; then
    mkdir -p "$dest/lib/gstreamer-1.0"
    find "$stage/lib/gstreamer-1.0" -name '*.dylib' -exec cp -p {} "$dest/lib/gstreamer-1.0/" \;
  fi

  stage_vulkan "$dest" "$stage"
  stage_renderers "$dest" "$root" || return 1
  stage_sonames "$dest" "$stage" "$builddir"
  copy_dependency_closure "$dest" "$stage"
  relink "$dest" "$stage" "$prefix"
  resign "$dest" || return 1
  stage_licences "$dest" "$root" || return 1
  write_env_shim "$dest"
  stage_renderer_tool "$dest" "$root" || return 1
  "$root/scripts/scrub-build-paths.sh" "$dest" || return 1
  python3 "$root/scripts/lib/renderer-descriptor.py" \
      "$dest" "$root" "$(basename "$dest")" "$wine_version" || return 1
  python3 "$root/scripts/lib/artifact-manifest.py" \
      "$dest" "$root" "$wine_version" "$drop_version" || return 1
}
