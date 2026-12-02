#!/usr/bin/env bash
# Build one isolated x86_64 Wine wined3d.dll against the standalone vkd3d SDK
# and place it in a disposable clone of our source-built engine artifact.
#
# This is an experiment, not a production package. It changes the vkd3d source
# snapshot, static/shared topology and build flags together. A positive result
# therefore identifies a useful build shape, not one isolated causal variable.
#
#   scripts/build-vkd3d-wine-overlay.sh [options]
#     --arch 64         the only supported architecture
#     --jobs N          parallel jobs (default: host core count)
#     --preflight       validate inputs without configuring or compiling
#     --list            report inputs and the most recent overlay
#     -h, --help        show this help

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
# shellcheck source=lib/build-path-map.sh
. "$ROOT/scripts/lib/build-path-map.sh" || exit 1

BUILD="$ROOT/.build"
WINE_SRC="$ROOT/sources/crossover-26.3.0/wine"
CONFIG_ENV="$ROOT/scripts/lib/wine-configure-env.sh"
STAGE="$BUILD/stage"
PE_BIN="$BUILD/pe-bin"
SDK="$BUILD/renderer/vkd3d/sdk/x86_64-windows"
VKD3D_OUT="$BUILD/renderer/vkd3d"
BUILDDIR="$BUILD/work/wine-vkd3d-overlay"
PREFIX="$BUILD/work/wine-vkd3d-overlay-prefix"
RUNTIME="$BUILD/runtime"
LOGS="$BUILD/logs"
TARGET=dlls/wined3d/x86_64-windows/wined3d.dll
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
MODE=build
RUN_ID=$(date -u +%Y%m%d-%H%M%S)-$$
OVERLAY=""
ARTIFACT=""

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
        64) ;;
        32|32,64|64,32|both) die "the standalone SDK is x86_64-only; refusing an i386 Wine module" ;;
        *) die "--arch takes 64" ;;
      esac ;;
    --jobs) shift; JOBS=${1:-} ;;
    --preflight) MODE=preflight ;;
    --list) MODE=list ;;
    -h|--help) sed -n '8,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
case "$JOBS" in ''|*[!0-9]*|0) die "--jobs takes a positive integer" ;; esac

sha_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
imports_of() {
  "$PE_BIN/x86_64-w64-mingw32-objdump" -p "$1" 2>/dev/null \
    | sed -n 's/^[[:space:]]*DLL Name: //p' | tr 'A-Z' 'a-z' | LC_ALL=C sort -u
}
exports_of() {
  "$PE_BIN/x86_64-w64-mingw32-objdump" -p "$1" 2>/dev/null \
    | sed -n '/The Export Tables/,/The Function Table/p' \
    | sed -n 's/^[[:space:]]*\[[[:space:]]*[0-9][0-9]*\][[:space:]]*+[[:space:]]*[0-9a-fA-F][0-9a-fA-F]*[[:space:]]\(.*\)$/\1/p' \
    | LC_ALL=C sort
}

find_artifact() {
  local version candidate
  version=$(tr -d '[:space:]' <"$ROOT/VERSION" 2>/dev/null)
  candidate="$ROOT/artifacts/gamebeyond-engine-$version"
  [ -d "$candidate" ] || die "current source-built artifact is missing: artifacts/gamebeyond-engine-$version"
  [ ! -L "$candidate" ] || die "the source-built artifact may not be a symlink"
  ARTIFACT=$(cd "$candidate" && pwd -P) || die "cannot resolve the source-built artifact"
  [ -x "$ARTIFACT/bin/wine" ] && [ -d "$ARTIFACT/lib/wine/x86_64-windows" ] \
    || die "$ARTIFACT does not look like a GameBeyond Engine artifact"
}

