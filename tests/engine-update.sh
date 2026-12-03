#!/bin/bash
# Engine updates through the runtime: update, Go Back, Keep, every refusal,
# a crash at every step followed by the next command, and the two losses the
# review of the first attempt found. Run by run-tests.sh, or on its own:
#   tests/engine-update.sh
# Two fake engines, the fixture's wine standing in for Wine; nothing real runs.

if [[ -z "${FIXTURE_REPO:-}" ]]; then
  set -uo pipefail
  FIXTURE_REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  export GAMEBEYOND_SCREEN=1280x828
  source "$FIXTURE_REPO/tests/fixture.sh"
  source "$FIXTURE_REPO/tests/helpers.sh"
  swift build -c release --package-path "$FIXTURE_REPO/app" --product gamebeyond >/dev/null ||
    { printf 'ABORT: the gamebeyond Swift product did not build\n' >&2; exit 1; }
  ENGINE_UPDATE_ALONE=1
fi
source "$FIXTURE_REPO/tests/engine-update-helpers.sh"

printf 'engine updates\n'
engine_update_fixture
check "with the pinned engine not here, no update is offered" "false" "$(update_field engineUpdateAvailable)"
check_true "and none can be made" "$(update_run engine-update | grep -c 'not downloaded yet')"
stage_pinned
check "once it is, an update is offered" "true|false|" \
  "$(update_field engineUpdateAvailable)|$(update_field engineUpdateInterrupted)|$(update_field previousEngine)"
BEFORE=$(update_snapshot)

# refusals, each changing nothing
start_server
check_true "refused while the game runs" "$(update_run engine-update | grep -c 'stop the environment first')"
stop_server
sleep 30 &
BUSY_PID=$!
printf '%s\n' "$BUSY_PID" > "$ROOT/Environments/.update-game.app.lock"
check_true "refused while another command holds the game" "$(update_run engine-update | grep -c 'busy with another command')"
kill "$BUSY_PID" 2>/dev/null; wait "$BUSY_PID" 2>/dev/null
sed -i '' 's/"schema":1,/"schema":1,"target":{"unix_side":"arm64-unix"},/' "$PINNED/MANIFEST.json"
check_true "refused for an engine of another kind" "$(update_run engine-update | grep -c 'different kind')"
make_engine_source "$PINNED.fresh" "$RELEASE_NAME"
cp "$PINNED.fresh/MANIFEST.json" "$PINNED/MANIFEST.json"
rm -rf "$PINNED.fresh"
chmod 555 "$UPDATE_SS"
READ_ONLY=$(update_run engine-update)
chmod 755 "$UPDATE_SS"
check "where nothing can be written, a plain refusal" "1|0" \
  "$(grep -c "nothing was changed" <<<"$READ_ONLY")|$(grep -c "cut short\|put back" <<<"$READ_ONLY")"
check "no refusal changed anything" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"
check_true "there is nothing to go back to yet" "$(update_run engine-rollback --yes | grep -c 'no earlier Windows engine')"

# an update
OUTSIDE_BEFORE=$(outside_update)
export GAMEBEYOND_TEST_LOG="$UPDATE_WORK/wine.log"
UPDATED=$(update_run engine-update)
check_true "updates" "$(grep -c '^Updated\. If Update Game runs worse, you can go back\.$' <<<"$UPDATED")"
check "the game runs the pinned engine, keeping the one before" "$RELEASE_NAME|gamebeyond-engine-test|false|false" \
  "$(update_field engine)|$(update_field previousEngine)|$(update_field engineUpdateAvailable)|$(update_field engineUpdateInterrupted)"
check "Wine's update ran with the new engine" "$RELEASE_NAME" "$(cat "$UPDATE_SS/prefix/drive_c/windows/system32/engine.dll")"
check "without the game's graphics or D3DMetal" "mscoree,mshtml=;winemenubuilder.exe=d" \
  "$(grep -- '|wineboot --update$' "$GAMEBEYOND_TEST_LOG" | tail -n 1 | cut -d'|' -f5)"
unset GAMEBEYOND_TEST_LOG
check "the graphics choices stand" "d3d10 dxvk|d3d11 dxvk|d3d9 dxvk" "$(update_renderers)"
check "Mac folders stay unshared, though Wine's update linked them again" "off|0" \
  "$(update_field homeAccess)|$(find "$UPDATE_SS/prefix/drive_c/users" -type l | grep -c .)"
check "nothing outside the game changed" "$OUTSIDE_BEFORE" "$(outside_update)"
check "another game is untouched" "$SIBLING_BEFORE" "$(sibling_snapshot)"
check_true "a second update waits for Keep or Go Back" "$(update_run engine-update | grep -c 'Keep or Go Back first')"

# files added after the update, then Go Back
printf 'runtime\n' > "$UPDATE_SS/prefix/drive_c/windows/system32/added.dll"
mkdir -p "$UPDATE_SS/prefix/drive_c/Program Files (x86)/Later"
printf 'game\n' > "$UPDATE_SS/prefix/drive_c/Program Files (x86)/Later/game.exe"
# an extra installed since: its DLLs go with the Windows folder, so its record goes too
printf 'corefonts\n' >> "$UPDATE_SS/prefix/winetricks.log"
check "the extra shows as installed after the update" "true" \
  "$(update_run status --json | /usr/bin/jq '.installedComponents | index("corefonts") != null')"
