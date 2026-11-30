#!/bin/bash
# Renderer selection per environment.
#
# Sourced by bin/gamebeyond; not run on its own.
#
# This file carries no renderer knowledge of its own. Every DLL name, override
# fragment and supported/unavailable verdict comes from the environment's own
# engine clone: `bin/engine-renderer.sh` and
# `share/gamebeyond/renderers/renderers.json`. Hardcoding any of that here is
# exactly the mistake the retired D3DMetal/DXMT/DXVK/D9VK controls made, which
# is why they are gone rather than fixed.

RENDERER_APIS='d3d9 d3d10 d3d11 d3d12'

known_render_api() {
  case "$1" in d3d9|d3d10|d3d11|d3d12) return 0 ;; *) return 1 ;; esac
}

engine_renderer_tool() {
  printf '%s\n' "$GAMEBEYOND_ENGINE/bin/engine-renderer.sh"
}

require_renderer_tool() {
  local tool
  tool=$(engine_renderer_tool)
  [[ -x "$tool" ]] || die 'this environment has no renderer selection tool'
  printf '%s\n' "$tool"
}

environment_prefix() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/prefix"
}

# The property list key an API's override fragment is stored under. Flat
# keys, matching every other wrapper setting (GameBeyond Disc Image, GameBeyond
# Launch Executable, …), rather than a nested dictionary plutil handles less
# predictably.
renderer_plist_key() {
  printf 'GameBeyond Renderer %s\n' "$1"
}

# Persisted so `launch`, `tool` and installers never have to shell out to
# engine-renderer.sh just to rebuild WINEDLLOVERRIDES. The receipt at
# <prefix>/.gamebeyond-renderer.json is the engine's own record of what is
# installed, but it does not store the WINEDLLOVERRIDES fragment itself; the
# property list is already where every other per-environment choice lives, so
# it is the simplest place to keep the one string each API needs.
set_renderer_override() {
  local api="$1" fragment="$2" key
  key=$(renderer_plist_key "$api")
  if [[ -n "$fragment" ]]; then
    plutil -replace "$key" -string "$fragment" "$PLIST"
  else
    plutil -remove "$key" "$PLIST" 2>/dev/null || true
  fi
}

clear_renderer_override() {
  local api="$1" key
  key=$(renderer_plist_key "$api")
  plutil -remove "$key" "$PLIST" 2>/dev/null || true
}

# Every active API's fragment, joined with ';' for WINEDLLOVERRIDES.
renderer_dll_overrides() {
  local api fragment out=''
  for api in $RENDERER_APIS; do
    fragment=$(plutil -extract "$(renderer_plist_key "$api")" raw "$PLIST" 2>/dev/null) || continue
    [[ -n "$fragment" ]] || continue
    out=${out:+$out;}$fragment
  done
  printf '%s\n' "$out"
}

# The one JSON answer the app needs to build a per-API renderer picker: the
# environment's own descriptor cells, filtered to the bitness this prefix can
# actually host, plus which renderer is active per API and whether its files
# still verify.
renderers_json() {
  require_wrapper
  local tool prefix caps status
  tool=$(require_renderer_tool)
  prefix=$(environment_prefix)
  caps=$(run_gamebeyond_command "$tool" capabilities) ||
    die 'could not read this environment engine renderer capabilities'
  status=$(run_gamebeyond_command "$tool" status --prefix "$prefix" --json 2>/dev/null) || status='{}'
  CAPS="$caps" STATUS="$status" PREFIX="$prefix" python3 - <<'PYTHON'
import json, os

caps = json.loads(os.environ["CAPS"])
try:
    status = json.loads(os.environ["STATUS"])
except Exception:
    status = {}
selected = status.get("selected", {})
verified = status.get("verified", {})
prefix = os.environ["PREFIX"]

# A win32-only prefix (the "Legacy 32-bit" profile) is marked by Wine's own
# #arch=win32 in system.reg. Its syswow64 proves nothing: Wine creates it,
# empty, there too. Mirrors engine-renderer.sh's own prefix_bits().
try:
    with open(os.path.join(prefix, "system.reg"), errors="replace") as registry:
        win32_only = any(line.rstrip("\n") == "#arch=win32" for line in registry)
except OSError:
    win32_only = False
bitnesses = [32] if win32_only else [32, 64]

apis = {}
for api in ("d3d9", "d3d10", "d3d11", "d3d12"):
    cells = []
    for renderer in caps.get("renderers", []):
        matching = [c for c in renderer.get("apis", [])
                    if c.get("api") == api and c.get("bits") in bitnesses]
        if not matching:
            continue
        supported_bits = sorted(c["bits"] for c in matching if c.get("status") == "supported")
        missing_bits = sorted(b for b in bitnesses if b not in supported_bits)
        if supported_bits:
            known_issues = next((c.get("known_issues") for c in matching
                                  if c.get("known_issues")), None)
            cells.append({
                "id": renderer["id"], "name": renderer.get("name", renderer["id"]),
                "status": "supported", "reason": None, "knownIssues": known_issues,
                "bits": supported_bits, "missingBits": missing_bits,
            })
        else:
            reason = next((c.get("reason") for c in matching if c.get("reason")),
                           "unavailable")
            cells.append({
                "id": renderer["id"], "name": renderer.get("name", renderer["id"]),
                "status": "unavailable", "reason": reason, "knownIssues": None,
                "bits": [], "missingBits": bitnesses,
            })
    apis[api] = cells

print(json.dumps({
    "engine": caps.get("engine"),
    "defaultRenderer": caps.get("default_renderer", {}),
    "active": selected,
    "verified": verified,
    "bitnesses": bitnesses,
    "apis": apis,
}))
PYTHON
}