preflight() {
  local archive names headers resolved
  [ ! -L "$BUILD" ] || die ".build may not be a symlink for this destructive build"
  resolved=$(cd "$BUILD" 2>/dev/null && pwd -P) || die ".build is missing — run: make deps"
  [ "$resolved" = "$BUILD" ] || die ".build resolves outside the repository"
  [ -f "$WINE_SRC/configure" ] || die "audited Wine source missing — run: make verify-source"
  [ -f "$CONFIG_ENV" ] || die "shared Wine configure definition is missing"
  [ -d "$STAGE/lib/pkgconfig" ] || die "staged dependencies missing — run: make deps"
  for archive in clang objdump; do
    [ -x "$PE_BIN/x86_64-w64-mingw32-$archive" ] \
      || die "PE toolchain missing — run: make deps"
  done
  [ -f "$VKD3D_OUT/SHA256SUMS" ] \
    || die "standalone vkd3d missing — run: make build-vkd3d-pe"
  (cd "$VKD3D_OUT" && shasum -a 256 -c SHA256SUMS >/dev/null) \
    || die "standalone vkd3d checksum verification failed"
  names=$(cd "$SDK/lib" 2>/dev/null && find . -maxdepth 1 -type f -name '*.dll.a' -print | LC_ALL=C sort | tr '\n' ' ')
  [ "$names" = "./libvkd3d-shader.dll.a ./libvkd3d-utils.dll.a ./libvkd3d.dll.a " ] \
    || die "the SDK is not exactly the three expected x86_64 import libraries"
  headers=$(find "$SDK/include/vkd3d" -maxdepth 1 -type f -name '*.h' 2>/dev/null | wc -l | tr -d ' ')
  [ "$headers" -eq 15 ] || die "the standalone SDK does not contain its 15 generated headers"
  find_artifact
  if find "$ARTIFACT" -print | tr 'A-Z' 'a-z' \
      | grep -E 'd3dmetal|libd3dshared|apple_gptk|gptk|atidxx|nvapi|nvngx' >/dev/null; then
    die "the source-built artifact contains a non-redistributable renderer name"
  fi
  ok "audited Wine source, staged dependencies and x86_64 PE toolchain"
  ok "standalone vkd3d SDK: 15 headers, 3 import libraries, checksums valid"
  ok "source-built artifact: ${ARTIFACT#$ROOT/} (no installed-product payload)"
}

list_inputs() {
  find_artifact
  say "GameBeyond Engine — external-vkd3d Wine overlay"
  say "  source    ${WINE_SRC#$ROOT/}"
  say "  sdk       ${SDK#$ROOT/}"
  say "  build     ${BUILDDIR#$ROOT/}"
  say "  artifact  ${ARTIFACT#$ROOT/}"
  say "  scope     x86_64 wined3d only; disposable experimental overlay"
  local latest
  latest=$(find "$RUNTIME" -maxdepth 1 -type d -name 'gbe-vkd3d-overlay-*' 2>/dev/null | LC_ALL=C sort | tail -1)
  [ -n "$latest" ] && say "  latest    ${latest#$ROOT/}" || say "  latest    not built"
}

remove_builddir() {
  local parent
  mkdir -p "$BUILD/work" || die "cannot create .build/work"
  parent=$(cd "$BUILD/work" && pwd -P) || die "cannot resolve .build/work"
  [ "$parent" = "$BUILD/work" ] || die "refusing a symlinked .build/work directory"
  [ "$BUILDDIR" = "$ROOT/.build/work/wine-vkd3d-overlay" ] \
    || die "refusing to clean unexpected build path $BUILDDIR"
  [ ! -L "$BUILDDIR" ] || die "refusing to clean a symlinked build directory"
  rm -rf -- "$BUILDDIR"
}

configure_wine() {
  local status
  remove_builddir
  mkdir -p "$BUILDDIR" "$LOGS"
  # shellcheck source=lib/wine-configure-env.sh
  . "$CONFIG_ENV" || die "cannot source the shared Wine configure definition"
  wine_configure_env "$STAGE" "$PE_BIN"
  export VKD3D_PE_CFLAGS="-I$SDK/include/vkd3d"
  export VKD3D_PE_LIBS="-L$SDK/lib -lvkd3d-utils -lvkd3d -lvkd3d-shader"

  set --
  while IFS= read -r arg; do set -- "$@" "$arg"; done <<EOF
$(wine_configure_args "$PREFIX")
EOF
  : > "$LOGS/wine-vkd3d-overlay-configure.log"
  (cd "$BUILDDIR" && "$WINE_SRC/configure" "$@") \
    >"$LOGS/wine-vkd3d-overlay-configure.log" 2>&1
  status=$?
  [ "$status" -eq 0 ] || {
    tail -40 "$LOGS/wine-vkd3d-overlay-configure.log" | sed 's/^/       /' >&2
    die "alternate Wine configure exited $status"
  }
  ok "isolated Wine configure completed"
}

