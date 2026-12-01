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

# Whether TEXT is exactly one JSON object: `jq -e .` alone accepts several
# documents in a row, which --argjson then refuses.
one_json_object() {
  /usr/bin/jq -se 'length == 1 and (.[0] | type == "object")' <<<"$1" >/dev/null 2>&1
}

# The one JSON answer the app needs to build a per-API renderer picker: the
# environment's own descriptor cells, filtered to the bitness this prefix can
# actually host, plus which renderer is active per API and whether its files
# still verify.
renderers_json() {
  require_wrapper
  local tool prefix caps status bitnesses='[32,64]'
  tool=$(require_renderer_tool)
  prefix=$(environment_prefix)
  caps=$(run_gamebeyond_command "$tool" capabilities) ||
    die 'could not read this environment engine renderer capabilities'
  one_json_object "$caps" ||
    die "this environment's engine lists its renderers in a form GameBeyond cannot read (not one JSON object), so its copy of the engine is damaged; games still start, but choosing renderers needs the environment created again"
  status=$(run_gamebeyond_command "$tool" status --prefix "$prefix" --json 2>/dev/null) || status='{}'
  one_json_object "$status" || status='{}'
  # A win32-only prefix (the "Legacy 32-bit" profile) is marked by Wine's own
  # #arch=win32 in system.reg. Its syswow64 proves nothing: Wine creates it,
  # empty, there too. Mirrors engine-renderer.sh's own prefix_bits().
  ! grep -qx '#arch=win32' "$prefix/system.reg" 2>/dev/null || bitnesses='[32]'
  /usr/bin/jq -c --argjson status "$status" --argjson bitnesses "$bitnesses" '
    def present: select(. != null and . != false and . != "");
    def cells($api):
      [(.renderers // [])[] as $renderer
        | [($renderer.apis // [])[]
            | select(.api == $api and (.bits as $bits | $bitnesses | any(. == $bits)))] as $matching
        | select($matching | length > 0)
        | ([$matching[] | select(.status == "supported") | .bits] | sort) as $supported
        | (if $renderer | has("name") then $renderer.name else $renderer.id end) as $name
        | if ($supported | length) > 0 then
            {id: $renderer.id, name: $name, status: "supported", reason: null,
             knownIssues: (first($matching[] | .known_issues | present) // null),
             bits: $supported, missingBits: ($bitnesses - $supported)}
          else
            {id: $renderer.id, name: $name, status: "unavailable",
             reason: (first($matching[] | .reason | present) // "unavailable"),
             knownIssues: null, bits: [], missingBits: $bitnesses}
          end];
    {engine: .engine,
     defaultRenderer: (.default_renderer // {}),
     active: ($status.selected // {}),
     verified: ($status.verified // {}),
     bitnesses: $bitnesses,
     apis: ([("d3d9", "d3d10", "d3d11", "d3d12") as $api | {key: $api, value: cells($api)}] | from_entries)}
  ' <<<"$caps"
}

print_renderers_human() {
  local json="$1"
  /usr/bin/jq -r '
    def pad($width): tostring | . + (" " * ($width - length));
    def present: select(. != null and . != false and . != "");
    . as $document
    | "engine: \(.engine // "None")", "",
      ("api" | pad(6)) + " " + ("renderer" | pad(9)) + " " + ("bits" | pad(8)) + " " + ("on" | pad(3)) + " " + ("status" | pad(12)) + " detail",
      (("d3d9", "d3d10", "d3d11", "d3d12") as $api
        | ((.active[$api] | present) // .defaultRenderer[$api] // "-") as $active
        | (.apis[$api] // [])[]
        | (if .bits | length == 0 then "-" else .bits | map(tostring) | join(",") end) as $bits
        | ($api | pad(6)) + " " + (.id | pad(9)) + " " + ($bits | pad(8)) + " "
          + ((if .id == $active then "*" else " " end) | pad(3)) + " " + (.status | pad(12)) + " "
          + ((.reason | present) // (.knownIssues | present) // "")),
      "",
      "select with: gamebeyond renderer API ID",
      "remove with: gamebeyond renderer API default"
  ' <<<"$json"
}

# Every entry actually recorded, api -> renderer id. Absent means the
# descriptor's default is active. Read straight from the engine's own receipt
# rather than the property list, which only tracks the WINEDLLOVERRIDES
# fragment, not the choice itself.
active_renderers_json() {
  local receipt="$1" active
  # slurped, so a receipt with anything after its object is refused whole
  # rather than printed in part
  active=$(/usr/bin/jq -cs 'if length == 1 then .[0] | [(.entries // [])[] | {key: .api, value: .renderer}] | from_entries else error end' \
    "$receipt" 2>/dev/null) || active='{}'
  printf '%s\n' "$active"
}

default_renderer_for() {
  run_gamebeyond_command "$1" capabilities 2>/dev/null |
    /usr/bin/jq -r --arg api "$2" '.default_renderer[$api] // ""' || true
}

# Records what the tool printed: the requested API's fragment on its first
# WINEDLLOVERRIDES= line (or none, when it was removed), then a
# WINEDLLOVERRIDES_<api>= line, possibly empty, for each other API whose
# selection the change moved with it: APIs sharing DLLs move as one, and a
# fragment kept for one moved away would name DLLs no longer there. An engine
# that prints no such lines moved nothing else.
record_renderer_overrides() {
  local api="$1" out="$2" fragment="${3-}" line other
  [[ $# -eq 3 ]] ||
    fragment=$(printf '%s\n' "$out" | sed -n 's/^WINEDLLOVERRIDES=//p' | head -n 1)
  set_renderer_override "$api" "$fragment"
  while IFS= read -r line; do
    other=${line%%=*}
    other=${other#WINEDLLOVERRIDES_}
    known_render_api "$other" || continue
    set_renderer_override "$other" "${line#*=}"
  done < <(printf '%s\n' "$out" | sed -n '/^WINEDLLOVERRIDES_[a-z0-9]*=/p')
}

select_renderer() {
  local api="$1" id="$2" tool prefix out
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
  record_renderer_overrides "$api" "$out"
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
  record_renderer_overrides "$api" "$out" ""
  printf '%s\n' "$out"
}
