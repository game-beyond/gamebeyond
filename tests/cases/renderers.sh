#!/bin/bash
# Renderer selection through the engine's descriptor, and APIs that share DLLs.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'renderers\n'
new_fixture
RENDERERS_JSON=$(run renderers --json)
# 1 when the first cell of API with ID matches the jq CONDITION
renderer_cell() {
  jq --arg id "$2" "[.apis.$1[] | select(.id == \$id)][0] // {} | if $3 then 1 else 0 end" \
    <<<"$RENDERERS_JSON"
}
check "reports the descriptor's default renderer per API" "wined3d" \
  "$(jq -r .defaultRenderer.d3d11 <<<"$RENDERERS_JSON")"
check_true "lists a supported payload renderer with its DLL overrides" \
  "$(renderer_cell d3d11 dxvk '.status == "supported"')"
check_true "carries an unavailable cell with its reason rather than omitting it" \
  "$(renderer_cell d3d12 dxvk '.status == "unavailable" and (.reason | length > 0)')"
check_true "surfaces known_issues as a caveat, not a block" \
  "$(renderer_cell d3d12 vkd3d '.status == "supported" and (.knownIssues | length > 0)')"
check "a modern prefix reports both bitnesses" "[32,64]" \
  "$(jq -c .bitnesses <<<"$RENDERERS_JSON")"
check_true "renderers prints a human table too" \
  "$(run renderers | grep -c 'select with:')"

check "selecting a renderer reports the api's WINEDLLOVERRIDES fragment" \
  "WINEDLLOVERRIDES=d3d11,d3d10core,dxgi=n" "$(run renderer d3d11 dxvk)"
check "status --json then reports it active" "dxvk" \
  "$(run status --json |
     jq -r .activeRenderers.d3d11)"
check_true "an unavailable cell is rejected with its reason" \
  "$(run renderer d3d12 dxvk | grep -c 'no 32-bit Direct3D 12 runtime exists\|no DXVK Direct3D 12 payload')"
check "selecting the default renderer removes the selection" "WINEDLLOVERRIDES=" \
  "$(run renderer d3d11 default)"
check "and status no longer reports it active" "0" \
  "$(run status --json | jq 'if .activeRenderers | has("d3d11") then 1 else 0 end')"
# Naming the default is removing the selection, not pinning it past an engine
# that later changes its default.
run renderer d3d11 dxvk >/dev/null
check "naming the default renderer removes the selection too" "WINEDLLOVERRIDES=" \
  "$(run renderer d3d11 wined3d | tail -1)"
check "and records no choice" "0" \
  "$(run status --json | jq 'if .activeRenderers | has("d3d11") then 1 else 0 end')"
check_true "the listing names each renderer" "$(run renderers | grep -c '^d3d11  *dxvk ')"
check_true "rejects an unknown api" "$(run renderer d3d8 dxvk | grep -c 'error:')"

# Overrides must reach the engine on launch, joined with ';' onto the
# existing WINEDLLOVERRIDES, never replacing it.
run renderer d3d11 dxvk >/dev/null
make_steam_cef "$ROOT"
export GAMEBEYOND_TEST_LOG="$ROOT/renderer-launch.log"
: > "$GAMEBEYOND_TEST_LOG"
run launch >/dev/null
for _ in {1..40}; do
  grep -q 'explorer.exe' "$GAMEBEYOND_TEST_LOG" 2>/dev/null && break
  sleep 0.05
done
check_true "a launch records when the game was last played" \
  "$(run environments | awk -F'|' '$1=="steam" && $5 ~ /^[0-9]+$/ {print 1}')"
check_true "the selected renderer's override fragment reaches the launched engine" \
  "$(grep -c 'd3d11,d3d10core,dxgi=n' "$GAMEBEYOND_TEST_LOG")"
check_true "joined onto the base WINEDLLOVERRIDES rather than replacing it" \
  "$(grep -c 'winemenubuilder.exe=d;.*d3d11,d3d10core,dxgi=n' "$GAMEBEYOND_TEST_LOG")"
unset GAMEBEYOND_TEST_LOG

check_true "refuses to select a renderer while the environment is running" \
  "$(export GAMEBEYOND_TEST_SERVER_PID="$ROOT/renderer.pid"
     GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
       "$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
       --serve >/dev/null 2>&1 &
     for _ in {1..40}; do [[ -s "$GAMEBEYOND_TEST_SERVER_PID" ]] && break; sleep 0.05; done
     OUT=$(run renderer d3d11 dxvk)
     kill "$(cat "$GAMEBEYOND_TEST_SERVER_PID")" 2>/dev/null || true
     grep -c 'stop the environment first' <<<"$OUT")"

# A receipt or an engine answer with something after its object is one
# document or none, never two: either would break the app's parse.
RECEIPT="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/.gamebeyond-renderer.json"
cp "$RECEIPT" "$ROOT/receipt.saved"
printf '{"entries": [{"api": "d3d11", "renderer": "dxvk"}]} junk' > "$RECEIPT"
check "a receipt with trailing junk reads as no selection" "{}" \
  "$(run status --json | jq -cS .activeRenderers)"
printf '{"schema": 2, "entries": []}\n{}\n' > "$RECEIPT"
check "a receipt of two documents falls back to none" "{}" \
  "$(run renderers --json | jq -cS .active)"
cp "$ROOT/receipt.saved" "$RECEIPT"
DESCRIPTOR="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/share/gamebeyond/renderers/renderers.json"
cp "$DESCRIPTOR" "$ROOT/descriptor.saved"
printf '{}\n{}\n' > "$DESCRIPTOR"
check_true "unreadable capabilities say what is wrong and what to do" \
  "$(run renderers --json | grep -c 'not one JSON object.*created again')"