verify_config() {
  local makefile="$BUILDDIR/Makefile" rule
  [ -f "$makefile" ] || die "alternate configure produced no Makefile"
  grep -Fqx "VKD3D_PE_CFLAGS = -I$SDK/include/vkd3d" "$makefile" \
    || die "alternate configure did not retain the standalone SDK headers"
  grep -Fqx "VKD3D_PE_LIBS = -L$SDK/lib -lvkd3d-utils -lvkd3d -lvkd3d-shader" "$makefile" \
    || die "alternate configure did not retain the standalone SDK import libraries"
  rule=$(sed -n '/^dlls\/wined3d\/x86_64-windows\/wined3d.dll:/,/^dlls\/wined3d\/x86_64-windows\/libwined3d.a:/p' "$makefile")
  printf '%s\n' "$rule" | grep -Fq -- "-L$SDK/lib" \
    || die "x86_64 wined3d does not link from the standalone SDK"
  for lib in -lvkd3d-utils -lvkd3d -lvkd3d-shader; do
    printf '%s\n' "$rule" | grep -Fq -- "$lib" \
      || die "x86_64 wined3d link rule is missing $lib"
  done
  if printf '%s\n' "$rule" | grep -q 'libs/vkd3d/x86_64-windows/libvkd3d.a'; then
    die "x86_64 wined3d still depends on Wine bundled vkd3d"
  fi
  ok "generated target uses external VKD3D_PE_LIBS and no bundled vkd3d archive"
}

build_module() {
  : > "$LOGS/wine-vkd3d-overlay-build.log"
  if ! (cd "$BUILDDIR" && make -j"$JOBS" "$TARGET") \
      >"$LOGS/wine-vkd3d-overlay-build.log" 2>&1; then
    tail -40 "$LOGS/wine-vkd3d-overlay-build.log" | sed 's/^/       /' >&2
    die "alternate x86_64 wined3d build failed"
  fi
  ok "built only the x86_64 wined3d target"
}

verify_module() {
  local built="$BUILDDIR/$TARGET" base="$ARTIFACT/lib/wine/x86_64-windows/wined3d.dll"
  local got expected="$BUILD/work/wine-vkd3d-overlay-expected-imports"
  [ -f "$built" ] || die "target did not produce $TARGET"
  file "$built" | grep -F 'PE32+ executable' | grep -Fq 'x86-64' \
    || die "alternate wined3d is not PE32+ x86-64"
  head -c 512 "$built" | strings | grep -c 'Wine builtin DLL' >/dev/null \
    || die "alternate wined3d lacks the Wine builtin marker"
  printf '%s\n' libvkd3d-1.dll libvkd3d-shader-1.dll libvkd3d-utils-1.dll \
    | LC_ALL=C sort > "$expected"
  got=$(imports_of "$built" | grep '^libvkd3d.*-1\.dll$' || true)
  [ "$got" = "$(cat "$expected")" ] \
    || die "alternate wined3d does not import all three standalone vkd3d DLLs"
  exports_of "$base" > "$BUILD/work/wine-vkd3d-overlay-base-exports"
  exports_of "$built" > "$BUILD/work/wine-vkd3d-overlay-alt-exports"
  cmp -s "$BUILD/work/wine-vkd3d-overlay-base-exports" "$BUILD/work/wine-vkd3d-overlay-alt-exports" \
    || die "alternate wined3d export surface differs from the packaged baseline"
  ok "PE32+ x86-64 builtin; all three standalone DLL imports; exports unchanged"
}

overlay_path_ok() {
  case "${1:-}" in "$RUNTIME"/gbe-vkd3d-overlay-"$RUN_ID") ;; *) return 1 ;; esac
  [ -n "${1:-}" ] && [ ! -L "$1" ]
}

cleanup_partial() {
  [ -n "$OVERLAY" ] && overlay_path_ok "$OVERLAY" && [ -d "$OVERLAY" ] \
    && rm -rf -- "$OVERLAY"
}

