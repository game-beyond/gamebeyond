#!/bin/bash
# Unit tests for bin/gamebeyond's configuration logic.
#
# Every test runs against a throwaway fixture in a temporary directory, selected
# with GAMEBEYOND_ROOT and GAMEBEYOND_DATA. Nothing here touches real data, and
# nothing here launches a real engine: the fixture's `wine` records its
# arguments instead of running anything.

set -uo pipefail

FIXTURE_REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# A launcher's desktop is sized from the screen; pin one so results do not
# depend on the Mac the suite runs on. 1280x828 leaves 1280x800 after the
# window's title bar.
export GAMEBEYOND_SCREEN=1280x828
source "$FIXTURE_REPO/tests/fixture.sh"

passed=0
failed=0

fail() {
  printf '  FAIL %s\n' "$1"
  failed=$((failed + 1))
}

ok() {
  passed=$((passed + 1))
}

check() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    ok
  else
    fail "$label: expected [$expected], got [$actual]"
  fi
}

check_true() {
  if [[ -n "$2" && "$2" != 0 ]]; then ok; else fail "$1"; fi
}

# Runs gamebeyond against the fixture and prints its output.
#
# GAMEBEYOND_DATA matters as much as GAMEBEYOND_ROOT: without it the runtime
# resolves to the real data directory and these tests reconfigure the user's
# live environments. assert_isolated below refuses to let that happen again.
run() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
    "$FIXTURE_REPO/bin/gamebeyond" "$@" 2>&1
}

run_env() {
  local environment="$1"
  shift
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV="$environment" \
    "$FIXTURE_REPO/bin/gamebeyond" "$@" 2>&1
}

# Refuses to continue unless the runtime is pointed at the fixture.
assert_isolated() {
  local resolved
  resolved=$(run status 2>/dev/null | awk '/^wrapper/ {$1=""; sub(/^ +/, ""); print}')
  case "$resolved" in
    "$ROOT"/*) return 0 ;;
    *)
      printf 'ABORT: tests would operate on %s, not the fixture at %s\n' \
        "${resolved:-<unknown>}" "$ROOT" >&2
      exit 1
      ;;
  esac
}

plist_value() {
  plutil -extract "$1" raw "$ROOT/Environments/steam.app/Contents/Info.plist" 2>/dev/null
}

status_field() {
  run "${2:-status}" --json |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["'"$1"'"])'
}

new_fixture() {
  ROOT=$(mktemp -d)
  TMPDIRS+=("$ROOT")
  make_fixture "$ROOT"
  assert_isolated
}

TMPDIRS=()
VOLUMES=()
# Disk images first: a folder holding a mounted one cannot be deleted.
cleanup() {
  local item
  for item in ${VOLUMES[@]+"${VOLUMES[@]}"}; do hdiutil detach "$item" -force -quiet 2>/dev/null; done
  for item in ${TMPDIRS[@]+"${TMPDIRS[@]}"}; do rm -rf "$item"; done
}
trap cleanup EXIT

# the runtime reaches its Swift half through libexec/gamebeyond: no tests without it
printf 'swift runtime build\n'
swift build -c release --package-path "$FIXTURE_REPO/app" --product gamebeyond >/dev/null || {
  printf 'ABORT: the gamebeyond Swift product did not build\n' >&2
  exit 1
}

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
python3 - "$REBUILT/MANIFEST.json" <<'PYTHON'
import json, sys
path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    manifest = json.load(handle)
manifest["wine_version"] = "11.0-rebuilt"
with open(path, "w", encoding="utf-8") as handle:
    json.dump(manifest, handle)
PYTHON
check_true "refuses a different build under the same name by default" \
  "$(run engine-stage "$REBUILT" | grep -c 'already uses the name')"
check_true "and says how to re-stage it" \
  "$(run engine-stage "$REBUILT" | grep -c -- '--replace')"
check "the refusal leaves the staged engine alone" "11.0" \
  "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["wine_version"])' \
      "$ROOT/Engines/gamebeyond-engine-test/MANIFEST.json")"
run engine-stage "$REBUILT" --replace >/dev/null
check "--replace swaps the staged engine" "11.0-rebuilt" \
  "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["wine_version"])' \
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
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["wine_version"])' \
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
  "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["wine_version"])' \
      "$ROOT/Environments/restaged.app/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json")"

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
  "$(run doctor --json | python3 -c 'import json,sys; print("engineDownloadMegabytes" in json.load(sys.stdin))' |
     grep -c True)"

printf 'engine after an app update\n'
new_fixture
# The app before the update: this runtime pinned to an older release.
OLD_APP=$(mktemp -d)
TMPDIRS+=("$OLD_APP")
cp -R "$FIXTURE_REPO/bin" "$FIXTURE_REPO/lib" "$OLD_APP/"
sed -i '' "s/^ENGINE_RELEASE_VERSION=.*/ENGINE_RELEASE_VERSION='0.9.0'/" "$OLD_APP/lib/engine-release.sh"
# the old app keeps this checkout's Swift half
mkdir "$OLD_APP/libexec"
printf '#!/bin/sh\nexec "%s/libexec/gamebeyond" "$@"\n' "$FIXTURE_REPO" > "$OLD_APP/libexec/gamebeyond"
chmod +x "$OLD_APP/libexec/gamebeyond"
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
check "leaves nothing being removed behind" "0" \
  "$(find "$ROOT/Engines" "$ROOT/Environments" -maxdepth 1 -name '.removing-*' | grep -c .)"
run_env newer create >/dev/null
check "a new environment gets the pinned engine" "$RELEASE_NAME" \
  "$(plutil -extract name raw "$ROOT/Environments/newer.app/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json")"
check "from a base rebuilt on it" "$RELEASE_NAME" "$(base_engine)"
fetch_with "$FIXTURE_REPO" "$RELEASE_NAME" >/dev/null
check "keeps a base built on the current engine" "$RELEASE_NAME" "$(base_engine)"
# A create waits for the engines lock rather than have its base or engine
# removed from under it.
sleep 30 &
LOCK_HOLDER=$!
printf '%s\n' "$LOCK_HOLDER" > "$ROOT/Engines/.lock"
run_env waiting create >/dev/null &
CREATING=$!
sleep 2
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

printf 'fresh environments\n'
new_fixture
check_true "create refuses when no engine is staged" \
  "$(rm -rf "$ROOT/Engines"; run_env unstaged create | grep -c 'not staged')"
make_engine_source "$ROOT/engine-source"
run engine-stage "$ROOT/engine-source" >/dev/null
run_env fresh create >/dev/null
FRESH="$ROOT/Environments/fresh.app"
check_true "creates an environment with our engine and an initialised prefix" \
  "$([[ -x "$FRESH/Contents/SharedSupport/gamebeyond-engine/bin/wine" && \
       -d "$FRESH/Contents/SharedSupport/prefix/drive_c/windows" ]] && echo 1 || echo 0)"
# The point of the engine-only rule: nothing a previous generation needed is
# generated any more, so there is no second engine to fall back to.
check_true "carries no legacy launcher, engine or renderer payload" \
  "$([[ ! -e "$FRESH/Contents/MacOS/Sikarugir" && \
       ! -e "$FRESH/Contents/SharedSupport/wine" && \
       ! -e "$FRESH/Contents/Frameworks" ]] && echo 1 || echo 0)"
check "records our engine as the runner" "gamebeyond" \
  "$(plutil -extract 'GameBeyond Runner' raw "$FRESH/Contents/Info.plist")"
check_true "writes no renderer-selection keys" \
  "$([[ -z "$(plutil -extract D3DMETAL raw "$FRESH/Contents/Info.plist" 2>/dev/null)" && \
       -z "$(plutil -extract D9VK raw "$FRESH/Contents/Info.plist" 2>/dev/null)" ]] && echo 1 || echo 0)"
check_true "flushes and validates the base prefix before cloning" \
  "$([[ -s "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/system.reg" && \
       -s "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/user.reg" && \
       -s "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/userdef.reg" ]] && echo 1 || echo 0)"
check_true "clones rather than copying, where the filesystem can" \
  "$(grep -c 'cp -c -R' "$FIXTURE_REPO/bin/gamebeyond")"
check_true "and falls back for filesystems that cannot clone" \
  "$(grep -c 'ditto' "$FIXTURE_REPO/bin/gamebeyond")"
check_true "refuses to overwrite an environment that exists" \
  "$(run_env fresh create | grep -c 'refusing to overwrite')"

printf 'environments an older version created\n'
new_fixture
make_legacy_environment "$ROOT" oldgame 'Old Game'
LEGACY="$ROOT/Environments/oldgame.app"
# Recognising and removing one is supported. Running it is not: both of its
# executables fail loudly, so "LEGACY … RAN" in any output is a defect.
check_true "lists it beside supported environments" \
  "$(run environments | grep -c '^oldgame|Old Game|')"
check "reports it as unsupported" "False" "$(run_env oldgame status --json |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["supported"])')"
check_true "says so in the human report" \
  "$(run_env oldgame status | grep -c 'created by an older version')"
check "reports supported environments as supported" "True" "$(status_field supported)"
LEGACY_OUTPUT=$(
  run_env oldgame launch
  run_env oldgame tool winecfg
  run_env oldgame component corefonts
  run_env oldgame windows win7
  run_env oldgame msync off
  run_env oldgame home-access on
  run_env oldgame repair-ui
  run_env oldgame play 620
  run_env oldgame games
  run_env oldgame logs
  run_env oldgame desktop 1600x1000
)
check "never runs the engine it shipped with" "0" \
  "$(grep -c 'LEGACY LAUNCHER RAN\|LEGACY WINE RAN' <<<"$LEGACY_OUTPUT")"
check "refuses every command that would act on it" "11" \
  "$(grep -c 'no longer supported' <<<"$LEGACY_OUTPUT")"
check_true "leaves its files untouched" \
  "$([[ -x "$LEGACY/Contents/MacOS/Sikarugir" ]] && echo 1 || echo 0)"
# Removal is the whole point of still recognising one, and it must go through
# the same stop-first path as any other environment.
check_true "stops without executing anything of its own" \
  "$(run_env oldgame stop | grep -c 'Stopped oldgame')"
check_true "removes it" "$(run_env oldgame remove-env oldgame | grep -c 'Old Game removed')"
check "and it is gone" "0" "$([[ -e "$LEGACY" ]] && echo 1 || echo 0)"

printf 'removing any environment\n'
new_fixture
# Every environment goes through one flow, including the predefined ones: a
# client that cannot be removed from the app is a client that cannot be fixed.
check_true "removes a predefined client environment" \
  "$(run remove-env steam | grep -c 'Steam removed')"
run_env ubisoft create >/dev/null
check_true "removes another predefined client environment" \
  "$(run_env ubisoft remove-env ubisoft | grep -c 'removed')"
run_env rockstar create >/dev/null
check_true "removes Rockstar, which once had a bottle of its own" \
  "$(run_env rockstar remove-env rockstar | grep -c 'removed')"
run new-env 'Diablo II' >/dev/null
check_true "removes a custom environment" \
  "$(run remove-env diablo-ii | grep -c 'removed')"
check_true "rejects traversal as an environment id" \
  "$(run remove-env '../steam' | grep -c 'error:')"
check_true "refuses to remove a missing environment" \
  "$(run remove-env nothing-here | grep -c 'error:')"
# The base is a by-product, not an environment: it must never be listed or
# removable through the environment id.
mkdir -p "$ROOT/Environments/.base.app"
check "the base is not listed as an environment" "0" \
  "$(run environments | grep -c 'base')"
check_true "the base is not reachable as an environment id" \
  "$(run remove-env .base | grep -c 'error:')"

printf 'stop before delete\n'
new_fixture
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/wineserver.pid"
export GAMEBEYOND_TEST_LOG="$ROOT/stop.log"
"$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
  --serve >/dev/null 2>&1 &
for _ in {1..40}; do
  [[ -s "$GAMEBEYOND_TEST_SERVER_PID" ]] && break
  sleep 0.05
done
SERVER_PID=$(cat "$GAMEBEYOND_TEST_SERVER_PID")
check "sees the environment's own Wine server" "True" "$(status_field running)"
check_true "refuses to delete an environment that is still running" \
  "$(run remove-env steam | grep -c 'stop the environment first')"
check_true "the environment survived the refusal" \
  "$([[ -d "$ROOT/Environments/steam.app" ]] && echo 1 || echo 0)"
run stop >/dev/null
check_true "stop waits for that server to actually exit" \
  "$(! kill -0 "$SERVER_PID" 2>/dev/null && echo 1 || echo 0)"
check_true "and the environment can then be removed" \
  "$(run remove-env steam | grep -c 'removed')"
unset GAMEBEYOND_TEST_SERVER_PID
# A Windows process whose Wine server died shows only its Windows command line,
# and one that ignores TERM must still go: the app closing closes everything.
# What identifies it is code mapped from inside the environment, so the
# stand-in runs from there under a Windows-looking command line.
new_fixture
STANDIN="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/standin"
printf '#include <signal.h>\n#include <unistd.h>\nint main(void){signal(SIGTERM,SIG_IGN);for(;;)pause();}\n' |
  cc -x c -o "$ROOT/standin" -
cp "$ROOT/standin" "$STANDIN"
(exec -a 'C:\windows\system32\services.exe' "$STANDIN") >/dev/null 2>&1 &
ORPHAN_PID=$!
sleep 0.2
check "an orphan without its Wine server still counts as running" "True" \
  "$(status_field running)"
run stop >/dev/null
check_true "stop kills an orphan that ignores TERM" \
  "$(! kill -0 "$ORPHAN_PID" 2>/dev/null && echo 1 || echo 0)"
kill -9 "$ORPHAN_PID" 2>/dev/null || true
# Only its own: a process running from elsewhere, even inside the environment's
# directory or naming its prefix, is left alone.
(cd "$ROOT/Environments/steam.app" &&
  WINEPREFIX="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix" \
  exec "$ROOT/standin") >/dev/null 2>&1 &
OUTSIDER_PID=$!
sleep 0.2
run stop >/dev/null
check_true "stop leaves a process that only sits in the environment alone" \
  "$(kill -0 "$OUTSIDER_PID" 2>/dev/null && echo 1 || echo 0)"
kill -9 "$OUTSIDER_PID" 2>/dev/null || true
# The app maps Steam's icon out of the prefix to draw it; that is not Wine.
cp "$ROOT/standin" "$ROOT/Environments/steam.app/Contents/drive_c/icon-standin"
"$ROOT/Environments/steam.app/Contents/drive_c/icon-standin" >/dev/null 2>&1 &
VIEWER_PID=$!
sleep 0.2
check "a process mapping a file from the prefix is not a running environment" "False" \
  "$(status_field running)"
kill -9 "$VIEWER_PID" 2>/dev/null || true
"$STANDIN" >/dev/null 2>&1 &
ORPHAN_PID=$!
sleep 0.2
check_true "the listing marks an environment with an orphan as running" \
  "$(run environments | grep -c '^steam|Steam|running|')"
kill -9 "$ORPHAN_PID" 2>/dev/null || true
sleep 0.2
check_true "and stopped once it is gone" "$(run environments | grep -c '^steam|Steam|stopped|')"
# Detection matches resolved paths: a moved environment is found on its disk,
# under a name lsof and ps escape outside UTF-8 (the app may run with no
# locale), and one id being the start of another does not mix them up.
run_env steam2 create >/dev/null
mkdir -p "$ROOT/Jeux vidéo"
run move-env "$ROOT/Jeux vidéo" >/dev/null
MOVED_ENGINE="$ROOT/Jeux vidéo/steam.app/Contents/SharedSupport/gamebeyond-engine/bin"
cp "$ROOT/standin" "$MOVED_ENGINE/standin"
"$MOVED_ENGINE/standin" >/dev/null 2>&1 &
ORPHAN_PID=$!
sleep 0.2
check "a moved environment with a non-ASCII path lists as running" "steam|running steam2|stopped" \
  "$(LC_ALL=C run environments | awk -F'|' '/^steam/ {printf "%s%s|%s", sep, $1, $3; sep=" "}')"
check "and its status says so" "True" "$(LC_ALL=C status_field running)"
check "the other is not running" "False" \
  "$(LC_ALL=C GAMEBEYOND_ENV=steam2 status_field running)"
kill -9 "$ORPHAN_PID" 2>/dev/null || true
sleep 0.2
cp "$ROOT/standin" "$ROOT/Environments/steam2.app/Contents/SharedSupport/gamebeyond-engine/bin/standin"
"$ROOT/Environments/steam2.app/Contents/SharedSupport/gamebeyond-engine/bin/standin" >/dev/null 2>&1 &
ORPHAN_PID=$!
sleep 0.2
check "nor the other way round" "steam|stopped steam2|running" \
  "$(LC_ALL=C run environments | awk -F'|' '/^steam/ {printf "%s%s|%s", sep, $1, $3; sep=" "}')"
kill -9 "$ORPHAN_PID" 2>/dev/null || true
# A Wine server is found by its command line, which only ps shows; started
# by its resolved path, the one with the non-ASCII folder in it.
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/moved-server.pid"
"$(cd "$MOVED_ENGINE" && pwd -P)/wineserver" --serve >/dev/null 2>&1 &
for _ in {1..40}; do
  [[ -s "$GAMEBEYOND_TEST_SERVER_PID" ]] && break
  sleep 0.05
done
check "a Wine server on a non-ASCII path counts as running" "True" "$(LC_ALL=C status_field running)"
LC_ALL=C run stop >/dev/null
check "and stop finds it" "False" "$(LC_ALL=C status_field running)"
unset GAMEBEYOND_TEST_SERVER_PID
# Quitting with nothing running must not pay for starting the engine.
new_fixture
STOP_START=$(date +%s)
run stop >/dev/null
check_true "stopping an idle environment is immediate" \
  "$(( $(date +%s) - STOP_START < 4 ? 1 : 0 ))"

printf 'launch\n'
new_fixture
make_steam_cef "$ROOT"
export GAMEBEYOND_TEST_LOG="$ROOT/launch.log"
: > "$GAMEBEYOND_TEST_LOG"
LAUNCH_START=$(date +%s)
LAUNCH_OUT=$(run launch)
for _ in {1..40}; do
  grep -q 'explorer.exe' "$GAMEBEYOND_TEST_LOG" 2>/dev/null && break
  sleep 0.05
done
check "launches without error" "0" "$(grep -c 'error:' <<<"$LAUNCH_OUT")"
check_true "detaches rather than holding the command pipe open" \
  "$(( $(date +%s) - LAUNCH_START < 3 ? 1 : 0 ))"
check_true "rebuilds the launch argv without eval and uses our engine" \
  "$(grep -c 'explorer.exe /desktop=GameBeyond,1280x800 C:\\Program Files (x86)\\Steam\\steam.exe' \
      "$GAMEBEYOND_TEST_LOG")"
check_true "hands the engine its own prefix and library environment" \
  "$([ "$(grep -c "$ROOT/Environments/steam.app/Contents/SharedSupport/prefix" \
          "$GAMEBEYOND_TEST_LOG")" = 1 ] && \
      [ "$(grep -c 'gamebeyond-engine/lib' "$GAMEBEYOND_TEST_LOG")" = 1 ] && echo 1 || echo 0)"
check_true "applies the Steam UI repair for Steam" \
  "$(grep -c 'Steam UI compatibility fix' <<<"$LAUNCH_OUT")"
check_true "dispatches launcher repairs only to their matching clients" \
  "$([ "$(awk '/^  launch\)/,/^    ;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'steam) prepare_steam_ui')" = 1 ] && \
      [ "$(awk '/^  launch\)/,/^    ;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'rockstar) prepare_rockstar_launch')" = 1 ] && echo 1 || echo 0)"
# Launching a singleton again is also the restore-window path used by the app.
# It must send the executable to the existing Wine session without creating a
# second virtual desktop, which leaves Chromium launchers waiting forever for
# a window on the wrong desktop.
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/server.pid"
"$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
  --serve >/dev/null 2>&1 &
for _ in {1..40}; do
  [ -s "$GAMEBEYOND_TEST_SERVER_PID" ] && break
  sleep 0.05
done
: > "$GAMEBEYOND_TEST_LOG"
run launch >/dev/null
for _ in {1..40}; do
  grep -q 'Steam\\steam.exe' "$GAMEBEYOND_TEST_LOG" 2>/dev/null && break
  sleep 0.05
done
check "a running environment reuses its existing virtual desktop" "0" \
  "$(grep -c 'explorer.exe /desktop=' "$GAMEBEYOND_TEST_LOG")"
check_true "and sends the launcher executable to that Wine session" \
  "$(grep -c 'C:\\Program Files (x86)\\Steam\\steam.exe' "$GAMEBEYOND_TEST_LOG")"
run stop >/dev/null
unset GAMEBEYOND_TEST_SERVER_PID
# A leftover renderer flag from an older environment must not stop a launch:
# the preflight that reapplied it aborted before Wine ever started.
plutil -insert D9VK -integer 1 "$ROOT/Environments/steam.app/Contents/Info.plist"
: > "$GAMEBEYOND_TEST_LOG"
LAUNCH_OUT=$(run launch)
for _ in {1..40}; do
  grep -q 'explorer.exe' "$GAMEBEYOND_TEST_LOG" 2>/dev/null && break
  sleep 0.05
done
check "a stale renderer flag does not abort launch" "0" "$(grep -c 'error:' <<<"$LAUNCH_OUT")"
check_true "the engine still starts" "$(grep -c 'explorer.exe' "$GAMEBEYOND_TEST_LOG")"

# Rockstar launches its Chromium UI through SocialClubHelper rather than the
# launcher command line. Preserve that vendor binary and put our flag-injecting
# shim in its place; repeat the operation to prove an updater is self-healed.
new_fixture
run_env rockstar create >/dev/null
make_rockstar_cef "$ROOT"
: > "$GAMEBEYOND_TEST_LOG"
LAUNCH_OUT=$(run_env rockstar launch)
ROCKSTAR_SOCIAL="$ROOT/Environments/rockstar.app/Contents/drive_c/Program Files/Rockstar Games/Social Club"
check_true "applies the Rockstar sign-in repair before launch" \
  "$(grep -c 'Rockstar sign-in compatibility fix' <<<"$LAUNCH_OUT")"
check "preserves Rockstar's original Chromium helper" "vendor-v1" \
  "$(dd if="$ROCKSTAR_SOCIAL/SocialClubHelper_real.exe" bs=1 skip=2 count=9 2>/dev/null)"
check_true "preserves Rockstar's original Chromium library" \
  "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll.gamebeyond-original")"
