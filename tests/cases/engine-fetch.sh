#!/bin/bash
# Downloading the pinned engine, and what a fetch clears after an app update.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'engine download\n'
new_fixture
RELEASE_NAME=$(source "$FIXTURE_REPO/lib/engine-release.sh"; printf '%s' "$ENGINE_RELEASE_NAME")
RELEASE_WORK=$(mktemp -d)
TMPDIRS+=("$RELEASE_WORK")
# A tiny release laid out as GameBeyondEngine's package.sh lays it out.
make_engine_source "$RELEASE_WORK/$RELEASE_NAME" "$RELEASE_NAME"
tar -cJf "$RELEASE_WORK/release.tar.xz" -C "$RELEASE_WORK" "$RELEASE_NAME"
RELEASE_SHA=$(shasum -a 256 "$RELEASE_WORK/release.tar.xz" | awk '{print $1}')
printf 'not a tarball\n' > "$RELEASE_WORK/garbage.tar.xz"
GARBAGE_SHA=$(shasum -a 256 "$RELEASE_WORK/garbage.tar.xz" | awk '{print $1}')
fetch() {
  GAMEBEYOND_ENGINE_URL="file://$RELEASE_WORK/$1" GAMEBEYOND_ENGINE_SHA256="$2" run engine-fetch
}
# Nothing left over but what was there before: no partial, no unpacked tree,
# no staging swap, and current still on the fixture's engine.
untouched() {
  [[ "$(readlink "$ROOT/Engines/current")" == "$ROOT/Engines/gamebeyond-engine-test" &&
     ! -e "$ROOT/Engines/$RELEASE_NAME" && ! -e "$ROOT/Engines/.downloads/unpacked" &&
     -z "$(find "$ROOT/Engines" -maxdepth 1 -name '.*.incoming.*' | head -1)" ]] &&
    echo 1 || echo 0
}
check_true "refuses while no checksum is pinned" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" /bin/bash -c \
     'source "$1"; ENGINE_RELEASE_SHA256=""; fetch_gamebeyond_engine' _ "$FIXTURE_REPO/bin/gamebeyond" 2>&1 |
     grep -c 'ENGINE_RELEASE_SHA256 in lib/engine-release.sh')"
check_true "refuses a download that does not match its checksum" \
  "$(fetch release.tar.xz "$(printf '0%.0s' {1..64})" | grep -c 'does not match its checksum')"
check "and stages nothing" "1" "$(untouched)"
check_true "does not keep the bad download to resume onto" \
  "$([[ ! -e "$ROOT/Engines/.downloads/$RELEASE_NAME.tar.xz.part" ]] && echo 1 || echo 0)"
check_true "refuses an archive that does not unpack" \
  "$(fetch garbage.tar.xz "$GARBAGE_SHA" | grep -c 'could not unpack')"
check "and stages nothing from it" "1" "$(untouched)"
check_true "says why it could not download" \
  "$(fetch missing.tar.xz "$RELEASE_SHA" | grep -c 'could not download')"
# An interrupted download resumes from where it stopped.
mkdir -p "$ROOT/Engines/.downloads"
head -c 100 "$RELEASE_WORK/release.tar.xz" > "$ROOT/Engines/.downloads/$RELEASE_NAME.tar.xz.part"
FETCHED=$(fetch release.tar.xz "$RELEASE_SHA")
check_true "stages a verified release" \
  "$(grep -c "staged: $ROOT/Engines/$RELEASE_NAME" <<<"$FETCHED")"
check "points new environments at it" "$ROOT/Engines/$RELEASE_NAME" \
  "$(readlink "$ROOT/Engines/current")"
check "leaves no download or unpacked tree behind" "0" \
  "$(find "$ROOT/Engines/.downloads" -mindepth 1 | grep -c .)"
check "a second fetch downloads nothing" "0" \
  "$(fetch release.tar.xz "$RELEASE_SHA" | grep -c 'Downloading')"