cp "$ROOT/descriptor.saved" "$DESCRIPTOR"

# Direct3D 10 and 11 share DLLs, so the engine moves them as one: each API's
# kept fragment follows what the tool says it moved, so none names DLLs that
# are gone.
new_fixture
run new-env 'Shared Game' >/dev/null
add_shared_renderers "$ROOT/Environments/shared-game.app/Contents/SharedSupport/gamebeyond-engine"
SHARED_ENGINE="$ROOT/Environments/shared-game.app/Contents/SharedSupport/gamebeyond-engine"
SHARED_RECEIPT="$ROOT/Environments/shared-game.app/Contents/SharedSupport/prefix/.gamebeyond-renderer.json"
# each API's fragment as the receipt now selects it, empty for none
kept_fragments() {
  local api renderer fragments=()
  for api in d3d10 d3d11; do
    renderer=$(/usr/bin/jq -r --arg api "$api" 'first(.entries[] | select(.api == $api) | .renderer) // empty' \
      "$SHARED_RECEIPT" 2>/dev/null)
    fragments+=("$([[ -z "$renderer" ]] || "$FIXTURE_REPO/libexec/gamebeyond" renderer-tool env --engine "$SHARED_ENGINE" \
      --api "$api" --renderer "$renderer" | sed 's/^WINEDLLOVERRIDES=//')")
  done
  printf '%s|%s' "${fragments[0]}" "${fragments[1]}"
}
shared_launch_overrides() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=shared-game bash -c \
    'source "$1"; prepare_gamebeyond_environment; printf "%s\n" "$WINEDLLOVERRIDES"' _ "$FIXTURE_REPO/bin/gamebeyond"
}
run_env shared-game graphics builtin >/dev/null
run_env shared-game renderer d3d10 dxvk >/dev/null
run_env shared-game renderer d3d11 dxmt >/dev/null
check "moving Direct3D 11 to DXMT takes Direct3D 10's fragment along" \
  "d3d10core,d3d11,dxgi=n|d3d10core,d3d11,dxgi=n" "$(kept_fragments)"
run_env shared-game renderer d3d10 dxvk >/dev/null
check "and the reverse" "d3d10,d3d10core,d3d11,dxgi=n|d3d11,d3d10core,dxgi=n" "$(kept_fragments)"
SHARED_BEFORE=$(kept_fragments)
check_true "a change the shared API cannot follow is refused" \
  "$(run_env shared-game renderer d3d11 eleven | grep -c 'nothing was changed')"
check "leaving every fragment as it was" "$SHARED_BEFORE" "$(kept_fragments)"
run_env shared-game renderer d3d11 default >/dev/null
check "the default for one clears what the tool returned to builtin" "|" "$(kept_fragments)"
check "so launch names neither" "0" "$(shared_launch_overrides | grep -c 'd3d10\|d3d11')"
run_env shared-game renderer d3d10 dxmt >/dev/null
run_env shared-game renderer d3d11 dxmt >/dev/null
run_env shared-game graphics builtin >/dev/null
check "Graphics Built-in clears them too" "|" "$(kept_fragments)"
# A renderer one bitness lacks still installs, and says what will fail.
SHARED_DESCRIPTOR="$SHARED_ENGINE/share/gamebeyond/renderers/renderers.json"
/usr/bin/jq '(.renderers[] | select(.id == "dxmt") | .apis[] | select(.api == "d3d11" and .bits == 32))
  |= (.status = "unavailable" | .reason = "no 32-bit build")' "$SHARED_DESCRIPTOR" > "$SHARED_DESCRIPTOR.new" &&
  mv "$SHARED_DESCRIPTOR.new" "$SHARED_DESCRIPTOR"
check_true "a renderer missing a bitness warns that such titles will fail" \
  "$(run_env shared-game renderer d3d11 dxmt | grep -c '^warning: dxmt is not available on 32-bit here (no 32-bit build)')"
# Launch never runs quietly without the overrides it cannot read.
printf 'not json\n' > "$SHARED_RECEIPT"
SHARED_LAUNCH=$(run_env shared-game tool winecfg)
check_true "a receipt that cannot be read stops the launch and says what to do" \
  "$(grep -c 'graphics selection cannot be read.*choose its Graphics setting again' <<<"$SHARED_LAUNCH")"
check_true "and fails rather than starting Wine" "$(run_env shared-game tool winecfg >/dev/null || echo 1)"
run_env shared-game renderer d3d11 dxmt >/dev/null
check "choosing again gets out of it" "d3d10core,d3d11,dxgi=n" "$(kept_fragments | cut -d'|' -f2)"
check "and Wine then starts" "0" "$(run_env shared-game tool winecfg >/dev/null; echo $?)"
# A tool that fails for any other reason is reported as such, and choosing a
# renderer never resets the other APIs' selections because of it.
check_true "a failing renderer tool is reported as itself" \
  "$(GAMEBEYOND_SWIFT=/usr/bin/false run_env shared-game tool winecfg | grep -c 'renderer tool failed (exit 1')"
printf '#!/bin/sh\n[ "$2" = status ] && { echo "engine-renderer: crashed" >&2; exit 2; }\nexec "%s/libexec/gamebeyond" "$@"\n' \
  "$FIXTURE_REPO" > "$ROOT/swift-status-fails"
chmod +x "$ROOT/swift-status-fails"
GAMEBEYOND_SWIFT="$ROOT/swift-status-fails" run_env shared-game renderer d3d9 dxvk >/dev/null
check_true "and a status that fails otherwise never resets the other APIs' selections" \
  "$(/usr/bin/jq -r '[.entries[].api] | join(",")' "$SHARED_RECEIPT" | grep -c 'd3d10,d3d11,d3d9')"
