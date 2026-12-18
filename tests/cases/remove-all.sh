#!/bin/bash
# Removing everything GameBeyond put on the Mac, and a removal cancelled partway.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'removing everything\n'
new_fixture
check_true "refuses without --yes" "$(run remove-all | grep -c 'confirm with: gamebeyond remove-all --yes')"
check_true "and removes nothing" "$([[ -d "$ROOT/Environments/steam.app" ]] && echo 1)"
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/wineserver.pid"
"$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
  --serve >/dev/null 2>&1 &
wait_until 2 test -s "$GAMEBEYOND_TEST_SERVER_PID"
check_true "refuses while a game is running, naming it" \
  "$(run remove-all --yes | grep -c '^error: stop these first, then remove again: steam$')"
check_true "and removes nothing" "$([[ -d "$ROOT/Environments/steam.app" ]] && echo 1)"
run stop >/dev/null
unset GAMEBEYOND_TEST_SERVER_PID
printf '%s\n' "$$" > "$ROOT/Environments/.steam.app.lock"
check_true "refuses while a command holds a game" \
  "$(run remove-all --yes | grep -c 'stop these first.*steam')"
rm -f "$ROOT/Environments/.steam.app.lock"
# a game moved to a second folder, one on a disk that is gone, the user's
# D3DMetal, and things outside the fixture that must survive
SECOND=$(mktemp -d)
UNPLUGGED=$(mktemp -d)
OUTSIDE=$(mktemp -d)
TMPDIRS+=("$SECOND" "$UNPLUGGED" "$OUTSIDE")
run new-env 'Second Game' >/dev/null
run_env second-game move-env "$SECOND" >/dev/null
run new-env 'Far Game' --in "$UNPLUGGED" >/dev/null
mv "$UNPLUGGED/far-game.app" "$OUTSIDE/far-game.app"
mkdir -p "$ROOT/D3DMetal/3.0/external" "$ROOT/Covers" "$ROOT/Cache/winetricks" "$ROOT/Environments/artifacts"
printf 'apple\n' > "$ROOT/D3DMetal/3.0/external/libd3dshared.dylib"
printf 'keep\n' > "$OUTSIDE/sibling-file"
mkdir -p "$OUTSIDE/documents"
printf 'mine\n' > "$OUTSIDE/documents/letter"
ln -s "$OUTSIDE/documents" "$ROOT/Environments/stray.app"
check_true "refuses a link that is not to an environment, before removing any" \
  "$(run remove-all --yes | grep -c 'stray.app: .* is not an environment$')"
check_true "leaving its folder and every game" \
  "$([[ -f "$OUTSIDE/documents/letter" && -d "$ROOT/Environments/steam.app" && -d "$SECOND/second-game.app" ]] && echo 1)"
rm "$ROOT/Environments/stray.app"
printf '%s %s\n' 1 "/nowhere/disk/lost-game.app" > "$ROOT/Environments/.leftovers"
# a base kept on a disk for new games there, and one on a disk that is gone
mkdir -p "$SECOND/.gamebeyond-base.app/Contents"
printf '%s\n' "$SECOND/.gamebeyond-base.app" /nowhere/disk/.gamebeyond-base.app > "$ROOT/Environments/.disk-bases"
SIBLING="$ROOT-sibling"
TMPDIRS+=("$SIBLING")
mkdir "$SIBLING" && printf 'keep\n' > "$SIBLING/file"
# a disc image still mounted where a game's disc goes
hdiutil create -quiet -size 2m -fs HFS+ -volname 'GB Disc' "$OUTSIDE/disc.dmg"
mkdir -p "$ROOT/Environments/.discs/steam"
VOLUMES+=("$ROOT/Environments/.discs/steam")
hdiutil attach -quiet -nobrowse -mountpoint "$ROOT/Environments/.discs/steam" "$OUTSIDE/disc.dmg"
printf 'disc\n' > "$ROOT/Environments/.discs/steam/file"
/bin/rm -rfx -- "$ROOT/Environments/.discs" 2>/dev/null
check_true "a disc that stays mounted is not emptied" "$([[ -f "$ROOT/Environments/.discs/steam/file" ]] && echo 1)"
ln -s "$OUTSIDE" "$ROOT/link-out"
ln -s "$OUTSIDE" "$ROOT/Environments/artifacts/link-out"
ln -s "$OUTSIDE" "$SECOND/second-game.app/Contents/drive_c/link-out"
REMOVED=$(run remove-all --yes)
check_true "removes every game" "$(grep -c '^Steam removed.$' <<<"$REMOVED")"
check_true "including one moved to another folder" "$(grep -c '^Second Game removed.$' <<<"$REMOVED")"
check "and its files there" "0" "$(find "$SECOND" -mindepth 1 | grep -c .)"
check_true "names a game on a disk that is not connected" \
  "$(grep -c "^Far Game is on a disk that is not connected: .*/far-game.app$" <<<"$REMOVED")"
