#!/usr/bin/env bash
# M4 runtime validation.
#
# Proves the packaged engine runs Windows code: a fresh prefix from wineboot,
# a 32-bit and a 64-bit console PE run to completion through the new-WoW64
# path, a GUI PE that opens a real window under winemac.drv and closes itself,
# and a clean wineserver shutdown with no process left behind.
#
#   scripts/smoke-test.sh [artifact-dir] [options]
#
#     --build-only   compile and check the test PEs only; no prefix, no window
#     --no-gui       run everything except the GUI PEs
#     --keep         keep the scratch prefix instead of deleting it
#
# The test PEs are built here, from tests/pe/*.c, with the pinned llvm-mingw
# toolchain — nothing downloaded, nothing opaque. The scratch prefix lives in
# .build/runtime/ under a name unique to this run, so concurrent or repeated
# runs never share state, and is removed only after its path has been checked.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)

RED=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
fail=0
ok()   { printf '  %sok%s   %s\n' "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1"; fail=$((fail+1)); }
skip() { printf '  %s--%s   %s\n' "$DIM" "$OFF" "$1"; }
note() { printf '  %s..%s   %s\n' "$DIM" "$OFF" "$1"; }
die()  { printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$1" >&2; exit 2; }

BUILD_ONLY=0; RUN_GUI=1; KEEP=0; ART=""
while [ $# -gt 0 ]; do
  case "$1" in
    --build-only) BUILD_ONLY=1 ;;
    --no-gui)     RUN_GUI=0 ;;
    --keep)       KEEP=1 ;;
    -h|--help)    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)           die "unknown option $1" ;;
    *)            ART=$1 ;;
  esac
  shift
done

PE_BIN="$ROOT/.build/pe-bin"
RUNTIME="$ROOT/.build/runtime"
SRC="$ROOT/tests/pe"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
LOGDIR="$ROOT/.build/logs/smoke/$RUN_ID"
PE_OUT="$RUNTIME/pe-$RUN_ID"
PREFIX="$RUNTIME/gbe-smoke-$RUN_ID"
MARKER=".gbe-smoke-prefix"
start_time=$(date +%s)

# ---------------------------------------------------------------- the engine

if [ -z "$ART" ]; then
  version=$(tr -d '[:space:]' <"$ROOT/VERSION" 2>/dev/null)
  ART="$ROOT/artifacts/gamebeyond-engine-$version"
  [ -d "$ART" ] || die "current artifact is missing: artifacts/gamebeyond-engine-$version — run: make build-wine"
fi
ART=$(cd "$ART" 2>/dev/null && pwd -P) || die "no such artifact directory"
[ -x "$ART/bin/wine" ]       || die "$ART/bin/wine is missing or not executable"
[ -x "$ART/bin/wineserver" ] || die "$ART/bin/wineserver is missing or not executable"
[ -f "$ART/bin/engine-env.sh" ] || die "$ART/bin/engine-env.sh is missing"

mkdir -p "$LOGDIR" || die "cannot create $LOGDIR"

echo "GameBeyond Engine — runtime smoke test"
echo "  artifact  ${ART#$ROOT/}"
echo "  logs      ${LOGDIR#$ROOT/}"

# Every wine invocation goes through this: it runs from / with an environment
# built only from the artifact's own shim, which is how a caller outside the
# artifact directory has to reach it. Nothing of this shell's state leaks in
# beyond HOME/PATH/TMPDIR, so the shim is genuinely under test.
#
#   engine <timeout-seconds> <log> <command...>
engine() {
  local secs=$1 log=$2; shift 2
  local pid rc waited=0
  (
    cd / || exit 127
    # shellcheck disable=SC1090
    . "$ART/bin/engine-env.sh" || exit 127
    export WINEPREFIX="$PREFIX"
    export WINEDEBUG="${SMOKE_WINEDEBUG:-err+all,fixme-all}"
    export WINEDLLOVERRIDES="mscoree,mshtml="
    exec "$@"
  ) >"$log" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$secs" ]; then
      kill -TERM "$pid" 2>/dev/null
      sleep 2
      kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      echo "smoke-test: timed out after ${secs}s" >>"$log"
      return 124
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$pid"; rc=$?
  return $rc
}