stage_overlay() {
  local built="$BUILDDIR/$TARGET" arch=x86_64-windows dll resolved
  mkdir -p "$RUNTIME"
  resolved=$(cd "$RUNTIME" && pwd -P) || die "cannot resolve .build/runtime"
  [ "$resolved" = "$RUNTIME" ] || die "refusing a symlinked .build/runtime directory"
  OVERLAY="$RUNTIME/gbe-vkd3d-overlay-$RUN_ID"
  overlay_path_ok "$OVERLAY" || die "refusing unexpected overlay path $OVERLAY"
  [ ! -e "$OVERLAY" ] || die "overlay already exists: $OVERLAY"
  trap 'status=$?; [ "$status" -eq 0 ] || cleanup_partial; exit "$status"' EXIT
  if ! cp -Rc "$ARTIFACT" "$OVERLAY" 2>/dev/null; then
    # A failed clonefile copy can leave a partial destination. Remove only the
    # exact run-scoped path before the ordinary-copy fallback, or cp would nest
    # the artifact inside it.
    cleanup_partial
    cp -R "$ARTIFACT" "$OVERLAY" || die "cannot clone the source-built artifact"
  fi
  : > "$OVERLAY/.gbe-vkd3d-overlay"
  cp -f "$built" "$OVERLAY/lib/wine/$arch/wined3d.dll" \
    || die "cannot stage alternate wined3d"
  for dll in libvkd3d-1 libvkd3d-shader-1 libvkd3d-utils-1; do
    cp "$VKD3D_OUT/$arch/$dll.dll" "$OVERLAY/lib/wine/$arch/$dll.dll" \
      || die "cannot stage $dll.dll"
  done
  cp "$VKD3D_OUT/LICENSE" "$OVERLAY/licenses/standalone-vkd3d-LICENSE" \
    || die "cannot stage the standalone vkd3d licence"

  python3 - "$ARTIFACT" "$OVERLAY" "$RUN_ID" <<'PY'
import hashlib, json, os, sys
base, overlay, run_id = sys.argv[1:]
control = {".gbe-vkd3d-overlay"}
allowed = control | {
    "lib/wine/x86_64-windows/wined3d.dll",
    "lib/wine/x86_64-windows/libvkd3d-1.dll",
    "lib/wine/x86_64-windows/libvkd3d-shader-1.dll",
    "lib/wine/x86_64-windows/libvkd3d-utils-1.dll",
    "licenses/standalone-vkd3d-LICENSE",
}
def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()
def tree(root):
    out = {}
    for parent, dirs, files in os.walk(root):
        dirs.sort(); files.sort()
        for name in list(dirs):
            path = os.path.join(parent, name)
            if os.path.islink(path):
                out[os.path.relpath(path, root)] = {"kind": "symlink", "target": os.readlink(path)}
                dirs.remove(name)
        for name in files:
            path = os.path.join(parent, name)
            rel = os.path.relpath(path, root)
            if os.path.islink(path):
                out[rel] = {"kind": "symlink", "target": os.readlink(path)}
            else:
                out[rel] = {"kind": "file", "sha256": digest(path), "bytes": os.path.getsize(path)}
    return out
before, after = tree(base), tree(overlay)
changed = sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))
if set(changed) != allowed:
    raise SystemExit("overlay diff escaped allowlist: " + ", ".join(changed))
manifest = {
    "schema": 1,
    "kind": "disposable-external-vkd3d-wined3d-overlay",
    "run_id": run_id,
    "source_artifact": os.path.basename(base.rstrip(os.sep)),
    "scope": "x86_64 only",
    "causal_limit": "source snapshot, linkage topology and build flags change together",
    "changes": [{"path": k, "before": before.get(k), "after": after.get(k)} for k in changed],
}
with open(os.path.join(overlay, "EXPERIMENT-MANIFEST.json"), "w") as f:
    json.dump(manifest, f, indent=2, sort_keys=True); f.write("\n")
PY
  [ -s "$OVERLAY/EXPERIMENT-MANIFEST.json" ] || die "overlay manifest was not written"
  trap - EXIT
  ok "disposable overlay exact-diff manifest written"
  ok "overlay ready: ${OVERLAY#$ROOT/}"
}

say "GameBeyond Engine — external-vkd3d Wine overlay"
say "  scope   x86_64 wined3d only; production artifact remains read-only"
case "$MODE" in
  list) list_inputs; exit 0 ;;
  preflight) step preflight; preflight; exit 0 ;;
esac
step preflight
preflight
step configure
configure_wine
verify_config
step build
build_module
verify_module
step overlay
stage_overlay
