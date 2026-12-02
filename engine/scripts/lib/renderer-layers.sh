#!/usr/bin/env bash
# What a renderer layer has to ship before a cell can be said to run on it.
#
# Sourced, never executed. Pure: every function answers from its arguments and
# from the payload directory it is handed, so the self-test can drive all of it
# against synthetic trees.
#
# Why this is a file of its own: a layer is not one
# DLL, and the products ship different subsets. GameBeyond's partial DXVK
# carries only d3d10core and d3d11, while ours carries DXVK's complete D3D10
# chain. DXMT is a deliberate exception: its supported D3D10 path is Wine's
# front end over DXMT's d3d10core and dxgi, so absence of d3d10.dll alone must
# not disable that future cell.

# api_dlls <api> -> every DLL an api's cell overrides when the layer has it.
api_dlls() {
  case "$1" in
    d3d9)  echo "d3d9" ;;
    # DXVK's D3D10 frontend creates its device through d3d11.dll. Mixing its
    # native d3d10/dxgi with Wine's builtin d3d11 leaves DXGID3D10CreateDevice
    # unimplemented and invokes WineDbg, so d3d11 is part of this layer too.
    d3d10) echo "d3d10 d3d10_1 d3d10core d3d11 dxgi" ;;
    d3d11) echo "d3d11 d3d10core dxgi" ;;
    d3d12) echo "d3d12 d3d12core dxgi" ;;
  esac
}

# api_entry_dll <api> -> the DLL that exports the api's device-creation entry
# point, the one the probe imports by name.
api_entry_dll() {
  case "$1" in
    d3d9)  echo "d3d9" ;;
    d3d10) echo "d3d10" ;;
    d3d11) echo "d3d11" ;;
    d3d12) echo "d3d12" ;;
  esac
}

# dir_dlls <dir> <api> -> the api_dlls that actually exist in <dir>.
dir_dlls() {
  local dir=$1 api=$2 d out=""
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  for d in $(api_dlls "$api"); do
    [ -f "$dir/$d.dll" ] && out="$out $d"
  done
  printf '%s\n' "${out# }"
}

# layer_entry_reason <layer> <api> <dir> -> "" when the payload in <dir> can
# serve <api>, a human reason otherwise.
#
# The default rule is that a layer which ships an API's core but not its entry
# point cannot serve that API. The explicit DXMT/D3D10 exception below models
# that renderer's intended Wine-front-end composition. The failure behind the
# default was observed as D3D10CreateDeviceAndSwapChain returning
# DXGI_ERROR_UNSUPPORTED through GameBeyond's partial DXVK.
# That cell is not "the layer failing at D3D10";
# it is a cell that was never this layer's D3D10 path, so it is n/a with a
# reason rather than a recorded failure against the layer.
layer_entry_reason() {
  local layer=$1 api=$2 dir=$3 entry ships
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  ships=$(dir_dlls "$dir" "$api")
  # "no DLL at all for this api" is a different answer, and the caller's.
  [ -n "$ships" ] || return 0
  entry=$(api_entry_dll "$api")
  case " $ships " in *" $entry "*) return 0 ;; esac
  case "$layer:$api:$ships" in
    dxmt:d3d10:*d3d10core*dxgi*) return 0 ;;
  esac
  echo "$layer here ships no $entry.dll (only: $ships), so the $api entry point would stay builtin over the layer's core — that cell is not this layer's $api path"
}

# ---------------------------------------------------------------------------
# Beta packaging: what the artifact declares to GameBeyond.
#
# Everything below answers from the layer name and, where a layer has one, from
# the payload directory it is handed. It is the single source of truth for the
# renderer descriptor written into a packaged artifact
# (share/gamebeyond/renderers/renderers.json), so the shipped selector tool
# carries no rules of its own -- it only reads that file.

# layer_kind <layer> -> "builtin" | "payload"
#
# A builtin layer is compiled into the engine and selected by environment
# alone. A payload layer ships PE DLLs that have to be installed somewhere the
# loader will prefer over the builtin.
layer_kind() {
  case "$1" in
    wined3d|vkd3d) echo builtin ;;
    *)             echo payload ;;
  esac
}

# layer_apis <layer> -> the Direct3D APIs this layer can serve at all.
layer_apis() {
  case "$1" in
    wined3d) echo "d3d9 d3d10 d3d11" ;;
    vkd3d)   echo "d3d12" ;;
    dxvk)    echo "d3d9 d3d10 d3d11" ;;
    dxmt)    echo "d3d10 d3d11" ;;
    *)       echo "" ;;
  esac
}

# layer_load_order <layer> -> the WINEDLLOVERRIDES letter a payload needs.
#
# Our own DXVK is built by us and carries no "Wine builtin DLL" marker, so it
# loads as native from a prefix's system directory. A builtin-marked payload
# can only be loaded builtin, out of the engine's own system_dll_path
# -- which is why the marker is verified rather
# than assumed, and why this is a per-layer answer and not a constant.
layer_load_order() {
  case "$(layer_kind "$1")" in
    builtin) echo "" ;;
    *)       echo n ;;
  esac
}

# layer_overrides <layer> <api> <dir> -> the WINEDLLOVERRIDES fragment that
# selects this layer for this api, or "" for a builtin layer.
#
# Driven by dir_dlls, exactly like installation is, so the override string can
# never name a DLL the payload does not ship: overriding an absent DLL to
# native makes the load fail outright rather than fall back.
layer_overrides() {
  local layer=$1 api=$2 dir=$3 order d out=""
  order=$(layer_load_order "$layer")
  [ -n "$order" ] || return 0
  for d in $(dir_dlls "$dir" "$api"); do out="$out$d,"; done
  [ -n "$out" ] || return 0
  printf '%s=%s\n' "${out%,}" "$order"
}

# prefix_system_dir <prefix> <bits> -> where a native PE of that bitness has to
# be installed inside a prefix.
#
# Under new-WoW64 a win64 prefix keeps 64-bit modules in system32 and 32-bit
# modules in syswow64 -- the reverse of the intuitive reading, and the single
# easiest thing for a caller to get backwards. A win32-only prefix
# (scripts/create-prefix.sh --profile winxp32) has no syswow64 at all and keeps
# its i386 modules in system32.
# A win32-only prefix is marked by Wine's own `#arch=win32` in system.reg. Its
# syswow64 is no evidence either way: Wine creates that directory, empty, even
# for a winxp32 prefix, and treating it as a 64-bit host put 64-bit DLLs in
# system32, where a 32-bit game then loads them.
prefix_is_win32() {
  grep -qx '#arch=win32' "$1/system.reg" 2>/dev/null
}

prefix_system_dir() {
  local prefix=$1 bits=$2
  if [ "$bits" = 32 ] && ! prefix_is_win32 "$prefix" && \
     [ -d "$prefix/drive_c/windows/syswow64" ]; then
    printf '%s\n' "$prefix/drive_c/windows/syswow64"
  else
    printf '%s\n' "$prefix/drive_c/windows/system32"
  fi
}

# pe_has_builtin_marker <file> -> 0 when the image announces itself as a Wine
# builtin. Wine refuses a builtin-marked image under a native load order
# (status=c0000135), so a payload we intend to install as native must not carry
# it. The marker sits in the DOS stub, well inside the first 512 bytes.
pe_has_builtin_marker() {
  [ -f "$1" ] || return 1
  head -c 512 "$1" 2>/dev/null | LC_ALL=C strings -a 2>/dev/null \
    | grep -q 'Wine builtin DLL'
}
