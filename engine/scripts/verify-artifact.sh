#!/usr/bin/env bash
# Enforces the M3 artifact contract (docs/app-integration.md)
# and the M6 licence-compliance gate.
#
# Read-only apart from a relocation test, which copies the artifact into a
# mktemp directory and runs it from there — the only honest way to check the
# claim "relocatable", since every link in the tree is supposed to be
# @loader_path relative.
#
#   scripts/verify-artifact.sh [artifact-dir] [--no-relocation-test]
#
# With no directory it verifies the tree VERSION names, else the single tree under artifacts/.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
. "$ROOT/scripts/lib/contamination-scan.sh"
. "$ROOT/scripts/lib/pick-artifact.sh"

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
fail=0
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1"; fail=$((fail+1)); }
skip() { printf '  %s--%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 2; }

RELOCATE=1; ART=""
while [ $# -gt 0 ]; do
  case "$1" in
    --no-relocation-test) RELOCATE=0 ;;
    -h|--help) echo "usage: scripts/verify-artifact.sh [artifact-dir] [--no-relocation-test]"; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) ART=$1 ;;
  esac
  shift
done

if [ -z "$ART" ]; then
  ART=$(gbe_pick_artifact "$ROOT")
  case $? in
    1) die "no artifact under artifacts/ — run: make build-wine" ;;
    2) die "$ART artifacts under artifacts/, none named for VERSION; name the one to verify" ;;
  esac
fi
ART=$(cd "$ART" 2>/dev/null && pwd -P) || die "no such artifact directory"

work=$(mktemp -d "${TMPDIR:-/tmp}/gbe-artifact.XXXXXX") || die "mktemp failed"
case "$work" in
  /*/gbe-artifact.*) trap 'rm -rf -- "$work"' EXIT ;;
  *) die "mktemp returned an unexpected path: $work" ;;
esac

echo "GameBeyond Engine — artifact contract"
echo "  artifact  ${ART#$ROOT/}"

# every Mach-O in the tree, computed once
mach_o() {
  find "$1" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0 \
    | xargs -0 file 2>/dev/null | sed -n 's/^\(.*\):[[:space:]][[:space:]]*Mach-O .*$/\1/p'
}
mach_o "$ART" > "$work/macho"
count=$(wc -l < "$work/macho" | tr -d ' ')

# otool -L prints the header, then the file's own install name, then the real
# dependencies. The id is not a dependency: counting it makes every dylib look
# like it depends on itself, which reads as a dangling @rpath entry.
needed_libs() {
  local self; self=$(otool -D "$1" 2>/dev/null | tail -n +2 | head -1)
  otool -L "$1" 2>/dev/null | tail -n +2 | awk '{print $1}' \
    | while IFS= read -r lib; do [ "$lib" = "$self" ] || printf '%s\n' "$lib"; done
}

echo
echo "the binaries run"
WINE_VERSION=$(sed -n 's/.*"wine_version": "\(.*\)".*/\1/p' "$ART/MANIFEST.json" 2>/dev/null)
if [ -x "$ART/bin/wine" ]; then
  got=$("$ART/bin/wine" --version 2>&1)
  if [ "$got" = "wine-$WINE_VERSION" ]; then ok "bin/wine --version → $got"
  else bad "bin/wine --version printed '$got', expected 'wine-$WINE_VERSION'"; fi
else
  bad "bin/wine missing or not executable"
fi
if [ -x "$ART/bin/wineserver" ]; then
  # -h prints usage and exits without touching or creating a prefix
  if "$ART/bin/wineserver" -h >"$work/ws" 2>&1 || grep -qi 'usage' "$work/ws"; then
    ok "bin/wineserver runs — $(head -1 "$work/ws")"
  else
    bad "bin/wineserver did not run: $(head -3 "$work/ws" | tr '\n' ' ')"
  fi
else
  bad "bin/wineserver missing or not executable"
fi

echo
echo "new-WoW64 layout"
for d in i386-windows x86_64-windows x86_64-unix; do
  n=$(find "$ART/lib/wine/$d" -type f 2>/dev/null | wc -l | tr -d ' ')
  if [ -d "$ART/lib/wine/$d" ] && [ "$n" -gt 0 ]; then ok "lib/wine/$d — $n files"
  else bad "lib/wine/$d missing or empty"; fi
