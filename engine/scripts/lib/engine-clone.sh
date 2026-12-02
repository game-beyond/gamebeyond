#!/usr/bin/env bash
# Disposable engine clones for the M5 GPU bench.
#
# Sourced, never executed. Defines no state at source time beyond two
# constants, so the self-test can source it and drive every function against
# synthetic trees.
#
# Why this exists: every renderer payload both
# reference products ship carries Wine's "Wine builtin DLL" marker. Wine
# refuses a builtin-marked image under a native load order, and under a builtin
# load order it resolves the module from the engine's own
# lib/wine/<arch>-windows first (system_dll_path, dlls/ntdll/loader.c) --
# WINESYSTEMDLLPATH does not override it. So the only way to measure such a
# payload is to install it *into an engine directory*, which we may not do to
# an installed product. A disposable APFS clone of the engine tree gives us an
# engine directory we own, byte-identical to the product's, that can be thrown
# away afterwards.
#
# The rules this file enforces, because an rm -rf and a cp -f driven by
# variables need a proof rather than a convention:
#
#   * a clone destination is always <runtime>/gbe-bench-engine-*-<run-id>, is
#     never a symlink, and is never inside the source tree;
#   * a clone source must look like a Wine engine tree and must carry no
#     non-redistributable payload (D3DMetal, libd3dshared, apple_gptk,
#     atidxx, nvapi, nvngx) -- if it ever does, we refuse to clone it at all
#     rather than clone it and delete the offending files;
#   * an install writes only under a destination that carries this run's
#     marker file, only to lib/wine/{i386,x86_64}-windows, and only from a
#     payload file that is itself not on the deny list;
#   * nothing here ever opens a path under the installed product for writing.
#
# The source tree is read with find/cp and nothing else. Callers keep the
# installed product's Frameworks directory on DYLD_FALLBACK_LIBRARY_PATH and
# read it in place; only the engine directory is cloned.

# Marker written at the root of every clone. Removal requires it.
GBE_CLONE_MARKER=".gbe-bench-engine-clone"

# Case-insensitive name fragments that may never be cloned or installed.
# D3DMetal and libd3dshared are Apple-proprietary (docs/source-audit.md §4);
# atidxx is an AMD-derived shim; nvapi/nvngx ship beside them.
GBE_CLONE_DENY='d3dmetal|libd3dshared|apple_gptk|gptk|atidxx|nvapi|nvngx'

# Set by engine_clone_create so provenance can record how the copy was made.
GBE_CLONE_METHOD=""

# engine_clone_deny_hit <name-or-path> -> 0 when the deny list matches
engine_clone_deny_hit() {
  printf '%s\n' "$1" | tr 'A-Z' 'a-z' | grep -qE "$GBE_CLONE_DENY"
}

# engine_clone_scan_source <dir>
#
# Prints every path inside <dir> that the deny list matches, relative to <dir>
# so that the enclosing directory names (which we do not control) cannot
# produce a hit. Empty output means the tree is clean.
engine_clone_scan_source() {
  local dir=$1
  [ -d "$dir" ] || return 0
  ( cd "$dir" 2>/dev/null || exit 0
    find . -print 2>/dev/null | tr 'A-Z' 'a-z' | grep -E "$GBE_CLONE_DENY" )
}

# engine_clone_layer_supported <stack> <layer> -> 0 for the cells this
# mechanism covers. Deliberately an allow list: a new layer has to be
# considered for licence and for payload shape before it is added.
engine_clone_layer_supported() {
  case "$1:$2" in
    ref-gb:dxvk|ref-gb:d9vk) return 0 ;;
    *) return 1 ;;
  esac
}

# engine_clone_path <runtime> <stack> <layer> <run-id>
engine_clone_path() {
  printf '%s/gbe-bench-engine-%s-%s-%s\n' "$1" "$2" "$3" "$4"
}