check "disables Rockstar's broken legacy GL switch" "0|1" \
  "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll")|$(grep -c 'xse-gl' "$ROCKSTAR_SOCIAL/libcef.dll")"
check_true "installs the dedicated Rockstar shim" \
  "$(cmp -s "$ROOT/compat/socialclubhelper-wrapper.exe" \
      "$ROCKSTAR_SOCIAL/SocialClubHelper.exe" && echo 1 || echo 0)"
LAUNCH_OUT=$(run_env rockstar launch)
check "leaves an already installed Rockstar shim untouched" "0" \
  "$(grep -c 'Rockstar sign-in compatibility fix' <<<"$LAUNCH_OUT")"
dd if=/dev/zero bs=1024 count=600 of="$ROCKSTAR_SOCIAL/SocialClubHelper.exe" 2>/dev/null
printf 'MZvendor-v2' | dd of="$ROCKSTAR_SOCIAL/SocialClubHelper.exe" conv=notrunc 2>/dev/null
printf 'MZ updated Chromium switch: use-gl\n' > "$ROCKSTAR_SOCIAL/libcef.dll"
run_env rockstar launch >/dev/null
check "preserves an updated Rockstar helper on the next launch" "vendor-v2" \
  "$(dd if="$ROCKSTAR_SOCIAL/SocialClubHelper_real.exe" bs=1 skip=2 count=9 2>/dev/null)"
check_true "reinstalls the shim after Rockstar updates itself" \
  "$(cmp -s "$ROOT/compat/socialclubhelper-wrapper.exe" \
      "$ROCKSTAR_SOCIAL/SocialClubHelper.exe" && echo 1 || echo 0)"
# Play while Rockstar still runs from before its update: the repair used to be
# skipped, leaving only Dock icons. Stubs stand in for a running environment.
rockstar_launch_with() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=rockstar bash -c '
    source "$1"; game="$2"
    environment_running() { [[ ! -f "$ROOT/stopped" ]]; }
    stop_environment() { : > "$ROOT/stopped"; echo STOPPED; }
    rockstar_game_running() { [[ "$game" == yes ]]; }
    prepare_rockstar_launch' _ "$FIXTURE_REPO/bin/gamebeyond" "$1"
}
printf 'MZvendor-v3' | dd of="$ROCKSTAR_SOCIAL/SocialClubHelper.exe" conv=notrunc 2>/dev/null
cp "$ROCKSTAR_SOCIAL/libcef.dll.gamebeyond-original" "$ROCKSTAR_SOCIAL/libcef.dll"
rm -f "$ROOT/stopped"
ROCKSTAR_OUT=$(ROOT="$ROOT" rockstar_launch_with yes)
check "never restarts Rockstar under a running game" "0" "$(grep -c STOPPED <<<"$ROCKSTAR_OUT")"
check "and leaves the files for the next start" "1" "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll")"
ROCKSTAR_OUT=$(ROOT="$ROOT" rockstar_launch_with no)
check "restarts a launcher left without its repair" "1" "$(grep -c STOPPED <<<"$ROCKSTAR_OUT")"
check_true "then repairs it" "$(grep -c 'xse-gl' "$ROCKSTAR_SOCIAL/libcef.dll")"
rm -f "$ROOT/stopped"
ROCKSTAR_OUT=$(ROOT="$ROOT" rockstar_launch_with no)
check "leaves a repaired launcher running" "0" "$(grep -c STOPPED <<<"$ROCKSTAR_OUT")"
rm -f "$ROOT/stopped"
check_true "repair-ui repairs Rockstar too" \
  "$(awk '/^  repair-ui\)/,/;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'prepare_rockstar_ui')"
check_true "reapplies the Chromium patch after Rockstar updates itself" \
  "$([ "$(grep -c 'use-gl' "$ROCKSTAR_SOCIAL/libcef.dll")" = 0 ] && \
      [ "$(grep -c 'xse-gl' "$ROCKSTAR_SOCIAL/libcef.dll")" = 1 ] && echo 1 || echo 0)"
check_true "uses CrossOver's proven in-process ANGLE SwiftShader route" \
  "$([ "$(grep -c -- '--in-process-gpu' "$FIXTURE_REPO/compat/socialclubhelper-wrapper.c")" = 1 ] && \
      [ "$(grep -c -- '--use-gl=angle --use-angle=swiftshader' "$FIXTURE_REPO/compat/socialclubhelper-wrapper.c")" = 1 ] && echo 1 || echo 0)"

# A title starts through the launcher, its folder one argument however many
# words it has; a launcher that is not there starts nothing.
export GAMEBEYOND_TEST_ARGV_LOG="$ROOT/play-title.argv"
: > "$GAMEBEYOND_TEST_ARGV_LOG"
TITLE_OUT=$(run_env rockstar play-title 'Red Dead Redemption 2')
for _ in {1..40}; do
  grep -q 'launchTitleInFolder' "$GAMEBEYOND_TEST_ARGV_LOG" 2>/dev/null && break
  sleep 0.05
done
check_true "play-title hands the launcher the folder as one argument" \
  "$(grep -c 'Launcher\\Launcher.exe\]\[-launchTitleInFolder\]\[Red Dead Redemption 2\]$' "$GAMEBEYOND_TEST_ARGV_LOG")"
rm "$ROOT/Environments/rockstar.app/Contents/drive_c/Program Files/Rockstar Games/Launcher/Launcher.exe"
TITLE_OUT=$(run_env rockstar play-title 'Red Dead Redemption 2')
check_true "play-title refuses a launcher that is not installed" \
  "$(grep -c 'error: launch executable is missing' <<<"$TITLE_OUT")"
check "and does not claim to start it" "0" "$(grep -c 'Starting' <<<"$TITLE_OUT")"
unset GAMEBEYOND_TEST_ARGV_LOG

printf 'tools and components\n'
new_fixture
export GAMEBEYOND_TEST_LOG="$ROOT/tools.log"
: > "$GAMEBEYOND_TEST_LOG"
run tool winecfg >/dev/null
check_true "routes tools through our engine with its complete environment" \
  "$([ "$(grep -c "$ROOT/Environments/steam.app/Contents/SharedSupport/prefix" \
          "$GAMEBEYOND_TEST_LOG")" = 1 ] && \
      [ "$(grep -c 'gamebeyond-engine/lib' "$GAMEBEYOND_TEST_LOG")" = 1 ] && \
      [ "$(grep -c 'winecfg' "$GAMEBEYOND_TEST_LOG")" = 1 ] && echo 1 || echo 0)"
check_true "rejects an unknown tool" "$(run tool nonsense | grep -c 'error:')"
check_true "offers the Visual C++ 2005 runtime" \
  "$(awk '/^component_verbs/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'vcrun2005')"
check_true "legacy DirectX includes D3DX9 used by 2005-era games" \
  "$(awk '/^component_verbs/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'd3dx9_26')"
check_true "components require a stopped environment" \
  "$(awk '/^install_component\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'require_stopped')"
check_true "runs Winetricks directly, through our engine" \
  "$([ "$(awk '/^run_winetricks\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
        grep -c 'prepare_gamebeyond_environment')" = 1 ] && \
      [ "$(awk '/^run_winetricks\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
        grep -c 'exec "\$WINETRICKS"')" = 1 ] && echo 1 || echo 0)"
check_true "verifies the Winetricks download against a pinned digest" \
  "$(awk '/^ensure_winetricks\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -c 'WINETRICKS_SHA256')"

printf 'cabextract stand-in\n'
CAB_WORK=$(mktemp -d)
TMPDIRS+=("$CAB_WORK")
CABEXTRACT="$FIXTURE_REPO/lib/tools/cabextract"
mkdir -p "$CAB_WORK/tmp/inner" "$CAB_WORK/out" "$CAB_WORK/secret"
# An installer such as Visual C++'s carries its cabinet far into the file,
# where bsdtar does not look; the stand-in cuts it out.
CARVE_WORK=$(mktemp -d)
TMPDIRS+=("$CARVE_WORK")
perl -e 'my ($name, $content) = @ARGV;
  my $file = pack("V V v v v v", length($content), 0, 0, 0, 0, 0x20) . $name . "\0";
  my $data = pack("V v v", 0, length($content), length($content)) . $content;
  my $data_at = 44 + length($file);
  print "MSCF", pack("V V V V V C C v v v v v", 0, $data_at + length($data), 0, 44, 0, 3, 1, 1, 1, 0, 0, 0),
    pack("V v v", $data_at, 1, 0), $file, $data;' inner.txt 'from the cabinet' > "$CARVE_WORK/plain.cab"
{ printf 'MZ'; head -c 200000 /dev/zero | tr '\0' 'x'; cat "$CARVE_WORK/plain.cab"; printf 'trailer'; } > "$CARVE_WORK/installer.exe"
check "extracts a cabinet buried inside an installer" "0:from the cabinet" \
  "$(TMPDIR="$CARVE_WORK" "$CABEXTRACT" -q -d "$CARVE_WORK/out" "$CARVE_WORK/installer.exe"; echo "$?:$(cat "$CARVE_WORK/out/inner.txt" 2>/dev/null)")"
check "a filter that matches nothing in it is no failure" "0" \
  "$(TMPDIR="$CARVE_WORK" "$CABEXTRACT" -q -d "$CARVE_WORK/none" "$CARVE_WORK/installer.exe" -F 'absent.dll'; echo $?)"
printf 'MZ not a cabinet at all' > "$CARVE_WORK/junk.exe"
check "a file with no cabinet in it is refused" "1" \
  "$(TMPDIR="$CARVE_WORK" "$CABEXTRACT" -q -d "$CARVE_WORK/junk" "$CARVE_WORK/junk.exe" 2>/dev/null; echo $?)"
check "and nothing is left in the temporary folder" "0" \
  "$(find "$CARVE_WORK" -maxdepth 1 -name 'cabextract*' | grep -c .)"

printf 'victim\n' > "$CAB_WORK/tmp/victim"
printf 'absolute\n' > "$CAB_WORK/absolute"
printf 'secret\n' > "$CAB_WORK/secret/file"
# An archive with what an untrusted cabinet may hold: names that climb out or
# are absolute, a link, and a file reached through a linked folder.
python3 - "$CAB_WORK" <<'PY'
import io, sys, tarfile
work = sys.argv[1]
with tarfile.open(work + "/evil.tar", "w") as archive:
    def add(name, data=b"", kind=tarfile.REGTYPE, target=""):
        info = tarfile.TarInfo(name)
        info.type, info.linkname, info.size = kind, target, len(data)
        archive.addfile(info, io.BytesIO(data))
    add("../../victim", b"evil\n")
    add(work + "/absolute", b"evil\n")
    add("link", kind=tarfile.SYMTYPE, target=work + "/secret/file")
    add("Linked", kind=tarfile.SYMTYPE, target=work + "/secret")
    add("Linked/file", b"evil\n")
    add("Sub/Good.DLL", b"good\n")
    add("Other.txt", b"other\n")
PY
cab() { TMPDIR="$CAB_WORK/tmp/inner" "$CABEXTRACT" "$@" 2>/dev/null; }
cab -d "$CAB_WORK/out" "$CAB_WORK/evil.tar"
check "a name climbing out moves nothing from outside" "victim" "$(cat "$CAB_WORK/tmp/victim" 2>/dev/null)"
check "an absolute name neither" "absolute" "$(cat "$CAB_WORK/absolute" 2>/dev/null)"
check "nor a file reached through a link" "secret" "$(cat "$CAB_WORK/secret/file" 2>/dev/null)"
check "extracts the cabinet's own files" "./Other.txt ./Sub/Good.DLL" \
  "$(cd "$CAB_WORK/out" && find ./Other.txt ./Sub -type f | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "never a link" "0" "$(find "$CAB_WORK/out" -type l | grep -c .)"
check_true "and says a listed file was not delivered" \
  "$(cab -d "$CAB_WORK/out2" "$CAB_WORK/evil.tar"; echo "status $?" | grep -c 'status [1-9]')"
check "leaves no staging behind" "0" "$(find "$CAB_WORK/tmp/inner" -mindepth 1 | grep -c .)"
rm -rf "$CAB_WORK/out" && mkdir -p "$CAB_WORK/out" "$CAB_WORK/elsewhere"
ln -s "$CAB_WORK/elsewhere" "$CAB_WORK/out/sub"
cab -L -F '*.dll' -d "$CAB_WORK/out" "$CAB_WORK/evil.tar"
check "writes nothing through a link already in the folder" "0" \
  "$(find "$CAB_WORK/elsewhere" -mindepth 1 | grep -c .)"
rm -rf "$CAB_WORK/out" && mkdir -p "$CAB_WORK/out"
cab -L -F '*.dll' -d "$CAB_WORK/out" "$CAB_WORK/evil.tar"
check "filters without regard to case, and lowercases" "good" "$(cat "$CAB_WORK/out/sub/good.dll" 2>/dev/null)"
check "and extracts nothing else" "1" "$(find "$CAB_WORK/out" -type f | grep -c .)"
# Nothing is made outside, not even a folder on the way through a link.
rm -rf "$CAB_WORK/out" "$CAB_WORK/elsewhere" && mkdir -p "$CAB_WORK/out" "$CAB_WORK/elsewhere"
ln -s "$CAB_WORK/elsewhere" "$CAB_WORK/out/lnk"
python3 - "$CAB_WORK" <<'PY'
import io, sys, tarfile
work = sys.argv[1]
def archive(path, entries):
    with tarfile.open(path, "w") as out:
        for name, data, mode in entries:
            info = tarfile.TarInfo(name)
            if data is None:
                info.type, info.mode = tarfile.DIRTYPE, mode
                out.addfile(info)
            else:
                info.size = len(data)
                out.addfile(info, io.BytesIO(data))
archive(work + "/through.tar", [("lnk/new/f.dll", b"evil\n", 0)])
# a folder whose mode lets nobody in, and names the listing gets wrong
archive(work + "/odd.tar", [("Locked/", None, 0o644), ("Locked/inner.dll", b"in\n", 0),
                            ("C:/drive.dll", b"drive\n", 0), ("\u00dcn\u00ef.dll", b"utf\n", 0)])
PY
cab -d "$CAB_WORK/out" "$CAB_WORK/through.tar"
check "makes no folder through a link in the target" "0" "$(find "$CAB_WORK/elsewhere" -mindepth 1 | grep -c .)"
rm -rf "$CAB_WORK/out" && mkdir -p "$CAB_WORK/out"
CAB_STATUS=$(LC_ALL=C TMPDIR="$CAB_WORK/tmp/inner" "$CABEXTRACT" -F '*.dll' -d "$CAB_WORK/out" "$CAB_WORK/odd.tar" >/dev/null 2>&1; echo $?)
check "delivers what the C locale lists differently, and a name with a drive letter" "0:drive:utf" \
  "$CAB_STATUS:$(cat "$CAB_WORK/out/drive.dll"):$(cat "$CAB_WORK/out/$(printf '\303\234n\303\257.dll')" 2>/dev/null)"
check "and leaves no staging behind, even a folder it could not enter" "0" \
  "$(find "$CAB_WORK/tmp/inner" -mindepth 1 | grep -c .)"
# Cancelled while it extracts, it leaves nothing either: the second read of
# the cabinet, a pipe here, waits until it is cancelled.
mkfifo "$CAB_WORK/slow.cab"
TMPDIR="$CAB_WORK/tmp/inner" "$CABEXTRACT" -d "$CAB_WORK/out" "$CAB_WORK/slow.cab" >/dev/null 2>&1 &
CAB_PID=$!
cat "$CAB_WORK/odd.tar" > "$CAB_WORK/slow.cab"
for _ in {1..50}; do [[ -n "$(ls "$CAB_WORK/tmp/inner")" ]] && break; sleep 0.1; done
kill -TERM "$CAB_PID"
# lets its archive reader go, so the cancel is handled
/usr/bin/perl -e 'open(my $pipe, "+<", $ARGV[0])' "$CAB_WORK/slow.cab"
wait "$CAB_PID" 2>/dev/null
check "a cancel leaves no staging behind" "0" "$(find "$CAB_WORK/tmp/inner" -mindepth 1 | grep -c .)"

printf 'renaming\n'
new_fixture
run_env mygame new-env 'My Game' >/dev/null
run_env my-game rename-env 'Diablo II' >/dev/null
check_true "a renamed environment lists under its new name, same id" \
  "$(run environments | grep -c '^my-game|Diablo II|')"
run rename-env 'Valve Stuff' >/dev/null
check_true "a launcher can be renamed too" "$(run environments | grep -c '^steam|Valve Stuff|')"
check_true "rejects an unusable name" "$(run rename-env '***' | grep -c 'error:')"
check_true "rejects a bar, which the app reads as a field" \
  "$(run rename-env 'Tom | Jerry' | grep -c 'error:')"
# Cut to 40 characters, then trimmed: an id ending in a dash is refused by
# the listing and by remove-env, so it could be neither seen nor removed.
FORTY=$(printf 'a%.0s' {1..39})
check "an id cut to 40 characters does not end in a dash" "$FORTY" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; environment_id "$2"' _ \
     "$FIXTURE_REPO/bin/gamebeyond" "$FORTY b")"
check "other characters become one dash, none at either end" "hello-world-2" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; environment_id "$2"' _ \
     "$FIXTURE_REPO/bin/gamebeyond" '--Hello, World! 2--')"
check "a game with such a name gets that id" "$FORTY" "$(run new-env "$FORTY b" | tail -1)"
check_true "it lists" "$(run environments | grep -c "^$FORTY|$FORTY b|")"
check_true "and can be removed" "$(run remove-env "$FORTY" | grep -c 'removed')"

printf 'moving an environment\n'
new_fixture
mkdir -p "$ROOT/disk"
check_true "moves an environment to another folder" \
  "$(run move-env "$ROOT/disk" | grep -c 'Moved to')"
check_true "leaves a link in its place" "$([[ -L "$ROOT/Environments/steam.app" ]] && echo 1)"
check_true "its files are in the new folder" "$([[ -f "$ROOT/disk/steam.app/Contents/Info.plist" ]] && echo 1)"
check_true "still lists as usual" "$(run environments | grep -c '^steam|Steam|stopped|')"
check_true "refuses to move onto itself" "$(run move-env "$ROOT/disk" | grep -c 'error:')"
check_true "moves back to the default folder" \
  "$(run move-env "$ROOT/Environments" | grep -c 'Moved to')"
check_true "and is a plain folder again" \
  "$([[ -d "$ROOT/Environments/steam.app" && ! -L "$ROOT/Environments/steam.app" ]] && echo 1)"
check "nothing left behind" "0" "$(find "$ROOT/disk" -mindepth 1 | wc -l | tr -d ' ')"
run move-env "$ROOT/disk" >/dev/null
run_env named new-env 'Named Game' >/dev/null
run_env named-game move-env "$ROOT/disk" >/dev/null
run_env named-game rename-env 'Renamed Game' >/dev/null
mv "$ROOT/disk" "$ROOT/unplugged"
# The name is in the property list on the disk, so it is kept beside the link.
check_true "a disconnected disk lists as offline, by name" \
  "$(run environments | grep -c '^steam|Steam|offline|')"
check_true "a game of your own keeps the name it was last given" \
  "$(run environments | grep -c '^named-game|Renamed Game|offline|||no$')"
check_true "its client too" "$(run clients | grep -c '^steam|Steam|offline$')"
check_true "refuses to recreate over it" "$(run create | grep -c 'not connected')"
check_true "removing it only drops the link, and says where the files are" \
  "$(run remove-env steam | grep -c "files on .*/disk/steam.app were left as they are")"
check_true "and keeps the files on the disk" "$([[ -f "$ROOT/unplugged/steam.app/Contents/Info.plist" ]] && echo 1)"
check_true "remove-client works on an offline client too" \
  "$(run_env rockstar create >/dev/null; run_env rockstar move-env "$ROOT/unplugged" >/dev/null
     mv "$ROOT/unplugged/rockstar.app" "$ROOT/rockstar-away"
     run remove-client rockstar | grep -c 'left as they are')"
rm -rf "$ROOT/rockstar-away"
run remove-env named-game >/dev/null
check "removing it forgets the name kept beside it" "0" \
  "$(find "$ROOT/Environments" -maxdepth 1 -name '.*.name' | grep -c .)"
run_env rockstar create >/dev/null
run_env rockstar move-env "$ROOT/unplugged" >/dev/null
run_env rockstar remove-env rockstar >/dev/null
check_true "removing one records where its files were, for a removal cut short" \
  "$(grep -c '/unplugged/.removing-rockstar-[0-9]*$' "$ROOT/Environments/.leftovers")"
check "removing a moved environment deletes its files" "0" \
  "$([[ -e "$ROOT/unplugged/rockstar.app" || -L "$ROOT/Environments/rockstar.app" ]] && echo 1 || echo 0)"
check_true "a new game can be made straight into a folder" \
  "$(run new-env 'Far Game' --in "$ROOT/unplugged" | tail -1 | grep -c '^far-game$')"
check_true "kept there, with a link in its place" \
  "$([[ -L "$ROOT/Environments/far-game.app" && -f "$ROOT/unplugged/far-game.app/Contents/Info.plist" ]] && echo 1)"
check_true "and keeps its name" "$(run environments | grep -c '^far-game|Far Game|')"
check_true "a missing folder is refused" "$(run new-env 'Lost Game' --in "$ROOT/nowhere" | grep -c 'no such folder')"
check "before anything is made" "0" "$([[ -e "$ROOT/Environments/lost-game.app" ]] && echo 1 || echo 0)"
check_true "a launcher refuses one too" "$(run install-client rockstar --in "$ROOT/nowhere" | grep -c 'no such folder')"
# An installer already kept elsewhere stays there, and says so.
mkdir -p "$ROOT/other" "$ROOT/Environments/artifacts"
printf 'MZ\n' > "$ROOT/Environments/artifacts/SteamSetup.exe"
rm -rf "$ROOT/unplugged/steam.app"
run create >/dev/null
run move-env "$ROOT/unplugged" >/dev/null
UNPLUGGED=$(cd "$ROOT/unplugged" && pwd -P)
check_true "install-client --in says an environment kept elsewhere stays" \
  "$(run install-client steam --in "$ROOT/other" | grep -c "steam is already kept in $UNPLUGGED; it stays there")"
check "and leaves it there" "$UNPLUGGED/steam.app" "$(readlink "$ROOT/Environments/steam.app")"
# A move that fails must leave the environment as it was, and its own reason
# last, the line the app shows. mv stands in for a disk that refuses.
STUBS="$ROOT/stubs"
mkdir -p "$STUBS"
printf '#!/bin/sh\ncase "$*" in *"$GAMEBEYOND_TEST_FAIL_MV"*) echo "mv: refused" >&2; exit 1 ;; esac\nexec /bin/mv "$@"\n' \
  > "$STUBS/mv"