ASKED=$(update_run engine-rollback)
check_true "Go Back without --yes says what it undoes, on which day" \
  "$(grep -c "anything installed into Windows since the update on $(date '+%-d %B %Y'), including sign-ins" <<<"$ASKED")"
check_true "and what it keeps" "$(grep -c '^Kept: your games and the files in your user folders\.$' <<<"$ASKED")"
check_true "and changes nothing" "$(grep -c 'nothing was changed; to go back, run: gamebeyond engine-rollback --yes' <<<"$ASKED")"
check "the game still on the new engine" "$RELEASE_NAME" "$(update_field engine)"
check_true "Go Back" "$(update_run engine-rollback --yes | grep -c '^Back on the previous Windows engine\.$')"
check "keeps games installed since, drops what they put in Windows" "game|0" \
  "$(cat "$UPDATE_SS/prefix/drive_c/Program Files (x86)/Later/game.exe")|$(ls "$UPDATE_SS/prefix/drive_c/windows/system32" | grep -c added)"
check "and the extra no longer shows as installed" "false" \
  "$(update_run status --json | /usr/bin/jq '.installedComponents | index("corefonts") != null')"
rm -rf "$UPDATE_SS/prefix/drive_c/Program Files (x86)/Later"
check "puts back the engine, Windows, hives and receipt byte for byte" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"
check "the game reports its own engine again" "gamebeyond-engine-test||true" \
  "$(update_field engine)|$(update_field previousEngine)|$(update_field engineUpdateAvailable)"
check "nothing outside the game changed either way" "$OUTSIDE_BEFORE" "$(outside_update)"

# Keep
update_run engine-update >/dev/null
check_true "Keep" "$(update_run engine-keep | grep -c '^Kept the new Windows engine\.$')"
check "drops the way back" "0|$RELEASE_NAME|" "$(point_exists)|$(update_field engine)|$(update_field previousEngine)"
check_true "then there is nothing to keep" "$(update_run engine-keep | grep -c 'no earlier Windows engine kept')"
check_true "nor to update to" "$(update_run engine-update | grep -c 'already uses this Windows engine')"
reset_update_game

# Keep works while the game runs; it only deletes the way back
update_run engine-update >/dev/null
start_server
check_true "Keep while the game runs" "$(update_run engine-keep | grep -c '^Kept')"
stop_server
reset_update_game

# home access on: the update keeps it on
update_run home-access on >/dev/null
SHARED_BEFORE=$(update_snapshot)
update_run engine-update >/dev/null
check "a game sharing Mac folders still shares them" "on" "$(update_field homeAccess)"
update_run engine-rollback --yes >/dev/null
check "and Go Back leaves it so" "$SHARED_BEFORE" "$(update_snapshot)"
update_run home-access off >/dev/null
# off leaves a real folder where on linked one the fixture lacked (Templates)
BEFORE=$(update_snapshot)

# review: a Z: left behind made the update share the Mac's folders
ln -s / "$UPDATE_SS/prefix/dosdevices/z:"
update_run engine-update >/dev/null
check "a stray Z: does not share the profile folders" "0" "$(find "$UPDATE_SS/prefix/drive_c/users" -type l | grep -c .)"
check "and stays as it was" "/" "$(readlink "$UPDATE_SS/prefix/dosdevices/z:")"
update_run engine-rollback --yes >/dev/null
rm -f "$UPDATE_SS/prefix/dosdevices/z:"
check "which Go Back keeps too" "$BEFORE" "$(update_snapshot)"

# a choice the new engine cannot serve
cp "$PINNED/share/gamebeyond/renderers/renderers.json" "$ROOT/renderers.json"
/usr/bin/jq '(.renderers[] | select(.id == "dxvk") | .apis[] | select(.api == "d3d9")) |= (.status = "unavailable" | .reason = "not built")' \
  "$ROOT/renderers.json" > "$PINNED/share/gamebeyond/renderers/renderers.json"
FELL_BACK=$(update_run engine-update)
check "names the choice the new engine lacks" "1" \
  "$(grep -c "^The graphics choice DXVK isn't in the new engine, so Update Game uses the default again\.$" <<<"$FELL_BACK")"
check "and uses the default for it" "d3d10 dxvk|d3d11 dxvk" "$(update_renderers)"
update_run engine-rollback --yes >/dev/null
cp "$ROOT/renderers.json" "$PINNED/share/gamebeyond/renderers/renderers.json"
check "Go Back brings the choice back" "$BEFORE" "$(update_snapshot)"

# Wine's update failing puts everything back by itself
FAILED=$(GAMEBEYOND_TEST_WINEBOOT_STATUS=1 update_run engine-update)
check_true "a failed update says the game was put back" \
  "$(grep -c "The update didn't finish, so Update Game was put back the way it was\. Nothing was lost\.$" <<<"$FAILED")"
