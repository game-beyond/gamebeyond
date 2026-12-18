#!/bin/bash
# Moving an environment between folders, and what a crash among a move's steps leaves.

source "${BASH_SOURCE[0]%/*}/../case.sh"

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
check_true "a new environment that cannot be put in its folder says why, last" \
  "$(tail -1 <<<"$FAILED_NEW" | grep -c '^error: could not create lost-game in .*/other$')"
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
  wait_until 30 test -e "$ROOT/gate.paused"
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
# the clone is made, then recording the engine in it fails
printf '#!/bin/sh\n[ "$1 $2" = "-replace GameBeyond Runner" ] && exit 1\nexec /usr/bin/plutil "$@"\n' > "$CREATE_STUBS/plutil"
chmod +x "$CREATE_STUBS/plutil"
check_true "making an environment can fail partway" \
  "$(PATH="$CREATE_STUBS:$PATH" run new-env 'Broken Game' >/dev/null || echo 1)"
check "and leaves nothing" "0" "$([[ -e "$ROOT/Environments/broken-game.app" ]] && echo 1 || echo 0)"
check "so trying again works" "broken-game" "$(run new-env 'Broken Game' | tail -1)"
check_true "creating over an existing one is refused" "$(run create | grep -c 'refusing to overwrite')"
check_true "and leaves it" "$([[ -f "$ROOT/Environments/steam.app/Contents/Info.plist" ]] && echo 1)"