chmod +x "$STUBS/mv"
FAILED_NEW=$(PATH="$STUBS:$PATH" GAMEBEYOND_TEST_FAIL_MV=lost-game.app run new-env 'Lost Game' --in "$ROOT/other")
check "a new environment whose move fails says why, last" "error: moving failed; lost-game is unchanged" \
  "$(tail -1 <<<"$FAILED_NEW")"
check "and is deleted, so the name can be tried again" "0" \
  "$([[ -e "$ROOT/Environments/lost-game.app" || -e "$ROOT/other/lost-game.app" ]] && echo 1 || echo 0)"
# What a killed command left is swept by the next that changes environments;
# what a running one holds the lock of is not, whatever the pid in its name.
sleep 0 & DEAD_PID=$!
wait "$DEAD_PID"
mkdir -p "$ROOT/Environments/.removing-ghost-$$/Contents" "$ROOT/Environments/.removing-live-$DEAD_PID"
printf '%s\n' "$DEAD_PID" > "$ROOT/Environments/.ghost.app.lock"
printf '%s\n' "$$" > "$ROOT/Environments/.live.app.lock"
printf 'Ghost\n' > "$ROOT/Environments/.ghost.name"
run new-env 'Swept Game' >/dev/null
check "a killed command's leftovers are swept, past its lock" "0" "$(ls -A "$ROOT/Environments" | grep -c ghost)"
check "a running one's are not" "1" "$([[ -d "$ROOT/Environments/.removing-live-$DEAD_PID" ]] && echo 1 || echo 0)"
check_true "a locked environment refuses a second command" \
  "$(run remove-env live | grep -c '^error: live is busy with another command$')"
rm -rf "$ROOT/Environments/.removing-live-$DEAD_PID" "$ROOT/Environments/.live.app.lock"
# Killed between renaming the original away and making its link: no
# <id>.app, so the original is the only copy listed, and is put back.
run new-env 'Crashed Game' >/dev/null
mv "$ROOT/Environments/crashed-game.app" "$ROOT/Environments/.crashed-game.app.original-$DEAD_PID"
run new-env 'Sweeper One' >/dev/null
check_true "an original whose link was never made is put back" \
  "$(run environments | grep -c '^crashed-game|Crashed Game|stopped|')"
# Beside a folder of that id it may be the only copy of another game: kept.
mkdir -p "$ROOT/Environments/.crashed-game.app.original-$DEAD_PID/Contents" \
  "$ROOT/Environments/.crashed-game.app.ready-$DEAD_PID/Contents"
run new-env 'Sweeper Two' >/dev/null
check "an original or ready copy beside a folder of that id is left alone" "2" \
  "$(ls -A "$ROOT/Environments" | grep -c 'crashed-game.app.[or]')"
run remove-env crashed-game >/dev/null
run new-env 'Sweeper Two B' >/dev/null
check "removing the game takes them too, so none comes back" "0" \
  "$(ls -A "$ROOT/Environments" | grep -c crashed-game)"
# Once the link is made the move was done: the original goes.
run new-env 'Linked Game' >/dev/null
run_env linked-game move-env "$ROOT/other" >/dev/null
mkdir -p "$ROOT/Environments/.linked-game.app.original-$DEAD_PID/Contents"
run new-env 'Sweeper Two C' >/dev/null
check "an original beside the link is deleted" "0" "$(ls -A "$ROOT/Environments" | grep -c 'linked-game.app.original')"
check_true "and the game stays where it went" "$(run environments | grep -c '^linked-game|Linked Game|stopped|')"
# Killed between renaming the original away and making the link, and the
# pid then taken by another process: adding the game again puts it back
# rather than making a new one, and the copy that move made goes.
sleep 60 & REUSED_PID=$!
run new-env 'Reused Game' >/dev/null
printf 'mine\n' > "$ROOT/Environments/reused-game.app/Contents/saved-game"
cp -R "$ROOT/Environments/reused-game.app" "$ROOT/other/reused-game.app"
mv "$ROOT/Environments/reused-game.app" "$ROOT/Environments/.reused-game.app.original-$REUSED_PID"
printf '%s %s\n' "$REUSED_PID" "$ROOT/other/reused-game.app" >> "$ROOT/Environments/.leftovers"
check_true "adding a game whose move was cut short says it is there" \
  "$(run new-env 'Reused Game' | grep -c 'refusing to overwrite')"
check "and puts the original back, though its pid runs" "mine" \
  "$(cat "$ROOT/Environments/reused-game.app/Contents/saved-game" 2>/dev/null)"
check "the copy that move made goes" "0" "$([[ -e "$ROOT/other/reused-game.app" ]] && echo 1 || echo 0)"
check "and its line" "0" "$(cat "$ROOT/Environments/.leftovers" 2>/dev/null | grep -c reused-game)"
kill "$REUSED_PID"; wait "$REUSED_PID" 2>/dev/null
# A removal cut short was being deleted, and is not put back.
mkdir -p "$ROOT/Environments/.removing-gone-$DEAD_PID/Contents"
run new-env 'Sweeper Three' >/dev/null
check "a removal cut short is not put back" "0" "$(ls -A "$ROOT/Environments" | grep -c gone)"
# One left outside Environments, on a disk that comes and goes, is recorded.
mkdir -p "$ROOT/away/.removing-gone-$DEAD_PID/Contents"
printf '%s\n' "$ROOT/away/.removing-gone-$DEAD_PID" >> "$ROOT/Environments/.leftovers"
mv "$ROOT/away" "$ROOT/away-unplugged"
run new-env 'Sweeper Four' >/dev/null
check "a recorded leftover on a disk not connected is kept in mind" "1" \
  "$(grep -c 'away/.removing-gone-' "$ROOT/Environments/.leftovers")"
mv "$ROOT/away-unplugged" "$ROOT/away"
run new-env 'Sweeper Five' >/dev/null
check "and swept once it is" "0" "$(ls -A "$ROOT/away" | grep -c .)"
check "then forgotten" "0" "$([[ -e "$ROOT/Environments/.leftovers" ]] && echo 1 || echo 0)"
# A line is kept while its environment is locked, though its path is not
# made yet.
printf '%s %s\n' "$DEAD_PID" "$ROOT/other/.not-yet.app.moving-$DEAD_PID" >> "$ROOT/Environments/.leftovers"
printf '%s\n' "$$" > "$ROOT/Environments/.not-yet.app.lock"
printf '%s\n' "$DEAD_PID" > "$ROOT/Environments/.leftovers.lock"
run new-env 'Sweeper Six' >/dev/null
check "a running command's line is kept" "1" "$(grep -c "not-yet" "$ROOT/Environments/.leftovers")"
check "past a lock its process left" "0" "$([[ -e "$ROOT/Environments/.leftovers.lock" ]] && echo 1 || echo 0)"
check "and the command's own lock goes with it" "0" "$(ls -A "$ROOT/Environments" | grep -c 'sweeper-six.app.lock')"
rm "$ROOT/Environments/.leftovers" "$ROOT/Environments/.not-yet.app.lock"
# Killed moving home, once its copy was ready and the link gone: the copy is
# put in place, and the old one on the other disk, recorded, goes.
run new-env 'Home Game' >/dev/null
run_env home-game move-env "$ROOT/other" >/dev/null
cp -R "$ROOT/other/home-game.app" "$ROOT/Environments/.home-game.app.ready-$DEAD_PID"
rm "$ROOT/Environments/home-game.app"
printf '%s %s\n' "$DEAD_PID" "$ROOT/other/home-game.app" >> "$ROOT/Environments/.leftovers"
run new-env 'Sweeper Seven' >/dev/null
check_true "a copy ready to go home is put in place" \
  "$([[ -d "$ROOT/Environments/home-game.app" && ! -L "$ROOT/Environments/home-game.app" ]] &&
     run environments | grep -c '^home-game|Home Game|stopped|')"
check "and the old one goes" "0" "$([[ -e "$ROOT/other/home-game.app" ]] && echo 1 || echo 0)"
# Killed the same way moving home on one disk: the folder itself was renamed
# ready, so the link points at nothing on a disk that is there.
run_env home-game move-env "$ROOT/other" >/dev/null
mv "$ROOT/other/home-game.app" "$ROOT/Environments/.home-game.app.ready-$DEAD_PID"
run new-env 'Sweeper Eight' >/dev/null
check_true "a folder renamed ready on one disk is put in place too" \
  "$([[ -f "$ROOT/Environments/home-game.app/Contents/Info.plist" && ! -L "$ROOT/Environments/home-game.app" ]] && echo 1)"
# Killed before the link went: the link still works, so the copy goes.
run_env home-game move-env "$ROOT/other" >/dev/null
cp -R "$ROOT/other/home-game.app" "$ROOT/Environments/.home-game.app.ready-$DEAD_PID"
printf '%s %s\n' "$DEAD_PID" "$ROOT/other/home-game.app" >> "$ROOT/Environments/.leftovers"
run new-env 'Sweeper Nine' >/dev/null
check "a ready copy is dropped while its link works" "0" "$(ls -A "$ROOT/Environments" | grep -c 'home-game.app.ready')"
check_true "and the copy linked to is kept" "$([[ -f "$ROOT/other/home-game.app/Contents/Info.plist" ]] && echo 1)"
check "its line forgotten" "0" "$(cat "$ROOT/Environments/.leftovers" 2>/dev/null | grep -c home-game)"
# Killed the same way with its disk unplugged since: the ready copy is kept,
# and goes with the game when it is removed, so no sweep brings it back.
cp -R "$ROOT/other/home-game.app" "$ROOT/Environments/.home-game.app.ready-$DEAD_PID"
mv "$ROOT/other" "$ROOT/other-unplugged"
run new-env 'Sweeper Nine B' >/dev/null
check_true "a ready copy is kept while its link's disk is not connected" \
  "$([[ -d "$ROOT/Environments/.home-game.app.ready-$DEAD_PID" ]] && run environments | grep -c '^home-game|Home Game|offline|')"
run remove-env home-game >/dev/null
run new-env 'Sweeper Nine C' >/dev/null
check "removing it offline does not bring it back" "0" "$(ls -A "$ROOT/Environments" | grep -c home-game)"
mv "$ROOT/other-unplugged" "$ROOT/other"
rm -rf "$ROOT/other/home-game.app"
# Killed moving out, between renaming the original away and the link: the
# original is put back, and the finished copy, recorded, goes.
run new-env 'Out Game' >/dev/null
mkdir -p "$ROOT/out"
cp -R "$ROOT/Environments/out-game.app" "$ROOT/out/out-game.app"
mv "$ROOT/Environments/out-game.app" "$ROOT/Environments/.out-game.app.original-$DEAD_PID"
printf '%s %s\n' "$DEAD_PID" "$ROOT/out/out-game.app" >> "$ROOT/Environments/.leftovers"
run new-env 'Sweeper Ten' >/dev/null
check "a copy stranded by a move put back goes" "0" "$([[ -e "$ROOT/out/out-game.app" ]] && echo 1 || echo 0)"
check_true "so moving there again works" "$(run_env out-game move-env "$ROOT/out" | grep -c 'Moved to')"
printf '%s %s\n' "$DEAD_PID" "$(cd "$ROOT/out" && pwd -P)/out-game.app" >> "$ROOT/Environments/.leftovers"
run new-env 'Sweeper Eleven' >/dev/null
check_true "a recorded copy the link points at stays" "$([[ -f "$ROOT/out/out-game.app/Contents/Info.plist" ]] && echo 1)"
# Moved before its name was kept beside the link, as an older version did.
run_env swept-game move-env "$ROOT/other" >/dev/null
rm "$ROOT/Environments/.swept-game.name"
run environments >/dev/null
check "a moved game without its name kept gets it when listed" "Swept Game" \
  "$(cat "$ROOT/Environments/.swept-game.name" 2>/dev/null)"
touch -t 202001010000 "$ROOT/Environments/.swept-game.name"
run environments >/dev/null
check "and it is not rewritten while unchanged" "202001010000" \
  "$(stat -f %Sm -t %Y%m%d%H%M "$ROOT/Environments/.swept-game.name")"
# One command at a time per environment, and what a crash among a move's
# renames leaves. The folder far stands for another disk; a gate stands in
# for ln, mv or ditto, and pauses, fails or kills the command at a chosen
# call.
GATES="$ROOT/gates"
mkdir -p "$GATES" "$ROOT/far" "$ROOT/near" "$ROOT/near-two"
printf '#!/bin/sh\nif [ "$1 $2" = "-f %%d" ]; then case "$3" in */far|*/far/*) echo 999; exit ;; esac; fi\nexec /usr/bin/stat "$@"\n' \
  > "$GATES/stat"
cat > "$GATES/gate" <<'SH'
#!/bin/bash
tool=${0##*/}
case "$tool" in ditto) real=/usr/bin/ditto ;; *) real=/bin/$tool ;; esac
wait_to_go() { : > "$GATE_PAUSED"; while [[ ! -e "$GATE_GO" ]]; do sleep 0.1; done; }
if [[ " $GATE_TOOLS " == *" $tool "* && "$*" == *"$GATE_MATCH"* ]]; then
  case "$GATE_DO" in
    kill) kill -9 $PPID; exit 1 ;;
    fail) echo "$tool: refused" >&2; exit 1 ;;
    cut) /bin/rm "${@: -1}"; kill -9 $PPID; exit 1 ;;
    pause) wait_to_go ;;
  esac
  "$real" "$@" || exit
  case "$GATE_DO" in
    kill-after) kill -9 $PPID ;;
    pause-after) wait_to_go ;;
  esac
  exit 0
fi
exec "$real" "$@"
SH
chmod +x "$GATES/stat" "$GATES/gate"
for tool in ln mv ditto; do ln -sf gate "$GATES/$tool"; done
# gated TOOLS MATCH ACTION ENVIRONMENT COMMAND...
gated() {
  local tools="$1" match="$2" action="$3" environment="$4"
  shift 4
  GATE_TOOLS="$tools" GATE_MATCH="$match" GATE_DO="$action" \
    GATE_PAUSED="$ROOT/gate.paused" GATE_GO="$ROOT/gate.go" PATH="$GATES:$PATH" \
    run_env "$environment" "$@"
}
wait_for_gate() {
  for _ in {1..300}; do [[ -e "$ROOT/gate.paused" ]] && return; sleep 0.1; done
}
listed() { run environments | grep -c "^$1|"; }
FAR=$(cd "$ROOT/far" && pwd -P)
NEAR=$(cd "$ROOT/near" && pwd -P)
rm -f "$ROOT/gate.paused" "$ROOT/gate.go"
# Another command's sweep, between the mover renaming the original away and
# making its link, leaves that original alone.
run new-env 'Busy Game' >/dev/null
gated ln "Environments/busy-game.app" pause busy-game move-env "$ROOT/far" > "$ROOT/busy.out" &
MOVER=$!
wait_for_gate
run new-env 'Busy Sweeper' >/dev/null
check "a sweep leaves a running move's original alone" "1" \
  "$(ls -A "$ROOT/Environments" | grep -c '^\.busy-game\.app\.original-')"
check_true "a second command on that game is refused" \
  "$(run remove-env busy-game | grep -c '^error: busy-game is busy with another command$')"
touch "$ROOT/gate.go"
wait "$MOVER"
rm -f "$ROOT/gate.paused" "$ROOT/gate.go"
check_true "and the move finishes as it should" "$(tail -1 "$ROOT/busy.out" | grep -c "^Moved to $FAR/busy-game.app.$")"
check "linked to its new copy, with nothing inside it" "$FAR/busy-game.app:0" \
  "$(readlink "$ROOT/Environments/busy-game.app"):$(ls "$FAR/busy-game.app" | grep -c busy)"
# Removing a game while it is being copied elsewhere: refused, so it cannot
# come back from the copy.
run new-env 'Copied Game' >/dev/null
gated ditto "copied-game.app.moving-" pause-after copied-game move-env "$ROOT/far" > "$ROOT/busy.out" &
MOVER=$!
wait_for_gate
check_true "removing a game being copied is refused" \
  "$(run remove-env copied-game | grep -c 'copied-game is busy with another command')"
touch "$ROOT/gate.go"
wait "$MOVER"
rm -f "$ROOT/gate.paused" "$ROOT/gate.go"
check_true "and the move goes on" "$(run environments | grep -c '^copied-game|Copied Game|stopped|')"
check "no lock outlives its command" "0" "$(ls -A "$ROOT/Environments" | grep -c '\.lock$')"
# Killed moving out on one disk, between the rename and the link: the next
# sweep links the folder again, and a lock its process left does not block.
run new-env 'Renamed Game' >/dev/null
gated ln "Environments/renamed-game.app" kill renamed-game move-env "$ROOT/near" >/dev/null
check "a move killed between rename and link leaves it unlisted" "0" "$(listed renamed-game)"
run new-env 'Renamed Sweeper' >/dev/null
check "until the next sweep links it again" "$NEAR/renamed-game.app" "$(readlink "$ROOT/Environments/renamed-game.app")"
check_true "by name" "$(run environments | grep -c '^renamed-game|Renamed Game|stopped|')"
# The same between two folders elsewhere on one disk: the link pointed at
# nothing, on a disk that is there.
gated ln "Environments/renamed-game.app" kill renamed-game move-env "$ROOT/near-two" >/dev/null
check_true "between two folders the link points at nothing" \
  "$([[ ! -e "$ROOT/Environments/renamed-game.app" ]] && echo 1)"
run new-env 'Renamed Sweeper Two' >/dev/null
check "and is pointed at the folder again" "$(cd "$ROOT/near-two" && pwd -P)/renamed-game.app" \
  "$(readlink "$ROOT/Environments/renamed-game.app")"
# Killed from one disk to another as the old link was removed, before the
# new one was made: the new copy is linked, the old one goes, the name stays.
gated ln "Environments/renamed-game.app" cut renamed-game move-env "$ROOT/far" >/dev/null
check "a move killed while repointing the link leaves none" "0" \
  "$([[ -e "$ROOT/Environments/renamed-game.app" || -L "$ROOT/Environments/renamed-game.app" ]] && echo 1 || echo 0)"
run new-env 'Renamed Sweeper Three' >/dev/null
check "the next sweep links the new copy" "$FAR/renamed-game.app" "$(readlink "$ROOT/Environments/renamed-game.app")"
check_true "under its name" "$(run environments | grep -c '^renamed-game|Renamed Game|stopped|')"
check "and the old copy goes" "0" "$([[ -e "$ROOT/near-two/renamed-game.app" ]] && echo 1 || echo 0)"
# Killed removing a moved game, once its folder was renamed for removal: it
# is not listed as on a disk that is not connected.
gated mv ".removing-renamed-game-" kill-after renamed-game remove-env renamed-game >/dev/null
check "a removal killed partway does not list the game" "0" "$(listed renamed-game)"
run new-env 'Removal Sweeper' >/dev/null
check "and its files go with the next sweep" "0" "$(ls -A "$FAR" | grep -c renamed-game)"
# Moving home, the link gone and neither the copy nor the link put in its
# place: nothing is deleted, and the next sweep puts the copy home.
run new-env 'Home Two' --in "$ROOT/far" >/dev/null
HOME_TWO_OUT=$(gated "ln mv" "Environments/home-two.app" fail home-two move-env "$ROOT/Environments")
check "a move home failing once the link is gone says so, last" \
  "error: moving failed partway; the next command puts home-two back" "$(tail -1 <<<"$HOME_TWO_OUT")"
check "keeping the copy ready" "1" "$(ls -A "$ROOT/Environments" | grep -c '^\.home-two\.app\.ready-')"
run new-env 'Home Sweeper' >/dev/null
check_true "the next sweep puts it home" \
  "$([[ -d "$ROOT/Environments/home-two.app" && ! -L "$ROOT/Environments/home-two.app" ]] && run environments | grep -c '^home-two|Home Two|stopped|')"
check "and the old copy goes" "0" "$(ls -A "$FAR" | grep -c home-two)"
# A staging folder of an earlier move whose pid now runs is swept all the
# same: its pid could be the mover's own.
mkdir -p "$FAR/.home-two.app.moving-$$/Contents"
PATH="$GATES:$PATH" run_env home-two move-env "$ROOT/far" >/dev/null
check "an earlier staging folder with a running pid is swept" "0" "$(ls -A "$FAR" | grep -c moving)"
# A removed game stays removed, though a copy of it is recorded on a disk
# not connected.
mkdir -p "$ROOT/gone-disk/home-two.app/Contents"
printf '%s %s\n' "$DEAD_PID" "$ROOT/gone-disk/home-two.app" >> "$ROOT/Environments/.leftovers"
mv "$ROOT/gone-disk" "$ROOT/gone-disk-unplugged"
run remove-env home-two >/dev/null
mv "$ROOT/gone-disk-unplugged" "$ROOT/gone-disk"
run new-env 'Removed Sweeper' >/dev/null
check "a removed game is not linked again from a recorded copy" "0" "$(listed home-two)"
rm -rf "$ROOT/gone-disk"
# An environment whose making fails partway goes, so the name can be tried
# again; one that was there before is never touched.
CREATE_STUBS="$ROOT/create-stubs"
mkdir -p "$CREATE_STUBS"
printf '#!/bin/sh\nexit 1\n' > "$CREATE_STUBS/cp"
printf '#!/bin/sh\nmkdir -p "$2/Contents"\nexit 1\n' > "$CREATE_STUBS/ditto"
chmod +x "$CREATE_STUBS/cp" "$CREATE_STUBS/ditto"
check_true "making an environment can fail partway" \
  "$(PATH="$CREATE_STUBS:$PATH" run new-env 'Broken Game' >/dev/null || echo 1)"
check "and leaves nothing" "0" "$([[ -e "$ROOT/Environments/broken-game.app" ]] && echo 1 || echo 0)"
check "so trying again works" "broken-game" "$(run new-env 'Broken Game' | tail -1)"
check_true "creating over an existing one is refused" "$(run create | grep -c 'refusing to overwrite')"
check_true "and leaves it" "$([[ -f "$ROOT/Environments/steam.app/Contents/Info.plist" ]] && echo 1)"

