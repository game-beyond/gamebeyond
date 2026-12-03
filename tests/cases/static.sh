#!/bin/bash
# What the code must and must not contain, packaging, and doctor.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'no legacy surface\n'
# The product rule is that GameBeyondEngine is the only engine. These assert the
# code for the others is gone, not merely unreachable from the UI: a dormant
# path is one a later change can wire back up by accident.
new_fixture
RUNTIME_CODE=$(cat "$FIXTURE_REPO/bin/gamebeyond" "$FIXTURE_REPO"/lib/*.sh |
  grep -v '^[[:space:]]*#')
for word in cxbottle CROSSOVER crossover_bottle launch_crossover set_runner \
  runner_mode LAUNCHER WSS- Sikarugir SIKARUGIR TEMPLATE_URL ensure_template \
  ensure_engine set_backend install_d3d9 D9VK_ROOT ENGINE_DLL_ROOT \
  migrate_wrapper register_wrapper lsregister; do
  check "no $word remains in the runtime" "0" "$(grep -c -- "$word" <<<"$RUNTIME_CODE")"
done
for command in runner crossover-windows crossover-dinput crossover-open \
  backend backend9 migrate; do
  check_true "the $command command is gone" \
    "$(run "$command" wined3d 2>&1 | grep -c 'unknown command')"
done
check "the app has no engine-selection call" "0" \
  "$(grep -rc 'setRunner\|"runner"\|crossover' "$FIXTURE_REPO/app/Sources" | grep -v ':0$' | grep -c .)"
check "no renderer payload config is shipped" "0" \
  "$([[ -e "$FIXTURE_REPO/compat/dxvk.conf" ]] && echo 1 || echo 0)"

printf 'shell portability\n'
# macOS ships bash 3.2. A bash 4 expansion parses in a newer shell and then
# fails the moment it runs, which is how installing a client silently did
# nothing at all.
for script in "$FIXTURE_REPO"/bin/gamebeyond "$FIXTURE_REPO"/lib/*.sh; do
  check_true "$(basename "$script") parses under the system bash" \
    "$(/bin/bash -n "$script" 2>/dev/null && echo 1 || echo 0)"
done
# Comments may name the construct; code must not use it.
check "uses no bash 4 case expansion" "0" \
  "$(cat "$FIXTURE_REPO"/lib/*.sh "$FIXTURE_REPO"/bin/gamebeyond \
     | grep -v '^[[:space:]]*#' | grep -c '\${[a-z_]*,,}')"

printf 'packaging\n'
# gamebeyond sources lib/*.sh, so a bundle without them runs nothing.
BUNDLE_RUNTIME="$FIXTURE_REPO/app/build/GameBeyond.app/Contents/Resources/runtime"
if [[ -d "$BUNDLE_RUNTIME" ]]; then
  # and runs lib/*.pl and lib/tools, so those too
  for part in "$FIXTURE_REPO"/lib/*.sh "$FIXTURE_REPO"/lib/*.pl; do
    check_true "the bundle ships $(basename "$part")" \
      "$([[ -f "$BUNDLE_RUNTIME/lib/$(basename "$part")" ]] && echo 1 || echo 0)"
  done
  for part in "$FIXTURE_REPO"/lib/tools/*; do
    check_true "the bundle ships tools/$(basename "$part"), executable" \
      "$([[ -x "$BUNDLE_RUNTIME/lib/tools/$(basename "$part")" ]] && echo 1 || echo 0)"
  done
  check_true "the bundle ships the runtime's Swift half, executable" \
    "$([[ -x "$BUNDLE_RUNTIME/libexec/gamebeyond" ]] && echo 1 || echo 0)"
  BUNDLE_SPARKLE="$FIXTURE_REPO/app/build/GameBeyond.app/Contents/Frameworks/Sparkle.framework"
  check_true "the bundle ships Sparkle with its installer, executable" \
    "$([[ -x "$BUNDLE_SPARKLE/Autoupdate" && -x "$BUNDLE_SPARKLE/Updater.app/Contents/MacOS/Updater" ]] && echo 1 || echo 0)"
  check_true "the bundle ships Sparkle's licence" \
    "$([[ -s "$BUNDLE_RUNTIME/LICENSE.sparkle" ]] && echo 1 || echo 0)"
  check_true "the bundled runtime answers help" \
    "$("$BUNDLE_RUNTIME/bin/gamebeyond" help 2>&1 | grep -c 'Usage: gamebeyond')"
  # Not a named file: lib/renderers.sh was retired and later reused, so what
  # matters is that a stale bundle carries nothing the runtime no longer has.
  check "the bundle carries no library the runtime lacks" "" \
    "$(cd "$BUNDLE_RUNTIME/lib" && for part in *.sh; do
         [[ -f "$FIXTURE_REPO/lib/$part" ]] || printf '%s ' "$part"; done)"
else
  printf '  skipped: no app bundle at %s; build the app to check what it ships\n' "$BUNDLE_RUNTIME"
fi

printf 'prerequisite reporting\n'
new_fixture
EMPTY_HOME=$(mktemp -d)
TMPDIRS+=("$EMPTY_HOME")
DOCTOR=$(HOME="$EMPTY_HOME" GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$EMPTY_HOME" \
  "$FIXTURE_REPO/bin/gamebeyond" doctor 2>&1 || true)
check_true "reports a missing GameBeyondEngine rather than aborting" \
  "$(grep -c 'GameBeyondEngine.*not staged' <<<"$DOCTOR")"
check "does not report the retired template dependency" "0" \
  "$(grep -c '^template' <<<"$DOCTOR")"
check_true "reaches the last line of the report" \
  "$(grep -c 'Steam wrapper' <<<"$DOCTOR")"
check "reports the staged engine as JSON the app can read" "gamebeyond-engine-test" \
  "$(run doctor --json | jq -r .gameBeyondEngine)"