# engine_clone_path_ok <path> <runtime> <run-id>
#
# The single definition of "a path this run is allowed to create and destroy".
engine_clone_path_ok() {
  local p=$1 runtime=$2 run_id=$3
  [ -n "$p" ] && [ -n "$runtime" ] && [ -n "$run_id" ] || return 1
  case "$runtime" in /*) ;; *) return 1 ;; esac
  case "$p" in *..*) return 1 ;; esac
  case "$p" in "$runtime"/gbe-bench-engine-*-"$run_id") ;; *) return 1 ;; esac
  [ -L "$p" ] && return 1
  return 0
}

# engine_clone_create <src> <dest> <runtime> <run-id>
#
# Prints "" on success and a human reason otherwise, the same contract the
# bench's install_layer uses so a refusal becomes a recorded n/a rather than a
# hard failure. Sets GBE_CLONE_METHOD on success.
engine_clone_create() {
  local src=$1 dest=$2 runtime=$3 run_id=$4 offenders
  GBE_CLONE_METHOD=""
  if ! engine_clone_path_ok "$dest" "$runtime" "$run_id"; then
    echo "refusing clone destination $dest: not a run-scoped disposable path"; return
  fi
  [ -e "$dest" ] && { echo "clone destination $dest already exists"; return; }
  [ -L "$src" ] && { echo "engine source $src is a symlink"; return; }
  [ -d "$src" ] || { echo "no engine tree at $src"; return; }
  [ -x "$src/bin/wine" ] && [ -d "$src/lib/wine" ] || {
    echo "$src does not look like a Wine engine tree"; return; }
  case "$dest/" in "$src"/*) echo "clone destination is inside the engine source"; return ;; esac
  offenders=$(engine_clone_scan_source "$src")
  if [ -n "$offenders" ]; then
    echo "engine source carries non-redistributable payloads: $(echo "$offenders" | head -3 | tr '\n' ' ')"
    return
  fi
  mkdir -p "$(dirname "$dest")" || { echo "cannot create $(dirname "$dest")"; return; }
  # -c is clonefile(2): on APFS the copy is copy-on-write, so a 750 MB engine
  # costs no space and no time. A non-APFS host falls back to a real copy.
  if cp -Rc "$src" "$dest" 2>/dev/null; then
    GBE_CLONE_METHOD=apfs-clonefile
  else
    # A partial clonefile copy has no marker yet, so engine_clone_remove would
    # (correctly) refuse it. Discard it under the path guard alone -- leaving
    # it would make the `cp -R` below nest the source inside the destination.
    if engine_clone_path_ok "$dest" "$runtime" "$run_id" && [ -d "$dest" ]; then
      rm -rf -- "$dest"
    fi
    if cp -R "$src" "$dest" 2>/dev/null; then
      GBE_CLONE_METHOD=copy
    else
      echo "cannot clone $src to $dest"; return
    fi
  fi
  if ! : > "$dest/$GBE_CLONE_MARKER"; then
    engine_clone_path_ok "$dest" "$runtime" "$run_id" && rm -rf -- "$dest"
    echo "cannot write the disposable marker into $dest"; return
  fi
  return 0
}

# engine_clone_install_dll <clone> <payload-dir> <arch> <dll-basename> <runtime> <run-id>
#
# Installs one FOSS renderer DLL over the clone's own builtin of the same name.
# Prints "" on success, a reason otherwise.
engine_clone_install_dll() {
  local clone=$1 dir=$2 arch=$3 dll=$4 runtime=$5 run_id=$6 src dst
  engine_clone_path_ok "$clone" "$runtime" "$run_id" || {
    echo "$clone is not a run-scoped disposable clone path"; return; }
  [ -n "$clone" ] && [ -f "$clone/$GBE_CLONE_MARKER" ] || {
    echo "$clone is not a marked disposable clone"; return; }
  case "$arch" in i386-windows|x86_64-windows) ;; *) echo "unexpected arch $arch"; return ;; esac
  case "$dll" in */*|*..*|"") echo "refusing DLL name $dll"; return ;; esac
  if engine_clone_deny_hit "$dll"; then
    echo "$dll is on the non-redistributable list"; return
  fi
  if engine_clone_deny_hit "$dir"; then
    echo "payload directory $dir is on the non-redistributable list"; return
  fi
  src="$dir/$dll.dll"
  dst="$clone/lib/wine/$arch/$dll.dll"
  [ -L "$src" ] && { echo "$src is a symlink"; return; }
  [ -f "$src" ] || { echo "no $dll.dll in $dir"; return; }
  [ -d "$clone/lib/wine/$arch" ] || { echo "clone has no lib/wine/$arch"; return; }
  cp -f "$src" "$dst" || { echo "cannot install $dll.dll into the clone"; return; }
  return 0
}

# engine_clone_remove <path> <runtime> <run-id>
#
# Refuses anything that is not a marked clone this run created. Same shape as
# the prefix guard, for the same reason.
engine_clone_remove() {
  local p=$1 runtime=$2 run_id=$3
  engine_clone_path_ok "$p" "$runtime" "$run_id" || return 1
  [ -d "$p" ] || return 1
  [ -f "$p/$GBE_CLONE_MARKER" ] || return 1
  rm -rf -- "$p"
}

# engine_clone_sha <file> -> sha256, or "-" when absent
engine_clone_sha() {
  [ -f "$1" ] || { echo "-"; return; }
  shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
}

# engine_clone_reapable <path> <runtime> -> 0 when <path> is a disposable clone
# left behind by *some* run of this harness.
#
# Deliberately weaker than engine_clone_path_ok in exactly one way: it does not
# demand the current run's id, because the clones worth reaping belong to runs
# that are over. Every other guard is unchanged, and the marker file still has
# to be there, so a path that this file never created cannot be reaped.
engine_clone_reapable() {
  local p=$1 runtime=$2 name
  [ -n "$p" ] && [ -n "$runtime" ] || return 1
  case "$runtime" in /*) ;; *) return 1 ;; esac
  case "$p" in *..*) return 1 ;; esac
  case "$p" in "$runtime"/gbe-bench-engine-*) ;; *) return 1 ;; esac
  name=${p##*/}
  printf '%s\n' "$name" \
    | grep -Eq '^gbe-bench-engine-ref-gb-(dxvk|d9vk)-[0-9]{8}-[0-9]{6}-[0-9]+$' \
    || return 1
  [ -L "$p" ] && return 1
  [ -d "$p" ] || return 1
  [ -f "$p/$GBE_CLONE_MARKER" ] || return 1
  return 0
}

# engine_clone_reap <path> <runtime>
engine_clone_reap() {
  engine_clone_reapable "$1" "$2" || return 1
  rm -rf -- "$1"
}