# A partial the server cannot resume, here longer than the release as a
# finished but corrupt one is to a server answering 416, would fail every
# later fetch the same way: it goes, and the download starts over.
/bin/rm -rf "$ROOT/Engines/$RELEASE_NAME"
{ cat "$RELEASE_WORK/release.tar.xz"; printf 'more'; } > "$ROOT/Engines/.downloads/$RELEASE_NAME.tar.xz.part"
check_true "starts over from a partial that cannot be resumed" \
  "$(fetch release.tar.xz "$RELEASE_SHA" | grep -c "staged: $ROOT/Engines/$RELEASE_NAME")"
check "and leaves no download behind" "0" "$(find "$ROOT/Engines/.downloads" -mindepth 1 | grep -c .)"
/bin/rm -rf "$ROOT/Engines/$RELEASE_NAME"
check "a fetch gives back the caller's signal traps" "trap -- 'echo mine' SIGTERM" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENGINE_URL="file://$RELEASE_WORK/release.tar.xz" \
       GAMEBEYOND_ENGINE_SHA256="$RELEASE_SHA" /bin/bash -c \
       'source "$1"; trap "echo mine" TERM; fetch_gamebeyond_engine >/dev/null 2>&1; trap -p TERM' _ "$FIXTURE_REPO/bin/gamebeyond")"
check_true "reports the download size as JSON the app can read" \
  "$(run doctor --json | jq 'has("engineDownloadMegabytes")' | grep -c true)"

printf 'engine after an app update\n'
new_fixture
# The app before the update: this runtime pinned to an older release.
OLD_APP=$(mktemp -d)
TMPDIRS+=("$OLD_APP")
cp -R "$FIXTURE_REPO/bin" "$FIXTURE_REPO/lib" "$OLD_APP/"
# and its Swift half, which a copy of the checkout shim would not find
mkdir -p "$OLD_APP/libexec"
ln -s "$FIXTURE_REPO/app/.build/release/gamebeyond" "$OLD_APP/libexec/gamebeyond"
sed -i '' "s/^ENGINE_RELEASE_VERSION=.*/ENGINE_RELEASE_VERSION='0.9.0'/" "$OLD_APP/lib/engine-release.sh"
OLD_NAME=gamebeyond-engine-0.9.0
RELEASES=$(mktemp -d)
TMPDIRS+=("$RELEASES")
for name in "$OLD_NAME" "$RELEASE_NAME"; do
  make_engine_source "$RELEASES/$name" "$name"
  tar -cJf "$RELEASES/$name.tar.xz" -C "$RELEASES" "$name"
done
release_sha() { shasum -a 256 "$RELEASES/$1.tar.xz" | awk '{print $1}'; }
fetch_with() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENGINE_URL="file://$RELEASES/$2.tar.xz" \
    GAMEBEYOND_ENGINE_SHA256="$(release_sha "$2")" "$1/bin/gamebeyond" engine-fetch 2>&1
}
doctor_value() { run doctor --json | jq -r ".$1"; }
staged() { [[ -d "$ROOT/Engines/$1" ]] && echo 1 || echo 0; }
base_engine() {
  plutil -extract name raw "$ROOT/Environments/.base.app/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json" 2>/dev/null
}
fetch_with "$OLD_APP" "$OLD_NAME" >/dev/null
GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=older "$OLD_APP/bin/gamebeyond" create >/dev/null 2>&1
check "the old app's environment uses its engine" "$OLD_NAME" \
  "$(plutil -extract name raw "$ROOT/Environments/older.app/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json")"