printf 'moving to another disk\n'
# Real volumes: a disk image of each kind, attached for this section only.
new_fixture
attach_volume() {
  local format="$1" image="$ROOT/$2.dmg" mountpoint="$ROOT/$2"
  hdiutil create -size "$3" -fs "$format" -volname "$2" -quiet "$image" 2>/dev/null &&
    mkdir -p "$mountpoint" &&
    hdiutil attach "$image" -nobrowse -mountpoint "$mountpoint" -quiet 2>/dev/null || return 1
  VOLUMES+=("$mountpoint")
}
if attach_volume APFS GBApple 200m && attach_volume ExFAT GBEXFAT 20m; then
  APPLE="$ROOT/GBApple"
  STUBS="$ROOT/stubs"
  mkdir -p "$STUBS"
  # A copier that copies, then stays running, so a cancel finds it mid-copy.
  printf '#!/bin/sh\n/usr/bin/ditto "$@" || exit\nprintf "%%s\\n" "$$" > "$GAMEBEYOND_TEST_COPIER_PID"\nexec /bin/sleep 60\n' \
    > "$STUBS/ditto"
  printf '#!/bin/sh\ncase "$*" in *"$GAMEBEYOND_TEST_FAIL_MV"*) echo "mv: refused" >&2; exit 1 ;; esac\nexec /bin/mv "$@"\n' \
    > "$STUBS/mv"
  chmod +x "$STUBS/ditto" "$STUBS/mv"
  staging_left() { find "$APPLE" -maxdepth 1 -name '.*.moving-*' | grep -c .; }
  copier_running() { kill -0 "$(cat "$ROOT/copier.pid" 2>/dev/null || echo 0)" 2>/dev/null && echo 1 || echo 0; }
  wait_for_copier() {
    for _ in {1..100}; do [[ -s "$ROOT/copier.pid" ]] && return; sleep 0.1; done
  }
  still_home() { [[ -d "$ROOT/Environments/steam.app" && ! -L "$ROOT/Environments/steam.app" &&
                   -f "$ROOT/Environments/steam.app/Contents/Info.plist" ]] && echo 1 || echo 0; }

  rm -f "$ROOT/copier.pid"
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" PATH="$STUBS:$PATH" \
    GAMEBEYOND_TEST_COPIER_PID="$ROOT/copier.pid" \
    "$FIXTURE_REPO/bin/gamebeyond" move-env "$APPLE" > "$ROOT/cancel.out" 2>&1 &
  MOVER=$!
  wait_for_copier
  kill -TERM "$MOVER"
  wait "$MOVER"
  check "cancelling a copy stops the copier" "0" "$(copier_running)"
  check "and removes the half-made copy" "0" "$(staging_left)"
  check_true "and says so" "$(tail -1 "$ROOT/cancel.out" | grep -c 'cancelled; steam is unchanged')"
  check "the environment is where it was" "1" "$(still_home)"
  # The app no longer reading: the next progress line cannot be written.
  rm -f "$ROOT/copier.pid"
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" PATH="$STUBS:$PATH" \
    GAMEBEYOND_TEST_COPIER_PID="$ROOT/copier.pid" \
    "$FIXTURE_REPO/bin/gamebeyond" move-env "$APPLE" 2>/dev/null | head -1 >/dev/null
  check "a closed output stops the copy too" "0" "$(copier_running)"
  check "and leaves no half-made copy" "0" "$(staging_left)"
  check "the environment is still where it was" "1" "$(still_home)"
  # The rename after the copy failing must not lose anything.
  MOVE_OUT=$(PATH="$STUBS:$PATH" GAMEBEYOND_TEST_FAIL_MV=.moving- run move-env "$APPLE")
  check "a failed final rename says why, last" "error: moving failed; steam is unchanged" \
    "$(tail -1 <<<"$MOVE_OUT")"
  check "and leaves the environment where it was" "1" "$(still_home)"
  check "with nothing on the disk" "0" "$(find "$APPLE" -maxdepth 1 -name '*steam*' | grep -c .)"
  # A move that was killed outright leaves its staging folder for the next.
  mkdir -p "$APPLE/.steam.app.moving-99999/Contents"
  check_true "moves an environment to another disk" "$(run move-env "$APPLE" | grep -c 'Moved to')"
  check_true "its files are there, with a link in its place" \
    "$([[ -L "$ROOT/Environments/steam.app" && -f "$APPLE/steam.app/Contents/Info.plist" ]] && echo 1)"
  check "an earlier move's leftover staging folder is gone" "0" "$(staging_left)"
  check "and so is the original" "0" "$(find "$ROOT/Environments" -maxdepth 1 -name '.removing-*' | grep -c .)"
  check_true "moves back from the disk" "$(run move-env "$ROOT/Environments" | grep -c 'Moved to')"
  check "a plain folder again" "1" "$(still_home)"
  check "nothing left on the disk" "0" "$(find "$APPLE" -maxdepth 1 -name '*steam*' | grep -c .)"
  check_true "a new game can be made straight onto the disk" \
    "$(run new-env 'Disk Game' --in "$APPLE" | tail -1 | grep -c '^disk-game$')"
  check_true "kept there, by name" \
    "$([[ -f "$APPLE/disk-game.app/Contents/Info.plist" ]] && run environments | grep -c '^disk-game|Disk Game|stopped|')"
  check_true "an exFAT disk is refused" \
    "$(run move-env "$ROOT/GBEXFAT" | grep -c 'formatted exfat')"
  check_true "for a new game too" "$(run new-env 'Fat Game' --in "$ROOT/GBEXFAT" | grep -c 'formatted exfat')"
  check "before anything is made" "0" "$([[ -e "$ROOT/Environments/fat-game.app" ]] && echo 1 || echo 0)"
  check "the environment refused stays home" "1" "$(still_home)"
  # A cancel while the original is deleted: the move is done by then and
  # stays done, so it succeeds and says the old copy goes later.
  python3 -c 'import os, sys; [open(os.path.join(sys.argv[1], f"f{n}"), "w").close() for n in range(10000)]' \
    "$(mkdir -p "$ROOT/Environments/steam.app/Contents/Bulk" && echo "$ROOT/Environments/steam.app/Contents/Bulk")"
  # The command given, cancelled once, as the app does, while it deletes the
  # old copy.
  cancel_late() {
    GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
      "$FIXTURE_REPO/bin/gamebeyond" "$@" > "$ROOT/late.out" 2>&1 &
    MOVER=$!
    for _ in {1..1200}; do
      grep -q '^Removing the old copy...$' "$ROOT/late.out" 2>/dev/null && break
      sleep 0.05
    done
    kill -TERM "$MOVER" 2>/dev/null
    wait "$MOVER"
  }
  cancel_late move-env "$APPLE"
  check "a cancel while the original is deleted still succeeds" "0" "$?"
  check_true "says it is removing the old copy" "$(grep -c '^Removing the old copy...$' "$ROOT/late.out")"
  check_true "and that the move is done, last" "$(tail -1 "$ROOT/late.out" | grep -c '^Moved to .*steam.app; the old copy will be cleared later.$')"
  check_true "the environment is moved all the same" \
    "$([[ -L "$ROOT/Environments/steam.app" && -f "$APPLE/steam.app/Contents/Info.plist" ]] && echo 1)"
  # Partly deleted, it must never pass for a complete original to put back.
  check "what is left is named for removal" "0:1" \
    "$(find "$ROOT/Environments" -maxdepth 1 -name '.steam.app.original-*' | grep -c .):$(find "$ROOT/Environments" -maxdepth 1 -name '.removing-steam-*' | grep -c .)"
  # A new game cancelled the same way carries on, and is kept.
  python3 -c 'import os, sys; [open(os.path.join(sys.argv[1], f"f{n}"), "w").close() for n in range(10000)]' \
    "$(mkdir -p "$ROOT/Environments/.base.app/Contents/Bulk" && echo "$ROOT/Environments/.base.app/Contents/Bulk")"
  cancel_late new-env 'Late Game' --in "$APPLE"
  check "a new game cancelled while its old copy is deleted succeeds" "0" "$?"
  check "and prints its id, last" "late-game" "$(tail -1 "$ROOT/late.out")"
  check_true "having said the old copy goes later" "$(grep -c 'the old copy will be cleared later' "$ROOT/late.out")"
  check_true "kept on the disk, with its link" \
    "$([[ -L "$ROOT/Environments/late-game.app" && -f "$APPLE/late-game.app/Contents/Info.plist" ]] && echo 1)"
  check "with no original left to put back" "0" \
    "$(find "$ROOT/Environments" -maxdepth 1 -name '.late-game.app.original-*' | grep -c .)"
  rm -rf "$ROOT/Environments/.base.app/Contents/Bulk"
  # Back again: the old copy is on the disk now, which nothing links to.
  cancel_late move-env "$ROOT/Environments"
  check "moving back, cancelled the same way, succeeds too" "0" "$?"
  check_true "and is home" "$(still_home)"
  check_true "leaving the old copy on the disk" \
    "$(find "$APPLE" -maxdepth 1 -name '.removing-steam-*' | grep -c .)"
  run new-env 'Sweeper' >/dev/null
  check "which the next sweep clears, with the earlier one" "0" \
    "$(find "$ROOT/Environments" "$APPLE" -maxdepth 1 -name '.removing-*' -o -maxdepth 1 -name '.*.original-*' | grep -c .)"
  # A launcher cancelled the same way stays placed, and is not installed.
  mkdir -p "$ROOT/Environments/artifacts"
  printf 'MZ\n' > "$ROOT/Environments/artifacts/SteamSetup.exe"
  cancel_late install-client steam --in "$APPLE"
  check "a launcher cancelled while its old copy is deleted stops" "1" "$?"
  check_true "saying so, last" "$(tail -1 "$ROOT/late.out" | grep -c '^error: installing Steam was cancelled')"
  check "before its installer runs" "0" "$(grep -c '^Running the\|^Downloading' "$ROOT/late.out")"
  check_true "kept on the disk, with its link" \
    "$([[ -L "$ROOT/Environments/steam.app" && -f "$APPLE/steam.app/Contents/Info.plist" ]] && echo 1)"
  # Killed from one disk to another once the link points at the new copy:
  # the old one, recorded before, goes with the next sweep.
  LINK_STUBS="$ROOT/link-stubs"
  mkdir -p "$LINK_STUBS"
  printf '#!/bin/sh\n/bin/ln "$@" || exit\ncase "$*" in *"/Environments/hop-game.app") kill -9 $PPID ;; esac\n' \
    > "$LINK_STUBS/ln"
  chmod +x "$LINK_STUBS/ln"
  mkdir -p "$ROOT/hop"
  run new-env 'Hop Game' --in "$ROOT/hop" >/dev/null
  PATH="$LINK_STUBS:$PATH" run_env hop-game move-env "$APPLE" >/dev/null 2>&1
  check "a move killed once the link points at the new copy" "$(cd "$APPLE" && pwd -P)/hop-game.app" \
    "$(readlink "$ROOT/Environments/hop-game.app")"
  check_true "leaves the old copy recorded" "$(grep -c "/hop/hop-game.app$" "$ROOT/Environments/.leftovers")"
  run new-env 'Hop Sweeper' >/dev/null
  check "which the next sweep deletes" "0" "$([[ -e "$ROOT/hop/hop-game.app" ]] && echo 1 || echo 0)"
  check_true "keeping the new one" "$(run environments | grep -c '^hop-game|Hop Game|stopped|')"
else
  printf '  skipped: hdiutil could not make a disk image here\n'
fi

printf 'sharing identical files\n'
# Wine copies most of the engine's DLLs into the prefix, and every environment
# carries the same engine: on APFS an identical file becomes a clone.
new_fixture
SHARE_APP="$ROOT/Environments/steam.app"
SHARE_BASE="$ROOT/Environments/.base.app"
SHARE_ENGINE="$SHARE_APP/Contents/SharedSupport/gamebeyond-engine/lib/wine"
SHARE_SYSTEM32="$SHARE_APP/Contents/drive_c/windows/system32"
SHARE_SYSWOW64="$SHARE_APP/Contents/drive_c/windows/syswow64"
inode() { stat -f %i "$1"; }
random_file() { head -c "$2" /dev/urandom > "$1"; }
# Copies as wineboot makes them, with a mode and time of their own.
random_file "$SHARE_ENGINE/x86_64-windows/kernel32.dll" 300000
cp "$SHARE_ENGINE/x86_64-windows/kernel32.dll" "$SHARE_SYSTEM32/kernel32.dll"
chmod 755 "$SHARE_SYSTEM32/kernel32.dll"
touch -t 200102030405.06 "$SHARE_SYSTEM32/kernel32.dll"
random_file "$SHARE_ENGINE/i386-windows/kernel32.dll" 200000
cp "$SHARE_ENGINE/i386-windows/kernel32.dll" "$SHARE_SYSWOW64/kernel32.dll"
# The same name and size, other bytes.
random_file "$SHARE_ENGINE/x86_64-windows/user32.dll" 100000
random_file "$SHARE_SYSTEM32/user32.dll" 100000
cp "$SHARE_SYSTEM32/user32.dll" "$ROOT/user32.reference"
random_file "$SHARE_ENGINE/x86_64-windows/gdi32.dll" 100000
ln -s "$SHARE_ENGINE/x86_64-windows/gdi32.dll" "$SHARE_SYSTEM32/gdi32.dll"
KERNEL_INODE=$(inode "$SHARE_SYSTEM32/kernel32.dll")
KERNEL_METADATA=$(stat -f '%Lp %Fm' "$SHARE_SYSTEM32/kernel32.dll")
WOW_INODE=$(inode "$SHARE_SYSWOW64/kernel32.dll")
USER_INODE=$(inode "$SHARE_SYSTEM32/user32.dll")
SHARE_OUT=$(run compact)
check_true "an identical copy is replaced" \
  "$([[ "$(inode "$SHARE_SYSTEM32/kernel32.dll")" != "$KERNEL_INODE" ]] && echo 1)"
check_true "by one still byte-identical" \
  "$(cmp -s "$SHARE_SYSTEM32/kernel32.dll" "$SHARE_ENGINE/x86_64-windows/kernel32.dll" && echo 1)"
check "with its own mode and modification time" "$KERNEL_METADATA" \
  "$(stat -f '%Lp %Fm' "$SHARE_SYSTEM32/kernel32.dll")"
check_true "syswow64 shares the 32-bit side" \
  "$([[ "$(inode "$SHARE_SYSWOW64/kernel32.dll")" != "$WOW_INODE" ]] &&
     cmp -s "$SHARE_SYSWOW64/kernel32.dll" "$SHARE_ENGINE/i386-windows/kernel32.dll" && echo 1)"
check_true "a file of the same name and size but other bytes is left alone" \
  "$([[ "$(inode "$SHARE_SYSTEM32/user32.dll")" == "$USER_INODE" ]] &&
     cmp -s "$SHARE_SYSTEM32/user32.dll" "$ROOT/user32.reference" && echo 1)"
check "a link stays the same link" "$SHARE_ENGINE/x86_64-windows/gdi32.dll" \
  "$([[ -L "$SHARE_SYSTEM32/gdi32.dll" ]] && readlink "$SHARE_SYSTEM32/gdi32.dll")"
check_true "says what it shared" \
  "$(grep -cE '^Shared ([2-9]|[1-9][0-9]+) files \([0-9]+ MB\); the disk has about [0-9]+ MB more free space.$' <<<"$SHARE_OUT")"
check "and leaves no temporary file" "0" \
  "$(find "$SHARE_APP/Contents/SharedSupport" -name '*.compacting' | grep -c .)"
# Another environment on the same disk shares the engine and the rest of
# Windows, at the same place in each.
run new-env 'Twin' >/dev/null
TWIN_APP="$ROOT/Environments/twin.app"
for SHARE_PATH in Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-unix/ntdll.so \
  Contents/SharedSupport/prefix/drive_c/windows/system32/vcruntime140.dll; do
  random_file "$SHARE_BASE/$SHARE_PATH" 150000
  cp "$SHARE_BASE/$SHARE_PATH" "$TWIN_APP/$SHARE_PATH"
done
TWIN_ENGINE_INODE=$(inode "$TWIN_APP/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-unix/ntdll.so")
TWIN_WINDOWS_INODE=$(inode "$TWIN_APP/Contents/SharedSupport/prefix/drive_c/windows/system32/vcruntime140.dll")
run_env twin compact >/dev/null
check_true "the engine is shared with another environment" \
  "$([[ "$(inode "$TWIN_APP/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-unix/ntdll.so")" != "$TWIN_ENGINE_INODE" ]] &&
     cmp -s "$TWIN_APP/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-unix/ntdll.so" \
       "$SHARE_BASE/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-unix/ntdll.so" && echo 1)"
check_true "and so is a Windows file the engine does not have" \
  "$([[ "$(inode "$TWIN_APP/Contents/SharedSupport/prefix/drive_c/windows/system32/vcruntime140.dll")" != "$TWIN_WINDOWS_INODE" ]] && echo 1)"
# Running, it is refused.
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/wineserver.pid"
"$SHARE_APP/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" --serve >/dev/null 2>&1 &
for _ in {1..40}; do [[ -s "$GAMEBEYOND_TEST_SERVER_PID" ]] && break; sleep 0.05; done
random_file "$SHARE_ENGINE/x86_64-windows/shell32.dll" 100000
cp "$SHARE_ENGINE/x86_64-windows/shell32.dll" "$SHARE_SYSTEM32/shell32.dll"
SHELL_INODE=$(inode "$SHARE_SYSTEM32/shell32.dll")
check_true "a running environment is refused" "$(run compact | grep -c 'stop the environment first')"
run stop >/dev/null
unset GAMEBEYOND_TEST_SERVER_PID
shell_untouched() {
  [[ "$(inode "$SHARE_SYSTEM32/shell32.dll")" == "$SHELL_INODE" ]] &&
    cmp -s "$SHARE_SYSTEM32/shell32.dll" "$SHARE_ENGINE/x86_64-windows/shell32.dll" && echo 1
}
check_true "and left as it was" "$(shell_untouched)"
SHARE_STUBS="$ROOT/share-stubs"
mkdir -p "$SHARE_STUBS"
# A disk that cannot clone, such as Mac OS Extended: nothing to do, no error.
printf '#!/bin/sh\n/sbin/mount "$@" | sed "s/(apfs/(hfs/"\n' > "$SHARE_STUBS/mount"
chmod +x "$SHARE_STUBS/mount"
SHARE_OUT=$(PATH="$SHARE_STUBS:$PATH" run compact; echo "status $?")
check "a disk that cannot clone is skipped without error" "status 0" "$SHARE_OUT"
check_true "and nothing changes" "$(shell_untouched)"
/bin/rm "$SHARE_STUBS/mount"
# A clone that fails leaves the original.
printf '#!/bin/sh\n[ "$1" = -c ] && case "$2" in */shell32.dll) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$SHARE_STUBS/cp"
chmod +x "$SHARE_STUBS/cp"
PATH="$SHARE_STUBS:$PATH" run compact >/dev/null
check_true "a failed clone leaves the original" "$(shell_untouched)"
check "and nothing beside it" "0" "$(find "$SHARE_SYSTEM32" -name '*.compacting' | grep -c .)"
/bin/rm "$SHARE_STUBS/cp"
# Killed between the clone and the rename: the file is still whole.
printf '#!/bin/sh\ncase "$3" in */system32/shell32.dll) kill -9 $PPID; exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$SHARE_STUBS/mv"
chmod +x "$SHARE_STUBS/mv"
# In a subshell, so the shell does not report the kill.
(PATH="$SHARE_STUBS:$PATH" run compact) >/dev/null 2>&1
check_true "a run killed before its rename leaves the file whole" "$(shell_untouched)"
check "with the clone beside it" "1" "$(find "$SHARE_SYSTEM32" -name '.shell32.dll.compacting' | grep -c .)"
/bin/rm "$SHARE_STUBS/mv"
run compact >/dev/null
check "which the next run clears" "0" "$(find "$SHARE_SYSTEM32" -name '*.compacting' | grep -c .)"
check_true "and shares the file then" \
  "$([[ "$(inode "$SHARE_SYSTEM32/shell32.dll")" != "$SHELL_INODE" ]] &&
     cmp -s "$SHARE_SYSTEM32/shell32.dll" "$SHARE_ENGINE/x86_64-windows/shell32.dll" && echo 1)"
# A special bit is given to the clone too; an ACL, which it would not carry,
# leaves the file alone.
random_file "$SHARE_ENGINE/x86_64-windows/setuid.dll" 100000
cp "$SHARE_ENGINE/x86_64-windows/setuid.dll" "$SHARE_SYSTEM32/setuid.dll"
chmod 4755 "$SHARE_SYSTEM32/setuid.dll"
random_file "$SHARE_ENGINE/x86_64-windows/acl.dll" 100000
cp "$SHARE_ENGINE/x86_64-windows/acl.dll" "$SHARE_SYSTEM32/acl.dll"
chmod +a 'everyone allow readattr' "$SHARE_SYSTEM32/acl.dll"
ACL_INODE=$(inode "$SHARE_SYSTEM32/acl.dll")
run compact >/dev/null
check "a file with a special bit keeps it" "4755" "$(stat -f '%Mp%Lp' "$SHARE_SYSTEM32/setuid.dll")"
check "a file with an ACL keeps it" "1:$ACL_INODE" \
  "$(ls -le "$SHARE_SYSTEM32/acl.dll" | grep -c 'everyone allow readattr'):$(inode "$SHARE_SYSTEM32/acl.dll")"
chmod -N "$SHARE_SYSTEM32/acl.dll"
# Real sharing, measured on a disk image nothing else writes to: 50 MB in
# the engine and its copy in Windows take 50 MB there, not 100, and a second
# environment on that disk adds next to nothing.
if attach_volume APFS GBShare 300m; then
  SHARE_DISK="$ROOT/GBShare"
  used_kilobytes() { sync; df -k "$SHARE_DISK" | awk 'NR == 2 { print $3 }'; }
  random_file "$SHARE_BASE/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-windows/big.dll" 52428800
  cp "$SHARE_BASE/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-windows/big.dll" \
    "$SHARE_BASE/Contents/SharedSupport/prefix/drive_c/windows/system32/big.dll"
  run new-env 'Disk One' >/dev/null
  SHARE_BEFORE=$(used_kilobytes)
  run_env disk-one move-env "$SHARE_DISK" >/dev/null
  SHARE_ONE=$(used_kilobytes)
  run new-env 'Disk Two' --in "$SHARE_DISK" >/dev/null
  SHARE_TWO=$(used_kilobytes)
  # du counts every clone in full; the disk's own count is what is stored.
  printf '  measured: first environment %d KB on the disk (du: %d KB), second %d KB (du: %d KB)\n' \
    $(( SHARE_ONE - SHARE_BEFORE )) "$(du -sk "$SHARE_DISK/disk-one.app" | cut -f1)" \
    $(( SHARE_TWO - SHARE_ONE )) "$(du -sk "$SHARE_DISK/disk-two.app" | cut -f1)"
  check_true "the first environment on a disk stores its Windows copy once" \
    "$(( SHARE_ONE - SHARE_BEFORE < 75 * 1024 ))"
  check_true "the second shares it with the first" "$(( SHARE_TWO - SHARE_ONE < 20 * 1024 ))"
  check_true "and both hold every byte" \
    "$(cmp -s "$SHARE_DISK/disk-one.app/Contents/SharedSupport/prefix/drive_c/windows/system32/big.dll" \
         "$SHARE_BASE/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-windows/big.dll" &&
       cmp -s "$SHARE_DISK/disk-two.app/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-windows/big.dll" \
         "$SHARE_BASE/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-windows/big.dll" && echo 1)"