print_renderers_human() {
  local json="$1"
  JSON="$json" python3 - <<'PYTHON'
import json, os
d = json.loads(os.environ["JSON"])
print("engine:", d.get("engine"))
print()
print("%-6s %-9s %-8s %-3s %-12s %s" % ("api", "renderer", "bits", "on", "status", "detail"))
for api in ("d3d9", "d3d10", "d3d11", "d3d12"):
    active = d["active"].get(api) or d["defaultRenderer"].get(api, "-")
    for cell in d["apis"].get(api, []):
        detail = cell.get("reason") or cell.get("knownIssues") or ""
        marker = "*" if cell["id"] == active else " "
        bits = ",".join(str(b) for b in cell["bits"]) or "-"
        print("%-6s %-9s %-8s %-3s %-12s %s" % (api, cell["id"], bits, marker, cell["status"], detail))
print()
print("select with: gamebeyond renderer API ID")
print("remove with: gamebeyond renderer API default")
PYTHON
}

# Every entry actually recorded, api -> renderer id. Absent means the
# descriptor's default is active. Read straight from the engine's own receipt
# rather than the property list, which only tracks the WINEDLLOVERRIDES
# fragment, not the choice itself.
active_renderers_json() {
  local receipt="$1"
  [[ -f "$receipt" ]] || { printf '{}\n'; return 0; }
  RECEIPT="$receipt" python3 - <<'PYTHON'
import json, os
try:
    doc = json.load(open(os.environ["RECEIPT"]))
except Exception:
    doc = {"entries": []}
print(json.dumps({entry["api"]: entry["renderer"] for entry in doc.get("entries", [])}))
PYTHON
}

default_renderer_for() {
  run_gamebeyond_command "$1" capabilities 2>/dev/null | API="$2" python3 -c '
import json, os, sys
print(json.load(sys.stdin).get("default_renderer", {}).get(os.environ["API"], ""))' || true
}

select_renderer() {
  local api="$1" id="$2" tool prefix out fragment
  require_wrapper
  require_stopped
  known_render_api "$api" || die "renderer api must be one of: $RENDERER_APIS"
  [[ -n "$id" ]] || die 'renderer requires an id, or "default" to remove the selection'
  tool=$(require_renderer_tool)
  # Selecting the default renderer for an API is the same as removing it: the
  # engine falls back to what renderers.json names as default_renderer.
  # Recording it as a choice would pin it past an engine that changes default.
  if [[ "$id" == default || "$id" == "$(default_renderer_for "$tool" "$api")" ]]; then
    remove_renderer "$api"
    return 0
  fi
  prefix=$(environment_prefix)
  out=$(run_gamebeyond_command "$tool" install --api "$api" --renderer "$id" --prefix "$prefix" 2>&1) ||
    die "could not select $id for $api: $out"
  fragment=$(printf '%s\n' "$out" | awk -F= '/^WINEDLLOVERRIDES=/{sub(/^WINEDLLOVERRIDES=/, ""); print; exit}')
  set_renderer_override "$api" "$fragment"
  printf '%s\n' "$out"
}

remove_renderer() {
  local api="$1" tool prefix out
  require_wrapper
  require_stopped
  known_render_api "$api" || die "renderer api must be one of: $RENDERER_APIS"
  tool=$(require_renderer_tool)
  prefix=$(environment_prefix)
  out=$(run_gamebeyond_command "$tool" remove --prefix "$prefix" --api "$api" 2>&1) ||
    die "could not remove the renderer for $api: $out"
  clear_renderer_override "$api"
  printf '%s\n' "$out"
}
