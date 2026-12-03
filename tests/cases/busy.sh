#!/bin/bash
# Nothing starts or changes an environment another command holds.

source "${BASH_SOURCE[0]%/*}/../case.sh"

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
