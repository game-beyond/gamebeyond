#!/bin/bash
# Tools and components through the engine, and the cabextract stand-in.

source "${BASH_SOURCE[0]%/*}/../case.sh"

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
NoDefaultCurrentDirectoryInExePath=1 run tool winecfg >/dev/null
check_true "a shell's Windows setting does not reach Windows programs" \
  "$([ "$(grep -c 'winecfg' "$GAMEBEYOND_TEST_LOG")" = 2 ] &&
     ! grep -q 'host-setting-leaked' "$GAMEBEYOND_TEST_LOG" && echo 1 || echo 0)"

printf 'what Wine starts with\n'
WINE_ENV_LOG="$ROOT/wine-environment.log"
wine_environment() {
  : > "$WINE_ENV_LOG"
  GAMEBEYOND_TEST_ENV_LOG="$WINE_ENV_LOG" run tool winecfg >/dev/null
  sort "$WINE_ENV_LOG"
}
NOISY=$(SHELL_NOISE=1 LANG=fr_FR.UTF-8 LC_ALL=fr_FR.UTF-8 TERM_PROGRAM=Terminal \
  DXVK_HUD=full CX_LIBVULKAN=bogus.dylib WINEDLLOVERRIDES='d3d9=n' WINEPATH='C:\nowhere' \
  GAMEBEYOND_DLLPATH_FIRST=/nowhere wine_environment)
check "a shell's other variables do not reach Wine" "" \
  "$(grep -E '^(SHELL_NOISE|LANG|LC_ALL|TERM_PROGRAM|DXVK_HUD|WINEPATH|GAMEBEYOND_DLLPATH_FIRST|GAMEBEYOND_DATA)=' <<<"$NOISY")"
check "nor its settings for Wine, under the runtime's names" "" \
  "$(grep -E 'bogus\.dylib|d3d9=n' <<<"$NOISY")"
check "what Wine needs does" \
  "HOME=$HOME|PATH=$ROOT/Environments/steam.app/Contents/SharedSupport/gamebeyond-engine/bin:/usr/bin:/bin:/usr/sbin:/sbin|TMPDIR=$(getconf DARWIN_USER_TEMP_DIR)|USER=$(id -un)|WINEDEBUG=-all|WINEPREFIX=$ROOT/Environments/steam.app/Contents/SharedSupport/prefix|" \
  "$(grep -E '^(HOME|USER|PATH|TMPDIR|WINEPREFIX|WINEDEBUG)=' <<<"$NOISY" | tr '\n' '|')"
check_true "with the engine's and the runtime's settings" \
  "$(grep -q '^VK_DRIVER_FILES=.*gamebeyond-engine' <<<"$NOISY" &&
     grep -q '^WINEDLLOVERRIDES=.*winemenubuilder.exe=d' <<<"$NOISY" &&
     grep -q '^MTL_HUD_LOG_ENABLED=1' <<<"$NOISY" && echo 1 || echo 0)"
# as the app opened from the Finder: no shell, and macOS gives it hardly anything
: > "$WINE_ENV_LOG"
env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" \
  GAMEBEYOND_WINE_ENV="$GAMEBEYOND_WINE_ENV" GAMEBEYOND_TEST_ENV_LOG="$WINE_ENV_LOG" \
  "$FIXTURE_REPO/bin/gamebeyond" tool winecfg >/dev/null 2>&1
# but for the test's own, passed on purpose
check "the same however GameBeyond was started" "$(grep -v '^GAMEBEYOND_TEST_' <<<"$NOISY")" \
  "$(sort "$WINE_ENV_LOG" | grep -v '^GAMEBEYOND_TEST_')"
PASSED=$(GAMEBEYOND_WINE_ENV='GAMEBEYOND_TEST_* DXVK_* WINEDEBUG WINEDLLOVERRIDES SHELL_NOISE' \
  DXVK_HUD=fps WINEDEBUG=+process WINEDLLOVERRIDES='d3d9=n' SHELL_NOISE=1 LANG=fr_FR.UTF-8 wine_environment)
check "GAMEBEYOND_WINE_ENV passes the caller's on purpose, patterns too" \
  "DXVK_HUD=fps|SHELL_NOISE=1|WINEDEBUG=+process|" \
  "$(grep -E '^(DXVK_HUD|SHELL_NOISE|WINEDEBUG|LANG)=' <<<"$PASSED" | tr '\n' '|')"
check_true "overrides for Wine's DLLs added to the runtime's" \
  "$(grep -q '^WINEDLLOVERRIDES=.*winemenubuilder.exe=d.*;d3d9=n$' <<<"$PASSED" && echo 1 || echo 0)"