# Wine is chatty. These are the diagnostics this engine emits on a healthy
# fresh prefix — each one verified harmless at M4 — and anything else at err
# level is surfaced rather than swallowed.
BENIGN='ole:(StdMarshalImpl_MarshalInterface|CoMarshalInterface|apartment_get_local_server_stream|start_rpcss)|setupapi:do_file_copyW Unsupported style|setupapi:SetupDiInstallDevice .*winebth|ntoskrnl:ZwLoadDriver .*winebth|winebth'
FATAL='wine: (cannot|could not|failed|Unhandled)|Assertion failed|^wineserver: |err:seh:|Segmentation fault|Bus error|Abort trap'

# classify_log <label> <log> — fails on a fatal line, reports the rest
classify_log() {
  local label=$1 log=$2 hits unexpected
  hits=$(grep -nE "$FATAL" "$log" 2>/dev/null | head -5)
  if [ -n "$hits" ]; then
    bad "$label: fatal wine diagnostic"
    echo "$hits" | sed 's/^/       /'
    return 1
  fi
  unexpected=$(grep -E ':err:|:warn:' "$log" 2>/dev/null | grep -vE "$BENIGN" | head -5)
  if [ -n "$unexpected" ]; then
    note "$label: unrecognised diagnostics (not fatal, recorded):"
    echo "$unexpected" | sed 's/^/       /'
  else
    ok "$label: only known-benign wine diagnostics"
  fi
  return 0
}

# --------------------------------------------------------------- the test PEs

echo
echo "test PEs (built here from tests/pe, pinned llvm-mingw)"
for f in "$SRC/console.c" "$SRC/gui.c" "$SRC/largeblock.c" "$SRC/inseng.c"; do
  [ -f "$f" ] || die "${f#$ROOT/} is missing"
done
[ -d "$PE_BIN" ] || die ".build/pe-bin is missing — run: make deps"
for cc in i686-w64-mingw32-clang x86_64-w64-mingw32-clang; do
  [ -x "$PE_BIN/$cc" ] || die "$cc missing from .build/pe-bin — run: make deps"
done
# the drivers are symlinks into toolchains/llvm-mingw-<pin>; say which pin
pin=$(basename "$(dirname "$(dirname "$(readlink "$PE_BIN/x86_64-w64-mingw32-clang")")")")
ok "toolchain $pin"

# per-run, so two runs never race over the same output directory
mkdir -p "$PE_OUT" || die "cannot create $PE_OUT"
remove_pe_out() {
  case "$PE_OUT" in
    "$RUNTIME"/pe-*)
      rm -f -- "$PE_OUT/console32.exe" "$PE_OUT/console64.exe" \
        "$PE_OUT/gui32.exe" "$PE_OUT/gui64.exe" "$PE_OUT/largeblock32.exe" "$PE_OUT/inseng32.exe"
      rmdir "$PE_OUT" 2>/dev/null || return 1 ;;
    *) return 1 ;;
  esac
}
trap 'remove_pe_out' EXIT

# build <name> <cc> <source> <extra-flags...>
build_pe() {
  local name=$1 cc=$2 src=$3; shift 3
  # --no-insert-timestamp: lld stamps the PE header with the current time, and
  # a build that differs by the clock is not a build we can pin.
  if ! "$PE_BIN/$cc" -O2 -Wall -Wl,--no-insert-timestamp -o "$PE_OUT/$name" \
       "$src" "$@" >"$LOGDIR/build-$name.log" 2>&1; then
    bad "$name failed to build"
    sed 's/^/       /' "$LOGDIR/build-$name.log" | head -10
    return 1
  fi
  return 0
}

