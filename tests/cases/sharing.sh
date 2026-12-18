#!/bin/bash
# Sharing identical files as clones, measured on a disk image.

source "${BASH_SOURCE[0]%/*}/../case.sh"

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
wait_until 2 test -s "$GAMEBEYOND_TEST_SERVER_PID"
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
# A clone that fails leaves the original: one of a file that cannot be read.
chmod 000 "$SHARE_ENGINE/x86_64-windows/shell32.dll"
run compact >/dev/null
chmod 644 "$SHARE_ENGINE/x86_64-windows/shell32.dll"
check_true "a failed clone leaves the original" "$(shell_untouched)"
check "and nothing beside it" "0" "$(find "$SHARE_SYSTEM32" -name '*.compacting' | grep -c .)"
# Killed between the clone and the rename: the file is still whole.
GAMEBEYOND_TEST_SHARE_KILL=/system32/shell32.dll run compact >/dev/null
check_true "a run killed before its rename leaves the file whole" "$(shell_untouched)"
check "with the clone beside it" "1" "$(find "$SHARE_SYSTEM32" -name '.shell32.dll.compacting' | grep -c .)"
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
# Extended attributes must match too, provenance aside.
random_file "$SHARE_ENGINE/x86_64-windows/tagged.dll" 100000
cp "$SHARE_ENGINE/x86_64-windows/tagged.dll" "$SHARE_SYSTEM32/tagged.dll"
xattr -w org.test.tag mine "$SHARE_SYSTEM32/tagged.dll"
random_file "$SHARE_ENGINE/x86_64-windows/both.dll" 100000
cp "$SHARE_ENGINE/x86_64-windows/both.dll" "$SHARE_SYSTEM32/both.dll"
xattr -w org.test.tag same "$SHARE_SYSTEM32/both.dll"
xattr -w org.test.tag same "$SHARE_ENGINE/x86_64-windows/both.dll"
TAGGED_INODE=$(inode "$SHARE_SYSTEM32/tagged.dll")
BOTH_INODE=$(inode "$SHARE_SYSTEM32/both.dll")
run compact >/dev/null
check "a file with an extended attribute its twin lacks is left alone" "$TAGGED_INODE:mine" \
  "$(inode "$SHARE_SYSTEM32/tagged.dll"):$(xattr -p org.test.tag "$SHARE_SYSTEM32/tagged.dll")"
check_true "one with the same attributes is shared" \
  "$([[ "$(inode "$SHARE_SYSTEM32/both.dll")" != "$BOTH_INODE" && "$(xattr -p org.test.tag "$SHARE_SYSTEM32/both.dll")" == same ]] && echo 1)"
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