check "every variable the runtime sets for Wine reaches it" "" \
  "$(bash -c 'source "$1/lib/wine-environment.sh"
    perl -ne '\''next if /^\s*#/; while (/\bexport\s+([^;|&#]*)/g) { my $r = $1; $r =~ s/"[^"]*"//g;
      $r =~ s/\x27[^\x27]*\x27//g; print "$1\n" while $r =~ /(?:^|\s)([A-Za-z_]\w*)(?==|\s|$)/g }'\'' \
      "$1/bin/gamebeyond" "$1"/lib/*.sh | sort -u |
    while read -r name; do
      [[ "$name" == GAMEBEYOND_TEST_* ]] || wine_setting "$name" || printf "%s " "$name"
    done' _ "$FIXTURE_REPO")"
check "every Wine start, winetricks' and the engine update's too, gets only that" "" \
  "$(grep -nE '^\s*exec\b|bin/wine(server)?" +[^]&|]' "$FIXTURE_REPO/bin/gamebeyond" "$FIXTURE_REPO"/lib/*.sh |
     grep -v 'exec_in_wine_environment\|exec /usr/bin/env -i\|run_gamebeyond_command\|^[^:]*:[0-9]*:\s*#')"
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
        grep -c '"\$WINETRICKS" --unattended')" = 1 ] && echo 1 || echo 0)"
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
# a clean Mac has no cabextract: winetricks gets ours, and it needs only what macOS ships
check_true "winetricks finds the stand-in when no cabextract is installed" \
  "$(awk '/^run_winetricks\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" |
     grep -c 'PATH="\$GAMEBEYOND_ENGINE/bin:\$GAMEBEYOND_LIB/tools:\$WINE_SYSTEM_PATH"')"
# a head bsdtar reads as no archive at all, so the cabinet has to be cut out
{ printf 'not an archive'; cat "$CARVE_WORK/plain.cab"; } > "$CARVE_WORK/wrapped.exe"
check "runs as winetricks calls it, with only system folders on PATH" "0:from the cabinet" \
  "$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$CARVE_WORK" /bin/bash "$CABEXTRACT" \
       -q -d "$CARVE_WORK/system" -L -F '*.TXT' "$CARVE_WORK/wrapped.exe"
     echo "$?:$(cat "$CARVE_WORK/system/inner.txt" 2>/dev/null)")"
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
# An archive from mtree lines on stdin, each name led by ./ (an absolute one
# by ABSOLUTE), which bsdtar keeps as written, ../ included.
tar_from_mtree() {
  { printf '#mtree\n'; cat; } > "$1.mtree"
  tar -cPf "$1" -s ',^\./,,' -s ',^ABSOLUTE,,' "@$1.mtree"
  rm -f "$1.mtree"
}
mkdir -p "$CAB_WORK/data"
printf 'evil\n' > "$CAB_WORK/data/evil"
printf 'good\n' > "$CAB_WORK/data/good"
printf 'other\n' > "$CAB_WORK/data/other"
printf 'in\n' > "$CAB_WORK/data/in"
printf 'drive\n' > "$CAB_WORK/data/drive"
printf 'utf\n' > "$CAB_WORK/data/utf"
# An archive with what an untrusted cabinet may hold: names that climb out or
# are absolute, a link, and a file reached through a linked folder.
tar_from_mtree "$CAB_WORK/evil.tar" <<EOF
../../victim type=file contents=$CAB_WORK/data/evil
ABSOLUTE$CAB_WORK/absolute type=file contents=$CAB_WORK/data/evil
./link type=link link=$CAB_WORK/secret/file
./Linked type=link link=$CAB_WORK/secret
./Linked/file type=file contents=$CAB_WORK/data/evil
./Sub/Good.DLL type=file contents=$CAB_WORK/data/good
./Other.txt type=file contents=$CAB_WORK/data/other
EOF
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
tar_from_mtree "$CAB_WORK/through.tar" <<EOF
./lnk/new/f.dll type=file mode=0 contents=$CAB_WORK/data/evil
EOF
# a folder whose mode lets nobody in, and names the listing gets wrong
tar_from_mtree "$CAB_WORK/odd.tar" <<EOF
./Locked type=dir mode=0644
./Locked/inner.dll type=file mode=0 contents=$CAB_WORK/data/in
./C:/drive.dll type=file mode=0 contents=$CAB_WORK/data/drive
./\303\234n\303\257.dll type=file mode=0 contents=$CAB_WORK/data/utf
EOF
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

printf 'installed components\n'
new_fixture
TRICKS_LOG="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/winetricks.log"
components_field() {
  run status --json | jq -r '.installedComponents | join(",")'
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
# .NET is Wine Mono in C:\windows\mono, not a winetricks verb; where it is,
# Wine's .NET loader is no longer switched off.
MONO_BIN="$ROOT/Environments/steam.app/Contents/SharedSupport/prefix/drive_c/windows/mono/mono-2.0/bin"
launch_overrides() {
  GAMEBEYOND_ROOT="$ROOT" GAMEBEYOND_DATA="$ROOT" bash -c 'source "$1"; ENV_ID=steam; WRAPPER="$ENVIRONMENTS/steam.app"; PLIST="$WRAPPER/Contents/Info.plist"
    prepare_gamebeyond_environment; printf "%s\n" "$WINEDLLOVERRIDES"' _ "$FIXTURE_REPO/bin/gamebeyond" | cut -d';' -f1
}
check ".NET is off without Wine Mono" "mscoree,mshtml=" "$(launch_overrides)"
mkdir -p "$MONO_BIN" && : > "$MONO_BIN/libmono-2.0-x86.dll"
check "reports .NET once Wine Mono is there" "vcrun2005,directx-legacy,corefonts,dotnet" "$(components_field)"
check ".NET is on with it" "mshtml=" "$(launch_overrides)"
check_true "adding it again changes nothing" "$(run component dotnet | grep -c 'can already run here')"

# A new environment starts with .NET, installed once into the base it is
# cloned from; one that cannot get it is made all the same.
MONO_SERVED="$ROOT/served-wine-mono.msi"
printf 'wine mono\n' > "$MONO_SERVED"
MONO_SUM=$(shasum -a 256 "$MONO_SERVED" | awk '{print $1}')
NEW_ENV_OUTPUT=$(run new-env 'Offline Game'; printf 'status %s' "$?")
check "offline, a new environment is still made" "status 0" "$(tail -1 <<<"$NEW_ENV_OUTPUT")"
check "saying in one plain line that .NET was not added" "1" \
  "$(grep -c '^.NET was not added (could not download Wine Mono); add it later from Windows Extras.$' <<<"$NEW_ENV_OUTPUT")"
check "with no error line for the app to take as a failure" "0" "$(grep -c '^error:' <<<"$NEW_ENV_OUTPUT")"
check "and without .NET" "" \
  "$(run_env offline-game status --json | jq -r '.installedComponents | join(",")')"
NEW_ENV_OUTPUT=$(GAMEBEYOND_WINE_MONO_URL="file://$MONO_SERVED" GAMEBEYOND_WINE_MONO_SHA256="$MONO_SUM" \
  GAMEBEYOND_TEST_MSIEXEC_STATUS=1 run new-env 'Broken Installer'; printf 'status %s' "$?")
check "a failing installer does not fail it either" "status 0" "$(tail -1 <<<"$NEW_ENV_OUTPUT")"
check "nor a bad checksum" "status 0" "$(GAMEBEYOND_WINE_MONO_URL="file://$MONO_SERVED" \
  run new-env 'Bad Checksum' >/dev/null; printf 'status %s' "$?")"
NEW_ENV_OUTPUT=$(GAMEBEYOND_WINE_MONO_URL="file://$MONO_SERVED" GAMEBEYOND_WINE_MONO_SHA256="$MONO_SUM" \
  GAMEBEYOND_TEST_LOG="$ROOT/dotnet-wine.log" run new-env 'Dotnet Game')
check "once it can, a new environment says it adds .NET" "1" "$(grep -c '^Adding .NET' <<<"$NEW_ENV_OUTPUT")"
check "and has it" "dotnet" \
  "$(run_env dotnet-game status --json | jq -r '.installedComponents | join(",")')"
check "installed into the base, not into the environment" "1:0" \
  "$(grep -c '/\.base\.app/.*msiexec' "$ROOT/dotnet-wine.log"):$(grep -c '/dotnet-game\.app/.*msiexec' "$ROOT/dotnet-wine.log")"
check "with no installer left in C:" "" \
  "$(find "$ROOT/Environments/dotnet-game.app/Contents/drive_c/" "$ROOT/Environments/.base.app/Contents/drive_c/" -maxdepth 1 -name '*.msi')"
NEW_ENV_OUTPUT=$(GAMEBEYOND_TEST_LOG="$ROOT/dotnet-wine.log" run new-env 'Later Game')
check "a later one has it from the base, offline, without starting Windows" "dotnet:0:0" \
  "$(run_env later-game status --json | jq -r '.installedComponents | join(",")'):$(grep -c 'NET' <<<"$NEW_ENV_OUTPUT"):$(grep -c '/later-game\.app/' "$ROOT/dotnet-wine.log")"

check "Steam's installer runs silently" "/S" \
  "$(bash -c 'source "$1"; client_installer_args steam' _ "$FIXTURE_REPO/bin/gamebeyond")"
check "Epic's MSI installer runs silently" "/qn" \
  "$(bash -c 'source "$1"; client_installer_args epic' _ "$FIXTURE_REPO/bin/gamebeyond")"
check_true "an MSI installer gets them too" \
  "$(awk '/^run_environment_installer\(\)/,/^}/' "$FIXTURE_REPO/bin/gamebeyond" | grep -c 'msiexec /i "\$windows_path" "\$@"')"
check "Battle.net's installer skips its language screen" "--lang=enUS" \
  "$(bash -c 'source "$1"; client_installer_args battlenet' _ "$FIXTURE_REPO/bin/gamebeyond")"
check "other installers stay interactive" "" \
  "$(bash -c 'source "$1"; client_installer_args rockstar' _ "$FIXTURE_REPO/bin/gamebeyond")"
check "Ubisoft is held back until its window draws" "ubisoft" \
  "$(bash -c 'source "$1"; for id in battlenet ea epic gog rockstar steam ubisoft; do ! client_not_working "$id" || printf "%s " "$id"; done' _ "$FIXTURE_REPO/bin/gamebeyond" | sed "s/ $//")"
check_true "install-client passes them to the installer" \
  "$(awk '/^install_client\(\)/,/^}/' "$FIXTURE_REPO/lib/steam.sh" | grep -c 'client_installer_args')"