pe_ok=1
build_pe console32.exe i686-w64-mingw32-clang   "$SRC/console.c" || pe_ok=0
build_pe console64.exe x86_64-w64-mingw32-clang "$SRC/console.c" || pe_ok=0
build_pe gui32.exe i686-w64-mingw32-clang   "$SRC/gui.c" -mwindows -luser32 -lgdi32 || pe_ok=0
build_pe largeblock32.exe i686-w64-mingw32-clang "$SRC/largeblock.c" -Wl,--large-address-aware || pe_ok=0
build_pe inseng32.exe i686-w64-mingw32-clang "$SRC/inseng.c" -lole32 -luuid || pe_ok=0
build_pe gui64.exe x86_64-w64-mingw32-clang "$SRC/gui.c" -mwindows -luser32 -lgdi32 || pe_ok=0
[ "$pe_ok" -eq 1 ] || die "the test PEs did not build"

for spec in "console32.exe:PE32 executable (console) Intel 80386" \
            "console64.exe:PE32+ executable (console) x86-64" \
            "gui32.exe:PE32 executable (GUI) Intel 80386" \
            "gui64.exe:PE32+ executable (GUI) x86-64"; do
  name=${spec%%:*}; want=${spec#*:}
  desc=$(file -b "$PE_OUT/$name")
  case "$desc" in
    "$want"*) ok "$name — $want" ;;
    *) bad "$name is '$desc', expected '$want'" ;;
  esac
done

# a rebuild has to land on the same bytes, or "reproducible" is a wish
rebuild="$LOGDIR/rebuild"
mkdir -p "$rebuild"
if "$PE_BIN/x86_64-w64-mingw32-clang" -O2 -Wall -Wl,--no-insert-timestamp \
     -o "$rebuild/console64.exe" "$SRC/console.c" >"$LOGDIR/rebuild.log" 2>&1; then
  a=$(shasum -a 256 "$PE_OUT/console64.exe" | cut -d' ' -f1)
  b=$(shasum -a 256 "$rebuild/console64.exe" | cut -d' ' -f1)
  [ "$a" = "$b" ] && ok "rebuilding console64.exe reproduces the same bytes ($(echo "$a" | cut -c1-16)...)" \
                  || bad "console64.exe is not reproducible: $a vs $b"
else
  bad "reproducibility rebuild failed"
fi
rm -f -- "$rebuild/console64.exe"
rmdir "$rebuild" 2>/dev/null || bad "could not remove the per-run reproducibility directory"
shasum -a 256 "$PE_OUT"/*.exe > "$LOGDIR/pe-sha256.txt"
sed 's/^/       /' "$LOGDIR/pe-sha256.txt"

if [ "$BUILD_ONLY" -eq 1 ]; then
  echo
  echo "summary"
  echo "  --build-only: no prefix created, no window opened"
  [ "$KEEP" -eq 1 ] && printf '  kept %s\n' "${PE_OUT#$ROOT/}" || remove_pe_out
  [ "$fail" -gt 0 ] && { printf '  %d failure(s)\n' "$fail"; exit 1; }
  echo "  all checks passed"
  exit 0
fi

# ------------------------------------------------------------ the environment

echo
echo "environment"
# M4's gate names CrossOver specifically; other wine processes on the machine
# are not part of the criterion but are worth stating, because the orphan check
# below has to distinguish them from ours.
cx=$(ps -Ao pid,comm | grep -i 'CrossOver' | grep -v grep)
if [ -z "$cx" ]; then
  ok "no CrossOver process is running"
else
  bad "CrossOver is running — the smoke test requires it stopped:"
  echo "$cx" | sed 's/^/       /'
fi
foreign=$(ps -Ao pid,comm | grep -icE 'winedevice|wineserver|\.exe' | tr -d ' ')
[ "$foreign" = "0" ] && note "no other wine process on this machine" \
                     || note "$foreign unrelated wine process(es) already running; the orphan check below is scoped to our prefix by inode, so they do not interfere"

# M3 left the environment contract proven only for the Vulkan probe, and the
# shim resolves the artifact from its own path — so test it the way a caller
# outside the artifact has to use it: absolute path, foreign cwd, and each
# shell the launcher might use. sh and zsh take the $0 branch, bash the
# BASH_SOURCE one.
for sh in /bin/bash /bin/sh /bin/zsh; do
  [ -x "$sh" ] || continue
  vals=$(cd / && "$sh" -c '. "$1/bin/engine-env.sh"; printf "%s\n%s\n%s\n" \
           "$DYLD_LIBRARY_PATH" "$VK_DRIVER_FILES" "$GST_PLUGIN_SYSTEM_PATH"' \
           "$sh" "$ART" 2>/dev/null)
  dyld=$(echo "$vals" | sed -n 1p)
  vk=$(echo "$vals" | sed -n 2p)
  gst=$(echo "$vals" | sed -n 3p)
  bad_shim=""
  case "$dyld" in "$ART/lib"|"$ART/lib:"*) ;; *) bad_shim="DYLD_LIBRARY_PATH=$dyld" ;; esac
  [ "$vk" = "$ART/share/vulkan/icd.d/MoltenVK_icd.json" ] || bad_shim="$bad_shim VK_DRIVER_FILES=$vk"
  [ "$gst" = "$ART/lib/gstreamer-1.0" ] || bad_shim="$bad_shim GST_PLUGIN_SYSTEM_PATH=$gst"
  if [ -z "$bad_shim" ]; then
    ok "engine-env.sh resolves the artifact under ${sh##*/}, sourced by absolute path from /"
  else
    bad "engine-env.sh under ${sh##*/}:$bad_shim"
  fi
