#!/bin/bash
# What counts as running, what stop stops, and the process checks behind them.

source "${BASH_SOURCE[0]%/*}/../case.sh"

printf 'stop before delete\n'
new_fixture
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/wineserver.pid"
export GAMEBEYOND_TEST_LOG="$ROOT/stop.log"
"$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver" \
  --serve >/dev/null 2>&1 &
wait_until 2 test -s "$GAMEBEYOND_TEST_SERVER_PID"
SERVER_PID=$(cat "$GAMEBEYOND_TEST_SERVER_PID")
check "sees the environment's own Wine server" "true" "$(status_field running)"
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
wait_until 2 runs_program "$ORPHAN_PID" "$STANDIN"
check "an orphan without its Wine server still counts as running" "true" \
  "$(status_field running)"
# found by asking the kernel through the Swift half, with lsof only behind it
mkdir -p "$ROOT/no-lsof"
printf '#!/bin/sh\nexit 1\n' > "$ROOT/no-lsof/lsof"
chmod +x "$ROOT/no-lsof/lsof"
check "and is found without lsof" "true|true" \
  "$(PATH="$ROOT/no-lsof:$PATH" status_field running)|$(PATH="$ROOT/no-lsof:$PATH" run environments | grep -c '^steam|Steam|running|' | sed 's/^1$/true/')"
check "and by lsof when the Swift half cannot run" "true" \
  "$(GAMEBEYOND_SWIFT=/usr/bin/false status_field running)"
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
wait_until 2 runs_program "$OUTSIDER_PID" "$ROOT/standin"
run stop >/dev/null
check_true "stop leaves a process that only sits in the environment alone" \
  "$(kill -0 "$OUTSIDER_PID" 2>/dev/null && echo 1 || echo 0)"
kill -9 "$OUTSIDER_PID" 2>/dev/null || true
# The app maps Steam's icon out of the prefix to draw it; that is not Wine.
cp "$ROOT/standin" "$ROOT/Environments/steam.app/Contents/drive_c/icon-standin"
"$ROOT/Environments/steam.app/Contents/drive_c/icon-standin" >/dev/null 2>&1 &
VIEWER_PID=$!
wait_until 2 runs_program "$VIEWER_PID" icon-standin
check "a process mapping a file from the prefix is not a running environment" "false" \
  "$(status_field running)"
kill -9 "$VIEWER_PID" 2>/dev/null || true
"$STANDIN" >/dev/null 2>&1 &
ORPHAN_PID=$!
wait_until 2 runs_program "$ORPHAN_PID" "$STANDIN"
check_true "the listing marks an environment with an orphan as running" \
  "$(run environments | grep -c '^steam|Steam|running|')"
kill -9 "$ORPHAN_PID" 2>/dev/null
wait "$ORPHAN_PID" 2>/dev/null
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
wait_until 2 runs_program "$ORPHAN_PID" "$MOVED_ENGINE/standin"
check "a moved environment with a non-ASCII path lists as running" "steam|running steam2|stopped" \
  "$(LC_ALL=C run environments | awk -F'|' '/^steam/ {printf "%s%s|%s", sep, $1, $3; sep=" "}')"
check "and its status says so" "true" "$(LC_ALL=C status_field running)"
check "the other is not running" "false" \
  "$(LC_ALL=C GAMEBEYOND_ENV=steam2 status_field running)"
kill -9 "$ORPHAN_PID" 2>/dev/null
wait "$ORPHAN_PID" 2>/dev/null
cp "$ROOT/standin" "$ROOT/Environments/steam2.app/Contents/SharedSupport/gamebeyond-engine/bin/standin"
"$ROOT/Environments/steam2.app/Contents/SharedSupport/gamebeyond-engine/bin/standin" >/dev/null 2>&1 &
ORPHAN_PID=$!
wait_until 2 runs_program "$ORPHAN_PID" standin
check "nor the other way round" "steam|stopped steam2|running" \
  "$(LC_ALL=C run environments | awk -F'|' '/^steam/ {printf "%s%s|%s", sep, $1, $3; sep=" "}')"
kill -9 "$ORPHAN_PID" 2>/dev/null || true
# A Wine server is found by its command line, which only ps shows; started
# by its resolved path, the one with the non-ASCII folder in it.
export GAMEBEYOND_TEST_SERVER_PID="$ROOT/moved-server.pid"
"$(cd "$MOVED_ENGINE" && pwd -P)/wineserver" --serve >/dev/null 2>&1 &
wait_until 2 test -s "$GAMEBEYOND_TEST_SERVER_PID"
check "a Wine server on a non-ASCII path counts as running" "true" "$(LC_ALL=C status_field running)"
LC_ALL=C run stop >/dev/null
check "and stop finds it" "false" "$(LC_ALL=C status_field running)"
unset GAMEBEYOND_TEST_SERVER_PID
# Quitting with nothing running must not pay for starting the engine.
new_fixture
STOP_START=$(date +%s)
run stop >/dev/null
check_true "stopping an idle environment is immediate" \
  "$(( $(date +%s) - STOP_START < 4 ? 1 : 0 ))"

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
wait_until 2 runs_program "$LOWER_STEAM" "$STANDIN"
check "recognises Steam whatever the case of its file name" "running" \
  "$(bash -c 'source "$1"; steam_running && echo running || echo stopped' _ "$FIXTURE_REPO/bin/gamebeyond")"
# status reads the process list once for both its checks
check "and so does status, from the one process list it reads" "true|false" \
  "$(status_field steamRunning)|$(status_field running)"
kill "$LOWER_STEAM" 2>/dev/null || true
wait "$LOWER_STEAM" 2>/dev/null
# the Wine desktop names Steam.exe in its arguments without Steam running
(exec -a 'C:\windows\explorer.exe /desktop=GameBeyond,1280x800 "C:\Program Files (x86)\Steam\Steam.exe"' "$STANDIN" 30) &
DESKTOP_ONLY=$!
wait_until 2 runs_program "$DESKTOP_ONLY" "$STANDIN"
check "a desktop naming Steam is not Steam running" "false" "$(status_field steamRunning)"
kill "$DESKTOP_ONLY" 2>/dev/null; wait "$DESKTOP_ONLY" 2>/dev/null
# a process list that cannot be read is no reason to fail the status
mkdir -p "$ROOT/failing-ps"
printf '#!/bin/sh\nexit 1\n' > "$ROOT/failing-ps/ps"
chmod +x "$ROOT/failing-ps/ps"
check "status answers when ps fails" "false|false" \
  "$(PATH="$ROOT/failing-ps:$PATH" run status --json | jq -r '"\(.running)|\(.steamRunning)"')"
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