else
  printf '  skipped: hdiutil could not make a disk image here\n'
fi

# A game is not started under a command that is changing its environment.
new_fixture
sleep 30 &
BUSY_PID=$!
printf '%s\n' "$BUSY_PID" > "$ROOT/Environments/.steam.app.lock"
check_true "starting a game is refused while another command holds its environment" \
  "$(run launch 2>&1 | grep -c 'busy with another command')"
check_true "and a Steam game likewise" \
  "$(run play 620 2>&1 | grep -c 'busy with another command')"
kill "$BUSY_PID" 2>/dev/null; wait "$BUSY_PID" 2>/dev/null || true
check "but not for the lock of a command that is gone" "0" \
  "$(run launch 2>&1 | grep -c 'busy with another command')"
rm -f "$ROOT/Environments/.steam.app.lock"

# Nor is anything else that starts Wine in it or changes it, such as during a
# move copying it for minutes; what only reads still answers, as the app polls
# it meanwhile, and so does stop.
new_fixture
sleep 30 &
BUSY_PID=$!
printf '%s\n' "$BUSY_PID" > "$ROOT/Environments/.steam.app.lock"
export GAMEBEYOND_TEST_LOG="$ROOT/busy-wine.log"
: > "$GAMEBEYOND_TEST_LOG"
printf 'MZ\n' > "$ROOT/Setup.exe"
# Should one get through, it downloads nothing.
mkdir -p "$ROOT/no-network"
printf '#!/bin/sh\nexit 7\n' > "$ROOT/no-network/curl"
chmod +x "$ROOT/no-network/curl"
busy_settings() {
  cat "$ROOT/Environments/steam.app/Contents/Info.plist" \
    "$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg" | md5 -q
}
SETTINGS_BEFORE=$(busy_settings)
refused() { PATH="$ROOT/no-network:$PATH" run "$@" | grep -c 'busy with another command'; }
for command in 'tool winecfg' 'component corefonts' 'repair-ui' 'disc clear' 'desktop off' \
  'msync off' 'windows win7' 'retina on' 'home-access on' 'graphics builtin' 'renderer d3d11 dxvk' \
  'launch-options 620 -novid' 'launch-arguments -windowed' 'rename-env Other' 'compact'; do
  # shellcheck disable=SC2086
  check_true "$command is refused while another command holds the environment" "$(refused $command)"
done
check_true "run-installer likewise" "$(refused run-installer "$ROOT/Setup.exe")"
check_true "and program" \
  "$(refused program "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/steam.exe")"
check "none of them started Wine" "0" "$(grep -c . "$GAMEBEYOND_TEST_LOG")"
check "or changed a setting" "$SETTINGS_BEFORE" "$(busy_settings)"
check_true "Wine itself refuses to start, however it is reached" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; run_gamebeyond_wine winecfg' \
       _ "$FIXTURE_REPO/bin/gamebeyond" 2>&1 | grep -c 'busy with another command')"
check "so the log stays empty" "0" "$(grep -c . "$GAMEBEYOND_TEST_LOG")"
for command in 'status' 'status --json' 'environments' 'renderers --json' 'graphics' 'graphics --json' \
  'games' 'logs' 'launch-options 620 --show' 'launch-arguments --show' 'performance --since 0 --json' \
  'doctor' 'stop'; do
  # shellcheck disable=SC2086
  check "$command still answers" "0" "$(refused $command)"
done
# An icon read meanwhile is kept outside: written into the original, it
# would be lost with it.
make_icon_exe "$ROOT/Environments/steam.app/Contents/drive_c/game.exe"
check_true "an icon read meanwhile is kept outside the environment" \
  "$(run exe-icon 'C:\game.exe' | grep -v "^$ROOT/Environments" | grep -c '\.ico$')"
check "and nothing is written into it" "0" \
  "$(run environments >/dev/null; find "$ROOT/Environments/steam.app/Contents/Resources" -name '*.ico' 2>/dev/null | grep -c .)"
# A lock whose pid now belongs to a process started after it was written,
# as after a crash or power loss, holds nothing.
touch -t 200001010000 "$ROOT/Environments/.steam.app.lock"
check "a lock whose pid was reused holds nothing" "0" "$(refused desktop off)"
printf '%s\n' "$BUSY_PID" > "$ROOT/Environments/.steam.app.lock"
kill "$BUSY_PID" 2>/dev/null; wait "$BUSY_PID" 2>/dev/null || true
run tool winecfg >/dev/null
check_true "once the command is gone, Wine starts again" "$(grep -c winecfg "$GAMEBEYOND_TEST_LOG")"
rm -f "$ROOT/Environments/.steam.app.lock"
unset GAMEBEYOND_TEST_LOG

# A game started just before a move or compact took the lock passed its busy
# check unseen; it is seen before anything is switched or replaced, so its
# saves are not lost with the old copy.
new_fixture
RACE_STUBS="$ROOT/race-stubs"
mkdir -p "$RACE_STUBS" "$ROOT/far"
RACE_FAR=$(cd "$ROOT/far" && pwd -P)
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/race-server.pid"
RACE_SERVER="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver"
# TOOL starts the environment's stand-in Wine server, once, then does its job
race_stub() {
  printf '#!/bin/sh\nif [ ! -s "%s" ]; then "%s" --serve >/dev/null 2>&1 &\n  while [ ! -s "%s" ]; do sleep 0.05; done\nfi\nexec %s "$@"\n' \
    "$GAMEBEYOND_TEST_SERVER_PID" "$RACE_SERVER" "$GAMEBEYOND_TEST_SERVER_PID" "$2" > "$RACE_STUBS/$1"
  chmod +x "$RACE_STUBS/$1"
}
race_over() { run stop >/dev/null; /bin/rm -f "$GAMEBEYOND_TEST_SERVER_PID" "$RACE_STUBS"/ditto "$RACE_STUBS"/df; }
# far looks like another disk, so the move copies
printf '#!/bin/sh\nif [ "$1" = -f ] && [ "$2" = %%d ]; then case "$3" in "%s"*) echo 999; exit 0 ;; esac; fi\nexec /usr/bin/stat "$@"\n' \
  "$RACE_FAR" > "$RACE_STUBS/stat"
chmod +x "$RACE_STUBS/stat"
race_stub ditto /usr/bin/ditto
RACE_OUT=$(PATH="$RACE_STUBS:$PATH" run move-env "$ROOT/far")
check_true "a game started during a move's copy stops the move" \
  "$(grep -c 'steam started while it was being moved, so it was not moved' <<<"$RACE_OUT")"
check_true "leaving the environment where it was" \
  "$([[ -d "$ROOT/Environments/steam.app" && ! -L "$ROOT/Environments/steam.app" ]] && echo 1)"
check "and no copy" "0" "$(find "$ROOT/far" -mindepth 1 -maxdepth 1 | grep -c .)"
race_over
RACE_ENGINE="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/lib/wine/x86_64-windows"
head -c 100000 /dev/urandom > "$RACE_ENGINE/race.dll"
cp "$RACE_ENGINE/race.dll" "$ROOT/Environments/steam.app/Contents/drive_c/windows/system32/race.dll"
RACE_INODE=$(stat -f %i "$ROOT/Environments/steam.app/Contents/drive_c/windows/system32/race.dll")
race_stub df /bin/df
check_true "a game started during compact's walk stops it" \
  "$(PATH="$RACE_STUBS:$PATH" run compact | grep -c 'steam started while it was being compacted')"
check "before it replaces a file" "$RACE_INODE" \
  "$(stat -f %i "$ROOT/Environments/steam.app/Contents/drive_c/windows/system32/race.dll")"
race_over
unset GAMEBEYOND_TEST_SERVER_PID
# A command that takes the environment between launch's own check and Wine's
# last one: the refusal reaches the caller, not only the log.
sleep 30 &
RACE_HOLDER=$!
RACE_ENV_SH="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/engine-env.sh"
cp "$RACE_ENV_SH" "$ROOT/engine-env.saved"
printf 'printf "%%s\\n" "%s" > "%s"\n' "$RACE_HOLDER" "$ROOT/Environments/.steam.app.lock" >> "$RACE_ENV_SH"
RACE_OUT=$(run launch; echo "status $?")
check_true "a launch refused at Wine's own check says so" "$(grep -c 'busy with another command' <<<"$RACE_OUT")"
check "and fails without saying it is starting" "0:1" \
  "$(grep -c '^Starting' <<<"$RACE_OUT"):$(grep -c 'status [1-9]' <<<"$RACE_OUT")"
check "nor recording it as played" "" "$(plutil -extract 'GameBeyond Last Played' raw "$ROOT/Environments/steam.app/Contents/Info.plist" 2>/dev/null)"
cp "$ROOT/engine-env.saved" "$RACE_ENV_SH"
kill "$RACE_HOLDER" 2>/dev/null; wait "$RACE_HOLDER" 2>/dev/null || true
rm -f "$ROOT/Environments/.steam.app.lock"

printf 'desktop\n'
# A launcher keeps a fixed Windows desktop for its login and browser windows;
# a game of your own gets none, so it goes full screen at the Mac's resolution.
new_fixture
run_env mygame new-env 'My Game' >/dev/null
check "a game of your own starts with no Windows desktop" "off" \
  "$(run_env my-game status | awk '/^desktop/ {print $2}')"
check "a launcher starts with the fixed desktop" "1280x800" \
  "$(run status | awk '/^desktop/ {print $2}')"
check "a game of your own starts on DXVK for Direct3D 9-11" '{"d3d10": "dxvk", "d3d11": "dxvk", "d3d9": "dxvk"}' \
  "$(run_env my-game status --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["activeRenderers"], sort_keys=True))')"
# Steam's browser helper draws through D3D11/DXGI and stops responding under
# DXVK, so a launcher keeps WineD3D.
check "a launcher stays on WineD3D" "{}" \
  "$(run status --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["activeRenderers"]))')"
desktop_for() {
  GAMEBEYOND_SCREEN="$1" bash -c 'source "$2"; default_desktop' _ "$1" "$FIXTURE_REPO/bin/gamebeyond"
}
check "fits 16:10 under a 16-inch MacBook's usable area" "1560x975" "$(desktop_for 1728x1003)"
check "is limited by width on a narrow screen" "1280x800" "$(desktop_for 1280x2000)"
check "falls back when the screen cannot be read" "1280x800" "$(desktop_for garbage)"
new_fixture
check "reports the configured size" "1280x800" "$(run status | awk '/^desktop/ {print $2}')"
run desktop 1920x1200 >/dev/null
check "sets a new size" "1920x1200" "$(run status | awk '/^desktop/ {print $2}')"
check "keeps explorer as the program" "/windows/explorer.exe" "$(plist_value 'Program Name and Path')"
check_true "keeps Steam's arguments" "$(plist_value 'Program Flags' | grep -c -- '-no-cef-sandbox')"
run desktop off >/dev/null
check "off reports off" "off" "$(run status | awk '/^desktop/ {print $2}')"
check_true "off runs Steam directly" \
  "$(plist_value 'Program Name and Path' | grep -ci 'Steam/Steam.exe')"
check_true "off keeps Steam's arguments" "$(plist_value 'Program Flags' | grep -c -- '-no-cef-sandbox')"
run desktop 1600x1000 >/dev/null
check "a size restores the desktop" "/windows/explorer.exe" "$(plist_value 'Program Name and Path')"
check_true "rejects a non-size" "$(run desktop nonsense | grep -c 'error:')"
check_true "rejects an implausible size" "$(run desktop 9x9 | grep -c 'error:')"
check "a rejected size changes nothing" "1600x1000" "$(run status | awk '/^desktop/ {print $2}')"

printf 'windows version\n'
new_fixture
check "defaults to Windows 10" "win10" "$(status_field windows)"
run windows win7 >/dev/null
check "reports the version it was set to" "win7" "$(status_field windows)"
# Setting it twice must not leave two Version entries behind.
run windows winxp >/dev/null
check "replaces rather than appends" "1" \
  "$(grep -c '"Version"=' "$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg")"
# Written aside and renamed over the hive, so a full disk or a crash leaves
# the old one whole: here no file may grow at all.
USER_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg"
chmod 600 "$USER_REG"
cp "$USER_REG" "$ROOT/user.reg.before"
(ulimit -f 0; run windows win7 >/dev/null 2>&1)
check_true "a hive that cannot be written is left whole" "$(cmp -s "$USER_REG" "$ROOT/user.reg.before" && echo 1)"
check "with nothing beside it" "0" "$(find "$(dirname "$USER_REG")" -maxdepth 1 -name '.*gamebeyond-new*' | grep -c .)"
run windows win7 >/dev/null
check "a hive keeps its mode" "600" "$(stat -f %Lp "$USER_REG")"
sleep 0 & wait "$!"
: > "$(dirname "$USER_REG")/.user.reg.gamebeyond-new.$!"
run windows win10 >/dev/null
check "a temporary a killed write left is cleared" "0" \
  "$(find "$(dirname "$USER_REG")" -maxdepth 1 -name '.*gamebeyond-new*' | grep -c .)"
mv "$USER_REG" "$ROOT/user.reg.real"
ln -s "$ROOT/user.reg.real" "$USER_REG"
run windows win81 >/dev/null
check_true "a linked hive stays linked and is written where it leads" \
  "$([[ -L "$USER_REG" ]] && grep -c '"Version"="win81"' "$ROOT/user.reg.real")"
rm "$USER_REG" && mv "$ROOT/user.reg.real" "$USER_REG"
# Registry keys ignore case: written into a header spelled otherwise, a value
# reads back.
printf '\n[Software\\\\Wine\\\\mac driver] 1788606174\n"RetinaMode"="n"\n' >> "$USER_REG"
run retina on >/dev/null
check "a value under a header in other case reads back" "on:1" \
  "$(status_field retina):$(grep -ci '^\[Software\\\\Wine\\\\Mac Driver\]' "$USER_REG")"
check_true "rejects a version Wine does not know" \
  "$(run windows win95 | grep -c 'error:')"

printf 'd3dmetal\n'
new_fixture
D3DM_SOURCE="$ROOT/D3DMetal/4.0-test"
ENGINE_LIB="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/lib"
# An updated Steam, which is when D3DMetal applies.
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
mkdir -p "$STEAM_DIR/bin/cef"
mkdir -p "$D3DM_SOURCE/external" "$D3DM_SOURCE/wine/x86_64-windows"
printf 'apple\n' > "$D3DM_SOURCE/external/libd3dshared.dylib"
mkdir -p "$ROOT/D3DMetal/3.0/wine" && printf 'old\n' > "$ROOT/D3DMetal/3.0/external.txt"
BEFORE=$(cd "$ENGINE_LIB" && find . -type f | sort | xargs shasum)
# What launch exports, from the runtime's own function rather than a process.
launch_env() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=steam bash -c \
    'source "$1"; prepare_gamebeyond_environment; env' _ "$FIXTURE_REPO/bin/gamebeyond"
}
check "is off for a new environment" "off" "$(status_field d3dmetal)"
check "reports the copy that on would use" "4.0-test" "$(status_field d3dmetalAvailable)"
check "launch leaves Wine's own modules alone while off" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST=')"
check_true "refuses without a D3DMetal of the user's" \
  "$(mv "$ROOT/D3DMetal" "$ROOT/D3DMetal.hidden"; run d3dmetal on | grep -c 'error:';
     mv "$ROOT/D3DMetal.hidden" "$ROOT/D3DMetal")"
run d3dmetal on >/dev/null
# 3.0 has no libd3dshared, so it is not a usable copy whatever its version.
check "takes the newest usable copy" "4.0-test" "$(status_field d3dmetal)"
check "searches it ahead of the engine" "$D3DM_SOURCE/wine" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST=//p')"
check "loads Apple's libd3dshared" "$D3DM_SOURCE/external/libd3dshared.dylib" \
  "$(launch_env | sed -n 's/^CX_APPLEGPTK_LIBD3DSHARED_PATH=//p')"
check "selects the D3DMetal backend" "d3dmetal" \
  "$(launch_env | sed -n 's/^CX_ACTIVE_GRAPHICS_BACKEND=//p')"
check "excludes no program outside Rockstar" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
check "never writes into the engine" "$BEFORE" \
  "$(cd "$ENGINE_LIB" && find . -type f | sort | xargs shasum)"
# Steam's first-run updater hangs under D3DMetal; it has no bin/cef until then.
rm -rf "$STEAM_DIR/bin/cef"
check "is skipped until Steam has updated once" "0" \
  "$(launch_env | grep -c '^CX_ACTIVE_GRAPHICS_BACKEND=')"
mkdir -p "$STEAM_DIR/bin/cef"
check "and used once it has" "d3dmetal" \
  "$(launch_env | sed -n 's/^CX_ACTIVE_GRAPHICS_BACKEND=//p')"
# DLSS: Apple ships the piece as nvngx-on-metalfx; games load nvngx.
SYSTEM_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/system.reg"
check "DLSS is off for a new environment" "off" "$(status_field dlss)"
check "and not on offer from a copy without the piece" "False" "$(status_field dlssAvailable)"
check_true "which refuses to turn it on" "$(run dlss on | grep -c 'error:')"
mkdir -p "$D3DM_SOURCE/wine/x86_64-unix"
: > "$D3DM_SOURCE/wine/x86_64-windows/nvngx-on-metalfx.dll"
: > "$D3DM_SOURCE/wine/x86_64-unix/nvngx-on-metalfx.so"
check "is on offer once the copy has it" "True" "$(status_field dlssAvailable)"
check "launch leaves MetalFX alone while off" "0" "$(launch_env | grep -c '^D3DM_ENABLE_METALFX=')"
printf '\n[Software\\\\Nvidia Corporation\\\\Global\\\\NGXCore] 1\n#time=1\n' >> "$SYSTEM_REG"
run dlss on >/dev/null
check "turns on" "on" "$(status_field dlss)"
check "tells games where nvngx is, in the key already there" "1" \
  "$(grep -ic 'NGXCore\]' "$SYSTEM_REG")"
check_true "as a registry path" "$(grep -c '^"FullPath"="C:\\\\windows\\\\system32"$' "$SYSTEM_REG")"
check "launch turns MetalFX on" "1" "$(launch_env | sed -n 's/^D3DM_ENABLE_METALFX=//p')"
check_true "under the name games load" \
  "$([[ -e "$D3DM_SOURCE/wine/x86_64-windows/nvngx.dll" && -e "$D3DM_SOURCE/wine/x86_64-unix/nvngx.so" ]] && echo 1)"
run dlss off >/dev/null
check "turns off" "off" "$(status_field dlss)"
check "launch no longer turns MetalFX on" "0" "$(launch_env | grep -c '^D3DM_ENABLE_METALFX=')"
check_true "rejects anything but on or off" "$(run dlss maybe | grep -c 'error:')"
mv "$D3DM_SOURCE" "$D3DM_SOURCE.gone"
check_true "launch refuses a copy that has gone missing" \
  "$(launch_env 2>&1 | grep -c 'error:')"
mv "$D3DM_SOURCE.gone" "$D3DM_SOURCE"
run d3dmetal off >/dev/null
check "turns off" "off" "$(status_field d3dmetal)"
check "launch no longer selects it" "0" "$(launch_env | grep -c '^CX_ACTIVE_GRAPHICS_BACKEND=')"
check_true "rejects anything but on or off" "$(run d3dmetal maybe | grep -c 'error:')"

printf 'launch options\n'
new_fixture
check "a game has none by default" "" "$(run launch-options 620 --show)"
run launch-options 620 -vulkan -novid >/dev/null
check "keeps what was set" "-vulkan -novid" "$(run launch-options 620 --show)"
check "per game" "" "$(run launch-options 400 --show)"
run launch-options 620 >/dev/null
check "no options clears them" "" "$(run launch-options 620 --show)"
check_true "and removes the key" \
  "$(plist_value 'GameBeyond Launch Options 620' >/dev/null || echo 1)"
check_true "rejects an app id that is not a number" \
  "$(run launch-options abc -vulkan | grep -c 'error:')"
check_true "play passes them after -applaunch" \
  "$(awk '/^play_game\(\)/,/^}/' "$FIXTURE_REPO/lib/steam.sh" |
     grep -c 'applaunch "$appid" ${options\[@\]+"${options\[@\]}"}')"

printf 'retina\n'
new_fixture
USER_REG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/user.reg"
check "is off for a new environment" "off" "$(status_field retina)"
run retina on >/dev/null
check "turns on" "on" "$(status_field retina)"
check_true "where the Mac driver reads it" \
  "$(awk '/^\[Software\\\\Wine\\\\Mac Driver\]/{f=1; next} /^\[/{f=0} f' "$USER_REG" |
     grep -c '^"RetinaMode"="y"$')"
run retina on >/dev/null
check "replaces rather than appends" "1" "$(grep -c '"RetinaMode"=' "$USER_REG")"
run retina off >/dev/null
check "turns off" "off" "$(status_field retina)"
check "leaves the Windows version alone" "win10" "$(status_field windows)"
check_true "rejects anything else" "$(run retina maybe | grep -c 'error:')"

printf 'renderers\n'
new_fixture
RENDERERS_JSON=$(run renderers --json)
check "reports the descriptor's default renderer per API" "wined3d" \
  "$(python3 -c 'import json,sys; print(json.load(sys.stdin)["defaultRenderer"]["d3d11"])' \
      <<<"$RENDERERS_JSON")"
check_true "lists a supported payload renderer with its DLL overrides" \
  "$(python3 -c '
import json,sys
d=json.load(sys.stdin)
cells=[c for c in d["apis"]["d3d11"] if c["id"]=="dxvk"]
print(1 if cells and cells[0]["status"]=="supported" else 0)' <<<"$RENDERERS_JSON")"
check_true "carries an unavailable cell with its reason rather than omitting it" \
  "$(python3 -c '