done
gst_plugins=$(find "$ART/lib/gstreamer-1.0" -name '*.dylib' 2>/dev/null | wc -l | tr -d ' ')
[ "${gst_plugins:-0}" -gt 0 ] \
  && ok "GST_PLUGIN_SYSTEM_PATH points at $gst_plugins plugins (loaded on demand; no media playback is exercised here)" \
  || bad "the shim's GStreamer plugin directory holds no plugins"

free_gb=$(df -g "$ROOT" | awk 'NR==2 {print $4}')
[ "${free_gb:-0}" -ge 15 ] && ok "${free_gb} GB free on the volume holding the repository" \
                           || bad "only ${free_gb} GB free; the run needs headroom"

# ------------------------------------------------------------- the prefix

# safe_remove_prefix <path> — deletes only a path this run created. Prints its
# reason and returns non-zero when it refuses; the caller decides whether a
# refusal is a failure or, in the guard's own test below, the expected answer.
safe_remove_prefix() {
  local p=$1
  case "$p" in
    "$RUNTIME"/gbe-smoke-*) ;;
    *) echo "not a scratch prefix under .build/runtime"; return 1 ;;
  esac
  [ -L "$p" ] && { echo "it is a symlink"; return 1; }
  [ -e "$p" ] || return 0
  [ -d "$p" ] || { echo "not a directory"; return 1; }
  [ -f "$p/$MARKER" ] || { echo "no $MARKER file, so this run did not create it"; return 1; }
  rm -rf -- "$p"
  [ -e "$p" ] && { echo "the directory survived rm -rf"; return 1; }
  return 0
}

echo
echo "scratch prefix"
mkdir -p "$RUNTIME" || die "cannot create $RUNTIME"
[ -e "$PREFIX" ] && die "$PREFIX already exists"
mkdir "$PREFIX" || die "cannot create $PREFIX"
printf 'created by scripts/smoke-test.sh run %s\n' "$RUN_ID" > "$PREFIX/$MARKER"
ok "fresh prefix ${PREFIX#$ROOT/}"

# The wineserver's per-prefix directory is derived from the prefix's device and
# inode, exactly as server/request.c does it. Deriving it here gives the orphan
# check a handle that belongs to this prefix and to nothing else on the machine.
eval "$(stat -f 'pfx_dev=%d pfx_ino=%i' "$PREFIX")"
SERVERDIR=$(printf '/tmp/.wine-%s/server-%x-%x' "$(id -u)" "$pfx_dev" "$pfx_ino")
note "wineserver directory $SERVERDIR"

cleanup() {
  if [ "$KEEP" -eq 1 ]; then
    printf '  %s..%s   kept %s\n' "$DIM" "$OFF" "$PREFIX"
    return
  fi
  safe_remove_prefix "$PREFIX" >/dev/null 2>&1
  remove_pe_out
}
trap 'cleanup' EXIT

# --------------------------------------------------------------- wineboot

