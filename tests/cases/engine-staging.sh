#!/bin/bash
# Staging an engine artifact, re-staging and replacing it, and a swap cut short.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'engine staging\n'
new_fixture
check_true "stages the engine outside the app bundle" \
  "$([[ -L "$ROOT/Engines/current" && -x "$ROOT/Engines/current/bin/wine" ]] && echo 1 || echo 0)"
check "reports the artifact name as the engine" "gamebeyond-engine-test" \
  "$(status_field engine)"
check_true "refuses an artifact missing its manifest" \
  "$(rm -f "$ROOT/engine-source/MANIFEST.json"; run engine-stage "$ROOT/engine-source" |
     grep -c 'failed validation')"
make_engine_source "$ROOT/engine-source"
check_true "re-staging the same artifact is idempotent" \
  "$(run engine-stage "$ROOT/engine-source" | grep -c 'staged')"

# A rebuilt artifact normally keeps its version name. Refusing outright left
# install-app failing for good, with no way forward but deleting the staged
# directory by hand.
REBUILT="$ROOT/engine-rebuilt"
make_engine_source "$REBUILT"
jq -c '.wine_version = "11.0-rebuilt"' "$REBUILT/MANIFEST.json" > "$REBUILT/MANIFEST.json.new" &&
  mv "$REBUILT/MANIFEST.json.new" "$REBUILT/MANIFEST.json"
check_true "refuses a different build under the same name by default" \
  "$(run engine-stage "$REBUILT" | grep -c 'already uses the name')"
check_true "and says how to re-stage it" \
  "$(run engine-stage "$REBUILT" | grep -c -- '--replace')"
check "the refusal leaves the staged engine alone" "11.0" \
  "$(jq -r .wine_version \
      "$ROOT/Engines/gamebeyond-engine-test/MANIFEST.json")"
run engine-stage "$REBUILT" --replace >/dev/null
check "--replace swaps the staged engine" "11.0-rebuilt" \
  "$(jq -r .wine_version \
      "$ROOT/Engines/gamebeyond-engine-test/MANIFEST.json")"
check "leaves no temporary staging directory behind" "0" \
  "$(find "$ROOT/Engines" -maxdepth 1 \( -name '.*.incoming.*' -o -name '.*.previous.*' \) |
     grep -c .)"
# Cancelled between its two renames, a re-stage puts the previous engine back
# rather than leaving none; killed there outright, the next stage does.
SWAP_STUBS="$ROOT/swap-stubs"
mkdir -p "$SWAP_STUBS"
make_engine_source "$ROOT/engine-swap"
sed -i '' 's/"wine_version":"11.0"/"wine_version":"11.0-swap"/' "$ROOT/engine-swap/MANIFEST.json"
staged_version() {
  jq -r .wine_version \
    "$ROOT/Engines/gamebeyond-engine-test/MANIFEST.json" 2>/dev/null
}
swap_leftovers() {
  find "$ROOT/Engines" -maxdepth 1 \( -name '.*.incoming.*' -o -name '.*.previous.*' \) | grep -c .
}
cut_swap() {
  printf '#!/bin/sh\ncase "$1" in */.*.incoming.*) kill -%s $PPID; sleep 1; exit 1 ;; esac\nexec /bin/mv "$@"\n' \
    "$1" > "$SWAP_STUBS/mv"
  chmod +x "$SWAP_STUBS/mv"
  (PATH="$SWAP_STUBS:$PATH" run engine-stage "$ROOT/engine-swap" --replace) >/dev/null 2>&1
  /bin/rm "$SWAP_STUBS/mv"
}
cut_swap TERM
check "a cancelled re-stage keeps the staged engine" "11.0-rebuilt" "$(staged_version)"
check "and leaves nothing staged aside" "0" "$(swap_leftovers)"
cut_swap KILL
run engine-stage "$REBUILT" >/dev/null 2>&1
check "the next stage puts back an engine a killed re-stage set aside" "11.0-rebuilt" "$(staged_version)"
check "and clears what it left" "0" "$(swap_leftovers)"
sleep 30 &
SWAP_HOLDER=$!
mkdir "$ROOT/Engines/.gamebeyond-engine-test.previous.$SWAP_HOLDER"
touch -t 200001010000 "$ROOT/Engines/.gamebeyond-engine-test.previous.$SWAP_HOLDER"
run engine-stage "$REBUILT" >/dev/null 2>&1
check "and what a process whose pid was since reused left" "0" "$(swap_leftovers)"
kill "$SWAP_HOLDER" 2>/dev/null; wait "$SWAP_HOLDER" 2>/dev/null || true
check_true "rejects an unknown engine-stage option" \
  "$(run engine-stage "$ROOT/engine-source" --force | grep -c 'error:')"
# The cached base is matched on the manifest, not the name, so a same-name
# replacement still has to rebuild it.
run_env restaged create >/dev/null
check "a replaced engine invalidates the cached base" "11.0-rebuilt" \
  "$(jq -r .wine_version \
      "$ROOT/Environments/restaged.app/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json")"