import json,sys
d=json.load(sys.stdin)
cells=[c for c in d["apis"]["d3d12"] if c["id"]=="dxvk"]
print(1 if cells and cells[0]["status"]=="unavailable" and cells[0]["reason"] else 0)' \
      <<<"$RENDERERS_JSON")"
check_true "surfaces known_issues as a caveat, not a block" \
  "$(python3 -c '
import json,sys
d=json.load(sys.stdin)
cells=[c for c in d["apis"]["d3d12"] if c["id"]=="vkd3d"]
print(1 if cells and cells[0]["status"]=="supported" and cells[0]["knownIssues"] else 0)' \
      <<<"$RENDERERS_JSON")"
check "a modern prefix reports both bitnesses" "[32, 64]" \
  "$(python3 -c 'import json,sys; print(json.load(sys.stdin)["bitnesses"])' <<<"$RENDERERS_JSON")"
check_true "renderers prints a human table too" \
  "$(run renderers | grep -c 'select with:')"

check "selecting a renderer reports the api's WINEDLLOVERRIDES fragment" \
  "WINEDLLOVERRIDES=d3d11,d3d10core,dxgi=n" "$(run renderer d3d11 dxvk)"
check "status --json then reports it active" "dxvk" \
  "$(run status --json |
     python3 -c 'import json,sys; print(json.load(sys.stdin)["activeRenderers"]["d3d11"])')"
check_true "an unavailable cell is rejected with its reason" \
  "$(run renderer d3d12 dxvk | grep -c 'no 32-bit Direct3D 12 runtime exists\|no DXVK Direct3D 12 payload')"
check "selecting the default renderer removes the selection" "WINEDLLOVERRIDES=" \
  "$(run renderer d3d11 default)"
check "and status no longer reports it active" "0" \
  "$(run status --json | python3 -c 'import json,sys; print(1 if "d3d11" in json.load(sys.stdin)["activeRenderers"] else 0)')"
# Naming the default is removing the selection, not pinning it past an engine
# that later changes its default.
run renderer d3d11 dxvk >/dev/null
check "naming the default renderer removes the selection too" "WINEDLLOVERRIDES=" \
  "$(run renderer d3d11 wined3d | tail -1)"
check "and records no choice" "0" \
  "$(run status --json | python3 -c 'import json,sys; print(1 if "d3d11" in json.load(sys.stdin)["activeRenderers"] else 0)')"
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
  "$(run status --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["activeRenderers"]))')"
printf '{"schema": 2, "entries": []}\n{}\n' > "$RECEIPT"
check "a receipt of two documents falls back to none" "{}" \
  "$(run renderers --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["active"]))')"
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

printf 'legacy 32-bit Windows XP profile\n'
new_fixture
run new-env 'Legacy Game' --profile winxp32 >/dev/null
LEGACY32="$ROOT/Environments/legacy-game.app"
check "reports the winxp32 profile" "winxp32" \
  "$(run_env legacy-game status --json |
     python3 -c 'import json,sys; print(json.load(sys.stdin)["profile"])')"
check_true "seeds and preserves the 32-bit registry marker" \
  "$(grep -c '#arch=win32' "$LEGACY32/Contents/SharedSupport/prefix/system.reg")"
check_true "caches a separate base for the profile" \
  "$(grep -c '#arch=win32' "$ROOT/Environments/.base-winxp32.app/Contents/SharedSupport/prefix/system.reg")"
check "leaves the modern base untouched" "0" \
  "$(grep -c '#arch=win32' "$ROOT/Environments/.base.app/Contents/SharedSupport/prefix/system.reg")"
check "a winxp32 prefix hosts only 32-bit renderers" "[32]" \
  "$(run_env legacy-game renderers --json |
     python3 -c 'import json,sys; print(json.load(sys.stdin)["bitnesses"])')"
run new-env 'Other Legacy' --profile winxp32 >/dev/null
check_true "a second winxp32 environment clones the cached base rather than rebuilding it" \
  "$([[ -d "$ROOT/Environments/other-legacy.app" ]] && echo 1 || echo 0)"
check_true "rejects an unknown profile" \
  "$(run new-env 'Bad Profile' --profile win95 | grep -c 'error:')"

printf 'msync\n'
new_fixture
check "is on for a new environment" "True" "$(status_field msync)"
run msync off >/dev/null
check "turns off" "False" "$(status_field msync)"
run msync on >/dev/null
check "turns back on" "True" "$(status_field msync)"
check_true "rejects anything else" "$(run msync maybe | grep -c 'error:')"

printf 'home folder access\n'
new_fixture
PROFILE="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/drive_c/users/tester"
# Wine links the profile's folders at the real ones when it creates the prefix,
# so a new environment must come up with them closed. The property-list keys
# the legacy launcher read mean nothing to our engine: writing them reported
# "off" while the whole home folder stayed readable.
check "a new environment comes up closed" "off" "$(status_field homeAccess)"
check_true "with real directories rather than links out of the prefix" \
  "$([[ -d "$PROFILE/Desktop" && ! -L "$PROFILE/Desktop" && \
       -d "$PROFILE/Documents" && ! -L "$PROFILE/Documents" ]] && echo 1 || echo 0)"
run home-access on >/dev/null
check "turning it on reports on" "on" "$(status_field homeAccess)"
check_true "and links an empty folder at the real one" \
  "$([[ -L "$PROFILE/Desktop" ]] && echo 1 || echo 0)"
run home-access off >/dev/null
check "turning it off reports off" "off" "$(status_field homeAccess)"
check_true "replaces the escaping links with directories inside the prefix" \
  "$([[ -d "$PROFILE/Desktop" && ! -L "$PROFILE/Desktop" ]] && echo 1 || echo 0)"
check_true "leaves the user's real folders alone" \
  "$([[ -d "$HOME/Desktop" && -d "$HOME/Documents" ]] && echo 1 || echo 0)"
# Files the prefix already holds must never be hidden behind a new link.
printf 'save\n' > "$PROFILE/Documents/save.dat"
run home-access on >/dev/null
check "keeps a folder that has contents" "save" "$(cat "$PROFILE/Documents/save.dat")"
check_true "and does not link over it" \
  "$([[ ! -L "$PROFILE/Documents" ]] && echo 1 || echo 0)"
# Z: maps the whole filesystem, so it is as open as the profile links were:
# closed means gone too.
DRIVES="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/dosdevices"
run home-access off >/dev/null
check_true "off drops Wine's root drive" "$([[ ! -e "$DRIVES/z:" ]] && echo 1 || echo 0)"
check_true "and keeps C:" "$([[ -L "$DRIVES/c:" ]] && echo 1 || echo 0)"
run home-access on >/dev/null
check "on brings the root drive back" "/" "$(readlink "$DRIVES/z:")"
run home-access off >/dev/null
ln -sfn "$ROOT" "$DRIVES/z:"
run home-access off >/dev/null
check_true "a Z: someone pointed elsewhere is left alone" \
  "$([[ -L "$DRIVES/z:" ]] && echo 1 || echo 0)"
rm -f "$DRIVES/z:"
check_true "winetricks gets the root drive back only while it runs" \
  "$(awk '/^run_winetricks\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -c 'apply_root_drive on\|apply_root_drive off' | grep -c '^2$')"
check_true "rejects anything but on or off" "$(run home-access maybe | grep -c 'error:')"
# Applied after the prefix exists, not before: earlier there are no profile
# folders to act on, and the environment came up exposing the home folder.
check_true "is applied after the prefix is initialised" \
  "$(awk '/^build_base_env/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -n 'wineboot --init\|set_home_access off' | tail -1 | grep -c 'set_home_access')"

printf 'installed components\n'
new_fixture
TRICKS_LOG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/winetricks.log"
components_field() {
  run status --json | python3 -c 'import json,sys; print(",".join(json.load(sys.stdin)["installedComponents"]))'
}
check "a new environment has none" "" "$(components_field)"
# winetricks appends a verb to its log only once that verb installed.
printf 'vcrun2005\nd3dx9_26\nd3dx9_43\nxact_x64\n' > "$TRICKS_LOG"
check "reports a single-verb recipe" "vcrun2005" "$(components_field)"
# xact_x64 is logged but xact is not: a partial recipe is not installed.
printf 'd3dcompiler_43\nxinput\n' >> "$TRICKS_LOG"
check "needs every verb of a recipe" "vcrun2005" "$(components_field)"
printf 'xact\ncorefonts\n' >> "$TRICKS_LOG"
check "reports a recipe once all of it is in" "vcrun2005,directx-legacy,corefonts" \
  "$(components_field)"
check_true "rejects an unknown component" "$(run component nope | grep -c 'error:')"

check "Steam's installer runs silently" "/S" \
  "$(bash -c 'source "$1"; client_installer_args steam' _ "$FIXTURE_REPO/bin/gamebeyond")"
check "other installers stay interactive" "" \
  "$(bash -c 'source "$1"; client_installer_args rockstar' _ "$FIXTURE_REPO/bin/gamebeyond")"
check_true "install-client passes them to the installer" \
  "$(awk '/^install_client\(\)/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'client_installer_args')"

printf 'd3dmetal import\n'
new_fixture
APPLE_COPY="$ROOT/download/redist/lib"
mkdir -p "$APPLE_COPY/external/D3DMetal.framework/Versions/A/Resources" "$APPLE_COPY/wine/x86_64-windows"
: > "$APPLE_COPY/external/libd3dshared.dylib"
: > "$APPLE_COPY/wine/x86_64-windows/d3d12.dll"
plutil -create xml1 "$APPLE_COPY/external/D3DMetal.framework/Versions/A/Resources/Info.plist"
plutil -insert CFBundleShortVersionString -string 3.0 \
  "$APPLE_COPY/external/D3DMetal.framework/Versions/A/Resources/Info.plist"
check "doctor reports no D3DMetal before one is added" "" \
  "$(run doctor --json | /usr/bin/jq -r .d3dmetal)"
check_true "adds a copy from a folder holding Apple's redist/lib" \
  "$(run d3dmetal-import "$ROOT/download" | grep -c 'D3DMetal 3.0 added')"
check_true "into a folder named for its version" \
  "$([[ -f "$ROOT/D3DMetal/3.0/external/libd3dshared.dylib" && -f "$ROOT/D3DMetal/3.0/wine/x86_64-windows/d3d12.dll" ]] && echo 1)"
check "which doctor then reports" "3.0" "$(run doctor --json | /usr/bin/jq -r .d3dmetal)"
check_true "says so when that version is already there" \
  "$(run d3dmetal-import "$ROOT/download" | grep -c 'already added')"
hdiutil create -quiet -srcfolder "$ROOT/download" -volname Evaluation "$ROOT/apple.dmg"
rm -rf "$ROOT/D3DMetal"
check_true "adds a copy from Apple's disk image" \
  "$(run d3dmetal-import "$ROOT/apple.dmg" | grep -c 'D3DMetal 3.0 added')"
check "and leaves the image unmounted" "0" "$(mount | grep -c gamebeyond-d3dmetal)"
# Apple's larger download holds that image inside another.
mkdir -p "$ROOT/outer"
cp "$ROOT/apple.dmg" "$ROOT/outer/Evaluation environment for Windows games 3.0.dmg"
hdiutil create -quiet -srcfolder "$ROOT/outer" -volname Toolkit "$ROOT/toolkit.dmg"
rm -rf "$ROOT/D3DMetal"
check_true "adds a copy from the image inside Apple's larger download" \
  "$(run d3dmetal-import "$ROOT/toolkit.dmg" | grep -c 'D3DMetal 3.0 added')"
check "and leaves neither image mounted" "0" "$(mount | grep -c gamebeyond-d3dmetal)"
# A Wine library folder also has external/ beside wine/, but no framework.
mkdir -p "$ROOT/winelib/lib/external" "$ROOT/winelib/lib/wine"
: > "$ROOT/winelib/lib/external/libd3dshared.dylib"
check_true "refuses a folder that only looks like a copy" \
  "$(run d3dmetal-import "$ROOT/winelib" 2>&1 | grep -c 'no D3DMetal in there')"
mkdir -p "$ROOT/empty"
check_true "refuses a folder with no D3DMetal in it" \
  "$(run d3dmetal-import "$ROOT/empty" 2>&1 | grep -c 'no D3DMetal in there')"
check "and leaves nothing half-copied" "0" \
  "$(find "$ROOT/D3DMetal" -maxdepth 1 -name '.importing-*' | grep -c .)"
check_true "installing Rosetta where it already is says so" \
  "$(run rosetta-install | grep -c 'already installed')"

printf 'd3dmetal defaults\n'
new_fixture
mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run_env mygame new-env 'My Game' >/dev/null
check "a game of your own starts on D3DMetal when there is a copy" "4.0-test" \
  "$(run_env my-game status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["d3dmetal"])')"
# A native DXVK for 10/11 would override D3DMetal; Direct3D 9 is not D3DMetal's.
check "and keeps DXVK for Direct3D 9 only" '{"d3d9": "dxvk"}' \
  "$(run_env my-game status --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["activeRenderers"], sort_keys=True))')"
run remove-env steam >/dev/null
run create >/dev/null
check "Steam starts on D3DMetal when there is a copy" "4.0-test" "$(status_field d3dmetal)"

printf 'graphics\n'
new_fixture
mkdir -p "$ROOT/D3DMetal/4.0-test/external" "$ROOT/D3DMetal/4.0-test/wine"
: > "$ROOT/D3DMetal/4.0-test/external/libd3dshared.dylib"
run remove-env steam >/dev/null
run create >/dev/null
STEAM_DIR="$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam"
PAYLOADS="$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/share/gamebeyond/renderers"
GAME_DIR="$STEAM_DIR/steamapps/common/Portal 2"
mkdir -p "$STEAM_DIR/bin/cef" "$GAME_DIR/bin" "$GAME_DIR/tools" \
  "$PAYLOADS/dxvk/x86_64-windows" "$PAYLOADS/dxvk/i386-windows"
: > "$STEAM_DIR/steam.exe"
printf '"AppState"\n{\n\t"appid"\t\t"620"\n\t"name"\t\t"Portal 2"\n\t"installdir"\t\t"Portal 2"\n}\n' \
  > "$STEAM_DIR/steamapps/appmanifest_620.acf"
for dll in d3d9 d3d10 d3d10core d3d11 dxgi; do
  printf '64 %s\n' "$dll" > "$PAYLOADS/dxvk/x86_64-windows/$dll.dll"
  printf '32 %s\n' "$dll" > "$PAYLOADS/dxvk/i386-windows/$dll.dll"
done
# The least of a Windows program that says which processor it is for.
windows_program() {
  python3 -c 'import struct, sys
open(sys.argv[1], "wb").write(b"MZ" + bytes(58) + struct.pack("<I", 64) + b"PE\0\0" + struct.pack("<H", int(sys.argv[2], 16)))' "$1" "$2"
}
windows_program "$GAME_DIR/bin/Portal2.exe" 8664
windows_program "$GAME_DIR/tools/Old.exe" 014c
graphics_field() {
  run graphics --json | python3 -c 'import json,sys; print(json.dumps(eval("json.load(sys.stdin)" + sys.argv[1]), sort_keys=True))' "$1"
}
check "a launcher offers Automatic and Built-in" '["auto", "builtin"]' \
  "$(graphics_field '["environment"]["available"]')"
check "Automatic means D3DMetal when there is a copy" '"d3dmetal"' \
  "$(graphics_field '["environment"]["effective"]')"
check "a game also offers the engine's own renderers" '["auto", "dxvk", "builtin"]' \
  "$(graphics_field '["gameAvailable"]')"
run graphics builtin >/dev/null
check "Built-in turns D3DMetal off for the launcher" "off" "$(status_field d3dmetal)"
check "and reads back as the choice" '"builtin"' "$(graphics_field '["environment"]["choice"]')"
check "a game no longer offers Built-in, which Automatic now is" '["auto", "dxvk"]' \
  "$(graphics_field '["gameAvailable"]')"
run graphics auto >/dev/null
check "Automatic turns it back on" "4.0-test" "$(status_field d3dmetal)"
check_true "rejects a renderer a launcher cannot run on" "$(run graphics dxvk | grep -c 'error:')"

run graphics dxvk --game 620 >/dev/null
check "places the renderer beside a 64-bit program" "64 d3d11" "$(cat "$GAME_DIR/bin/d3d11.dll")"
check "and the 32-bit one beside a 32-bit program" "32 d3d9" "$(cat "$GAME_DIR/tools/d3d9.dll")"
check "records the game's choice" '{"620": {"choice": "dxvk"}}' "$(graphics_field '["games"]')"
check_true "launch lets a placed renderer win over the built-in one" \
  "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'd3d11,dxgi=n,b')"
check "and keeps Vulkan for it" "0" "$(launch_env | grep -c '^CX_LIBVULKAN=libvulkan.1.dylib')"
check "without taking the game off D3DMetal by name" "0" \
  "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
run graphics builtin --game 620 >/dev/null
check "another choice takes the placed files away" "0" \
  "$(find "$GAME_DIR" -name '*.dll' | wc -l | tr -d ' ')"
check "Built-in keeps the game's programs off D3DMetal" "old.exe:portal2.exe" \
  "$(launch_env | sed -n 's/^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=//p')"
check "and needs no override" "0" "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'n,b')"
run graphics auto --game 620 >/dev/null
check "Automatic forgets the game's choice" '{}' "$(graphics_field '["games"]')"
check "and excludes nothing" "0" "$(launch_env | grep -c '^GAMEBEYOND_DLLPATH_FIRST_EXCLUDE=')"
check "D3DMetal alone launches without Vulkan" "1" "$(launch_env | grep -c '^CX_LIBVULKAN=libvulkan.1.dylib')"
printf 'mod\n' > "$GAME_DIR/bin/dxgi.dll"
check_true "refuses a game that ships one of these DLLs itself" \
  "$(run graphics dxvk --game 620 | grep -c 'error:')"
check "and leaves that DLL alone" "mod" "$(cat "$GAME_DIR/bin/dxgi.dll")"
check "placing nothing anywhere" "1" "$(find "$GAME_DIR" -name '*.dll' | wc -l | tr -d ' ')"
check_true "rejects a game that is not installed" "$(run graphics dxvk --game 999 | grep -c 'error:')"
check "launch asks Metal for frame timings" "1" \
  "$(launch_env | sed -n 's/^MTL_HUD_LOG_ENABLED=//p')"
check "with the overlay it needs for that fully transparent" "0" \
  "$(launch_env | sed -n 's/^MTL_HUD_OPACITY=//p')"

# A date in the property list, which JSON cannot hold, loses no game's choice.
rm -f "$GAME_DIR/bin/dxgi.dll"
run graphics dxvk --game 620 >/dev/null
plutil -insert 'Some Date' -date 2026-01-01T00:00:00Z "$ROOT/Environments/steam.app/Contents/Info.plist"
check "a game's choice survives a date in the property list" '{"620": {"choice": "dxvk"}}' \
  "$(graphics_field '["games"]')"
check_true "and still reaches the launch" \
  "$(launch_env | grep '^WINEDLLOVERRIDES=' | grep -c 'd3d11,dxgi=n,b')"
plutil -remove 'Some Date' "$ROOT/Environments/steam.app/Contents/Info.plist"
run graphics auto --game 620 >/dev/null
# A copy that fails partway takes back what it placed, so trying again works.
chmod 555 "$GAME_DIR/tools"
check_true "a placement that cannot finish is refused" "$(run graphics dxvk --game 620 | grep -c 'error:')"
check "and leaves no file of it behind" "0" "$(find "$GAME_DIR" -name '*.dll' | grep -c .)"
chmod 755 "$GAME_DIR/tools"
check "so the next try places it" "64 d3d11" "$(run graphics dxvk --game 620 >/dev/null; cat "$GAME_DIR/bin/d3d11.dll" 2>/dev/null)"
run graphics auto --game 620 >/dev/null

# The receipt sits where a Windows program can write: it names nothing
# outside the game, and no link, that is then deleted.
OUTSIDE_DLL="$STEAM_DIR/steamapps/common/outside.dll"
printf 'mine\n' > "$OUTSIDE_DLL"
printf 'mine\n' > "$ROOT/absolute.dll"
printf 'mine\n' > "$ROOT/linked.dll"
ln -s "$ROOT/linked.dll" "$GAME_DIR/bin/link.dll"
/usr/bin/jq -nc --arg absolute "$ROOT/absolute.dll" '["../outside.dll", $absolute, "bin/link.dll"]' \
  > "$GAME_DIR/.gamebeyond-graphics.json"
RECEIPT_OUT=$(run graphics auto --game 620)
check "a crafted graphics receipt touches nothing it should not" "mine:mine:mine:1" \
  "$(cat "$OUTSIDE_DLL"):$(cat "$ROOT/absolute.dll"):$(cat "$ROOT/linked.dll"):$([[ -L "$GAME_DIR/bin/link.dll" ]] && echo 1)"
check "and says so for each" "3" "$(grep -c '^warning: left .* alone' <<<"$RECEIPT_OUT")"
rm -f "$GAME_DIR/bin/link.dll" "$OUTSIDE_DLL"

run_env mygame new-env 'My Game' >/dev/null
own_graphics() {
  run_env my-game graphics --json | python3 -c 'import json,sys; print(json.dumps(eval("json.load(sys.stdin)" + sys.argv[1]), sort_keys=True))' "$1"
}
own_renderers() {
  run_env my-game status --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["activeRenderers"], sort_keys=True))'
}
check "a game of your own offers every renderer for itself" '["auto", "dxvk", "builtin"]' \
  "$(own_graphics '["environment"]["available"]')"
check "and has no games inside to choose for" '[]' "$(own_graphics '["gameAvailable"]')"
run_env my-game graphics dxvk >/dev/null
check "DXVK serves Direct3D 9 to 11" '{"d3d10": "dxvk", "d3d11": "dxvk", "d3d9": "dxvk"}' "$(own_renderers)"
check "with D3DMetal out of its way" "off" \
  "$(run_env my-game status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["d3dmetal"])')"
check "and reads back" '"dxvk"' "$(own_graphics '["environment"]["choice"]')"
run_env my-game graphics builtin >/dev/null
check "Built-in selects nothing" '{}' "$(own_renderers)"
run_env my-game graphics auto >/dev/null
check "Automatic returns to D3DMetal with DXVK for Direct3D 9" '{"d3d9": "dxvk"}' "$(own_renderers)"
check "Automatic is the default, not a stored choice" '"auto"' "$(own_graphics '["environment"]["choice"]')"
check_true "rejects a choice that does not exist" "$(run_env my-game graphics fastest | grep -c 'error:')"