done
if [ -e "$ART/lib/wine/i386-unix" ]; then
  bad "lib/wine/i386-unix exists — this is not a new-WoW64 build"
else
  ok "lib/wine/i386-unix absent — new WoW64 confirmed"
fi

echo
echo "architecture"
: > "$work/arch"
while IFS= read -r f; do
  a=$(lipo -archs "$f" 2>/dev/null)
  [ "$a" = "x86_64" ] || printf '%s (%s)\n' "${f#$ART/}" "$a" >> "$work/arch"
done < "$work/macho"
if [ "$count" -eq 0 ]; then bad "no Mach-O files found in the artifact"
elif [ ! -s "$work/arch" ]; then ok "$count Mach-O files, every one x86_64 and nothing else"
else bad "$(wc -l < "$work/arch" | tr -d ' ') file(s) are not x86_64:"; sed 's/^/       /' "$work/arch"; fi

# an install_name_tool edit silently invalidates a signature it did not create,
# and macOS then kills whatever maps the file
: > "$work/sig"
while IFS= read -r f; do
  codesign -v "$f" >/dev/null 2>&1 || printf '%s — %s\n' "${f#$ART/}" \
    "$(codesign -v "$f" 2>&1 | head -1 | sed 's/.*: //')" >> "$work/sig"
done < "$work/macho"
if [ ! -s "$work/sig" ]; then ok "every Mach-O carries a valid signature"
else bad "$(wc -l < "$work/sig" | tr -d ' ') file(s) fail codesign -v:"; sed 's/^/       /' "$work/sig"; fi

pe=$(find "$ART/lib/wine/i386-windows" "$ART/lib/wine/x86_64-windows" -name '*.dll' 2>/dev/null | wc -l | tr -d ' ')
if [ "$pe" -gt 0 ]; then ok "$pe PE modules alongside them (not Mach-O, correctly)"; else bad "no PE modules found"; fi

# A clean legacy #arch=win32 prefix cannot bootstrap from 64-bit service
# programs. Wine disables these i386 targets by default in new-WoW64 builds,
# so enforce the GameBeyond profile contract explicitly.
legacy_missing=""
for p in conhost plugplay rpcss services spoolsv termsv wineboot winemenubuilder wuauserv; do
  [ -f "$ART/lib/wine/i386-windows/$p.exe" ] || legacy_missing="$legacy_missing $p.exe"
done
if [ -z "$legacy_missing" ]; then
  ok "all nine i386 bootstrap/service programs for clean winxp32 prefixes"
else
  bad "missing i386 winxp32 bootstrap/service programs:$legacy_missing"
fi

dxvk_root="$ART/share/gamebeyond/renderers/dxvk"
dxvk_missing=""
for arch in i386-windows x86_64-windows; do
  for dll in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do
    [ -f "$dxvk_root/$arch/$dll.dll" ] || dxvk_missing="$dxvk_missing $arch/$dll.dll"
  done
done
if [ -z "$dxvk_missing" ] && [ -f "$dxvk_root/SHA256SUMS" ]; then
  ok "DXVK renderer payload: six DLLs in both PE architectures, with hashes"
else
  bad "DXVK renderer payload incomplete:$dxvk_missing"
fi

# The hashes are shipped so a caller can check the payload it is about to
# install; a shipped SHA256SUMS that does not verify is worse than none.
if [ -f "$dxvk_root/SHA256SUMS" ]; then
  if ( cd "$dxvk_root" && shasum -a 256 -c SHA256SUMS ) >"$work/dxvk-sums" 2>&1; then
    ok "DXVK payload matches its own SHA256SUMS"
  else
    bad "DXVK payload does not match its SHA256SUMS"
    grep -v ': OK$' "$work/dxvk-sums" | sed 's/^/       /' | head -6
  fi
fi

# A renderer installed into a prefix loads as native. Wine refuses a
# builtin-marked image under a native load order with c0000135, so a marked
# payload here would be a renderer that silently fails at launch rather than
# one that works. The engine's own modules must
# carry the marker, which is the control for this check.
marked=""; unmarked_builtin=""
for arch in i386-windows x86_64-windows; do
  for dll in d3d9 d3d10 d3d10_1 d3d10core d3d11 dxgi; do
    f="$dxvk_root/$arch/$dll.dll"
    [ -f "$f" ] || continue
    head -c 512 "$f" | LC_ALL=C strings -a 2>/dev/null | grep -q 'Wine builtin DLL' \
      && marked="$marked $arch/$dll.dll"
  done
  for dll in d3d9 d3d11; do
    f="$ART/lib/wine/$arch/$dll.dll"
    [ -f "$f" ] || continue
    head -c 512 "$f" | LC_ALL=C strings -a 2>/dev/null | grep -q 'Wine builtin DLL' \
      || unmarked_builtin="$unmarked_builtin $arch/$dll.dll"
  done
