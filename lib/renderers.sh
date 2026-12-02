#!/bin/bash
# Renderer selection per environment.
#
# Sourced by bin/gamebeyond; not run on its own.
#
# This file carries no renderer knowledge of its own. Every DLL name, override
# fragment and supported/unavailable verdict comes from the environment's own
# engine clone, `share/gamebeyond/renderers/renderers.json`, read by
# `gamebeyond renderer-tool` (app/Sources/GameBeyondKit/Renderers). The
# prefix's receipt, `.gamebeyond-renderer.json`, is the one record of what is
# selected; only that tool writes it. Hardcoding any of that here is exactly
# the mistake the retired D3DMetal/DXMT/DXVK/D9VK controls made.

RENDERER_APIS='d3d9 d3d10 d3d11 d3d12'

known_render_api() {
  case "$1" in d3d9|d3d10|d3d11|d3d12) return 0 ;; *) return 1 ;; esac
}

# renderer_tool COMMAND [OPTIONS]: the Swift tool, over this environment's engine
renderer_tool() {
  "$GAMEBEYOND_SWIFT" renderer-tool "$@" --engine "$GAMEBEYOND_ENGINE"
}

environment_prefix() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/prefix"
}

# Every selected API's fragment, joined with ';' for WINEDLLOVERRIDES, from the
# receipt itself. A launch without them would run the wrong renderer quietly,
# so a failure stops it with what to do.
renderer_dll_overrides() {
  local out status=0 receipt
  # no receipt, no selection: so too for a prefix wineboot has yet to create
  receipt="$(environment_prefix)/.gamebeyond-renderer.json"
  [[ -e "$receipt" || -L "$receipt" ]] || return 0
  out=$(renderer_tool overrides --prefix "$(environment_prefix)" 2>&1) || status=$?
  if [[ "$status" == 0 ]]; then
    printf '%s\n' "$out" | sed -n 's/^WINEDLLOVERRIDES=//p'
  elif [[ "$status" == 126 || "$status" == 127 ]]; then
    die "GameBeyond's runtime is incomplete ($GAMEBEYOND_SWIFT cannot run); reinstall GameBeyond"
  elif receipt_unreadable "$out"; then
    die "this environment's graphics selection cannot be read; choose its Graphics setting again"
  else
    die "GameBeyond's renderer tool failed (exit $status: $(printf '%s' "${out:-no output}" | tail -n 1)); reinstall GameBeyond if this persists"
  fi
}

# Only the tool's own words that the receipt is unreadable, which reset fixes;
# never a crash or a missing tool, which reset would not fix but would undo
# every API's selection.
receipt_unreadable() {
  grep -q 'is not a receipt this tool reads' <<<"$1"
}

# A receipt the tool cannot read blocks every change but reset. Choosing a
# renderer again is the way out the launch error names, so it resets first:
# backups go back and payloads go, then the choice is applied afresh.
reset_unreadable_receipt() {
  local out
  out=$(renderer_tool status --prefix "$(environment_prefix)" --json 2>&1 >/dev/null) && return 0
  receipt_unreadable "$out" || return 0
  renderer_tool reset --prefix "$(environment_prefix)" >/dev/null 2>&1 || true
}

# The tool's WINEDLLOVERRIDES= line on stdout, its warnings on stderr.
print_renderer_outcome() {
  printf '%s\n' "$1" | sed -n '/^WINEDLLOVERRIDES=/p'
  printf '%s\n' "$1" | sed -n 's/^engine-renderer: \(warning: \)/\1/p' >&2
}

# The one JSON answer the app needs to build a per-API renderer picker: the
# environment's own descriptor cells, filtered to the bitness this prefix can
# actually host, plus which renderer is active per API and whether its files
# still verify.
renderers_json() {
  require_wrapper
  local prefix caps status bitnesses='[32,64]'
  prefix=$(environment_prefix)
  caps=$(renderer_tool capabilities 2>&1) ||
    die "this environment's engine lists its renderers in a form GameBeyond cannot read (${caps#engine-renderer: }); games still start, but choosing renderers needs the environment created again"
  status=$(renderer_tool status --prefix "$prefix" --json 2>/dev/null) || status='{}'
  # A win32-only prefix (the "Legacy 32-bit" profile) is marked by Wine's own
  # #arch=win32 in system.reg. Its syswow64 proves nothing: Wine creates it,
  # empty, there too. Mirrors PrefixLayout.hostedBits.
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
# descriptor's default is active.
active_renderers_json() {
  local receipt="$1" active
  # slurped, so a receipt with anything after its object is refused whole
  # rather than printed in part
  active=$(/usr/bin/jq -cs 'if length == 1 then .[0] | [(.entries // [])[] | {key: .api, value: .renderer}] | from_entries else error end' \
    "$receipt" 2>/dev/null) || active='{}'
  printf '%s\n' "$active"
}

default_renderer_for() {
  renderer_tool capabilities 2>/dev/null |
    /usr/bin/jq -r --arg api "$1" '.default_renderer[$api] // ""' || true
}

# The tool's WINEDLLOVERRIDES= line for the API asked for. APIs sharing DLLs
# move with it, which the receipt records; launch reads the receipt.
select_renderer() {
  local api="$1" id="$2" out
  require_wrapper
  require_stopped
  known_render_api "$api" || die "renderer api must be one of: $RENDERER_APIS"
  [[ -n "$id" ]] || die 'renderer requires an id, or "default" to remove the selection'
  # Selecting the default renderer for an API is the same as removing it: the
  # engine falls back to what renderers.json names as default_renderer.
  # Recording it as a choice would pin it past an engine that changes default.
  if [[ "$id" == default || "$id" == "$(default_renderer_for "$api")" ]]; then
    remove_renderer "$api"
    return 0
  fi
  reset_unreadable_receipt
  out=$(renderer_tool install --api "$api" --renderer "$id" --prefix "$(environment_prefix)" 2>&1) ||
    die "could not select $id for $api: $out"
  print_renderer_outcome "$out"
}

remove_renderer() {
  local api="$1" out
  require_wrapper
  require_stopped
  known_render_api "$api" || die "renderer api must be one of: $RENDERER_APIS"
  reset_unreadable_receipt
  out=$(renderer_tool remove --prefix "$(environment_prefix)" --api "$api" 2>&1) ||
    die "could not remove the renderer for $api: $out"
  print_renderer_outcome "$out"
}