check "and it was, byte for byte" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"

# review: a game started while the update was being prepared stops nothing
mkdir -p "$ROOT/mark"
GAMEBEYOND_TEST_PAUSE_COPY=1 GAMEBEYOND_TEST_STATE="$ROOT/mark" update_run engine-update > "$ROOT/started.out" &
UPDATING=$!
for _ in {1..100}; do [[ -e "$ROOT/mark/mark" ]] && break; sleep 0.05; done
start_server
wait "$UPDATING"
check_true "a game started meanwhile is not stopped; nothing changes" \
  "$(grep -c 'started while its engine was being updated' "$ROOT/started.out")"
check "and it keeps running" "true" "$(update_field running)"
stop_server
check "the game is as it was" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"

# a record that cannot be trusted never deletes the way back
update_run engine-update >/dev/null
rm "$UPDATE_POINT/ready"
mkdir "$UPDATE_POINT/ready"
check "an unreadable record is reported, the game still listed as supported" "true|true" \
  "$(update_field engineUpdateInterrupted)|$(update_field supported)"
check_true "with the reason" "$(update_field engineUpdateProblem | grep -c 'is not a plain file')"
check_true "nothing starts on its strength" "$(update_run launch | grep -c 'cannot be trusted')"
check_true "and nothing is deleted" "$([[ -d "$UPDATE_POINT/engine" && -d "$UPDATE_POINT/prefix/windows" ]] && echo 1)"
rmdir "$UPDATE_POINT/ready"
check_true "a lost record is refused the same way" "$(update_run engine-keep | grep -c 'cannot be trusted')"
check_true "keeping the way back" "$([[ -d "$UPDATE_POINT/engine" ]] && echo 1)"
: > "$UPDATE_POINT/ready"
update_run engine-rollback --yes >/dev/null
check "a readable record again goes back as usual" "$BEFORE|0" "$(update_snapshot)|$(point_exists)"

# lost marks: a finished update still runs and keeps; only Go Back is refused
update_run engine-update >/dev/null
xattr -c "$UPDATE_POINT/prefix/windows"
check "a finished update whose copies lost their marks is still finished" "gamebeyond-engine-test|false" \
  "$(update_field previousEngine)|$(update_field engineUpdateInterrupted)"
check_true "it launches" "$(update_run launch | grep -c '^Starting update-game')"
check_true "Go Back says plainly why it is not possible" \
  "$(update_run engine-rollback --yes | grep -c 'Going back is not possible.*fine on its current engine')"
check_true "the status carries that reason for the app" "$(update_field engineGoBackProblem | grep -c 'Keep removes')"
check_true "Keep still works" "$(update_run engine-keep | grep -c '^Kept')"
check "and leaves no mark behind" "0" \
  "$(xattr -r "$UPDATE_SS/gamebeyond-engine" "$UPDATE_SS/prefix/drive_c/windows" 2>/dev/null | grep -c engine-update)"
reset_update_game

# an interrupted update whose marks were lost: refused, with a way forward
update_crashed engine-swapped engine-update
xattr -c "$UPDATE_POINT/engine"
REFUSED=$(update_run launch)
check_true "launch refuses it, naming the engine in place and how to stay on it" \
  "$(grep -c "keep the engine now in place ($RELEASE_NAME).*engine-forget --yes" <<<"$REFUSED")"
check "the status offers to stay" "true" "$(update_field engineUpdateCanForget)"
check_true "staying needs --yes" "$(update_run engine-forget | grep -c 'nothing was changed')"
check_true "with it, the record goes" "$(update_run engine-forget --yes | grep -c '^Dropped')"
check "and the game is on the engine that was in place" "$RELEASE_NAME|false|0" \
  "$(update_field engine)|$(update_field engineUpdateInterrupted)|$(point_exists)"
reset_update_game

# offline, a moved game, removal
mkdir -p "$ROOT/disk"
update_run move-env "$ROOT/disk" >/dev/null
mv "$ROOT/disk" "$ROOT/unplugged"
check_true "refused while its disk is not connected" "$(update_run engine-update | grep -c 'not connected')"
check "status still answers one JSON document" "true" "$(update_run status --json | /usr/bin/jq -r .offline)"
mv "$ROOT/unplugged" "$ROOT/disk"
update_run engine-update >/dev/null
check_true "a moved game updates where it is" "$([[ -d "$ROOT/disk/update-game.app/Contents/SharedSupport/.engine-update/engine" ]] && echo 1)"
update_run remove-env update-game >/dev/null
check "removing the game removes its way back" "0" "$(find "$ROOT" -name '.engine-update*' 2>/dev/null | grep -c .)"

source "$FIXTURE_REPO/tests/engine-update-crashes.sh"
unset GAMEBEYOND_TEST_SERVER_PID

if [[ -n "${ENGINE_UPDATE_ALONE:-}" ]]; then
  printf '\n%d passed, %d failed\n' "$passed" "$failed"
  [[ "$failed" -eq 0 ]]
fi