done
if [ -z "$marked" ] && [ -z "$unmarked_builtin" ]; then
  ok "DXVK payload carries no Wine builtin marker, and the engine's own modules do"
else
  [ -n "$marked" ] && bad "DXVK payload is builtin-marked and could not load as native:$marked"
  [ -n "$unmarked_builtin" ] && bad "engine modules are missing the builtin marker:$unmarked_builtin"
fi

# DXMT is optional: it needs a Metal shader compiler this host may not have.
# Absent is a recorded fact, not a failure —
# but present and half-staged is, because a caller would select a renderer
# that cannot load.
dxmt_root="$ART/share/gamebeyond/renderers/dxmt"
if [ -d "$dxmt_root" ]; then
  dxmt_missing=""
  for arch in i386-windows x86_64-windows; do
    for dll in d3d10core d3d11 dxgi; do
      [ -f "$dxmt_root/$arch/$dll.dll" ] || dxmt_missing="$dxmt_missing $arch/$dll.dll"
    done
    [ -f "$ART/lib/wine/$arch/winemetal.dll" ] \
      || dxmt_missing="$dxmt_missing lib/wine/$arch/winemetal.dll"
  done
  [ -f "$ART/lib/wine/x86_64-unix/winemetal.so" ] \
    || dxmt_missing="$dxmt_missing lib/wine/x86_64-unix/winemetal.so"
  for t in dxmt-LICENSE dxmt-COPYING.LIB dxmt-mit-LICENSE; do
    [ -f "$ART/licenses/$t" ] || dxmt_missing="$dxmt_missing licenses/$t"
  done
  [ -f "$ART/licenses/dxmt-directx-headers-LICENSE" ] \
    || dxmt_missing="$dxmt_missing licenses/dxmt-directx-headers-LICENSE"
  [ -f "$ART/licenses/dxmt-llvm-LICENSE" ] || dxmt_missing="$dxmt_missing licenses/dxmt-llvm-LICENSE"
  if [ -z "$dxmt_missing" ] && [ -f "$dxmt_root/SHA256SUMS" ]; then
    ok "DXMT: D3D10/11 front ends in both PE architectures with hashes, winemetal as an engine builtin"
  else
    bad "DXMT renderer payload incomplete:$dxmt_missing"
  fi
else
  skip "no DXMT renderer payload — optional, and unbuilt on this host"
fi