check "reports the engine this app pins" "$RELEASE_NAME" "$(doctor_value pinnedEngine)"
check "and that it is not here yet" "false" "$(doctor_value pinnedEngineStaged)"
check "while the older one is still staged" "$OLD_NAME" "$(doctor_value gameBeyondEngine)"
# Litter from earlier releases: an engine no environment holds, and the
# partial download of a release that is no longer pinned.
make_engine_source "$ROOT/Engines/gamebeyond-engine-0.8.0" gamebeyond-engine-0.8.0
mkdir -p "$ROOT/Engines/.released"
: > "$ROOT/Engines/.released/gamebeyond-engine-0.8.0"
# Not downloaded: a local build engine-stage put there, maybe newer than any
# release; and a link, which is only a name.
make_engine_source "$RELEASES/gamebeyond-engine-dev" gamebeyond-engine-dev
run engine-stage "$RELEASES/gamebeyond-engine-dev" >/dev/null
make_engine_source "$RELEASES/linked" gamebeyond-engine-linked
ln -s "$RELEASES/linked" "$ROOT/Engines/gamebeyond-engine-linked"
printf partial > "$ROOT/Engines/.downloads/gamebeyond-engine-0.8.0.tar.xz.part"
# Another command creating an environment holds its lock: nothing it may be
# cloning goes.
sleep 30 &
LOCK_HOLDER=$!
printf '%s\n' "$LOCK_HOLDER" > "$ROOT/Environments/.creating.app.lock"
FETCHED=$(fetch_with "$FIXTURE_REPO" "$RELEASE_NAME")
check_true "stages the pinned engine" "$(grep -c "staged: $ROOT/Engines/$RELEASE_NAME" <<<"$FETCHED")"
check "points new environments at it" "$ROOT/Engines/$RELEASE_NAME" "$(readlink "$ROOT/Engines/current")"
check "removes the partial download of another release" "0" \
  "$(find "$ROOT/Engines/.downloads" -name '*.part' | grep -c .)"
check "keeps an unused engine while another command may clone it" "1" "$(staged gamebeyond-engine-0.8.0)"
check "and the base it may clone" "$OLD_NAME" "$(base_engine)"
kill "$LOCK_HOLDER" 2>/dev/null; wait "$LOCK_HOLDER" 2>/dev/null || true
/bin/rm -f "$ROOT/Environments/.creating.app.lock"
check "the pinned engine counts as staged" "true" "$(doctor_value pinnedEngineStaged)"
# a copy of that base kept on another disk for new games there
mkdir -p "$ROOT/games"
ditto "$ROOT/Environments/.base.app" "$ROOT/games/.gamebeyond-base.app"
printf '%s\n' "$ROOT/games/.gamebeyond-base.app" > "$ROOT/Environments/.disk-bases"
# The next fetch finds it here and only clears up.
FETCHED=$(fetch_with "$FIXTURE_REPO" "$RELEASE_NAME")
check "downloads nothing the second time" "0" "$(grep -c Downloading <<<"$FETCHED")"
check "removes an engine no environment uses" "0" "$(staged gamebeyond-engine-0.8.0)"
check "keeps the engine an environment still uses" "1" "$(staged "$OLD_NAME")"
check "and the fixture's, which Steam uses" "1" "$(staged gamebeyond-engine-test)"
check "keeps a local build it did not download" "1" "$(staged gamebeyond-engine-dev)"
check "removes a link no environment uses" "0" \
  "$([[ -L "$ROOT/Engines/gamebeyond-engine-linked" ]] && echo 1 || echo 0)"
check "but not what it pointed at" "1" "$([[ -x "$RELEASES/linked/bin/wine" ]] && echo 1 || echo 0)"
check "removes the base built on the old engine" "0" \
  "$([[ -e "$ROOT/Environments/.base.app" ]] && echo 1 || echo 0)"
check "and its copy on another disk, with the list of them" "0:0" \
  "$([[ -e "$ROOT/games/.gamebeyond-base.app" ]] && echo 1 || echo 0):$([[ -e "$ROOT/Environments/.disk-bases" ]] && echo 1 || echo 0)"
check "leaves nothing being removed behind" "0" \
  "$(find "$ROOT/Engines" "$ROOT/Environments" -maxdepth 1 -name '.removing-*' | grep -c .)"