printf 'performance\n'
LOG_DIR="$ROOT/Environments/steam.app/Contents/SharedSupport/Logs"
mkdir -p "$LOG_DIR"
check "reports nothing measured without a log" '{"seconds": 0}' "$(run performance --since 0 --json)"
hud_line() {
  printf '2026-11-14 18:%s.100 wine[%s:7a] metal-HUD: 100,356.09,1830.58,%s\n' "$1" "$2" "$3"
}
{
  hud_line 51:03 900 '16.67,0.50,16.67,0.60'
  hud_line 51:04 901 '50.00,45.00,50.00,47.00'
  hud_line 51:05 901 '50.00,46.00,50.00,46.00'
  hud_line 51:06 901 '40.00,35.00,60.00,57.00'
  printf 'wine: unrelated line\n'
} > "$LOG_DIR/GameBeyondEngine.log"
check "takes the process that drew longest, and names the graphics card as the limit" \
  '{"fps": 20.0, "frameMs": 50.0, "gpuMs": 46.0, "limit": "gpu", "seconds": 3}' \
  "$(run performance --since 0 --json | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin), sort_keys=True))')"
{
  hud_line 51:04 901 '50.00,5.00,50.00,7.00'
  hud_line 51:05 901 '50.00,6.00,50.00,6.00'
} > "$LOG_DIR/GameBeyondEngine.log"
check "slow with an idle graphics card is the processor's side" "cpu" \
  "$(run performance --since 0 --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["limit"])')"
{
  hud_line 51:04 901 '50.00,45.00,50.00,47.00'
  hud_line 51:05 901 'nan,inf,50.00,46.00'
} > "$LOG_DIR/GameBeyondEngine.log"
check "a second with nan or inf is left out, keeping the answer JSON" '{"seconds": 1}' \
  "$(run performance --since 0 --json | python3 -c 'import json,sys; print(json.dumps({"seconds": json.load(sys.stdin)["seconds"]}))')"
check "ignores what came before the session" '{"seconds": 0}' \
  "$(run performance --since 4102444800 --json)"
check_true "rejects a time that is not a number" "$(run performance --since yesterday --json | grep -c 'error:')"

printf 'environment leftovers\n'
new_fixture
LEFTOVER="$ROOT/Environments/rockstar.app"
# The app's status poll can write an icon into an environment mid-removal,
# leaving a folder that is not an environment. It must not pass for one.
mkdir -p "$LEFTOVER/Contents/Resources" && printf 'icon\n' > "$LEFTOVER/Contents/Resources/GameIcon.ico"
GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV=rockstar bash -c \
  'source "$1"; ensure_environment' _ "$FIXTURE_REPO/bin/gamebeyond" >/dev/null 2>&1
check_true "a leftover folder becomes a real environment" \
  "$([[ -f "$LEFTOVER/Contents/Info.plist" ]] && echo 1 || echo 0)"
check_true "without the debris" \
  "$([[ ! -e "$LEFTOVER/Contents/Resources/GameIcon.ico" ]] && echo 1 || echo 0)"
run remove-env rockstar >/dev/null
check_true "removal leaves nothing behind" \
  "$([[ -z "$(ls -A "$ROOT/Environments" | grep -i rockstar)" ]] && echo 1 || echo 0)"

printf 'client environments\n'
new_fixture
CLIENTS=$(run clients)
check_true "lists clients as id|name|state" "$(grep -c '^steam|Steam|' <<<"$CLIENTS")"
check "lists clients alphabetically by name" "$(cut -d'|' -f2 <<<"$CLIENTS" | sort -f)" \
  "$(cut -d'|' -f2 <<<"$CLIENTS")"
check "reports a client with no environment as available" "available" \
  "$(grep '^rockstar|' <<<"$CLIENTS" | cut -d'|' -f3)"
check "reports a client present in its environment as installed" "installed" \
  "$(grep '^steam|' <<<"$CLIENTS" | cut -d'|' -f3)"
check_true "Battle.net targets the installed client rather than its updater stub" \
  "$(awk -F'|' '$1 == "battlenet" { print $5 }' < <(bash -c 'source "$0"; client_catalog' "$FIXTURE_REPO/bin/gamebeyond") |
     grep -c 'Battle.net/Battle.net.exe$')"
check "Battle.net disables only its embedded browser GPU process" "--disable-gpu" \
  "$(bash -c 'source "$0"; client_launch_flags battlenet' "$FIXTURE_REPO/bin/gamebeyond")"
# Exercise the real command path too: catalog lookup must replace a stale or
# default target, persist the flag through desktop settings, and pass it to
# Wine without inheriting Steam's unrelated Chromium workarounds.
run_env battlenet create >/dev/null
BATTLENET="$ROOT/Environments/battlenet.app"
mkdir -p "$BATTLENET/Contents/drive_c/Program Files (x86)/Battle.net"
: > "$BATTLENET/Contents/drive_c/Program Files (x86)/Battle.net/Battle.net.exe"
export GAMEBEYOND_TEST_LOG="$ROOT/battlenet-launch.log"
: > "$GAMEBEYOND_TEST_LOG"
run_env battlenet launch >/dev/null
for _ in {1..40}; do
  grep -q 'Battle.net.exe' "$GAMEBEYOND_TEST_LOG" 2>/dev/null && break
  sleep 0.05
done
check_true "Battle.net launch uses its real client with the CEF GPU workaround" \
  "$(grep -c 'Battle.net\\Battle.net.exe --disable-gpu' "$GAMEBEYOND_TEST_LOG")"
check "Battle.net launch does not inherit Steam-only flags" "0" \
  "$(grep -c -- '-no-cef-sandbox\|-cef-single-process\|-noverifyfiles' "$GAMEBEYOND_TEST_LOG")"
run_env battlenet desktop off >/dev/null
check "desktop off preserves Battle.net's client flag" "--disable-gpu" \
  "$(plutil -extract 'Program Flags' raw "$BATTLENET/Contents/Info.plist")"
run_env battlenet desktop 1600x900 >/dev/null
check_true "a desktop size preserves Battle.net's client flag" \
  "$(plutil -extract 'Program Flags' raw "$BATTLENET/Contents/Info.plist" | grep -c -- '--disable-gpu$')"
run_env battlenet remove-env battlenet >/dev/null
# An interrupted install leaves an environment with nothing in it. That must
# not count as installed, and must not be thrown away either. Rockstar's
# installer unpacks its support files and only then fetches the launcher, so
# hide the executable rather than the directory to reproduce it.
mv "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/steam.exe" \
   "$ROOT/Environments/steam.app/Contents/drive_c/steam.exe.hidden"
check "a populated directory with no launcher is incomplete" "incomplete" \
  "$(run clients | grep '^steam|' | cut -d'|' -f3)"
check_true "keeps the incomplete environment" \
  "$([[ -d "$ROOT/Environments/steam.app" ]] && echo 1 || echo 0)"
check "still lists it as an environment" "steam" \
  "$(run environments | head -1 | cut -d'|' -f1)"
mv "$ROOT/Environments/steam.app/Contents/drive_c/steam.exe.hidden" \
   "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/steam.exe"
check "recovers once the client is present again" "installed" \
  "$(run clients | grep '^steam|' | cut -d'|' -f3)"
check_true "refuses to remove a client that is not installed" \
  "$(run remove-client rockstar | grep -c 'error:')"
check_true "refuses an unknown client" "$(run remove-client nope | grep -c 'error:')"
mkdir -p "$ROOT/Environments/"$'bad\nid.app'
check "hides malformed environment directory names" "0" \
  "$(run environments | grep -c 'bad')"

printf 'named environments\n'
new_fixture
# The fixture's Steam executable is empty: playable, but carrying no icon.
check "lists environments as id|name|state|icon|lastPlayed|playable" "steam|Steam|stopped|||yes" \
  "$(run environments | head -1)"
check "the Steam UI fix is found in whichever cef folder Steam uses" "True" \
  "$(mkdir -p "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64" &&
     : > "$ROOT/Environments/steam.app/Contents/drive_c/Program Files (x86)/Steam/bin/cef/cef.win7x64/steamwebhelper_real.exe" &&
     status_field steamUIFix)"
check_true "the icon extractor refuses a non-executable without leaving a file" \
  "$(/usr/bin/perl "$FIXTURE_REPO/lib/pe-icon.pl" "$ROOT/Environments/steam.app/Contents/Info.plist" "$ROOT/no.ico" 2>/dev/null; \
     [[ $? -ne 0 && ! -e "$ROOT/no.ico" ]] && echo 1 || echo 0)"
check_true "refuses a name with nothing usable in it" \
  "$(run new-env '///' | grep -c 'error:')"
check_true "refuses a name that clashes with a known client" \
  "$(run new-env 'Steam' | grep -c 'error:')"
# Names are typed by people; the directory has to be something else.
check "flattens a typed name into an id" "diablo-ii-resurrected" \
  "$(bash -c 'source "$0"; environment_id "Diablo II: Resurrected"' "$FIXTURE_REPO/bin/gamebeyond")"
# Byte by byte in ASCII, as the app does: under a UTF-8 locale tr would
# lowercase İ to i and the Kelvin sign to k, and the two would disagree.
check "a capital outside ASCII is a separator, whatever the locale" "stanbul-elvin" \
  "$(LC_ALL=en_US.UTF-8 bash -c 'source "$0"; environment_id "$1"' "$FIXTURE_REPO/bin/gamebeyond" $'İstanbul \xe2\x84\xaaelvin')"
run new-env 'Diablo II' >/dev/null
check_true "keeps the typed name for the app to show" \
  "$(run environments | grep -c '^diablo-ii|Diablo II|')"
check_true "refuses a name that is already taken" \
  "$(run new-env 'Diablo II' | grep -c 'already exists')"
# `new-env` prints progress before the id, and the app parses the last line.
check "prints the id on its final line" "some-game" \
  "$(run new-env 'Some Game' | tail -1)"

printf 'program icons\n'
new_fixture
STEAM_APP="$ROOT/Environments/steam.app"
GAME_FOLDER="$STEAM_APP/Contents/drive_c/Program Files/Rockstar Games/Red Dead Redemption 2"
mkdir -p "$GAME_FOLDER"
make_icon_exe "$GAME_FOLDER/RDR2.exe" first-image
touch -t 202001010000 "$GAME_FOLDER/RDR2.exe"
export GAMEBEYOND_TEST_LOG="$ROOT/icon.log"
: > "$GAMEBEYOND_TEST_LOG"
GAME_ICON=$(run exe-icon 'C:\Program Files\Rockstar Games\Red Dead Redemption 2\RDR2.exe')
check_true "prints one icon kept in the environment, by the program's Windows path" \
  "$([[ "$GAME_ICON" == "$STEAM_APP/Contents/Resources/Icons/"*.ico && $(wc -l <<<"$GAME_ICON") -eq 1 ]] && echo 1)"
check "an .ico of the program's own image" "first-image" "$(tail -c 11 "$GAME_ICON" 2>/dev/null)"
check "the same icon by its Unix path" "$GAME_ICON" "$(run exe-icon "$GAME_FOLDER/RDR2.exe")"
check "and in any letter case of the drive" "$GAME_ICON" \
  "$(run exe-icon 'c:\Program Files\Rockstar Games\Red Dead Redemption 2\RDR2.exe')"
touch -t 202101010000 "$GAME_ICON"
run exe-icon "$GAME_FOLDER/RDR2.exe" >/dev/null
check "an icon newer than its program is kept" "202101010000" "$(stat -f %Sm -t %Y%m%d%H%M "$GAME_ICON")"
make_icon_exe "$GAME_FOLDER/RDR2.exe" second-image
run exe-icon "$GAME_FOLDER/RDR2.exe" >/dev/null
check "a program updated since is extracted again" "second-image" "$(tail -c 12 "$GAME_ICON")"
check "another program gets another icon" "1" \
  "$(make_icon_exe "$STEAM_APP/Contents/drive_c/other.exe"; run exe-icon 'C:\other.exe' | grep -vc "^$GAME_ICON$")"
# Any drive the prefix maps.
mkdir -p "$ROOT/Library Disk"
make_icon_exe "$ROOT/Library Disk/Game.exe"
ln -s "$ROOT/Library Disk" "$STEAM_APP/Contents/SharedSupport/prefix/dosdevices/e:"
check_true "a program on another mapped drive has one too" \
  "$(run exe-icon 'E:\Game.exe' | grep -c "^$STEAM_APP/Contents/Resources/Icons/.*\.ico$")"
check "nothing for a drive the prefix does not map" "" "$(run exe-icon 'Q:\Game.exe')"
check "nothing for a program that is not there" "" "$(run exe-icon 'C:\Missing\Game.exe')"
check "nor one outside its drive" "" \
  "$(make_icon_exe "$STEAM_APP/Contents/SharedSupport/prefix/outside.exe"; run exe-icon 'C:\..\outside.exe')"
check "nor a Unix path outside the environment" "" "$(run exe-icon "$ROOT/Library Disk/Game.exe")"
check "nor a link inside it" "" \
  "$(ln -s "$ROOT/Library Disk/Game.exe" "$STEAM_APP/Contents/drive_c/linked.exe"; run exe-icon 'C:\linked.exe')"
check "nor a program without an icon" "" "$(run exe-icon 'C:\Program Files (x86)\Steam\Steam.exe')"
check "and each of those exits 0" "0" \
  "$(run exe-icon 'C:\Missing\Game.exe' >/dev/null; echo $?)"
check "no Wine is started for any of it" "0" "$(grep -c . "$GAMEBEYOND_TEST_LOG")"
# Cut short, as mid-download: nothing is kept, so a later call reads it again
# even when the finished program is no newer than that first call.
printf 'MZ' > "$STEAM_APP/Contents/drive_c/partial.exe"
touch -t 202001010000 "$STEAM_APP/Contents/drive_c/partial.exe"
ICONS_BEFORE=$(ls "$STEAM_APP/Contents/Resources/Icons" | wc -l)
check "nothing for a program cut short" "" "$(run exe-icon 'C:\partial.exe')"
check "which exits 75, to be asked again" "75" "$(run exe-icon 'C:\partial.exe' >/dev/null; echo $?)"
check "and nothing kept for it" "$ICONS_BEFORE" "$(ls "$STEAM_APP/Contents/Resources/Icons" | wc -l)"
# The listing reads the launch program's icon the same way, and still lists.
run program "$STEAM_APP/Contents/drive_c/partial.exe" >/dev/null
check "a launch program cut short still lists, with no icon" "0:steam|Steam|stopped||" \
  "$(LISTING=$(run environments); echo "$?:$(grep '^steam|' <<<"$LISTING" | cut -d'|' -f1-4)|")"
make_icon_exe "$STEAM_APP/Contents/drive_c/partial.exe" whole-image
touch -t 202001010000 "$STEAM_APP/Contents/drive_c/partial.exe"
check_true "its icon once it is whole" \
  "$(run exe-icon 'C:\partial.exe' | xargs tail -c 11 | grep -c 'whole-image')"
# Read in full and carrying none: an empty icon is kept, not read again.
printf 'plain text\n' > "$STEAM_APP/Contents/drive_c/plain.exe"
check "nothing for a file that is no executable" "" "$(run exe-icon 'C:\plain.exe')"
check "which keeps an empty icon" "1" \
  "$(find "$STEAM_APP/Contents/Resources/Icons" -name '*.ico' -empty | grep -c .)"
# While running: the stand-in maps code from the environment's engine.
printf '#include <unistd.h>\nint main(void){for(;;)pause();}\n' | cc -x c -o "$STEAM_APP/Contents/SharedSupport/gamebeyond-engine/bin/standin" -
"$STEAM_APP/Contents/SharedSupport/gamebeyond-engine/bin/standin" &
RUNNING_PID=$!
sleep 0.2
check "works while the environment is running" "True $GAME_ICON" \
  "$(status_field running) $(run exe-icon "$GAME_FOLDER/RDR2.exe")"
kill -9 "$RUNNING_PID" 2>/dev/null
wait "$RUNNING_PID" 2>/dev/null
# The game's own launch program goes through the same extraction.
run program "$GAME_FOLDER/RDR2.exe" >/dev/null
check "the environment's own icon still comes from its program" "$STEAM_APP/Contents/Resources/GameIcon.ico" \
  "$(status_field icon)"
mkdir -p "$ROOT/disk"
run move-env "$ROOT/disk" >/dev/null
check "a moved environment keeps its icons' names" "${GAME_ICON##*/}" "$(run exe-icon "$GAME_FOLDER/RDR2.exe" | sed 's|.*/||')"
mv "$ROOT/disk" "$ROOT/unplugged"
check "an offline environment prints nothing" "" "$(run exe-icon 'C:\other.exe')"
check "and exits 0" "0" "$(run exe-icon 'C:\other.exe' >/dev/null; echo $?)"
unset GAMEBEYOND_TEST_LOG

printf 'custom launch executable\n'
new_fixture
run new-env 'Custom Game' >/dev/null
CUSTOM_PLIST="$ROOT/Environments/custom-game.app/Contents/Info.plist"
mkdir -p "$ROOT/Environments/custom-game.app/Contents/drive_c/Games/Custom Game"
CUSTOM_EXE="$ROOT/Environments/custom-game.app/Contents/drive_c/Games/Custom Game/game.exe"
printf 'windows executable fixture\n' > "$CUSTOM_EXE"
run_env custom-game program "$CUSTOM_EXE" >/dev/null
check "stores a custom launch executable relative to C" "Games/Custom Game/game.exe" \
  "$(plutil -extract 'GameBeyond Launch Executable' raw "$CUSTOM_PLIST")"
# A game of your own starts with no Windows desktop, so the executable is the
# program itself rather than an argument to explorer's desktop.
check "points the environment at the custom executable" "/Games/Custom Game/game.exe" \
  "$(plutil -extract 'Program Name and Path' raw "$CUSTOM_PLIST")"
run_env custom-game desktop off >/dev/null
check "native-window mode keeps the custom executable" "/Games/Custom Game/game.exe" \
  "$(plutil -extract 'Program Name and Path' raw "$CUSTOM_PLIST")"
run_env custom-game desktop 1600x1000 >/dev/null
check_true "resizing keeps the custom executable" \
  "$(plutil -extract 'Program Flags' raw "$CUSTOM_PLIST" | grep -c 'Custom Game\\game.exe')"
printf 'outside\n' > "$ROOT/outside.exe"
check_true "rejects a launch executable outside the environment" \
  "$(run_env custom-game program "$ROOT/outside.exe" | grep -c 'error:')"
check_true "rejects something Windows cannot start" \
  "$(printf x > "$ROOT/Environments/custom-game.app/Contents/drive_c/readme.txt";
     run_env custom-game program \
       "$ROOT/Environments/custom-game.app/Contents/drive_c/readme.txt" | grep -c 'error:')"
# A game may start from a script or its installer's shortcut, or need
# arguments; the fixture's wine records the argv it was given.
CUSTOM_C="$ROOT/Environments/custom-game.app/Contents/drive_c"
# One line per start, each argument in brackets.
launched_with() {
  export GAMEBEYOND_TEST_ARGV_LOG="$ROOT/custom-launch.argv"
  : > "$GAMEBEYOND_TEST_ARGV_LOG"
  run_env custom-game launch >/dev/null
  for _ in {1..40}; do
    [[ -s "$GAMEBEYOND_TEST_ARGV_LOG" ]] && break
    sleep 0.05
  done
  cat "$GAMEBEYOND_TEST_ARGV_LOG"
}
run_env custom-game desktop off >/dev/null
run_env custom-game launch-arguments -windowed -skipintro >/dev/null
check "keeps a game's launch arguments" "-windowed -skipintro" \
  "$(run_env custom-game launch-arguments --show)"
check "and starts the game with them, one argument each" \
  '[C:\Games\Custom Game\game.exe][-windowed][-skipintro]' "$(launched_with)"
run_env custom-game launch-arguments >/dev/null
check "no arguments clears them" "" "$(run_env custom-game launch-arguments --show)"
run_env custom-game launch-arguments ' ' >/dev/null
check "arguments that are only a space start it with none" \
  '[C:\Games\Custom Game\game.exe]' "$(launched_with)"
run_env custom-game launch-arguments >/dev/null
printf 'script\n' > "$CUSTOM_C/Games/Custom Game/start.bat"
run_env custom-game program "$CUSTOM_C/Games/Custom Game/start.bat" >/dev/null
check "a script starts through cmd, called so brackets keep its quotes" \
  '[cmd.exe][/c][call][C:\Games\Custom Game\start.bat]' "$(launched_with)"
printf 'shortcut\n' > "$CUSTOM_C/Games/Custom Game/Game.lnk"
run_env custom-game program "$CUSTOM_C/Games/Custom Game/Game.lnk" >/dev/null
check "a shortcut is resolved by start" \
  '[start.exe][/wait][C:\Games\Custom Game\Game.lnk]' "$(launched_with)"

printf 'disc images\n'
new_fixture
# Games still ship as ISOs, and mounting one by hand to hunt for setup.exe is
# work the app can do.
check_true "mounts a disc image rather than handing it to Wine" \
  "$(grep -c 'run_iso_installer' "$FIXTURE_REPO/lib/steam.sh")"
check_true "recognises the usual image extensions" \
  "$(grep -c 'iso|\*.dmg|\*.img|\*.cdr' "$FIXTURE_REPO/lib/steam.sh")"
check_true "unmounts even when no installer is found" \
  "$(awk '/^run_iso_installer/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'detach_environment_disc')"
check_true "remembers a disc image for later launches" \
  "$(awk '/^run_iso_installer/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'remember_environment_disc')"
check_true "maps mounted media to Wine drive D" \
  "$(awk '/^mount_environment_disc/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'DOSDEVICES/d:')"
check_true "launch remounts the remembered disc" \
  "$(awk '/^  launch\)/,/^    ;;/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'mount_remembered_disc')"
check_true "direct game launch also remounts the disc" \
  "$(awk '/^play_game/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'mount_remembered_disc')"
plutil -replace 'GameBeyond Disc Image' -string '/tmp/game.iso' \
  "$ROOT/Environments/steam.app/Contents/Info.plist"
run disc eject >/dev/null
check "eject keeps the selected image" "/tmp/game.iso" \
  "$(plist_value 'GameBeyond Disc Image')"
run disc clear >/dev/null
check "clear forgets the selected image" "1" \
  "$(plist_value 'GameBeyond Disc Image' >/dev/null 2>&1 || echo 1)"
check_true "mount has a clear error when no image is selected" \
  "$(run disc mount | grep -c 'no CD/DVD image is selected')"

