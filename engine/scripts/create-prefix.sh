#!/usr/bin/env bash
# Create a GameBeyond prefix from a named compatibility profile.
#
#   scripts/create-prefix.sh [artifact-dir] --profile winxp32 DESTINATION
#
# winxp32 is a legacy, 32-bit-only Windows XP prefix. Modern new-WoW64 Wine
# cannot create it with WINEARCH=win32, but it can bootstrap a registry-marked
# 32-bit prefix when WINEARCH is deliberately unset. The marker is Wine's own
# persisted prefix format, not a copied CrossOver file.

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd -P)
. "$ROOT/scripts/lib/pick-artifact.sh"

die() { printf 'create-prefix: %s\n' "$1" >&2; exit 2; }

PROFILE=""
ART=""
DEST=""
while [ $# -gt 0 ]; do
  case "$1" in
    --profile)
      [ $# -ge 2 ] || die "--profile needs a value"
      PROFILE=$2
      shift
      ;;
    -h|--help)
      sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*) die "unknown option $1" ;;
    *)
      if [ -z "$ART" ] && [ -x "$1/bin/wine" ]; then ART=$1
      elif [ -z "$DEST" ]; then DEST=$1
      else die "unexpected argument $1"
      fi
      ;;
  esac
  shift
done

[ "$PROFILE" = "winxp32" ] || die "supported profile: winxp32"
[ -n "$DEST" ] || die "destination is required"

if [ -z "$ART" ]; then
  ART=$(gbe_pick_artifact "$ROOT")
  case $? in
    1) die "no artifact under artifacts/ — run: make build-wine" ;;
    2) die "$ART artifacts found, none named for VERSION; pass one before --profile" ;;
  esac
fi
ART=$(cd "$ART" 2>/dev/null && pwd -P) || die "artifact does not exist"
[ -x "$ART/bin/wine" ] || die "$ART/bin/wine is missing"
[ -x "$ART/bin/wineserver" ] || die "$ART/bin/wineserver is missing"
[ -f "$ART/bin/engine-env.sh" ] || die "$ART/bin/engine-env.sh is missing"

case "$DEST" in
  /*) ;;
  *) DEST="$PWD/$DEST" ;;
esac
[ ! -L "$DEST" ] || die "destination must not be a symlink"
if [ -e "$DEST" ]; then
  [ -d "$DEST" ] || die "destination exists and is not a directory"
  [ -z "$(find "$DEST" -mindepth 1 -maxdepth 1 -print -quit)" ] || \
    die "destination must be new or empty"
else
  mkdir -p "$DEST" || die "cannot create destination"
fi
DEST=$(cd "$DEST" && pwd -P) || die "cannot resolve destination"

# The Windows-side identity every GameBeyond prefix is created under. The same
# value is the artifact's runtime default (bin/engine-env.sh), so the profile
# directory this bootstrap creates is the one later runs resolve %USERPROFILE%
# to. Exported here as well rather than relied upon, because the assertion below
# has to fail loudly if the engine was built without the identity patch.
WINDOWS_USER=gamebeyond

# The server accepts a registry header followed by a global architecture
# option. On first boot it fills the otherwise-empty registry and drive tree.
printf 'WINE REGISTRY Version 2\n\n#arch=win32\n' >"$DEST/system.reg" || \
  die "cannot seed system.reg"
printf 'GameBeyond compatibility profile: winxp32\n' >"$DEST/.gamebeyond-profile"

LOG="$DEST/.gamebeyond-prefix-init.log"
(
  # shellcheck disable=SC1090
  . "$ART/bin/engine-env.sh" || exit 127
  export WINEPREFIX="$DEST"
  export WINEUSERNAME="$WINDOWS_USER"
  export WINEDEBUG="${WINEDEBUG:-err+all,fixme-all}"
  export WINEDLLOVERRIDES="mscoree,mshtml="
  unset WINEARCH

  "$ART/bin/wine" wineboot --init &&
  "$ART/bin/wine" reg add 'HKCU\Software\Wine' /v Version /t REG_SZ /d winxp /f
) >"$LOG" 2>&1
rc=$?

# Stop only the server addressed by this prefix.
(
  # shellcheck disable=SC1090
  . "$ART/bin/engine-env.sh" || exit 127
  export WINEPREFIX="$DEST"
  unset WINEARCH
  "$ART/bin/wineserver" -k
) >>"$LOG" 2>&1 || true

[ "$rc" -eq 0 ] || die "Wine initialization failed; see $LOG"
grep -qx '#arch=win32' "$DEST/system.reg" || \
  die "Wine did not preserve the 32-bit prefix architecture"
[ -d "$DEST/drive_c/windows/system32" ] || die "system32 was not created"
# Wine creates an empty syswow64 directory even for this profile. Architecture
# is defined by #arch and the PE files installed into system32, not by that
# harmless directory's existence.
[ -f "$DEST/drive_c/windows/system32/wineboot.exe" ] || \
  die "32-bit wineboot was not installed"
file "$DEST/drive_c/windows/system32/wineboot.exe" | grep -q 'Intel 80386' || \
  die "system32/wineboot.exe is not 32-bit"
# Identity. A prefix under any other profile name was built by an engine still
# carrying CodeWeavers' hardcoded user name, or by one whose ntdll drops an
# exported WINEUSERNAME — either way its %USERPROFILE% is not GameBeyond's.
[ -d "$DEST/drive_c/users/$WINDOWS_USER" ] || \
  die "the prefix has no drive_c/users/$WINDOWS_USER — rebuild the engine with patches/wine-11.0-drop-hardcoded-username.patch applied"
if [ -d "$DEST/drive_c/users/crossover" ]; then
  die "the prefix contains drive_c/users/crossover — the engine still carries CrossOver's hardcoded user name"
fi

printf 'created %s profile at %s\n' "$PROFILE" "$DEST"
printf 'log: %s\n' "$LOG"