run_env newer create >/dev/null
check "a new environment gets the pinned engine" "$RELEASE_NAME" \
  "$(plutil -extract name raw "$ROOT/Environments/newer.app/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json")"
check "from a base rebuilt on it" "$RELEASE_NAME" "$(base_engine)"
ditto "$ROOT/Environments/.base.app" "$ROOT/games/.gamebeyond-base.app"
printf '%s\n' "$ROOT/games/.gamebeyond-base.app" > "$ROOT/Environments/.disk-bases"
fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" >/dev/null
check "keeps a base built on the current engine" "$RELEASE_NAME" "$(base_engine)"
check_true "and its copy" "$([[ -d "$ROOT/games/.gamebeyond-base.app" ]] && grep -c gamebeyond-base "$ROOT/Environments/.disk-bases")"
# A create waits for the engines lock rather than have its base or engine
# removed from under it.
sleep 30 &
LOCK_HOLDER=$!
printf '%s\n' "$LOCK_HOLDER" > "$ROOT/Engines/.lock"
run_env waiting create > "$RELEASES/waiting.out" &
CREATING=$!
wait_until 2 grep -q '^Waiting for another Windows engine command' "$RELEASES/waiting.out"
check "a create waits while an engine command runs" "0" \
  "$([[ -e "$ROOT/Environments/waiting.app" ]] && echo 1 || echo 0)"
kill "$LOCK_HOLDER" 2>/dev/null; wait "$LOCK_HOLDER" 2>/dev/null || true
wait "$CREATING"
check "and goes on once it ends" "1" \
  "$([[ -f "$ROOT/Environments/waiting.app/Contents/Info.plist" ]] && echo 1 || echo 0)"
check "releasing the lock it took" "0" "$([[ -e "$ROOT/Engines/.lock" ]] && echo 1 || echo 0)"
# A rollback point an environment keeps holds its engine as much as the
# environment itself does.
mkdir -p "$ROOT/Environments/steam.app/Contents/SharedSupport/.engine-update/engine"
cp "$ROOT/Engines/$OLD_NAME/MANIFEST.json" "$ROOT/Environments/steam.app/Contents/SharedSupport/.engine-update/engine/"
run_env older remove-env older >/dev/null
fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" >/dev/null
check "keeps an engine kept to go back to" "1" "$(staged "$OLD_NAME")"
/bin/rm -rf "$ROOT/Environments/steam.app/Contents/SharedSupport/.engine-update"
# What a game on a disk that is not connected holds cannot be known.
ln -s /nonexistent/away.app "$ROOT/Environments/away.app"
fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" >/dev/null
check "keeps old engines while a game's disk is not connected" "1" "$(staged "$OLD_NAME")"
/bin/rm "$ROOT/Environments/away.app"
# Nor what a game whose folder cannot be read holds.
UNREADABLE="$ROOT/Environments/unreadable.app/Contents"
mkdir -p "$UNREADABLE/SharedSupport/gamebeyond-engine"
cp "$ROOT/Engines/$OLD_NAME/MANIFEST.json" "$UNREADABLE/SharedSupport/gamebeyond-engine/"
chmod 000 "$UNREADABLE"
fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" >/dev/null
check "keeps old engines while a game's folder cannot be read" "1" "$(staged "$OLD_NAME")"
chmod 755 "$UNREADABLE"
/bin/rm -rf "$ROOT/Environments/unreadable.app"
# A removal cut short is finished, never left as a partial engine.
mkdir -p "$ROOT/Engines/.removing-gamebeyond-engine-0.7.0/bin"
fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" >/dev/null
check "removes the old engine once nothing holds it" "0" "$(staged "$OLD_NAME")"
check "finishes a removal cut short" "0" \
  "$([[ -e "$ROOT/Engines/.removing-gamebeyond-engine-0.7.0" ]] && echo 1 || echo 0)"