check_true "and says so last" \
  "$(tail -1 <<<"$REMOVED" | grep -c '1 game on a disk that is not connected was kept')"
check_true "keeps its link and name" \
  "$([[ -L "$ROOT/Environments/far-game.app" && -f "$ROOT/Environments/.far-game.name" ]] && echo 1)"
check "removes the engines, bases, artifacts, D3DMetal, covers and downloads" "0" \
  "$(ls -A "$ROOT" | grep -cxE 'Engines|D3DMetal|Covers|Cache')"
check_true "but not the fixture's own files, which GameBeyond did not make" \
  "$([[ -d "$ROOT/engine-source" && -L "$ROOT/link-out" ]] &&
     grep -c '^Left as it is, not made by GameBeyond: .*/engine-source$' <<<"$REMOVED")"
check "leaves only that link and name in Environments" ".far-game.name far-game.app" \
  "$(ls -A "$ROOT/Environments" | tr '\n' ' ' | sed 's/ $//')"
check_true "names a copy a move left on a disk that is not connected" \
  "$(grep -c '^Left as it is: /nowhere/disk/lost-game.app$' <<<"$REMOVED")"
check_true "and a base kept on such a disk" \
  "$(grep -c '^Left as it is: /nowhere/disk/.gamebeyond-base.app$' <<<"$REMOVED")"
check_true "leaves a folder beside the data folder" "$([[ -f "$SIBLING/file" ]] && echo 1)"
check_true "never follows a link out of the fixture" \
  "$([[ -f "$OUTSIDE/sibling-file" && -f "$OUTSIDE/far-game.app/Contents/Info.plist" ]] && echo 1)"
mv "$OUTSIDE/far-game.app" "$UNPLUGGED/far-game.app"
find "$ROOT" -mindepth 1 -maxdepth 1 ! -name Environments -exec rm -rf {} +
check_true "removes that game once its disk is back" \
  "$(run remove-all --yes | tail -1 | grep -c 'Everything GameBeyond put on this Mac is removed')"
check "and its files" "0" "$(find "$UNPLUGGED" -mindepth 1 | grep -c .)"
check "and the data folder itself" "0" "$([[ -e "$ROOT" ]] && echo 1 || echo 0)"
check_true "the folder outside survives" "$([[ -f "$OUTSIDE/sibling-file" ]] && echo 1)"
check_true "with nothing left says so" "$(run remove-all --yes | grep -c '^Nothing to remove.$')"
# A data folder shared with other files: only GameBeyond's own go.
SHARED=$(mktemp -d)
TMPDIRS+=("$SHARED")
mkdir -p "$SHARED/Engines/old" "$SHARED/Covers" "$SHARED/D3DMetal/3.0" "$SHARED/Photos" \
  "$SHARED/Environments/artifacts" "$SHARED/Environments/.base.app/Contents"
printf 'mine\n' > "$SHARED/notes.txt"
printf 'mine\n' > "$SHARED/Photos/one.jpg"
printf 'mine\n' > "$SHARED/.hidden-mine"
printf 'mine\n' > "$SHARED/Environments/my-list.txt"
printf 'Ghost\n' > "$SHARED/Environments/.ghost.name"
SHARED_ROOT=$(GAMEBEYOND_ROOT="$SHARED" GAMEBEYOND_DATA="$SHARED" bash -c \
  'source "$1"; removable_data_root' _ "$FIXTURE_REPO/bin/gamebeyond" 2>&1)
printf '  removing from %s\n' "$SHARED_ROOT"
[[ -n "$SHARED_ROOT" && "$SHARED_ROOT" == "$(cd "$SHARED" && pwd -P)" ]] ||
  { printf 'ABORT: remove-all would act on %s, not %s\n' "$SHARED_ROOT" "$SHARED" >&2; exit 1; }
SHARED_OUT=$(GAMEBEYOND_ROOT="$SHARED" GAMEBEYOND_DATA="$SHARED" "$FIXTURE_REPO/bin/gamebeyond" remove-all --yes 2>&1)
check "keeps what is not GameBeyond's in a shared data folder" ".gamebeyond-removing .hidden-mine Environments Photos notes.txt" \
  "$(ls -A "$SHARED" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "and in its Environments" "my-list.txt" "$(ls -A "$SHARED/Environments" | tr '\n' ' ' | sed 's/ $//')"