echo
echo "wineboot"
boot_start=$(date +%s)
engine 180 "$LOGDIR/wineboot.log" "$ART/bin/wine" wineboot --init
rc=$?
boot_secs=$(( $(date +%s) - boot_start ))
if [ "$rc" -eq 0 ]; then
  ok "wineboot --init exited 0 in ${boot_secs}s"
else
  bad "wineboot --init exited $rc"
  tail -10 "$LOGDIR/wineboot.log" | sed 's/^/       /'
fi
[ -d "$PREFIX/drive_c/windows/system32" ] && ok "prefix has drive_c/windows/system32" \
                                           || bad "prefix has no drive_c/windows/system32"
# the prefix must be a WoW64 one: 32-bit system directory present, and no
# i386 unix loader anywhere near it
[ -d "$PREFIX/drive_c/windows/syswow64" ] && ok "prefix has drive_c/windows/syswow64 (WoW64 layout)" \
                                          || bad "prefix has no syswow64 directory"
# Identity: the profile directory wineboot created under the shim's WINEUSERNAME.
# A users/crossover here means the engine still carries CodeWeavers' hardcoded
# name (patches/wine-11.0-drop-hardcoded-username.patch is missing or stale).
if [ -d "$PREFIX/drive_c/users/crossover" ]; then
  bad "prefix has drive_c/users/crossover — CrossOver's hardcoded user name is still in the engine"
elif [ -d "$PREFIX/drive_c/users/gamebeyond" ]; then
  ok "prefix profile is drive_c/users/gamebeyond"
else
  bad "prefix has no drive_c/users/gamebeyond: $(ls "$PREFIX/drive_c/users" 2>/dev/null | tr '\n' ' ')"
fi
classify_log "wineboot" "$LOGDIR/wineboot.log"

# ---------------------------------------------------------- console PEs

# expect_lines <label> <log> <expected-file> — the "gbe:" lines, verbatim
expect_lines() {
  local label=$1 log=$2 want=$3
  # the PE writes through msvcrt in text mode, so every line arrives CRLF
  grep '^gbe: ' "$log" | tr -d '\r' > "$log.gbe"
  if diff -u "$want" "$log.gbe" > "$log.diff" 2>&1; then
    ok "$label: stdout matches the expected transcript exactly"
  else
    bad "$label: stdout differs from the expected transcript"
    sed 's/^/       /' "$log.diff" | head -20
  fi
}

console_expect() {  # <bits> <wow64-yes-or-no>
  cat <<EOF
gbe: start
gbe: pointer-bits $1
gbe: module-name-ok
gbe: sysinfo-ok
gbe: wow64 $2
gbe: osversion-ok
gbe: heap-ok
gbe: file-io-ok
gbe: registry-ok
gbe: done
EOF
}

echo
echo "console PEs"
for spec in "console64.exe:64:no" "console32.exe:32:yes"; do
  exe=$(echo "$spec" | cut -d: -f1)
  bits=$(echo "$spec" | cut -d: -f2)
  wow=$(echo "$spec" | cut -d: -f3)
  log="$LOGDIR/${exe%.exe}.log"
  engine 120 "$log" "$ART/bin/wine" "$PE_OUT/$exe"
  rc=$?
  if [ "$rc" -eq 42 ]; then
    ok "$exe ran to completion and exited 42 (its sentinel)"
  else
    bad "$exe exited $rc, expected 42"
    tail -10 "$log" | sed 's/^/       /'
  fi
  console_expect "$bits" "$wow" > "$log.expected"
  expect_lines "$exe" "$log" "$log.expected"
  classify_log "$exe" "$log"
  grep '^info: ' "$log" | tr -d '\r' | sed 's/^/       /'
done

# ------------------------------------------------------------------ GUI PE

gui_expect() {  # <bits>
  cat <<EOF
gbe: start
gbe: pointer-bits $1
gbe: display-driver-ok
gbe: wm-create
gbe: window-created
gbe: wm-paint
gbe: window-visible
gbe: self-close
gbe: wm-destroy
gbe: window-closed
gbe: done
EOF
}

echo
echo "GUI PE (winemac.drv)"
if [ "$RUN_GUI" -eq 0 ]; then
  skip "--no-gui: not run"
