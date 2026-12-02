#!/usr/bin/env bash
# renderer tool harness: runs each case against old and new tool copies.
#   harness.sh <old|new> [case...]   (run.sh lays out old/ and new/ and runs this)
set -u
S=$(cd "$(dirname "$0")" && pwd -P)
WHICH=$1; shift
TOOL="$S/$WHICH/bin/engine-renderer.sh"
SHARE="$S/$WHICH/share/gamebeyond/renderers"
SHIM="$S/shim"
pass=0; fail=0
ok()  { echo "  PASS $*"; pass=$((pass + 1)); }
bad() { echo "  FAIL $*"; fail=$((fail + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

run() { "$TOOL" "$@"; }
shimmed() { PATH="$SHIM:$PATH" "$TOOL" "$@"; }

# mkprefix <dir> [win32]: originals for d3d9, d3d11, dxgi, d3d10; none for d3d10_1, d3d10core
mkprefix() {
  local p=$1 d
  mkdir -p "$p/drive_c/windows/system32" "$p/drive_c/windows/syswow64"
  if [ "${2:-}" = win32 ]; then printf 'WINE REGISTRY Version 2\n#arch=win32\n' > "$p/system.reg"
  else printf 'WINE REGISTRY Version 2\n#arch=win64\n' > "$p/system.reg"; fi
  for d in d3d9 d3d11 dxgi d3d10; do
    printf 'original 64 %s\n' "$d" > "$p/drive_c/windows/system32/$d.dll"
    printf 'original 32 %s\n' "$d" > "$p/drive_c/windows/syswow64/$d.dll"
  done
  chmod 644 "$p"/drive_c/windows/*/*.dll
}

snapshot() {
  (cd "$1" && find . -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' f; do
    [ "$f" = ./.gamebeyond-renderer.lock ] && continue
    if [ -L "$f" ]; then echo "L $f"
    elif [ -d "$f" ]; then echo "D $f"
    elif [ "$f" = ./.gamebeyond-renderer.json ]; then   # by content, not by bytes
      echo "F $f $({ /usr/bin/jq -S . "$f" 2>/dev/null || cat "$f"; } | shasum -a 256 | cut -c1-16)"
    else echo "F $f $(stat -f %z "$f") $(shasum -a 256 < "$f" | cut -c1-16)"; fi
  done)
}
same_tree() { [ "$(snapshot "$1")" = "$2" ]; }
# restored: as same_tree, apart from the receipt, which stays once written
restored() { [ "$(snapshot "$1" | grep -v "^F ./.gamebeyond-renderer.json ")" = "$(printf '%s\n' "$2" | grep -v "^F ./.gamebeyond-renderer.json ")" ]; }
payload_hash() { shasum -a 256 < "$SHARE/$1/$2/$3" | cut -d' ' -f1; }
file_hash() { shasum -a 256 < "$1" | cut -d' ' -f1; }
verified() { run status --prefix "$1" --json | /usr/bin/jq -r ".verified.$2"; }


# truthful <prefix> <base-snapshot> <arch>: every recorded api verified and its
# files its renderer's; every system DLL the receipt does not list is as in base
truthful() {
  local p=$1 base=$2 arch=$3 problems="" rel listed
  [ "$(run status --prefix "$p" --json | /usr/bin/jq -r '[.verified[]] | all')" = true ] || problems="$problems unverified"
  listed=$(/usr/bin/jq -r '.entries[].files[] | .path' "$p/.gamebeyond-renderer.json" 2>/dev/null)
  while IFS=' ' read -r renderer rel bits; do
    [ -n "$rel" ] || continue
    local a=x86_64-windows; [ "$bits" = 32 ] && a=i386-windows
    cmp -s "$p/$rel" "$SHARE/$renderer/$a/${rel##*/}" || problems="$problems $rel-not-$renderer"
  done < <(/usr/bin/jq -r '.entries[] | .renderer as $r | .files[] | "\($r) \(.path) \(.bits)"' "$p/.gamebeyond-renderer.json" 2>/dev/null)
  for rel in $(cd "$p" && ls drive_c/windows/system32/*.dll drive_c/windows/syswow64/*.dll 2>/dev/null); do
    printf '%s\n' "$listed" | grep -qxF "$rel" && continue
    printf '%s\n' "$base" | grep -qF "F ./$rel " || { problems="$problems extra-$rel"; continue; }
    [ "$(printf '%s\n' "$base" | grep -F "F ./$rel ")" = "$(snapshot "$p" | grep -F "F ./$rel ")" ] || problems="$problems changed-$rel"
  done
  for rel in $(printf '%s\n' "$base" | awk '$2 ~ /\.dll$/ {print substr($2, 3)}'); do
    [ -e "$p/$rel" ] || problems="$problems missing-$rel"
  done
  [ -z "$(find "$p" -name '.gbe-*' ! -name '*.gbe-displaced')" ] || problems="$problems leftovers"
  TRUTH=$problems
  [ -z "$problems" ]
}

# stdout_contract <file>: notes, then WINEDLLOVERRIDES=, then per-api lines only
stdout_contract() {
  awk 'BEGIN { s = 0 }
       /^  / && s == 0 { next }
       /^WINEDLLOVERRIDES=/ && s == 0 { s = 1; next }
       /^WINEDLLOVERRIDES_d3d(9|10|11|12)=/ && s == 1 { next }
       { bad = 1 } END { exit bad || s != 1 }' "$1"
}

reset_restores() {   # reset_restores <prefix> <base>: reset on a copy gives the base back
  rm -rf "$1.reset"; cp -Rp "$1" "$1.reset"
  run reset --prefix "$1.reset" >/dev/null 2>&1 && same_tree "$1.reset" "$2"
}

new_case() { CASE=$(mktemp -d "$S/case.XXXXXX"); }

# ---------------------------------------------------------------- findings --
case_f1_newline() {
  echo "f1: prefix path with a newline / tab"
  local sep name
  for sep in newline tab; do
    new_case
    if [ $sep = newline ]; then name="$CASE/victim
x"; else name="$CASE/victim	x"; fi
    echo precious > "$CASE/victim"
    mkprefix "$name"; local before; before=$(snapshot "$name")
    run install --api d3d9 --renderer dxvk --prefix "$name" >/dev/null 2>&1
    run remove --prefix "$name" >/dev/null 2>&1
    check "f1 $sep: file outside the prefix survives remove" [ -f "$CASE/victim" ]
    check "f1 $sep: prefix restored" restored "$name" "$before"
  done
}

case_f1_crafted() {
  echo "f1: receipt naming a path outside the prefix"
  local path rc
  for path in '../victim.dll' 'drive_c/windows/system32/../../../victim.dll' "/elsewhere/victim.dll" 'drive_c/windows/system32/d3d9.dll
../../../victim.dll'; do
    new_case; mkprefix "$CASE/p"; echo precious > "$CASE/victim.dll"
    /usr/bin/jq -n --arg path "$path" '{schema:2, entries:[{renderer:"dxvk", api:"d3d9", bits:[64], kind:"payload",
      files:[{bits:64, path:$path, dll:"d3d9.dll", sha256:"00", displaced:false}]}]}' > "$CASE/p/.gamebeyond-renderer.json"
    run remove --prefix "$CASE/p" >/dev/null 2>&1; rc=$?
    check "f1 crafted $(printf %q "$path"): victim survives" [ -f "$CASE/victim.dll" ]
    check "f1 crafted $(printf %q "$path"): remove ignores it and succeeds" [ $rc = 0 ]
  done
}

case_f2_copy() {
  echo "f2: copied prefix acts on its own files only"
  new_case; mkprefix "$CASE/one"; local fresh; fresh=$(snapshot "$CASE/one")
  run install --api d3d11 --renderer dxvk --prefix "$CASE/one" >/dev/null
  run install --api d3d9 --renderer dxvk --prefix "$CASE/one" >/dev/null
  cp -Rp "$CASE/one" "$CASE/two"
  local whole; whole=$(cd "$CASE" && snapshot one)
  run status --prefix "$CASE/two" --json >/dev/null
  run remove --prefix "$CASE/two" --api d3d9 >/dev/null 2>&1
  run remove --prefix "$CASE/two" >/dev/null 2>&1
  check "f2: original prefix untouched by remove on its copy" same_tree "$CASE/one" "$whole"
  check "f2: copy back to its fresh state" restored "$CASE/two" "$fresh"
  check "f2: original still verified" [ "$(verified "$CASE/one" d3d11)" = true ]
  # writes only inside the prefix: everything under CASE except two/ unchanged
  new_case; mkprefix "$CASE/one"; echo keep > "$CASE/beside"
  run install --api d3d10 --renderer dxvk --prefix "$CASE/one" >/dev/null
  cp -Rp "$CASE/one" "$CASE/two"; mv "$CASE/one" "$CASE/moved"
  local outside; outside=$(cd "$CASE" && find . -path ./two -prune -o -print | LC_ALL=C sort | while read -r f; do [ -f "$f" ] && echo "$f $(file_hash "$f")" || echo "$f"; done)
  run install --api d3d11 --renderer dxmt --prefix "$CASE/two" >/dev/null 2>&1
  run remove --prefix "$CASE/two" >/dev/null 2>&1
  check "f2: install/remove on a copy writes nothing outside it" \
    [ "$outside" = "$(cd "$CASE" && find . -path ./two -prune -o -print | LC_ALL=C sort | while read -r f; do [ -f "$f" ] && echo "$f $(file_hash "$f")" || echo "$f"; done)" ]
}

case_f3_readonly() {
  echo "f3: unwritable directories"
  local out rc before
  new_case; mkprefix "$CASE/p"; before=$(snapshot "$CASE/p"); chmod 555 "$CASE/p"
  out=$(run install --api d3d11 --renderer dxvk --prefix "$CASE/p" 2>/dev/null); rc=$?
  chmod 755 "$CASE/p"
  check "f3 read-only root: install fails" [ $rc != 0 ]
  check "f3 read-only root: no WINEDLLOVERRIDES printed" eval '! printf "%s" "$out" | grep -q WINEDLLOVERRIDES'
  check "f3 read-only root: prefix unchanged" same_tree "$CASE/p" "$before"

  new_case; mkprefix "$CASE/p"
  run install --api d3d11 --renderer dxvk --prefix "$CASE/p" >/dev/null
  before=$(snapshot "$CASE/p"); chmod 555 "$CASE/p/drive_c/windows/system32"
  run install --api d3d11 --renderer dxmt --prefix "$CASE/p" >/dev/null 2>&1; rc=$?
  chmod 755 "$CASE/p/drive_c/windows/system32"
  check "f3 read-only system32: install fails" [ $rc != 0 ]
  check "f3 read-only system32: prefix unchanged, previous selection kept" same_tree "$CASE/p" "$before"
  check "f3 read-only system32: previous selection verified" [ "$(verified "$CASE/p" d3d11)" = true ]

  new_case; mkprefix "$CASE/p"
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null
  before=$(snapshot "$CASE/p"); chmod 555 "$CASE/p/drive_c/windows/syswow64"
  run remove --prefix "$CASE/p" >/dev/null 2>&1; rc=$?
  chmod 755 "$CASE/p/drive_c/windows/syswow64"
  check "f3 read-only syswow64: remove fails" [ $rc != 0 ]
  check "f3 read-only syswow64: remove leaves prefix unchanged" same_tree "$CASE/p" "$before"
}

with_disk() {   # with_disk <fn>: runs fn with DISK mounted, a fresh 2 MB APFS volume
  new_case; DISK="$CASE/mnt"; mkdir "$DISK"
  hdiutil create -quiet -size 2m -fs APFS -volname gbet "$CASE/disk.dmg" 2>/dev/null
  hdiutil attach -quiet -nobrowse -mountpoint "$DISK" "$CASE/disk.dmg" 2>/dev/null || { bad "could not attach disk image"; return; }
  "$@"
  hdiutil detach -quiet "$DISK" 2>/dev/null || hdiutil detach -quiet -force "$DISK"
}

disk_full_payload() {
  local before rc
  mkprefix "$DISK/p"; before=$(snapshot "$DISK/p")
  run install --api d3d9 --renderer dxvk --prefix "$DISK/p" >/dev/null 2>&1; rc=$?
  check "f3 disk full (space check): install fails" [ $rc != 0 ]
  check "f3 disk full (space check): prefix unchanged" same_tree "$DISK/p" "$before"
  GBE_FAKE_DF=1 shimmed install --api d3d9 --renderer dxvk --prefix "$DISK/p" >/dev/null 2>&1; rc=$?
  check "f3 disk full (mid-copy): install fails" [ $rc != 0 ]
  check "f3 disk full (mid-copy): prefix unchanged" same_tree "$DISK/p" "$before"
}

disk_full_backup() {
  # an original too large to copy on a nearly full disk: the old tool leaves a
  # truncated backup, and later trusts it as the original
  local original
  mkprefix "$DISK/p"; head -c 1100000 /dev/urandom > "$DISK/p/drive_c/windows/syswow64/d3d9.dll"
  original=$(file_hash "$DISK/p/drive_c/windows/syswow64/d3d9.dll")
  GBE_FAKE_DF=1 shimmed install --api d3d9 --renderer dxvk --prefix "$DISK/p" >/dev/null 2>&1
  local backup="$DISK/p/drive_c/windows/syswow64/d3d9.dll.gbe-displaced"
  check "f3 truncated backup: no partial backup left" eval '[ ! -e "$backup" ] || [ "$(file_hash "$backup")" = "$original" ]'
  cp -Rp "$DISK/p" "$CASE/p"; hdiutil detach -quiet "$DISK"; DISK=$CASE   # move to a roomy disk
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1
  run remove --prefix "$CASE/p" >/dev/null 2>&1
  check "f3 truncated backup: original d3d9.dll survives" [ "$(file_hash "$CASE/p/drive_c/windows/syswow64/d3d9.dll")" = "$original" ]
  mkdir -p "$CASE/mnt"
}

interrupt() {   # interrupt <shim-var> <call> [group]: SIGINT during that cp/mv call
  local var=$1 call=$2 target=${3:-} before rc pid out
  new_case; mkprefix "$CASE/p"
  run install --api d3d11 --renderer dxvk --prefix "$CASE/p" >/dev/null
  before=$(snapshot "$CASE/p"); mkdir "$CASE/state"
  set -m
  env "$var=$call" GBE_SHIM_STATE="$CASE/state" PATH="$SHIM:$PATH" \
    "$TOOL" install --api d3d10 --renderer dxmt --prefix "$CASE/p" >"$CASE/out" 2>&1 &
  pid=$!
  set +m
  local tries=0
  while [ ! -e "$CASE/state/mark" ] && [ $tries -lt 100 ]; do sleep 0.1; tries=$((tries + 1)); done
  if [ -n "$target" ]; then kill -"${SIGNAL:-INT}" -- "-$pid"; else kill -"${SIGNAL:-INT}" "$pid"; fi
  wait "$pid"; rc=$?
  check "f3 SIG${SIGNAL:-INT}${target:+ to the group} at $var call $call: reached the pause" [ -e "$CASE/state/mark" ]
  check "f3 SIG${SIGNAL:-INT}${target:+ to the group} at $var call $call: exits non-zero ($rc)" [ $rc != 0 ]
  check "f3 SIG${SIGNAL:-INT}${target:+ to the group} at $var call $call: prefix unchanged" same_tree "$CASE/p" "$before"
}

case_f3_disk() {
  echo "f3: full disk"
  with_disk disk_full_payload
  with_disk disk_full_backup
}

case_f3_signal() {
  echo "f3: interrupted install"
  interrupt GBE_SLOW_CP 2
  interrupt GBE_SLOW_MV 4
  interrupt GBE_SLOW_CP 2 group
  interrupt GBE_SLOW_MV 4 group
  SIGNAL=TERM interrupt GBE_SLOW_MV 4 group
  SIGNAL=HUP interrupt GBE_SLOW_MV 4 group
  SIGNAL=TERM interrupt GBE_SLOW_CP 2
}

case_f4_overlap() {
  echo "f4/a3: overlapping selections move together"
  local ra rb order a b drop label fresh
  for combo in "dxvk dxvk" "dxvk dxmt" "dxmt dxvk" "dxmt dxmt"; do
    set -- $combo
    for order in "d3d10 d3d11" "d3d11 d3d10"; do
      for drop in d3d10 d3d11; do
        new_case; mkprefix "$CASE/p"; fresh=$(snapshot "$CASE/p")
        a=${order% *}; b=${order#* }
        if [ $a = d3d10 ]; then ra=$1; rb=$2; else ra=$2; rb=$1; fi
        run install --api $a --renderer $ra --prefix "$CASE/p" >/dev/null
        run install --api $b --renderer $rb --prefix "$CASE/p" >/dev/null
        label="f4 $a=$ra then $b=$rb"
        check "$label: $a is $rb now" [ "$(run status --prefix "$CASE/p" --json | /usr/bin/jq -r .selected.$a)" = $rb ]
        check "$label: truthful" truthful "$CASE/p" "$fresh" win64
        run remove --prefix "$CASE/p" --api $drop >/dev/null
        check "$label, remove $drop: both removed, originals back" restored "$CASE/p" "$fresh"
      done
    done
  done
}

case_a3_refuse() {
  echo "a3: a renderer that cannot serve the API it would overwrite"
  local engine="$S/engine-nod10" before rc
  rm -rf "$engine"; mkdir -p "$engine/bin" "$engine/share/gamebeyond/renderers"
  cp "$TOOL" "$engine/bin/"
  for d in dxvk dxmt; do ln -s "$SHARE/$d" "$engine/share/gamebeyond/renderers/$d"; done
  /usr/bin/jq '(.renderers[] | select(.id == "dxmt") | .apis[] | select(.api == "d3d10")) |= (.status = "unavailable" | .reason = "test")'     "$SHARE/renderers.json" > "$engine/share/gamebeyond/renderers/renderers.json"
  new_case; mkprefix "$CASE/p"
  "$engine/bin/engine-renderer.sh" install --api d3d10 --renderer dxvk --prefix "$CASE/p" >/dev/null
  before=$(snapshot "$CASE/p")
  "$engine/bin/engine-renderer.sh" install --api d3d11 --renderer dxmt --prefix "$CASE/p" >"$CASE/out" 2>&1; rc=$?
  check "a3: install refused (exit $rc)" [ $rc = 1 ]
  check "a3: refusal names the shared API" grep -q "shares DLLs with d3d10" "$CASE/out"
  check "a3: refused install changes nothing" same_tree "$CASE/p" "$before"
}

case_a4_unknown() {
  echo "a4: a receipt entry naming a renderer this engine lacks"
  local fresh rc
  new_case; mkprefix "$CASE/p"; fresh=$(snapshot "$CASE/p")
  run install --api d3d11 --renderer dxmt --prefix "$CASE/p" >/dev/null
  /usr/bin/jq '(.entries[] | select(.api == "d3d10") | .renderer) = "gone"' \
    "$CASE/p/.gamebeyond-renderer.json" > "$CASE/r" && mv "$CASE/r" "$CASE/p/.gamebeyond-renderer.json"
  run remove --api d3d11 --prefix "$CASE/p" >"$CASE/out" 2>&1; rc=$?
  check "a4: removing an api that shares files with it succeeds (exit $rc)" [ $rc = 0 ]
  check "a4: no raw bash or jq error" eval '! grep -q "line [0-9]\|jq: error" "$CASE/out"'
  check "a4: both removed, originals back" restored "$CASE/p" "$fresh"
  run install --api d3d11 --renderer dxmt --prefix "$CASE/p" >/dev/null
  /usr/bin/jq '(.entries[] | select(.api == "d3d10") | .renderer) = "gone"' \
    "$CASE/p/.gamebeyond-renderer.json" > "$CASE/r" && mv "$CASE/r" "$CASE/p/.gamebeyond-renderer.json"
  run install --api d3d10 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1; rc=$?
  check "a4: installing over it moves both to a known renderer ($rc)" truthful "$CASE/p" "$fresh" win64
}

case_a1_lock() {
  echo "a1: two runs at once on one prefix"
  local round a b ra rb apis
  for round in 1 2 3; do
    new_case; mkprefix "$CASE/p"
    run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1 & a=$!
    run install --api d3d11 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1 & b=$!
    wait $a; ra=$?; wait $b; rb=$?
    apis=$(/usr/bin/jq -r '[.entries[].api] | join(",")' "$CASE/p/.gamebeyond-renderer.json")
    check "a1 round $round: both succeed and both are recorded ($ra $rb $apis)" [ "$ra $rb $apis" = "0 0 d3d10,d3d11,d3d9" ]
    check "a1 round $round: both verified" eval '[ "$(verified "$CASE/p" d3d9)$(verified "$CASE/p" d3d11)" = truetrue ]'
    local fresh; fresh=$(snapshot "$CASE/p")
    run install --api d3d10 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1 & a=$!
    run install --api d3d11 --renderer dxmt --prefix "$CASE/p" >/dev/null 2>&1 & b=$!
    wait $a; wait $b
    check "a1 round $round: racing overlapping installs leave every api verified" \
      eval '[ "$(run status --prefix "$CASE/p" --json | /usr/bin/jq -r "[.verified[]] | all")" = true ]'
  done
  # a lock held by a live process makes the next run wait; a dead one does not block
  new_case; mkprefix "$CASE/p"; : > "$CASE/p/.gamebeyond-renderer.lock"
  /bin/bash -c 'exec 9>>"$1/.gamebeyond-renderer.lock"; /usr/bin/perl -e "use Fcntl qw(:flock); open(my \$f, \">&=\", 9); flock(\$f, LOCK_EX)"; touch "$1.held"; sleep 2' _ "$CASE/p" &
  local holder=$!
  while [ ! -e "$CASE/p.held" ]; do sleep 0.1; done
  local started=$SECONDS
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1; ra=$?
  check "a1: waits for a live lock holder, then succeeds ($ra after $((SECONDS - started))s)" [ $ra = 0 -a $((SECONDS - started)) -ge 1 ]
  wait $holder
  set -m
  /bin/bash -c 'exec 9>>"$1/.gamebeyond-renderer.lock"; /usr/bin/perl -e "use Fcntl qw(:flock); open(my \$f, \">&=\", 9); flock(\$f, LOCK_EX)"; touch "$1.held2"; sleep 30' _ "$CASE/p" &
  holder=$!
  set +m
  while [ ! -e "$CASE/p.held2" ]; do sleep 0.1; done
  kill -9 -- -$holder; wait $holder 2>/dev/null
  started=$SECONDS
  run remove --prefix "$CASE/p" >/dev/null 2>&1; ra=$?
  check "a1: a lock left by a killed process does not block ($ra after $((SECONDS - started))s)" [ $ra = 0 -a $((SECONDS - started)) -le 1 ]
  check "a1: status does not need the lock" eval 'run status --prefix "$CASE/p" --json >/dev/null'
}

kill_matrix() {   # kill_matrix <label> <setup-commands> <command>: SIGKILL at every rename
  local label=$1 setup=$2 command=$3 base pid at reached
  for at in $(seq 1 40); do
    new_case; mkprefix "$CASE/p"; base=$(snapshot "$CASE/p")
    eval "$setup" >/dev/null 2>&1
    mkdir "$CASE/state"
    set -m
    env GBE_SLOW_MV=$at GBE_SHIM_STATE="$CASE/state" PATH="$SHIM:$PATH" \
      "$TOOL" $command --prefix "$CASE/p" >/dev/null 2>&1 &
    pid=$!
    set +m
    reached=0
    while kill -0 $pid 2>/dev/null; do [ -e "$CASE/state/mark" ] && { reached=1; break; }; sleep 0.05; done
    [ $reached = 1 ] || { wait $pid; echo "  --   $label: $((at - 1)) renames, all killed in turn"; return; }
    kill -9 -- "-$pid"; wait $pid 2>/dev/null
    check "$label killed at rename $at: status runs" eval 'run status --prefix "$CASE/p" --json >/dev/null'
    run remove --api d3d12 --prefix "$CASE/p" >/dev/null 2>&1
    truthful "$CASE/p" "$base" win64 >/dev/null
    local missing; missing=$(printf '%s\n' "$TRUTH" | tr ' ' '\n' | grep -E '^(missing|leftovers|extra)' | tr '\n' ' ')
    check "a5 $label killed at rename $at: no DLL missing, no leftovers ($missing)" [ -z "$missing" ]
    # unverified is acceptable; a false verified is not
    check "a5 $label killed at rename $at: no false verified" no_false_verified "$CASE/p"
    check "a5 $label killed at rename $at: reset gives the originals back" reset_restores "$CASE/p" "$base"
  done
}

no_false_verified() {   # every api status calls verified really is its renderer's
  local p=$1 api renderer rel bits a
  for api in $(run status --prefix "$p" --json | /usr/bin/jq -r '.verified | to_entries[] | select(.value) | .key'); do
    renderer=$(/usr/bin/jq -r --arg a $api 'first(.entries[] | select(.api == $a) | .renderer) // empty' "$p/.gamebeyond-renderer.json" 2>/dev/null)
    [ -n "$renderer" ] || continue
    while read -r rel bits; do
      a=x86_64-windows; [ "$bits" = 32 ] && a=i386-windows
      cmp -s "$p/$rel" "$SHARE/$renderer/$a/${rel##*/}" || return 1
    done < <(/usr/bin/jq -r --arg a $api '.entries[] | select(.api == $a) | .files[] | "\(.path) \(.bits)"' "$p/.gamebeyond-renderer.json")
  done
}

case_a5_leftovers() {
  echo "a5: SIGKILL at every rename"
  kill_matrix "fresh install" ":" "install --api d3d10 --renderer dxvk"
  kill_matrix "switch renderer" 'run install --api d3d11 --renderer dxvk --prefix "$CASE/p"' "install --api d3d10 --renderer dxmt"
  kill_matrix "remove all" 'run install --api d3d9 --renderer dxvk --prefix "$CASE/p"; run install --api d3d11 --renderer dxvk --prefix "$CASE/p"' "remove"
}

case_slash() {
  echo "3: trailing slash and // in --prefix"
  local fresh suffix
  for suffix in / //; do
    new_case; mkprefix "$CASE/p"; fresh=$(snapshot "$CASE/p")
    run install --api d3d10 --renderer dxvk --prefix "$CASE/p$suffix" >/dev/null
    check "slash '$suffix': install truthful" truthful "$CASE/p" "$fresh" win64
    check "slash '$suffix': status verified" [ "$(run status --prefix "$CASE/p$suffix" --json | /usr/bin/jq -r '[.verified[]] | all')" = true ]
    run remove --prefix "$CASE/p$suffix" >/dev/null
    check "slash '$suffix': remove restores" restored "$CASE/p" "$fresh"
  done
}

case_lock_edges() {
  echo "6: lock edge cases"
  local rc engine
  new_case; mkprefix "$CASE/p"; ln -s "$CASE/elsewhere" "$CASE/p/.gamebeyond-renderer.lock"
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>"$CASE/err"; rc=$?
  check "lock: a symlinked lock is refused ($rc)" [ $rc = 2 -a ! -e "$CASE/elsewhere" ]
  new_case; mkprefix "$CASE/p"; mkfifo "$CASE/p/.gamebeyond-renderer.lock"
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>"$CASE/err"; rc=$?
  check "lock: a FIFO lock is refused ($rc)" [ $rc = 2 ]
  # the shell tool's lock is held by a perl child; the Swift tool holds it itself
  if grep -q '^PERL=' "$TOOL"; then
    engine="$S/engine-noperl"; rm -rf "$engine"; mkdir -p "$engine/bin"
    sed 's|^PERL=/usr/bin/perl|PERL=/nonexistent/perl|' "$TOOL" > "$engine/bin/engine-renderer.sh"; ln -s "$S/$WHICH/share" "$engine/share"
    chmod +x "$engine/bin/engine-renderer.sh"
    new_case; mkprefix "$CASE/p"
    "$engine/bin/engine-renderer.sh" install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>"$CASE/err"; rc=$?
    check "lock: no perl stops with a clear error ($rc)" eval '[ $rc = 2 ] && grep -q "perl is missing" "$CASE/err" && [ ! -e "$CASE/p/.gamebeyond-renderer.json" ]'
  fi
  # no child of the tool holds the lock: while a rename is paused, only the holder has it open
  new_case; mkprefix "$CASE/p"; mkdir "$CASE/state"
  set -m
  env GBE_SLOW_MV=2 GBE_SHIM_STATE="$CASE/state" PATH="$SHIM:$PATH" "$TOOL" install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1 &
  local pid=$!
  set +m
  while [ ! -e "$CASE/state/mark" ]; do sleep 0.05; done
  local holders; holders=$(lsof -t "$CASE/p/.gamebeyond-renderer.lock" 2>/dev/null | while read -r h; do ps -o comm= -p "$h"; done | sort -u | tr '\n' ' ')
  wait $pid
  check "lock: only ${LOCK_HOLDER:-/usr/bin/perl} holds the lock while the tool runs ($holders)" [ "$holders" = "${LOCK_HOLDER:-/usr/bin/perl} " ]
}

case_receipt_shapes() {
  echo "4: malformed receipts are refused, and reset gets out"
  local doc command rc fresh
  for doc in '{"schema":2,"entries":[]} {"schema":2,"entries":[]}' '{"schema":2,"entries":[1]}' \
             '{"schema":2,"entries":[{"api":"d3d9","renderer":"dxvk","files":{}}]}' \
             '{"schema":2,"entries":[{"api":"d3d9","renderer":"dxvk","files":[{"path":3}]}]}' \
             '{"schema":2,"entries":[{"api":9,"renderer":"dxvk","files":[]}]}' '{"schema":1,"entries":[]}' 'not json' '[]'; do
    new_case; mkprefix "$CASE/p"; fresh=$(snapshot "$CASE/p")
    run install --api d3d10 --renderer dxvk --prefix "$CASE/p" >/dev/null
    printf '%s\n' "$doc" > "$CASE/p/.gamebeyond-renderer.json"
    for command in "install --api d3d9 --renderer dxvk" "remove" "status" "status --json"; do
      run $command --prefix "$CASE/p" >"$CASE/out" 2>"$CASE/err"; rc=$?
      check "receipt '$doc': $command refused with the way out ($rc)" \
        eval '[ $rc = 2 ] && grep -q "reset --prefix" "$CASE/err" && ! grep -q "jq: \|usage" "$CASE/err" && [ ! -s "$CASE/out" ]'
    done
    run reset --prefix "$CASE/p" >"$CASE/out" 2>&1; rc=$?
    check "receipt '$doc': reset restores the originals ($rc)" same_tree "$CASE/p" "$fresh"
    check "receipt '$doc': reset reports what it did" grep -q "restored drive_c/windows/system32/d3d11.dll" "$CASE/out"
    check "receipt '$doc': reset output keeps the stdout contract" stdout_contract "$CASE/out"
  done
}

case_matrix() {
  echo "5: every pair of steps (install of each supported cell, remove of each api), both prefix kinds"
  local cells arch first second base step problems rc
  cells="$(/usr/bin/jq -r '.renderers[] | .id as $r | [.apis[] | select(.status == "supported") | .api] | unique[] | "\($r):\(.)"' "$SHARE/renderers.json") remove:d3d9 remove:d3d10 remove:d3d11 remove:d3d12"
  for arch in win64 win32; do
    for first in $cells; do
      for second in $cells; do
        new_case; mkprefix "$CASE/p" $arch; base=$(snapshot "$CASE/p"); problems=""
        for step in $first $second; do
          if [ "${step%%:*}" = remove ]; then run remove --api ${step#*:} --prefix "$CASE/p" >"$CASE/out" 2>"$CASE/err"
          else run install --api ${step#*:} --renderer ${step%%:*} --prefix "$CASE/p" >"$CASE/out" 2>"$CASE/err"; fi
          rc=$?
          [ $rc = 0 ] || { [ $rc = 1 ] && grep -q "cannot serve" "$CASE/err"; } || problems="$problems $step-failed"
          [ -s "$CASE/out" ] && { stdout_contract "$CASE/out" || problems="$problems $step-stdout"; }
          truthful "$CASE/p" "$base" $arch || problems="$problems after-$step:$TRUTH"
          grep -q "restored builtin" "$CASE/out" && ! truthful "$CASE/p" "$base" $arch && problems="$problems false-restored"
        done
        reset_restores "$CASE/p" "$base" || problems="$problems reset"
        run remove --prefix "$CASE/p" >/dev/null 2>&1; restored "$CASE/p" "$base" || problems="$problems remove-all"
        check "matrix $arch $first -> $second${problems:+:$problems}" [ -z "$problems" ]
        rm -rf "$CASE"
      done
    done
  done
}

case_schema() {
  echo "receipt of another schema"
  local before command rc
  new_case; mkprefix "$CASE/p"
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null
  /usr/bin/jq '.schema = 1' "$CASE/p/.gamebeyond-renderer.json" > "$CASE/r" && mv "$CASE/r" "$CASE/p/.gamebeyond-renderer.json"
  before=$(snapshot "$CASE/p")
  for command in "install --api d3d11 --renderer dxvk" "remove" "status" "status --json"; do
    run $command --prefix "$CASE/p" >/dev/null 2>"$CASE/err"; rc=$?
    check "schema: $command refused ($rc)" [ $rc = 2 ]
    check "schema: $command says to choose the graphics setting again" grep -q "choose the graphics setting again" "$CASE/err"
  done
  check "schema: nothing changed" same_tree "$CASE/p" "$before"
}

case_f5_hash() {
  echo "f5: shasum failing"
  local before rc
  new_case; mkprefix "$CASE/p"; before=$(snapshot "$CASE/p")
  GBE_BROKEN_SHASUM=1 shimmed install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null 2>&1; rc=$?
  check "f5: install fails when shasum fails" [ $rc != 0 ]
  check "f5: install with failed shasum leaves the prefix unchanged" same_tree "$CASE/p" "$before"
  new_case; mkprefix "$CASE/p"
  run install --api d3d9 --renderer dxvk --prefix "$CASE/p" >/dev/null
  check "f5: status not verified when shasum fails" \
    [ "$(GBE_BROKEN_SHASUM=1 shimmed status --prefix "$CASE/p" --json | /usr/bin/jq -r .verified.d3d9)" = false ]
  /usr/bin/jq '.entries[].files[].sha256 = ""' "$CASE/p/.gamebeyond-renderer.json" > "$CASE/r" && mv "$CASE/r" "$CASE/p/.gamebeyond-renderer.json"
  check "f5: an empty recorded hash is never verified" \
    [ "$(GBE_BROKEN_SHASUM=1 shimmed status --prefix "$CASE/p" --json | /usr/bin/jq -r .verified.d3d9)" = false ]
}

[ $# -gt 0 ] || set -- f1_newline f1_crafted f2_copy f3_readonly f3_disk f3_signal f4_overlap a3_refuse a4_unknown a1_lock a5_leftovers slash lock_edges receipt_shapes schema f5_hash matrix
for c in "$@"; do "case_$c"; done
echo "$WHICH: $pass pass, $fail fail"