check "never removes the engine in use" "1" "$(staged "$RELEASE_NAME")"
sleep 30 &
LOCK_HOLDER=$!
printf '%s\n' "$LOCK_HOLDER" > "$ROOT/Engines/.lock"
check_true "one engine command at a time" \
  "$(fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" | grep -c 'busy with another command')"
check_true "staging waits its turn too" \
  "$(run engine-stage "$ROOT/engine-source" | grep -c 'busy with another command')"
kill "$LOCK_HOLDER" 2>/dev/null; wait "$LOCK_HOLDER" 2>/dev/null || true
check_true "a lock whose holder is gone is taken over" \
  "$(fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" | grep -c "staged: $ROOT/Engines/$RELEASE_NAME")"
check "and released after" "0" "$([[ -e "$ROOT/Engines/.lock" ]] && echo 1 || echo 0)"
# A lock that is a link to nothing is stale, and only the link goes.
ln -s "$RELEASES/lock-target" "$ROOT/Engines/.lock"
check_true "a lock that cannot be read is taken over" \
  "$(fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" | grep -c "staged: $ROOT/Engines/$RELEASE_NAME")"
check "without writing through it" "0" "$([[ -e "$RELEASES/lock-target" ]] && echo 1 || echo 0)"

# Locks taken from the runtime itself: TAKERS at once on LOCK, a winner
# holding it a moment; prints how many won.
lock_takers() {
  local lock="$1" takers="$2" taker
  for taker in $(seq "$takers"); do
    GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c \
      'source "$1"; take_lock "$2" 2>&1 && { echo won; sleep 1; }' _ "$FIXTURE_REPO/bin/gamebeyond" "$lock" &
  done | grep -c won
  wait
}
LOCKS="$ROOT/locks"
mkdir -p "$LOCKS/folder" "$LOCKS/elsewhere"
ln -s "$LOCKS/elsewhere" "$LOCKS/linked"
check "a folder in a lock's place is never taken" "0|0" \
  "$(lock_takers "$LOCKS/folder" 5)|$(ls -A "$LOCKS/folder" | grep -c .)"
check "nor a link to one, nor anything made inside it" "0|0" \
  "$(lock_takers "$LOCKS/linked" 5)|$(ls -A "$LOCKS/elsewhere" | grep -c .)"
# Twenty at once on a stale, an empty or a garbled lock: one takes it over.
sleep 0 & STALE_PID=$!; wait "$STALE_PID"
LOCK_WINNERS=""
for kind in stale empty garbage; do
  for round in 1 2 3; do
    case "$kind" in
      stale) printf '%s\n' "$STALE_PID" > "$LOCKS/.$kind-$round.lock" ;;
      empty) : > "$LOCKS/.$kind-$round.lock" ;;
      garbage) printf 'not a pid\n' > "$LOCKS/.$kind-$round.lock" ;;
    esac
    LOCK_WINNERS+="$(lock_takers "$LOCKS/.$kind-$round.lock" 20)"
  done
done
check "exactly one of twenty takes over a stale lock, every time" "111111111" "$LOCK_WINNERS"
check "and no takeover guard or pending file is left" "0" \
  "$(ls -A "$LOCKS" | grep -c 'takeover\|taking-')"
# A pending file of a taker killed outright goes when a lock is next taken there.
printf '%s\n' "$STALE_PID" > "$LOCKS/.killed.lock.taking-$STALE_PID"
lock_takers "$LOCKS/.next.lock" 1 >/dev/null
check "a killed taker's pending file is cleared" "0" \
  "$([[ -e "$LOCKS/.killed.lock.taking-$STALE_PID" ]] && echo 1 || echo 0)"
# A folder that cannot be written refuses quietly.
mkdir -p "$LOCKS/read-only" && chmod 555 "$LOCKS/read-only"
check "a lock that cannot be written fails without a message" "" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; take_lock "$2"' \
       _ "$FIXTURE_REPO/bin/gamebeyond" "$LOCKS/read-only/.lock" 2>&1)"
chmod 755 "$LOCKS/read-only"