else
  for spec in "gui64.exe:64" "gui32.exe:32"; do
    exe=${spec%%:*}; bits=${spec##*:}
    log="$LOGDIR/${exe%.exe}.log"
    guilog="$LOGDIR/${exe%.exe}-window.log"
    # +loaddll turns "did it use winemac.drv" from an assumption into a record
    SMOKE_WINEDEBUG="err+all,fixme-all,+loaddll" \
      engine 90 "$log" "$ART/bin/wine" "$PE_OUT/$exe" "$(cd "$LOGDIR" && pwd -P)/$(basename "$guilog")"
    rc=$?
    if [ "$rc" -eq 43 ]; then
      ok "$exe opened a window, painted it, closed itself and exited 43"
    elif [ "$rc" -eq 124 ]; then
      bad "$exe did not terminate — its own watchdog should have closed it"
    else
      bad "$exe exited $rc, expected 43"
      grep -v ':trace:' "$log" | tail -10 | sed 's/^/       /'
    fi
    gui_expect "$bits" > "$log.expected"
    # the in-process log file is written by the PE itself; assert on it, since
    # a GUI-subsystem PE is not guaranteed to keep a usable stdout
    if [ -f "$guilog" ]; then
      expect_lines "$exe (window log)" "$guilog" "$log.expected"
      grep '^info: ' "$guilog" | tr -d '\r' | sed 's/^/       /'
    else
      bad "$exe wrote no window log"
    fi
    if grep -q 'loaddll.*winemac\.drv' "$log"; then
      ok "$exe loaded winemac.drv: $(grep -m1 -o 'Loaded L"[^"]*winemac\.drv"[^ ]* .*' "$log" | cut -c1-80)"
    else
      bad "$exe did not load winemac.drv — the window came from some other driver"
    fi
    grep -v ':trace:' "$log" > "$log.nontrace"
    classify_log "$exe" "$log.nontrace"
  done
fi

# ------------------------------------------------------ 32-bit 2 GB block

echo
echo "32-bit address space"
engine 60 "$LOGDIR/largeblock32.log" "$ART/bin/wine" "$PE_OUT/largeblock32.exe"
rc=$?
if [ "$rc" -eq 42 ]; then
  ok "largeblock32.exe: no single 2 GB block for a large-address-aware program"
else
  bad "largeblock32.exe exited $rc: a 2 GB block was reserved (FreeArc installers hang on it)"
  grep '^gbe: ' "$LOGDIR/largeblock32.log" | tr -d '\r' | sed 's/^/       /'
fi

# ------------------------------------------------- the install engine

echo
echo "install engine (inseng)"
# Microsoft's DirectX setup downloads its files through inseng.dll
engine 60 "$LOGDIR/inseng32.log" "$ART/bin/wine" "$PE_OUT/inseng32.exe"
rc=$?
if [ "$rc" -eq 42 ]; then
  ok "inseng32.exe: callback registered, CIF loaded, component downloaded"
else
  bad "inseng32.exe exited $rc: DirectX setup would end in \"An internal system error occurred\""
  grep '^gbe: ' "$LOGDIR/inseng32.log" | tr -d '\r' | sed 's/^/       /'
fi

# ----------------------------------------------------------- links in C:

echo
echo "links in C:"
# GameBeyond hands an installer its files as links in C:\Games; Windows
# deleting or moving one must leave the Mac file it points to alone
link_src="$LOGDIR/link-targets"
link_dir="$PREFIX/drive_c/linktest"
rm -rf "$link_src" "$link_dir"; mkdir -p "$link_src" "$link_dir"
echo keep > "$link_src/deleted.bin"; echo keep > "$link_src/moved.bin"
ln -s "$link_src/deleted.bin" "$link_dir/deleted.bin"
ln -s "$link_src/moved.bin" "$link_dir/moved.bin"
engine 60 "$LOGDIR/links.log" "$ART/bin/wine" cmd /c \
  'del C:\linktest\deleted.bin & move C:\linktest\moved.bin C:\linktest\renamed.bin & del C:\linktest\renamed.bin'
[ -f "$link_src/deleted.bin" ] && ok "deleting a link in C: kept the file it points to" \
  || bad "deleting a link in C: deleted the file it points to"
[ -f "$link_src/moved.bin" ] && ok "moving a link in C: moved the link, not the file" \
  || bad "moving a link in C: moved the file it points to"
[ -z "$(ls -A "$link_dir")" ] && ok "the links themselves are gone" \
  || bad "links left in C:\\linktest: $(ls -A "$link_dir" | tr '\n' ' ')"
rm -rf "$link_dir"

# ------------------------------------------------------------- shutdown

echo
echo "shutdown"
# processes holding this prefix or its server directory open, by pid
prefix_pids() {
  { lsof -w +D "$PREFIX" 2>/dev/null; lsof -w +D "$SERVERDIR" 2>/dev/null; } \
    | awk 'NR>0 && $2 ~ /^[0-9]+$/ {print $2, $1}' | sort -u
}

before=$(prefix_pids)
if [ -n "$before" ]; then
  note "holding the prefix before shutdown:"; echo "$before" | sed 's/^/       /'
else
  note "no process was holding the prefix (wineserver had already timed out)"
fi

engine 60 "$LOGDIR/wineserver-k.log" "$ART/bin/wineserver" -k
rc=$?
# -k returns non-zero when there was nothing to kill; that is a clean state,
# not a failure, so it is only a failure if something is still there afterwards
if [ "$rc" -eq 0 ]; then
  ok "wineserver -k exited 0"
else
  note "wineserver -k exited $rc (no server was running)"
fi

waited=0; leftover=""
while [ "$waited" -lt 15 ]; do
  leftover=$(prefix_pids)
  [ -z "$leftover" ] && break
  sleep 1; waited=$((waited + 1))
done
if [ -z "$leftover" ]; then
  ok "no process holds $PREFIX or its wineserver directory (checked for ${waited}s)"
else
  bad "orphan process(es) still attached to this prefix:"
  echo "$leftover" | sed 's/^/       /'
fi
# the registry only reaches disk when the server writes it out, so this is a
# shutdown assertion, not a wineboot one
for f in system.reg user.reg userdef.reg; do
  [ -s "$PREFIX/$f" ] && ok "wineserver flushed $f" || bad "$f was never written to the prefix"
done
if [ -S "$SERVERDIR/socket" ]; then
  bad "the wineserver socket still exists: $SERVERDIR/socket"
else
  ok "wineserver socket is gone"
fi

# ------------------------------------------------------------- cleanup

echo
echo "cleanup"
if [ "$KEEP" -eq 1 ]; then
  skip "--keep: ${PREFIX#$ROOT/} left in place"
else
  # the guard is only worth having if it actually refuses; prove it does,
  # on the paths a mistyped variable would most plausibly produce
  guard_ok=1
  # an unmarked directory with a plausible name: the case the path check alone
  # would wave through
  unmarked="$RUNTIME/gbe-smoke-guard-$RUN_ID"
  mkdir -p "$unmarked"
  for danger in "/" "$HOME" "$ROOT" "$RUNTIME" "$unmarked"; do
    if safe_remove_prefix "$danger" >/dev/null 2>&1; then
      guard_ok=0; bad "the cleanup guard accepted '$danger'"
    fi
  done
  [ -d "$unmarked" ] || { guard_ok=0; bad "the guard deleted the unmarked directory"; }
  rmdir "$unmarked" 2>/dev/null
  [ "$guard_ok" -eq 1 ] && ok "cleanup guard refuses /, \$HOME, the repo, .build/runtime and an unmarked prefix"

  why=$(safe_remove_prefix "$PREFIX" 2>&1)
  if [ $? -eq 0 ]; then
    ok "scratch prefix removed"
    remove_pe_out
    trap - EXIT
  else
    bad "scratch prefix not removed: $why"
  fi
fi

echo
echo "summary"
printf '  elapsed %ss, logs in %s\n' "$(( $(date +%s) - start_time ))" "${LOGDIR#$ROOT/}"
if [ "$fail" -gt 0 ]; then
  printf '  %d failure(s)\n' "$fail"
  exit 1
fi
echo "  all checks passed"
exit 0