printf 'installer validation\n'
new_fixture
# An installer of your own starts from a folder inside the environment that
# mirrors its Mac folder, real folders holding links to the files, so one that
# unpacks beside itself or into a folder beside it lands in the environment,
# not in the Mac folder it was downloaded to.
mkdir -p "$ROOT/Downloads/Game Disc/Data/Maps"
printf 'MZ\n' > "$ROOT/Downloads/Game Disc/Setup.exe"
printf 'cab\n' > "$ROOT/Downloads/Game Disc/data1.cab"
printf 'map\n' > "$ROOT/Downloads/Game Disc/Data/Maps/one.map"
: > "$ROOT/Downloads/Game Disc/.DS_Store"
export GAMEBEYOND_TEST_LOG="$ROOT/installer.log"
export GAMEBEYOND_TEST_ARGV_LOG="$ROOT/installer.argv"
: > "$GAMEBEYOND_TEST_LOG"
run home-access off >/dev/null
INSTALLER_HOME="$ROOT/Environments/steam.app/Contents/drive_c/Games/steam"
link_folder() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" GAMEBEYOND_ENV="${2:-steam}" bash -c \
    'source "$1"; '"$1" _ "$FIXTURE_REPO/bin/gamebeyond"
}
mac_folder() { (cd "$ROOT/Downloads/Game Disc" && find . | sort | tr '\n' ' '); }
MAC_BEFORE=$(mac_folder)
check "names the folder after the environment" "steam" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"')"
check "links the installer and the files beside it, at any depth" "./Data/Maps/one.map ./Setup.exe ./data1.cab" \
  "$(cd "$INSTALLER_HOME" && find . -type l | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "a folder beside it is a real folder, not a link to the Mac's" "./Data ./Data/Maps" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 -type d | sort | tr '\n' ' ' | sed 's/ $//')"
check "files in it read through" "map" "$(cat "$INSTALLER_HOME/Data/Maps/one.map")"
check "leaves out dot-files" "0" "$([[ -e "$INSTALLER_HOME/.DS_Store" ]] && echo 1 || echo 0)"
# What an installer writes, into its folder or one beside it.
mkdir "$INSTALLER_HOME/Unpacked"
printf 'save\n' > "$INSTALLER_HOME/Data/Maps/two.map"
check "a file written into a folder beside it stays in the environment" "$MAC_BEFORE" "$(mac_folder)"
link_folder clear_installer_folder
check "afterwards the links go and what was unpacked stays" "./Data/Maps/two.map" \
  "$(cd "$INSTALLER_HOME" && find . -type f -o -type l | sort | tr '\n' ' ' | sed 's/ $//')"
check "an empty folder the installer made stays too" "1" \
  "$([[ -d "$INSTALLER_HOME/Unpacked" ]] && echo 1 || echo 0)"
check "and so does no record" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/SharedSupport/installer-folder" ]] && echo 1 || echo 0)"
check "the Mac folder is as it was" "$MAC_BEFORE" "$(mac_folder)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
# A patch runs in the game it patches: the game's own folders, empty ones
# such as Saves too, are not the mirror's to remove.
mkdir -p "$INSTALLER_HOME/Saves" "$ROOT/Patch"
printf 'game\n' > "$INSTALLER_HOME/game.exe"
printf 'MZ\n' > "$ROOT/Patch/Patch.exe"
check "a patch runs in the game's own folder" "steam" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Patch"')"
link_folder clear_installer_folder
check "and leaves the game's folders as they were, empty ones too" "./Saves ./game.exe" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
# A mirrored folder swapped for a link to one outside: what the record names
# there now is not the mirror's, though it has the same names.
link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' >/dev/null
mkdir -p "$ROOT/Outside/Maps"
ln -s "$ROOT/elsewhere" "$ROOT/Outside/Maps/one.map"
rm -rf "$INSTALLER_HOME/Data"
ln -s "$ROOT/Outside" "$INSTALLER_HOME/Data"
link_folder clear_installer_folder
check "cleanup does not follow a mirrored folder swapped for a link" "./Maps ./Maps/one.map" \
  "$(cd "$ROOT/Outside" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "and still clears the rest" "0" "$([[ -L "$INSTALLER_HOME/Setup.exe" ]] && echo 1 || echo 0)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games" "$ROOT/Outside"
# A build that fails partway leaves nothing: here a folder of the game's that
# cannot be written to, after two links and a folder of its own are made.
mkdir -p "$INSTALLER_HOME/Data/Maps" "$ROOT/Downloads/Game Disc/Extras"
printf 'read\n' > "$ROOT/Downloads/Game Disc/Extras/readme.txt"
chmod 555 "$INSTALLER_HOME/Data/Maps"
FAILED_LINK=$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' 2>&1)
check "a build that fails says so, last" "error: could not prepare a folder for the installer in steam" \
  "$(tail -1 <<<"$FAILED_LINK")"
check "and undoes what it made" "./Data ./Data/Maps" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | sort | tr '\n' ' ' | sed 's/ $//')"
check "with no record left" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/SharedSupport/installer-folder" ]] && echo 1 || echo 0)"
chmod 755 "$INSTALLER_HOME/Data/Maps"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games" "$ROOT/Downloads/Game Disc/Extras"
# A folder beside the installer that cannot be read is left out, not fatal.
mkdir -p "$ROOT/Downloads/Game Disc/Locked"
chmod 000 "$ROOT/Downloads/Game Disc/Locked"
check "an unreadable folder beside it does not stop the mirror" "steam" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"')"
check "and is left out" "0" "$([[ -e "$INSTALLER_HOME/Locked" ]] && echo 1 || echo 0)"
link_folder clear_installer_folder
chmod 755 "$ROOT/Downloads/Game Disc/Locked"
rmdir "$ROOT/Downloads/Game Disc/Locked"
# Too many entries: the files beside the installer only, said in one line.
LIMITED=$(GAMEBEYOND_TEST_MIRROR_LIMIT=3 link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' 2>&1)
check "a folder with too much in it is mirrored at its top only" "./Setup.exe ./data1.cab" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
check "and says so in one line" "1" "$(grep -c 'holds too much to mirror' <<<"$LIMITED")"
link_folder clear_installer_folder
# A home folder is too broad to walk at all.
mkdir -p "$ROOT/Home/Documents"
printf 'MZ\n' > "$ROOT/Home/Setup.exe"
printf 'private\n' > "$ROOT/Home/Documents/letter.txt"
HOME_LINK=$(HOME="$ROOT/Home" link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Home"' 2>&1)
check "an installer in the home folder gets only the files beside it" "./Setup.exe" \
  "$(cd "$INSTALLER_HOME" && find . -mindepth 1 | tr '\n' ' ' | sed 's/ $//')"
check "said in one line" "1" "$(grep -c 'holds too much to mirror' <<<"$HOME_LINK")"
link_folder clear_installer_folder
# Never into GameBeyond's data or an environment, wherever it is kept: an
# installer beside the folder holding them sees neither.
OUTER=$(mktemp -d)
TMPDIRS+=("$OUTER")
OUTER_DATA="$OUTER/Support/GameBeyond"
make_fixture "$OUTER_DATA"
printf 'MZ\n' > "$OUTER/Setup.exe"
mkdir -p "$OUTER/Kept"
GAMEBEYOND_ROOT="$OUTER_DATA" GAMEBEYOND_DATA="$OUTER_DATA" GAMEBEYOND_ENV=rockstar \
  "$FIXTURE_REPO/bin/gamebeyond" create >/dev/null 2>&1
GAMEBEYOND_ROOT="$OUTER_DATA" GAMEBEYOND_DATA="$OUTER_DATA" GAMEBEYOND_ENV=rockstar \
  "$FIXTURE_REPO/bin/gamebeyond" move-env "$OUTER/Kept" >/dev/null 2>&1
GAMEBEYOND_ROOT="$OUTER_DATA" GAMEBEYOND_DATA="$OUTER_DATA" bash -c \
  'source "$1"; link_installer_folder "$2"' _ "$FIXTURE_REPO/bin/gamebeyond" "$OUTER" >/dev/null 2>&1
check "the mirror leaves out GameBeyond's data and every environment" "./Kept ./Setup.exe ./Support" \
  "$(cd "$OUTER_DATA/Environments/steam.app/Contents/drive_c/Games/steam" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
# A self-extractor left its own setup.exe behind; the installer picked now is
# the one that must run, from a folder of its own.
mkdir -p "$INSTALLER_HOME"
printf 'old\n' > "$INSTALLER_HOME/setup.exe"
: > "$GAMEBEYOND_TEST_ARGV_LOG"
run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null
check "a leftover of the same name gets a folder of its own" \
  '[start][/d][C:\Games\steam 2][/wait][C:\Games\steam 2\Setup.exe]' "$(cat "$GAMEBEYOND_TEST_ARGV_LOG")"
check "which goes afterwards, leaving the leftover alone" "setup.exe" \
  "$(ls "$ROOT/Environments/steam.app/Contents/drive_c/Games/"*)"
rm -rf "$ROOT/Environments/steam.app/Contents/drive_c/Games"
: > "$GAMEBEYOND_TEST_LOG"
run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null
check_true "starts it from that folder, by its path there" \
  "$(grep -c 'start /d C:\\Games\\steam /wait C:\\Games\\steam\\Setup.exe' "$GAMEBEYOND_TEST_LOG")"
check "a setup program that unpacks nothing leaves no folder" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/drive_c/Games" ]] && echo 1 || echo 0)"
check "and nothing is written beside the installer" "$MAC_BEFORE" "$(mac_folder)"
INSTALL_STATUS=$(GAMEBEYOND_TEST_START_STATUS=3 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null; echo $?)
check "an installer that fails passes its exit status on" "3" "$INSTALL_STATUS"
# 3010 reaches Unix as its low byte, 194, as the fixture's exit does too.
INSTALL_STATUS=$(GAMEBEYOND_TEST_START_STATUS=3010 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null; echo $?)
check "one that only asks for a restart succeeds" "0" "$INSTALL_STATUS"
INSTALL_STATUS=$(GAMEBEYOND_TEST_START_STATUS=1641 run run-installer "$ROOT/Downloads/Game Disc/Setup.exe" >/dev/null; echo $?)
check "as does one that started a restart" "0" "$INSTALL_STATUS"
check "and its links still go" "0" \
  "$([[ -e "$ROOT/Environments/steam.app/Contents/drive_c/Games" ]] && echo 1 || echo 0)"
# A name Windows keeps for a device, or one too long to build paths under,
# still makes a folder.
run new-env 'Con' >/dev/null
check "a name Windows keeps for a device is changed" "Game Con" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' con)"
run new-env 'CONIN$' >/dev/null
run new-env 'Com0' >/dev/null
check "so is a console or port 0 name" "Game CONIN$ Game Com0" \
  "$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' conin) $(
     link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' com0)"
LONG_ID=$(run new-env "$(printf 'Longname%.0s' {1..40})" | tail -1)
LONG_FOLDER=$(link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Downloads/Game Disc"' "$LONG_ID")
check_true "a long name is shortened" "$(( ${#LONG_FOLDER} == 64 ))"
check_true "and the installer is there" \
  "$([[ -L "$ROOT/Environments/$LONG_ID.app/Contents/drive_c/Games/$LONG_FOLDER/Setup.exe" ]] && echo 1)"
# A folder such as Downloads holds thousands of files.
mkdir -p "$ROOT/Busy"
(cd "$ROOT/Busy" && for number in $(seq 3000); do : > "file$number"; done)
printf 'MZ\n' > "$ROOT/Busy/Setup.exe"
LINK_START=$(python3 -c 'import time; print(time.time())')
link_folder 'link_installer_folder "$GAMEBEYOND_ROOT/Busy"' >/dev/null
check_true "links a 3000-file folder in under two seconds" \
  "$(python3 -c 'import sys, time; print(1 if time.time() - float(sys.argv[1]) < 2 else 0)' "$LINK_START")"
link_folder clear_installer_folder
unset GAMEBEYOND_TEST_ARGV_LOG
unset GAMEBEYOND_TEST_LOG
new_fixture
# Handed anything that is not a readable file, Wine opens a file browser rather
# than reporting a problem: a stray window with no explanation.
check_true "rejects a missing installer" \
  "$(run run-installer /nope/missing.exe | grep -c 'error:')"
check_true "rejects a directory" "$(run run-installer "$ROOT" | grep -c 'error:')"
check_true "rejects an empty path" "$(run run-installer '' 2>&1 | grep -c 'error:')"
# A `while read` loop ends on a failing read, which clears the variables it was
# assigning; that emptied the installer path and produced exactly that window.
check_true "looks the installer up without a clearing read loop" \
  "$(grep -c 'read -r _ _ url file _ <' "$FIXTURE_REPO/lib/steam.sh")"

# A name of 0 is a name, not an empty one to replace with the id.
ZERO_WORK=$(mktemp -d)
TMPDIRS+=("$ZERO_WORK")
mkdir -p "$ZERO_WORK/source" "$ZERO_WORK/drive_c"
printf 'MZ\n' > "$ZERO_WORK/source/Setup.exe"
check "an environment named 0 gets a folder named 0" "0" \
  "$(/usr/bin/perl "$FIXTURE_REPO/lib/installer-folder.pl" "$ZERO_WORK/source" "$ZERO_WORK/drive_c/Games" \
       0 zero-id "$ZERO_WORK/record" "$ZERO_WORK/data" "$ZERO_WORK/environments" 100 2>/dev/null)"
check "a name with nothing usable still gets the id" "zero-id" \
  "$(/usr/bin/perl "$FIXTURE_REPO/lib/installer-folder.pl" "$ZERO_WORK/source" "$ZERO_WORK/drive_c/Games" \
       '???' zero-id "$ZERO_WORK/record" "$ZERO_WORK/data" "$ZERO_WORK/environments" 100 2>/dev/null)"

printf 'no legacy surface\n'
# The product rule is that GameBeyondEngine is the only engine. These assert the
# code for the others is gone, not merely unreachable from the UI: a dormant
# path is one a later change can wire back up by accident.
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

printf 'process checks\n'
new_fixture
# `ps | grep -q` under `pipefail` reports failure even on a match, because grep
# exits early and SIGPIPEs ps. That made steam_running answer "no" while Steam
# was plainly running, so `play` waited its full timeout and gave up.
cat > "$ROOT/pipefail-probe.sh" <<'PROBE'
#!/bin/bash
set -euo pipefail
check_piped() { ps -Ao args= | grep -q "launchd"; }
check_captured() {
  local processes
  processes=$(ps -Ao args=)
  grep -q "launchd" <<<"$processes"
}
check_piped && echo "piped=found" || echo "piped=missed"
check_captured && echo "captured=found" || echo "captured=missed"
PROBE
chmod +x "$ROOT/pipefail-probe.sh"
PROBE_OUT=$("$ROOT/pipefail-probe.sh")
check "the piped form is the trap this guards against" "piped=missed" \
  "$(grep -o 'piped=[a-z]*' <<<"$PROBE_OUT")"
check "the captured form used by steam_running is reliable" "captured=found" \
  "$(grep -o 'captured=[a-z]*' <<<"$PROBE_OUT")"
check_true "steam_running does not use a bare grep -q pipeline" \
  "$(awk '/^steam_running\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'processes=')"
# Windows paths are case-insensitive, and Steam started as steam.exe was
# reported as not running, so play waited three minutes and gave up.
STANDIN=$(command -v sleep)
(exec -a 'C:\Program Files (x86)\Steam\steam.exe -no-cef-sandbox' "$STANDIN" 30) &
LOWER_STEAM=$!
sleep 0.2
check "recognises Steam whatever the case of its file name" "running" \
  "$(bash -c 'source "$1"; steam_running && echo running || echo stopped' _ "$FIXTURE_REPO/bin/gamebeyond")"
kill "$LOWER_STEAM" 2>/dev/null || true
check "environment_running uses no grep pipeline either" "0" \
  "$(awk '/^environment_processes\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'grep')"
# Detection matches the whole command line, because missing a live Wine server
# would let an environment be deleted from under a running game. Killing is
# narrower: a path match alone would also hit a copy running into it.
check_true "restricts what it signals to Wine processes" \
  "$(awk '/^signal_unsupported_environment\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -c '\*wine\*')"

# A cleanup added later must not drop the lock's: an import while locked
# still releases it.
check_true "an exit cleanup added later keeps the lock's" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c \
       'source "$1"; lock_environment steam; open_d3dmetal_image /nonexistent.dmg 2>/dev/null; exit 0' \
       _ "$FIXTURE_REPO/bin/gamebeyond" >/dev/null 2>&1
     [[ ! -e "$ROOT/Environments/.steam.app.lock" ]] && echo 1)"
check "and only that one place sets the exit trap" "1" \
  "$(cat "$FIXTURE_REPO/bin/gamebeyond" "$FIXTURE_REPO"/lib/*.sh | grep -v '^[[:space:]]*#' | grep -c 'trap .* EXIT')"

check_true "a subshell's exit cleanup does not run the parent's, releasing its lock" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c \
       'source "$1"; lock_environment steam; mine() { :; }; ( on_exit mine ); [[ -e "$ENVIRONMENTS/.steam.app.lock" ]] && echo 1' \
       _ "$FIXTURE_REPO/bin/gamebeyond" 2>/dev/null)"
check_true "and one cleanup that dies skips no other" \
  "$(GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c \
       'source "$1"; root=$2; first() { : > "$root/first-ran"; }; failing() { die broken; }; on_exit first; on_exit failing' \
       _ "$FIXTURE_REPO/bin/gamebeyond" "$ROOT" >/dev/null 2>&1; [[ -e "$ROOT/first-ran" ]] && echo 1)"

# Printed as JSON by jq: a quote or a backslash in a path or a folder name
# keeps it one valid document.
ODD_NAME='He said "hi" \ there'
ODD_ROOT="$ROOT/$ODD_NAME"
mkdir -p "$ODD_ROOT/D3DMetal/$ODD_NAME/external" "$ODD_ROOT/D3DMetal/$ODD_NAME/wine"
: > "$ODD_ROOT/D3DMetal/$ODD_NAME/external/libd3dshared.dylib"
make_fixture "$ODD_ROOT" >/dev/null 2>&1
odd_json() { GAMEBEYOND_ROOT="$ODD_ROOT" GAMEBEYOND_DATA="$ODD_ROOT" "$FIXTURE_REPO/bin/gamebeyond" "$1" --json; }
check "status --json stays valid with a quote and a backslash" "$ODD_ROOT|$ODD_NAME" \
  "$(odd_json status | /usr/bin/jq -er '.dataRoot + "|" + .d3dmetalAvailable')"
check "doctor --json too" "$ODD_NAME" "$(odd_json doctor | /usr/bin/jq -er '.d3dmetal')"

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

printf 'removing everything\n'
new_fixture
check_true "refuses without --yes" "$(run remove-all | grep -c 'confirm with: gamebeyond remove-all --yes')"
check_true "and removes nothing" "$([[ -d "$ROOT/Environments/steam.app" ]] && echo 1)"
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/wineserver.pid"
"$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
  --serve >/dev/null 2>&1 &
for _ in {1..40}; do
  [[ -s "$GAMEBEYOND_TEST_SERVER_PID" ]] && break
  sleep 0.05
done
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
printf '#!/bin/sh\n[ -e "%s" ] || kill -TERM "$(cat "%s")" 2>/dev/null\nexec /usr/sbin/lsof "$@"\n' \
  "$ROOT/Environments/a-game.app" "$ROOT/remove-all.pid" > "$KILL_STUBS/lsof"
# among the rest: as it starts on the data folder's own files
printf '#!/bin/sh\ncase "$2" in */zz-kill) kill -TERM "$(cat "%s")" ;; esac\nexit 0\n' \
  "$ROOT/remove-all.pid" > "$KILL_STUBS/hdiutil"
chmod +x "$KILL_STUBS/lsof" "$KILL_STUBS/hdiutil"
cancelled_remove_all() {
  PATH="$KILL_STUBS:$PATH" GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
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
/bin/rm "$KILL_STUBS/lsof"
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

# The renderer tool against real payloads: every harness case but the 81-pair
# matrix, which takes another twenty minutes (GAMEBEYOND_TEST_MATRIX=1 adds it).
printf 'renderer tool harness\n'
ARTIFACT=${GAMEBEYOND_TEST_ARTIFACT:-$(ls -d "$FIXTURE_REPO"/engine/artifacts/gamebeyond-engine-* 2>/dev/null | tail -n 1)}
if [[ -n "$ARTIFACT" && -d "$ARTIFACT/share/gamebeyond/renderers" ]]; then
  HARNESS_CASES=(f1_newline f1_crafted f2_copy f3_readonly f3_disk f3_signal f4_overlap a3_refuse a4_unknown
    a1_lock a5_leftovers slash lock_edges receipt_shapes schema f5_hash)
  [[ -z "${GAMEBEYOND_TEST_MATRIX:-}" ]] || HARNESS_CASES+=(matrix)
  HARNESS_OUTPUT=$("$FIXTURE_REPO/tests/renderer-tool/run.sh" "$ARTIFACT" new "${HARNESS_CASES[@]}" 2>&1)
  harness_line=$(grep -E '^new: [0-9]+ pass, [0-9]+ fail$' <<<"$HARNESS_OUTPUT")
  if [[ -n "$harness_line" ]]; then
    harness_passed=${harness_line#new: }
    harness_failed=${harness_line#*pass, }
    passed=$((passed + ${harness_passed%% *}))
    failed=$((failed + ${harness_failed%% *}))
    grep '^  FAIL' <<<"$HARNESS_OUTPUT"
    printf '  %s\n' "$harness_line"
  else
    fail "the renderer tool harness did not finish: $(tail -n 1 <<<"$HARNESS_OUTPUT")"
  fi
else
  printf '  skipped: no engine artifact in engine/artifacts (or set GAMEBEYOND_TEST_ARTIFACT)\n'
fi

for suite in GameBeyondCoreTests GameBeyondKitTests; do
  printf '%s (swift)\n' "$suite"
  if SWIFT_OUTPUT=$(cd "$FIXTURE_REPO/app" && swift run -c release "$suite" 2>&1); then
    swift_line=$(grep -E '^[0-9]+ passed' <<<"$SWIFT_OUTPUT")
    passed=$((passed + ${swift_line%% *}))
    printf '  %s\n' "$swift_line"
  else
    grep -E '^  FAIL|^[0-9]+ passed' <<<"$SWIFT_OUTPUT"
    failed=$((failed + 1))
  fi
done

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
  "$(run doctor --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["gameBeyondEngine"])')"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[[ "$failed" -eq 0 ]]