echo
echo "linkage"
: > "$work/host"; : > "$work/unresolved"
while IFS= read -r f; do
  needed_libs "$f" | while IFS= read -r lib; do
    case "$lib" in
      /opt/homebrew/*|/usr/local/*|/Applications/CrossOver.app/*|*D3DMetal*|*libd3dshared*)
        printf '%s → %s\n' "${f#$ART/}" "$lib" >> "$work/host" ;;
      /usr/lib/*|/System/Library/*) ;;
      @rpath/*|@loader_path/*|@executable_path/*) ;;
      "$ART"/*) ;;
      *) printf '%s → %s\n' "${f#$ART/}" "$lib" >> "$work/unresolved" ;;
    esac
  done
done < "$work/macho"
if [ ! -s "$work/host" ]; then
  ok "no /opt/homebrew, /usr/local, CrossOver, D3DMetal or libd3dshared reference"
else
  bad "host or proprietary path referenced:"; sed 's/^/       /' "$work/host"
fi
if [ ! -s "$work/unresolved" ]; then
  ok "every reference is a system framework or @rpath-relative"
else
  bad "reference to a path that is neither system nor inside the artifact:"
  sed 's/^/       /' "$work/unresolved"
fi

# An LC_RPATH into the build host is a leaked absolute path even when no load
# command currently uses it. The first packaging pass left one in
# winegstreamer.so, and a check that only reads LC_LOAD_DYLIB does not see it.
: > "$work/rpathleak"
while IFS= read -r f; do
  otool -l "$f" 2>/dev/null | awk '/LC_RPATH/{r=1} r&&/ path /{print $2; r=0}' \
    | while IFS= read -r rp; do
        case "$rp" in
          @loader_path/*|@executable_path/*|@rpath/*) ;;
          *) printf '%s → LC_RPATH %s\n' "${f#$ART/}" "$rp" >> "$work/rpathleak" ;;
        esac
      done
done < "$work/macho"
if [ ! -s "$work/rpathleak" ]; then
  ok "every LC_RPATH is @loader_path relative — no build-host path survives"
else
  bad "absolute LC_RPATH left in the artifact:"; sed 's/^/       /' "$work/rpathleak"
fi

# Wine dlopens most host libraries by a soname baked into config.h. Nothing
# links them, so a linkage sweep cannot tell whether they were shipped at all.
echo
echo "dlopened libraries"
CFG="$ROOT/.build/wine-build/include/config.h"
if [ ! -f "$CFG" ]; then
  skip "no config.h to read sonames from"
else
  : > "$work/soname"
  for soname in $(sed -n 's/^#define SONAME_[A-Z0-9_]* "\(.*\)"$/\1/p' "$CFG" | sort -u); do
    [ -e "$ART/lib/$soname" ] && continue
    # only ours matter; a soname configure found in the system stays there
    [ -e "$ROOT/.build/stage/lib/$soname" ] && printf '%s\n' "$soname" >> "$work/soname"
  done
  if [ ! -s "$work/soname" ]; then
    ok "every soname Wine dlopens that we build is present in lib/"
  else
    bad "built but not shipped, so it will fail at runtime:"
    sed 's/^/       /' "$work/soname"
  fi
fi

echo
echo "linkage (continued)"
# a rewritten install name that does not actually resolve is not a repair
: > "$work/dangling"
while IFS= read -r f; do
  rpaths=$(otool -l "$f" 2>/dev/null | awk '/LC_RPATH/{r=1} r&&/ path /{print $2; r=0}')
  needed_libs "$f" | grep '^@rpath/' | while IFS= read -r lib; do
    leaf=${lib#@rpath/}
    found=0
    for rp in $rpaths; do
      cand=${rp//@loader_path/$(dirname "$f")}
      [ -e "$cand/$leaf" ] && { found=1; break; }
    done
    [ "$found" -eq 1 ] || printf '%s → %s\n' "${f#$ART/}" "$lib" >> "$work/dangling"
  done
done < "$work/macho"
if [ ! -s "$work/dangling" ]; then
  ok "every @rpath reference resolves through the binary's own LC_RPATH"
else
  bad "unresolvable @rpath reference:"; sed 's/^/       /' "$work/dangling"
fi

echo
echo "build-machine paths"
if python3 "$ROOT/scripts/lib/build-paths.py" scan "$ART" "$ROOT" >"$work/paths" 2>&1; then
  ok "no file names the build root or a /Users path"
else
  bad "$(wc -l < "$work/paths" | tr -d ' ') file(s) name a build-machine path — run: scripts/scrub-build-paths.sh"
  head -5 "$work/paths" | sed 's/^/       /'
fi

echo
echo "contents"
hits=$(gbe_scan_dir "$ART" "$GBE_CONTAM_GLOBS")
if [ -z "$hits" ]; then ok "no CrossOver product binary, cx* helper, bottle template/data, D3DMetal or libd3dshared"
else bad "proprietary artefact present:"; printf '       %s\n' $hits; fi

# The source drop branded Wine's built-in iexplore registration as a CrossOver
# product. Provenance belongs in the manifest and licences, never in a Windows
# user's installed-programs list.
if grep -aR -q -e 'CrossOver HTML engine' -e 'Uninstall\\CXHTML' \
     "$ART/lib/wine" 2>/dev/null; then
  bad "Wine payload still exposes CrossOver HTML product branding"
else
  ok "Wine payload has no CrossOver HTML product branding"
fi

# docs/source-audit.md §6: legitimate to build from the drop, never to ship —
# each carries its own GPL corresponding-source/anti-tivoisation obligation
# for no benefit to the engine.
hits=$(gbe_scan_dir "$ART" "$GBE_SHIPLIST_GLOBS")
if [ -z "$hits" ]; then ok "no cabextract, Ghostscript, po4a or busybox (ship-list rule)"
else bad "ship-list component present:"; printf '       %s\n' $hits; fi

n=$(ls "$ART/licenses" 2>/dev/null | wc -l | tr -d ' ')
if [ "$n" -gt 0 ]; then ok "licenses/ — $n files"; else bad "licenses/ missing or empty"; fi
# Everything statically linked into libMoltenVK.dylib, and the DXVK payload the
# check above already requires, needs its licence in the tree — a shipped binary
# whose licence is missing is a compliance failure, not a cosmetic one.
for f in MANIFEST.json share/vulkan/icd.d/MoltenVK_icd.json lib/libMoltenVK.dylib \
         lib/libvulkan.1.dylib bin/engine-env.sh \
         licenses/wine-LICENSE licenses/gnutls-LICENSE \
         licenses/moltenvk-LICENSE licenses/moltenvk-glslang-LICENSE \
         licenses/moltenvk-spirv-cross-LICENSE licenses/moltenvk-cereal-LICENSE \
         licenses/dxvk-LICENSE share/gamebeyond/renderers/dxvk/LICENSE \
         licenses/vkd3d-LICENSE \
         bin/engine-renderer.sh share/gamebeyond/renderers/renderers.json; do
  [ -e "$ART/$f" ] && ok "$f present" || bad "$f missing"
done
if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$ART/MANIFEST.json" 2>/dev/null; then
  ok "MANIFEST.json parses"
  src_sha=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["source_drop"]["sha256"])' "$ART/MANIFEST.json")
  want=$(python3 -c 'import json; print([a for a in json.load(open("checksums/manifest.json"))["artifacts"] if a["role"]=="primary"][0]["sha256"])')
  if [ "$src_sha" = "$want" ]; then ok "MANIFEST.json pins the audited source SHA-256"
  else bad "MANIFEST.json source SHA-256 does not match checksums/manifest.json"; fi
  # Renaming the product must not cost the drop's provenance, and the manifest
  # is where the two now live side by side.
  if ART="$ART" ROOT="$ROOT" python3 - >"$work/manifest-identity" 2>&1 <<'PY'; then
import json, os, sys
m = json.load(open(os.path.join(os.environ["ART"], "MANIFEST.json")))
want = open(os.path.join(os.environ["ROOT"], "VERSION")).read().strip()
problems = []
if m.get("engine_version") != want:
    problems.append("engine_version is %r, VERSION says %r" % (m.get("engine_version"), want))
if m.get("name") != "gamebeyond-engine-" + want:
    problems.append("name is %r, expected gamebeyond-engine-%s" % (m.get("name"), want))
drop = m.get("source_drop") or {}
for field in ("id", "version", "url", "sha256"):
    if not drop.get(field):
        problems.append("source_drop.%s is missing — the drop's provenance must survive the rename" % field)
if m.get("identity", {}).get("windows_user") != "gamebeyond":
    problems.append("identity.windows_user is %r, expected 'gamebeyond'"
                    % m.get("identity", {}).get("windows_user"))
if problems:
    print("\n".join(problems)); sys.exit(1)
PY
    ok "MANIFEST.json states the GameBeyond version, identity and drop provenance"
  else
    bad "MANIFEST.json identity/provenance:"; sed 's/^/       /' "$work/manifest-identity"
  fi
else
  bad "MANIFEST.json is not valid JSON"
fi

# The shim is sourced by callers, so $0 names the caller under bash. Exercise
# that exact path from outside the artifact instead of merely checking the file
# exists. Each value must resolve back into this artifact.
if [ -f "$ART/bin/engine-env.sh" ]; then
  if shim=$(
    cd / && /bin/bash -c '. "$1/bin/engine-env.sh"; printf "%s\n%s\n%s\n" \
      "$DYLD_LIBRARY_PATH" "$VK_DRIVER_FILES" "$GST_PLUGIN_SYSTEM_PATH"' _ "$ART"
  ); then
    shim_dyld=$(printf '%s\n' "$shim" | sed -n '1p')
    shim_vk=$(printf '%s\n' "$shim" | sed -n '2p')
    shim_gst=$(printf '%s\n' "$shim" | sed -n '3p')
    case "$shim_dyld" in "$ART/lib"|"$ART/lib:"*) ;; *) bad "engine-env.sh set an incorrect DYLD_LIBRARY_PATH: $shim_dyld" ;; esac
    [ "$shim_vk" = "$ART/share/vulkan/icd.d/MoltenVK_icd.json" ] \
      || bad "engine-env.sh set an incorrect VK_DRIVER_FILES: $shim_vk"
    [ "$shim_gst" = "$ART/lib/gstreamer-1.0" ] \
      || bad "engine-env.sh set an incorrect GST_PLUGIN_SYSTEM_PATH: $shim_gst"
    case "$shim_dyld|$shim_vk|$shim_gst" in
      "$ART/lib|$ART/share/vulkan/icd.d/MoltenVK_icd.json|$ART/lib/gstreamer-1.0")
        ok "bin/engine-env.sh resolves the artifact when sourced from another cwd" ;;
    esac
  else
    bad "bin/engine-env.sh could not be sourced by bash"
  fi
fi

# The env shim's two CX_* defaults are load-bearing, not cosmetic:
# dlls/win32u/vulkan.c honours CX_LIBVULKAN only while
# CX_ACTIVE_GRAPHICS_BACKEND reads exactly "wined3d", so a shim that set it to
# anything else would silently drop every renderer here back to the Khronos
# loader, which hides MoltenVK from callers that do not request
# VK_KHR_portability_enumeration.
if [ -f "$ART/bin/engine-env.sh" ]; then
  cx=$(cd / && /bin/bash -c '. "$1/bin/engine-env.sh"; printf "%s|%s\n" \
        "$CX_LIBVULKAN" "$CX_ACTIVE_GRAPHICS_BACKEND"' _ "$ART")
  if [ "$cx" = "libMoltenVK.dylib|wined3d" ]; then
    ok "engine-env.sh selects MoltenVK directly through the CX_LIBVULKAN gate"
  else
    bad "engine-env.sh Vulkan selection is not the validated one: $cx"
  fi
fi

# Identity. The shim is the only thing that pins the Windows-side user name, and
# it has to survive into wineboot, so a prefix's C:\users\<name> is the same on
# every host and matches what a later run resolves %USERPROFILE% to.
if [ -f "$ART/bin/engine-env.sh" ]; then
  user=$(cd / && env -u WINEUSERNAME /bin/bash -c '. "$1/bin/engine-env.sh"; printf "%s\n" "$WINEUSERNAME"' _ "$ART")
  if [ "$user" = "gamebeyond" ]; then
    ok "engine-env.sh pins the Windows user name to gamebeyond"
  else
    bad "engine-env.sh WINEUSERNAME is '${user:-<unset>}', expected gamebeyond"
  fi
fi

# Product identity must not carry the vendor's. The source drop's provenance
# belongs in MANIFEST.json and licenses/, not in the name users see.
case "$(basename "$ART")" in
  *cx[0-9]*|*crossover*|*CrossOver*)
    bad "the artifact name '$(basename "$ART")' carries CrossOver branding" ;;
  *) ok "the artifact name carries no CrossOver branding" ;;
esac

echo
echo "renderer contract"
#
# The descriptor is what GameBeyond reads instead of hardcoding a renderer
# list, so an artifact that declares a cell it cannot serve is worse than one
# that declares nothing. Every claim is checked back against this tree.
desc="$ART/share/gamebeyond/renderers/renderers.json"
if [ -f "$desc" ] && python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$desc" 2>/dev/null; then
  ok "renderers.json parses"
  if DESC="$desc" ART="$ART" python3 - >"$work/desc" 2>&1 <<'PY'; then
import json, os, sys
d = json.load(open(os.environ["DESC"]))
art = os.environ["ART"]
problems = []
if d.get("schema") != 1:
    problems.append("schema is %r, expected 1" % d.get("schema"))
if d.get("engine") != os.path.basename(art):
    problems.append("engine is %r, but this artifact is %r"
                    % (d.get("engine"), os.path.basename(art)))
if "wined3d" not in d.get("default_renderer", {}).values():
    problems.append("no api defaults to a builtin renderer")
if "CX_ACTIVE_GRAPHICS_BACKEND" not in d.get("env_contract", {}).get("do_not_override", []):
    problems.append("env_contract does not warn about CX_ACTIVE_GRAPHICS_BACKEND")
supported = 0
for r in d["renderers"]:
    for c in r["apis"]:
        if c["status"] != "supported":
            if not c.get("reason"):
                problems.append("%s/%s/%s is unavailable with no reason"
                                % (r["id"], c["api"], c["bits"]))
            continue
        supported += 1
        if r["kind"] == "builtin":
            if c["dlls"] or c["dll_overrides"]:
                problems.append("%s/%s/%s is builtin but names DLLs to install"
                                % (r["id"], c["api"], c["bits"]))
            continue
        if not c["dlls"] or not c["dll_overrides"]:
            problems.append("%s/%s/%s is a supported payload cell with no DLLs"
                            % (r["id"], c["api"], c["bits"]))
        arch = "i386-windows" if c["bits"] == 32 else "x86_64-windows"
        for dll in c["dlls"]:
            p = os.path.join(art, r["payload"] or "", arch, dll + ".dll")
            if not os.path.isfile(p):
                problems.append("%s/%s/%s names a missing payload file: %s"
                                % (r["id"], c["api"], c["bits"], dll))
        # The override string must name exactly the DLLs the cell installs.
        named = set(c["dll_overrides"].rsplit("=", 1)[0].split(","))
        if named != set(c["dlls"]):
            problems.append("%s/%s/%s overrides %s but installs %s"
                            % (r["id"], c["api"], c["bits"], sorted(named), sorted(c["dlls"])))
if not supported:
    problems.append("no cell is supported at all")
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
    n=$(python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(sum(1 for r in d["renderers"] for c in r["apis"] if c["status"]=="supported"))' "$desc")
    ok "every one of $n declared cells resolves to files in this artifact"
  else
    bad "renderers.json declares something this artifact cannot serve:"
    sed 's/^/       /' "$work/desc" | head -8
  fi
else
  bad "share/gamebeyond/renderers/renderers.json is missing or not valid JSON"
fi

# The selector must work from wherever the artifact sits, because that is the
# only way GameBeyond ever calls it.
if [ -x "$ART/bin/engine-renderer.sh" ]; then
  if ( cd / && "$ART/bin/engine-renderer.sh" list ) >"$work/rlist" 2>&1 \
     && grep -q '^engine: ' "$work/rlist"; then
    ok "bin/engine-renderer.sh lists renderers when run from another cwd"
  else
    bad "bin/engine-renderer.sh could not list renderers:"
    tail -5 "$work/rlist" | sed 's/^/       /'
  fi
  if ( cd / && "$ART/bin/engine-renderer.sh" env --api d3d11 --renderer dxvk ) \
       2>/dev/null | grep -q '^WINEDLLOVERRIDES=d3d11,'; then
    ok "bin/engine-renderer.sh emits a DXVK override string for d3d11"
  else
    bad "bin/engine-renderer.sh did not emit a d3d11 DXVK override string"
  fi
fi

echo
echo "vulkan"
if NO_COLOR=1 "$ROOT/scripts/vulkan-probe.sh" --artifact "$ART" >"$work/vk" 2>&1; then
  ok "loader + ICD enumerate: $(grep -m1 '^  \[0\]' "$work/vk" | sed 's/^ *//')"
else
  bad "the artifact's Vulkan stack did not enumerate a device:"
  tail -5 "$work/vk" | sed 's/^/       /'
fi

echo
echo "relocatable"
if [ "$RELOCATE" -eq 0 ]; then
  skip "relocation test disabled"
else
  moved="$work/moved"
  if cp -a "$ART" "$moved" 2>/dev/null; then
    got=$("$moved/bin/wine" --version 2>&1)
    if [ "$got" = "wine-$WINE_VERSION" ]; then
      ok "bin/wine --version → $got from $moved"
    else
      bad "the artifact does not run from another directory: $got"
    fi
    if NO_COLOR=1 "$ROOT/scripts/vulkan-probe.sh" --artifact "$moved" >"$work/vk2" 2>&1; then
      ok "the Vulkan stack still enumerates after the move"
    else
      bad "the Vulkan stack broke when the artifact moved:"; tail -5 "$work/vk2" | sed 's/^/       /'
    fi
  else
    bad "could not copy the artifact for the relocation test"
  fi
fi

echo
echo "summary"
if [ "$fail" -gt 0 ]; then
  printf '  %d contract failure(s)\n' "$fail"
  exit 1
fi
echo "  the artifact satisfies every contract condition checked here"
exit 0