check "with every file in it" "mine" "$(cat "$SHARED/Photos/one.jpg")"
check "and names each" "4" "$(grep -c '^Left as it is, not made by GameBeyond: ' <<<"$SHARED_OUT")"
check "and does not claim everything is gone" "0:1" \
  "$(grep -c '^Everything GameBeyond' <<<"$SHARED_OUT"):$(grep -c 'stays, holding the files above' <<<"$SHARED_OUT")"
rm "$SHARED/Environments/my-list.txt"
mkdir -p "$SHARED/Covers"
SHARED_OUT=$(GAMEBEYOND_ROOT="$SHARED" GAMEBEYOND_DATA="$SHARED" "$FIXTURE_REPO/bin/gamebeyond" remove-all --yes 2>&1)
check "a rerun finishes once Environments is gone, covers written again too" ".gamebeyond-removing .hidden-mine Photos notes.txt" \
  "$(ls -A "$SHARED" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
# Cancelled partway (the app sends SIGTERM on quit), running it again
# finishes the job: once between two games, once among the rest.
new_fixture
run new-env 'A Game' >/dev/null
run new-env 'B Game' >/dev/null
KILL_STUBS="$ROOT/kill-stubs"
mkdir -p "$KILL_STUBS" "$ROOT/Environments/.discs/zz-kill"
# the first game gone, the next process scan cancels remove-all
printf '#!/bin/sh\n[ -e "%s" ] || kill -TERM "$(cat "%s")" 2>/dev/null\nexec "%s" "$@"\n' \
  "$ROOT/Environments/a-game.app" "$ROOT/remove-all.pid" "$FIXTURE_REPO/libexec/gamebeyond" \
  > "$KILL_STUBS/swift"
# among the rest: as it starts on the data folder's own files
printf '#!/bin/sh\ncase "$2" in */zz-kill) kill -TERM "$(cat "%s")" ;; esac\nexit 0\n' \
  "$ROOT/remove-all.pid" > "$KILL_STUBS/hdiutil"
chmod +x "$KILL_STUBS/swift" "$KILL_STUBS/hdiutil"
cancelled_remove_all() {
  PATH="$KILL_STUBS:$PATH" GAMEBEYOND_SWIFT="$KILL_STUBS/swift" GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
    "$FIXTURE_REPO/bin/gamebeyond" remove-all --yes >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$ROOT/remove-all.pid"
  wait "$!" 2>/dev/null
  # a game's own removal it started may still be finishing
  for _ in {1..100}; do
    ls "$ROOT/Environments"/.*.app.lock >/dev/null 2>&1 || break
    sleep 0.1
  done
}
cancelled_remove_all
check_true "a cancel between games stops it" "$([[ ! -d "$ROOT/Environments/a-game.app" && -d "$ROOT/Environments/steam.app" ]] && echo 1)"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$FIXTURE_REPO/libexec/gamebeyond" > "$KILL_STUBS/swift"
cancelled_remove_all
check_true "a cancel among the data folder's files stops it" "$([[ ! -d "$ROOT/Environments/steam.app" && -d "$ROOT/Engines" ]] && echo 1)"
/bin/rm -r "$KILL_STUBS" "$ROOT/Environments/.discs/zz-kill" "$ROOT/remove-all.pid"
check_true "running it again finishes the job" \
  "$(run remove-all --yes | tail -1 | grep -c "GameBeyond's files are removed")"
check "leaving none of GameBeyond's files" ":" \
  "$(ls -A "$ROOT" | grep -xE 'Engines|D3DMetal|Covers|Environments' | tr '\n' ' ' | sed 's/ $//'):$(ls -A "$ROOT/Environments" 2>/dev/null | tr '\n' ' ')"
NOT_OURS=$(mktemp -d)
TMPDIRS+=("$NOT_OURS")
printf 'mine\n' > "$NOT_OURS/document"
check_true "a data folder holding nothing of GameBeyond's has nothing to remove" \
  "$(GAMEBEYOND_ROOT="$NOT_OURS" GAMEBEYOND_DATA="$NOT_OURS" "$FIXTURE_REPO/bin/gamebeyond" remove-all --yes 2>&1 |
     grep -c '^Nothing to remove.$')"
check_true "and leaves it alone" "$([[ -f "$NOT_OURS/document" ]] && echo 1)"
# only the read-only check, never remove-all itself, against real folders
removable_root() {
  GAMEBEYOND_ROOT="$NOT_OURS" GAMEBEYOND_DATA="$1" bash -c \
    'source "$1"; removable_data_root' _ "$FIXTURE_REPO/bin/gamebeyond" 2>&1
}
check_true "refuses the whole disk" "$(removable_root / | grep -c 'refusing')"
check_true "refuses the home folder" "$(removable_root "$HOME" | grep -c 'refusing')"
check_true "refuses the folder holding GameBeyond" "$(removable_root "$FIXTURE_REPO" | grep -c 'refusing')"
