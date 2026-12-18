# Where an environment's files live. A moved environment leaves a symlink at
# its usual path under ENVIRONMENTS, so every path the runtime, the app and
# Wine build stays the same; only the data sits elsewhere, such as an external
# disk.

# A symlink whose target is gone: the disk holding it is not connected.
environment_offline() {
  [[ -L "${1:-$WRAPPER}" && ! -d "${1:-$WRAPPER}" ]]
}

# The file system a folder is on, such as apfs, hfs or exfat.
volume_type() {
  local device
  # mount prints "<device> on <path> (<type>, ...)"; diskutil wants a volume,
  # not any folder on it.
  device=$(df -P "$1" | awk 'NR == 2 { print $1 }')
  mount | awk -v device="$device" '$1 == device { sub(/^.*\(/, ""); sub(/,.*/, ""); print; exit }'
}

# Wine prefixes need symlinks and Unix permissions, which exFAT, FAT and NTFS
# do not keep.
require_unix_volume() {
  local type
  type=$(volume_type "$1")
  [[ -n "$type" ]] || die "cannot tell what kind of disk $1 is on"
  case "$type" in
    apfs|hfs) ;;
    *) die "$1 is formatted $type; environments need APFS or Mac OS Extended" ;;
  esac
}

# Copies with a percentage on its own line every few seconds, which the app
# shows as progress; a large game takes many minutes to copy. Cancelling (a
# signal, or the app no longer reading) stops the copy and removes what it
# made; the original was never touched. That stays so after a finished copy,
# until the caller's next trap replaces it: until then it is only staging.
# The third argument is the source's size in kilobytes, measured once by the
# caller.
copy_with_progress() {
  local source="$1" total="$3" copied
  COPY_TARGET="$2"
  ditto "$source" "$COPY_TARGET" &
  COPIER=$!
  trap abandon_copy TERM INT HUP PIPE
  # A sleep in the background, so a signal is handled at once, not after it.
  while sleep 5 & wait $! && kill -0 "$COPIER" 2>/dev/null; do
    copied=$(du -sk "$COPY_TARGET" 2>/dev/null | cut -f1) || copied=0
    printf 'Copying... %d%%\n' $(( copied * 100 / (total > 0 ? total : 1) )) || abandon_copy
  done
  local status=0
  wait "$COPIER" || status=$?
  return "$status"
}

abandon_copy() {
  trap '' TERM INT HUP PIPE
  kill "$COPIER" 2>/dev/null || true
  wait "$COPIER" 2>/dev/null || true
  /bin/rm -rf "$COPY_TARGET"
  die "moving was cancelled; $ENV_ID is unchanged"
}

# A moved environment's name, kept beside its link: the property list holding
# it is on a disk that may not be connected.
environment_name_record() {
  printf '%s\n' "$ENVIRONMENTS/.$1.name"
}

# Takes the name when the caller has read it already. The listing calls this
# every few seconds, so an unchanged record is left as it is.
remember_environment_name() {
  local label record recorded=""
  if [[ $# -gt 0 ]]; then
    label="$1"
  else
    label=$(plutil -extract 'GameBeyond Name' raw "$PLIST" 2>/dev/null) || label=""
  fi
  record=$(environment_name_record "$ENV_ID")
  if [[ -L "$WRAPPER" && -n "$label" ]]; then
    IFS= read -r recorded 2>/dev/null < "$record" || true
    [[ "$recorded" == "$label" ]] || printf '%s\n' "$label" > "$record"
  elif [[ -e "$record" ]]; then
    /bin/rm -f "$record"
  fi
}

# Whether PID, named by PATH (a lock holding it, or a folder named after it),
# is still the process that made PATH: alive, and started no later than PATH
# was last written. After a crash or a power loss the pid may since belong to
# an unrelated process, which then started later; that one holds nothing.
owner_alive() {
  local path="$1" owner="$2" started written
  [[ "$owner" =~ ^[0-9]+$ ]] || return 1
  started=$(LC_ALL=C ps -o lstart= -p "$owner" 2>/dev/null) || return 1
  started=$(LC_ALL=C date -j -f '%a %b %e %T %Y' "$(printf '%s' "$started" | sed 's/ *$//')" +%s 2>/dev/null) ||
    return 0
  written=$(stat -f %m "$path" 2>/dev/null) || return 0
  (( started <= written ))
}

# Creates LOCK holding this pid, only if it does not exist: the pid is written
# to a file of its own first and hard-linked into place, so no reader ever
# sees a lock without its pid (what shlock did; lockf would need a process
# kept open to hold the lock, and leaves no pid for owner_alive). link(1), not
# ln: ln links into a folder, or a link to one, of that name.
create_lock() {
  local lock="$1" pending="$1.taking-$$" created=0
  /bin/rm -f "$pending"
  { printf '%s\n' $$ > "$pending"; } 2>/dev/null || return 1
  /bin/link "$pending" "$lock" 2>/dev/null && created=1
  /bin/rm -f "$pending"
  (( created ))
}

# Removes FILE when the process named in it is gone. It is renamed away
# first, so of two removers only one takes it, and put back if it was not the
# stale one. Unreadable, such as a link to nothing, is stale; the rename moves
# the link itself, never what it points at. A folder is never a lock.
remove_stale_lock() {
  local file="$1" holder
  [[ ! -d "$file" ]] || return 1
  holder=$(cat "$file" 2>/dev/null) || holder=""
  ! owner_alive "$file" "$holder" || return 1
  /bin/mv "$file" "$file.$$" 2>/dev/null || return 1
  if [[ "$(cat "$file.$$" 2>/dev/null)" != "$holder" ]]; then
    /bin/link "$file.$$" "$file" 2>/dev/null || true
    /bin/rm -f "$file.$$"
    return 1
  fi
  /bin/rm -f "$file.$$"
}

# Takes LOCK for this process, or fails while a running process holds it. A
# stale one is taken over by one taker at a time, holding LOCK.takeover, made
# the same way: unguarded, a taker moving a fresh lock aside to check it let
# a third create one in the gap, and two held it.
take_lock() {
  local lock="$1" pending taken=1
  # what takers killed outright left beside the locks in this folder
  for pending in "${lock%/*}"/.*.taking-* "${lock%/*}"/*.taking-*; do
    [[ -f "$pending" ]] || continue
    owner_alive "$pending" "${pending##*.taking-}" || /bin/rm -f "$pending"
  done
  create_lock "$lock" && return 0
  create_lock "$lock.takeover" ||
    { remove_stale_lock "$lock.takeover" && create_lock "$lock.takeover"; } || return 1
  remove_stale_lock "$lock" && create_lock "$lock" && taken=0
  /bin/rm -f "$lock.takeover"
  return "$taken"
}

# One command at a time changes an environment: whoever moves, removes,
# creates or puts it back holds Environments/.<id>.app.lock until it exits,
# and a sweep touches an id's leftovers only holding that lock. So no
# leftover of a live command is ever swept, whatever its pid; one this
# process holds is not taken again.
LOCKED_ENVIRONMENT=""
environment_lock() {
  printf '%s\n' "$ENVIRONMENTS/.$1.app.lock"
}

lock_environment() {
  [[ "$LOCKED_ENVIRONMENT" != "$1" ]] || return 0
  mkdir -p "$ENVIRONMENTS"
  take_lock "$(environment_lock "$1")" || die "$1 is busy with another command"
  LOCKED_ENVIRONMENT="$1"
  on_exit finish_command
}

# Starting Wine takes no lock, since a game must not hold one while it plays;
# it only refuses while another command holding the lock is running. So does
# every command that changes an environment (see the dispatch in
# bin/gamebeyond); this process's own lock never stops it.
require_not_busy() {
  ! environment_busy || die "$ENV_ID is busy with another command; try again when it finishes"
}

environment_busy() {
  local lock holder
  lock=$(environment_lock "$ENV_ID")
  holder=$(cat "$lock" 2>/dev/null) || return 1
  [[ "$holder" != "$$" ]] && owner_alive "$lock" "$holder"
}

# A new environment cut short goes before its lock does, so no other command
# sees it half made. Then every lock this process holds goes.
DISCARD_ON_EXIT=""
finish_command() {
  [[ -z "$DISCARD_ON_EXIT" ]] || discard_new_environment || true
  local lock
  for lock in "$ENVIRONMENTS"/.*.lock; do
    [[ "$(cat "$lock" 2>/dev/null)" != "$$" ]] || /bin/rm -f "$lock"
  done
}

# Runs a command holding ID's lock, or fails at once if another holds it.
with_environment_lock() {
  local id="$1" status=0
  shift
  if [[ "$id" == "$LOCKED_ENVIRONMENT" ]]; then "$@"; return; fi
  take_lock "$(environment_lock "$id")" || return 1
  "$@" || status=$?
  /bin/rm -f "$(environment_lock "$id")"
  return "$status"
}

# The id a leftover's path belongs to.
leftover_id() {
  local name="${1##*/}"
  case "$name" in
    .removing-*) name=${name#.removing-}; printf '%s\n' "${name%-*}" ;;
    .*.app.*) name=${name#.}; printf '%s\n' "${name%.app.*}" ;;
    *) printf '%s\n' "${name%.app}" ;;
  esac
}

# What a killed or failed command left: a staging copy, a renamed-away
# original or a copy ready to go in place, and a name kept for a link that is
# not there. In a folder of your own only this environment's leftovers are
# touched. Sweeping Environments also sweeps every leftover recorded
# elsewhere, such as on the disk a game moved off, once that disk is
# connected.
sweep_leftovers() {
  local folder="$1" pattern="${2:-*}" leftover record id
  for leftover in "$folder"/.$pattern.app.moving-* "$folder"/.$pattern.app.original-* \
    "$folder"/.$pattern.app.ready-* "$folder"/.removing-$pattern-*; do
    [[ -e "$leftover" ]] || continue
    with_environment_lock "$(leftover_id "$leftover")" sweep_leftover "$leftover" || true
  done
  [[ "$folder" == "$ENVIRONMENTS" ]] || return 0
  sweep_recorded_leftovers
  for record in "$ENVIRONMENTS"/.*.name; do
    [[ -f "$record" ]] || continue
    id=${record##*/.}
    with_environment_lock "${id%.name}" sweep_name_record "${id%.name}" || true
  done
}

# A name goes with its link, but not while a recorded copy of that game may
# still be linked again.
sweep_name_record() {
  [[ ! -e "$ENVIRONMENTS/$1.app" && ! -L "$ENVIRONMENTS/$1.app" ]] || return 0
  ! grep -q "/$1\.app\$" "$LEFTOVER_RECORD" 2>/dev/null || return 0
  /bin/rm -f "$(environment_name_record "$1")"
}

# Fails while it is kept, as it cannot be told yet what to do with it. An
# original renamed away to be swapped for a link, or a ready copy made to
# replace one, is put back when there is no <id>.app: it is then the only
# copy listed, and complete, as a deleted copy is renamed .removing- first.
# Otherwise an original goes only when the link is there (the move was done),
# and a ready copy only while the link works (the move never got to it); a
# ready copy also goes in place of a link to nothing on a disk that is
# connected (the folder renamed ready on one disk). Beside any other folder
# of that id either is left alone. What is put back is named in RESTORED,
# `<wrapper>@<pid>`, for sweep_stranded_copy.
RESTORED=" "
sweep_leftover() {
  local leftover="$1" owner="${1##*-}" wrapper target
  [[ -e "$leftover" && "$owner" =~ ^[0-9]+$ ]] || return 0
  case "$leftover" in
    */.*.app.original-*|*/.*.app.ready-*)
      wrapper=${leftover%.*-*}
      wrapper="${wrapper%/*}/${wrapper##*/.}"
      if [[ ! -e "$wrapper" && ! -L "$wrapper" ]]; then
        mv "$leftover" "$wrapper" || return 1
        RESTORED+="$wrapper@$owner "
        return 0
      fi ;;
  esac
  case "$leftover" in
    */.*.app.original-*)
      [[ -L "$wrapper" ]] || return 1 ;;
    */.*.app.ready-*)
      [[ -L "$wrapper" ]] || return 1
      if [[ ! -d "$wrapper" ]]; then
        target=$(readlink "$wrapper") || return 1
        # Its disk is not connected: the copy there may be the newer one.
        [[ -d "${target%/*}" ]] || return 1
        /bin/rm "$wrapper" && mv "$leftover" "$wrapper" || return 1
        RESTORED+="$wrapper@$owner "
        return 0
      fi ;;
  esac
  /bin/rm -rf "$leftover"
}

# Gone with the environment when it is removed, so no sweep brings it back:
# a recorded copy elsewhere is left as it is, no longer to be linked again.
discard_move_leftovers() {
  local leftover removing="$ENVIRONMENTS/.removing-$1-$$" copies
  for leftover in "$ENVIRONMENTS/.$1.app.original-"* "$ENVIRONMENTS/.$1.app.ready-"*; do
    [[ -e "$leftover" ]] || continue
    mv "$leftover" "$removing" && /bin/rm -rf "$removing"
  done
  [[ -f "$LEFTOVER_RECORD" ]] || return 0
  copies=$(grep "/$1\.app\$" "$LEFTOVER_RECORD") || return 0
  with_leftover_record drop_leftover_lines "$copies" ""
}

# Leftovers made outside Environments, a line each: the pid of the process
# making it and its path, written before it is made. A disk that comes and
# goes cannot be found by looking, so a line stays while its environment's
# lock is held or its folder is not there. A path ending in -<pid> is swept as above; an
# <id>.app is a whole copy a crash could strand, swept by
# sweep_stranded_copy.
LEFTOVER_RECORD="$ENVIRONMENTS/.leftovers"

# Runs a command holding the record's lock. Every hold is short; a lock whose
# process is gone is taken over, and one that never frees is not waited on.
with_leftover_record() {
  local tries=0 status=0 locked=""
  while (( tries++ < 50 )); do
    take_lock "$LEFTOVER_RECORD.lock" && { locked=1; break; }
    sleep 0.1
  done
  "$@" || status=$?
  [[ -z "$locked" ]] || /bin/rm -f "$LEFTOVER_RECORD.lock"
  return "$status"
}

note_leftover() {
  with_leftover_record append_leftover_line "$$ $1"
}

append_leftover_line() {
  printf '%s\n' "$1" >> "$LEFTOVER_RECORD"
}

# Every line recording PATH goes, whichever process wrote it.
forget_leftover() {
  [[ -f "$LEFTOVER_RECORD" ]] || return 0
  with_leftover_record drop_leftover_lines "" "$1"
}

# Drops the given lines, and those recording PATH, rewriting the record in
# full; a line appended meanwhile waits for the lock, so none is lost.
drop_leftover_lines() {
  local remaining
  [[ -f "$LEFTOVER_RECORD" ]] || return 0
  remaining=$(DROPPED="$1" FORGOTTEN="$2" awk '
    BEGIN { count = split(ENVIRON["DROPPED"], lines, "\n"); for (i = 1; i <= count; i++) dropped[lines[i]] = 1 }
    $0 in dropped { next }
    { path = $0; sub(/^[0-9]+ /, "", path) }
    ENVIRON["FORGOTTEN"] != "" && path == ENVIRON["FORGOTTEN"] { next }
    { print }' "$LEFTOVER_RECORD")
  if [[ -n "$remaining" ]]; then
    printf '%s\n' "$remaining" > "$LEFTOVER_RECORD.$$" && mv "$LEFTOVER_RECORD.$$" "$LEFTOVER_RECORD"
  else
    /bin/rm -f "$LEFTOVER_RECORD"
  fi
}

# The record's lock is held to read and to rewrite, not while deleting, which
# can take minutes. Lines without a pid are an older version's.
sweep_recorded_leftovers() {
  local lines line owner leftover dropped=""
  [[ -f "$LEFTOVER_RECORD" ]] || return 0
  lines=$(with_leftover_record cat "$LEFTOVER_RECORD" 2>/dev/null) || return 0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    owner="" leftover="$line"
    if [[ "$line" =~ ^[0-9]+\ / ]]; then
      owner=${line%% *}
      leftover=${line#* }
    fi
    [[ -d "${leftover%/*}" ]] || continue
    if [[ "${leftover##*/}" == .* ]]; then
      with_environment_lock "$(leftover_id "$leftover")" sweep_leftover "$leftover" || continue
    else
      with_environment_lock "$(leftover_id "$leftover")" sweep_stranded_copy "$leftover" "$owner" || continue
    fi
    dropped+="$line"$'\n'
  done <<< "$lines"
  [[ -z "$dropped" ]] || with_leftover_record drop_leftover_lines "$dropped" ""
}

# A whole <id>.app a crash left unlisted, recorded by OWNER: the new copy
# moving out, the old one moving home or between disks, each complete once it
# has that name. With no <id>.app, or a link to nothing on a disk that is
# connected, it is linked again, never deleted. It goes only when it cannot
# be the environment: the link resolves to another folder, or this sweep just
# put back the copy that same move set aside. The line is kept while the
# link's disk is not connected; beside any other folder the copy is left as
# it is.
sweep_stranded_copy() {
  local copy="$1" owner="$2" wrapper="$ENVIRONMENTS/${1##*/}" listed target
  [[ -e "$copy" || -L "$copy" ]] || return 0
  [[ "$copy" == *.app ]] || return 1
  if [[ ! -e "$wrapper" ]]; then
    [[ -d "$copy" ]] || return 1
    if [[ -L "$wrapper" ]]; then
      target=$(readlink "$wrapper") || return 1
      [[ -d "${target%/*}" ]] || return 1
    fi
    ln -sfn "$copy" "$wrapper"
    return
  fi
  [[ -d "$wrapper" ]] || return 1
  if [[ -L "$wrapper" ]]; then
    [[ "$(readlink "$wrapper")" != "$copy" ]] || return 0
    listed=$(cd "$wrapper" && pwd -P) || return 1
    [[ "$listed" != "$(cd "$copy" 2>/dev/null && pwd -P)" ]] || return 0
  else
    [[ -n "$owner" && "$RESTORED" == *" $wrapper@$owner "* ]] || return 0
  fi
  /bin/rm -rf "$copy"
}

# Moves this environment's folder into DESTINATION, or back home when
# DESTINATION is the default Environments folder. Every step that must succeed
# says so, rather than relying on errexit, which a caller's `if` turns off.
move_environment() {
  local destination="$1" home current final staging needed free copied="" path
  lock_environment "$ENV_ID"
  # First, as a crash may have left this environment to be put back.
  sweep_leftovers "$ENVIRONMENTS"
  environment_offline && die "$ENV_ID is on a disk that is not connected"
  require_environment
  require_stopped
  [[ -d "$destination" ]] || die "no such folder: $destination"
  destination=$(cd "$destination" && pwd -P) || die "cannot open $1"
  home=$(cd "$ENVIRONMENTS" && pwd -P) || die "cannot open $ENVIRONMENTS"
  current=$(cd "$WRAPPER" && pwd -P) || die "cannot open $WRAPPER"
  sweep_leftovers "$(dirname "$current")" "$ENV_ID"

  if [[ "$destination" == "$home" ]]; then
    [[ -L "$WRAPPER" ]] || die "$ENV_ID is already in its default location"
    final="$WRAPPER"
  else
    final="$destination/$ENV_ID.app"
    [[ "$current" != "$final" ]] || die "$ENV_ID is already there"
    [[ "$final/" != "$current/"* ]] || die "cannot move an environment inside itself"
    [[ ! -e "$final" && ! -L "$final" ]] || die "$final already exists"
    require_unix_volume "$destination"
  fi

  # Kept by the sweep beside a folder of that id, with this process's pid
  # since taken: renaming onto one would move into it.
  for path in "$ENVIRONMENTS/.$ENV_ID.app.original-$$" "$ENVIRONMENTS/.$ENV_ID.app.ready-$$"; do
    [[ ! -e "$path" && ! -L "$path" ]] || die "an earlier move's leftover is in the way: $path"
  done

  # Same disk: a rename, instant. Another disk: copy first, so an interrupted
  # copy leaves the original untouched.
  if [[ "$(stat -f %d "$current")" == "$(stat -f %d "$destination")" ]]; then
    staging="$current"
  else
    # What a cancelled or crashed earlier move left behind.
    sweep_leftovers "$destination" "$ENV_ID"
    needed=$(du -sk "$current" | cut -f1) || die "cannot measure $ENV_ID"
    free=$(df -k "$destination" | awk 'NR == 2 { print $4 }') || die "cannot measure $destination"
    (( needed < free )) ||
      die "not enough space: needs $(( needed / 1048576 + 1 )) GB, $(( free / 1048576 )) GB free"
    staging="$destination/.$ENV_ID.app.moving-$$"
    note_leftover "$staging"
    printf 'Copying %d GB to %s...\n' $(( needed / 1048576 + 1 )) "$destination"
    if ! copy_with_progress "$current" "$staging" "$needed"; then
      /bin/rm -rf "$staging"
      die "copying failed; $ENV_ID is unchanged"
    fi
    # The copier is done; its pid may be reused while this runs.
    COPIER=''
    # Still staging, so a cancel here leaves the original as it was.
    compact_environment "$staging"
    copied=1
  fi

  # A game started just before this took the lock passed its busy check and
  # require_stopped did not see it yet: it has been writing to the original,
  # whose saves would go with it. Nothing is switched then.
  if environment_running; then
    [[ -z "$copied" ]] || /bin/rm -rf "$staging"
    die "$ENV_ID started while it was being moved, so it was not moved; quit it and move it again"
  fi
  # Renames only from here, quick, and not to be interrupted halfway: a
  # signal between two of them could leave no Environments/<id>.app at all.
  trap '' TERM INT HUP PIPE
  switch_environment || {
    trap - TERM INT HUP PIPE
    [[ -z "$copied" ]] || /bin/rm -rf "$staging"
    [[ -e "$WRAPPER" || -L "$WRAPPER" ]] ||
      die "moving failed partway; the next command puts $ENV_ID back"
    die "moving failed; $ENV_ID is unchanged"
  }
  remember_environment_name
  OLD_COPY_KEPT=""
  # Only a copy leaves an original to delete; a rename does not.
  [[ -z "$copied" ]] || remove_old_copy
  # Done, whether or not anyone still reads: a caller carries on.
  [[ -n "$OLD_COPY_KEPT" ]] || printf 'Moved to %s.\n' "$final" 2>/dev/null || true
  trap - TERM INT HUP PIPE
  # the last game may have left a disk
  tidy_disk_bases
}

# The original goes last and can take minutes. The move is done by then, so a
# cancel stops only the delete and the command carries on: what is left keeps
# its .removing- name for the next sweep. One deleted where it is, under the
# name of an environment, is not cancelled midway. Signals stay ignored after,
# until move_environment is done.
remove_old_copy() {
  REMOVER=""
  if [[ -n "$DELETE_IN_PLACE" ]]; then
    printf 'Removing the old copy...\n' 2>/dev/null || true
    /bin/rm -rf "$LEFTOVER"
    return 0
  fi
  trap keep_old_copy TERM INT HUP PIPE
  printf 'Removing the old copy...\n' || keep_old_copy
  if [[ -z "$OLD_COPY_KEPT" ]]; then
    /bin/rm -rf "$LEFTOVER" &
    REMOVER=$!
    wait "$REMOVER" || true
  fi
  trap '' TERM INT HUP PIPE
}

keep_old_copy() {
  trap '' TERM INT HUP PIPE
  OLD_COPY_KEPT=1
  # Reaped here, or the shell reports it killed as the last line.
  [[ -z "$REMOVER" ]] || { kill "$REMOVER" 2>/dev/null; wait "$REMOVER" 2>/dev/null; } || true
  printf 'Moved to %s; the old copy will be cleared later.\n' "$final" 2>/dev/null || true
}

# move_environment's last step: puts staging at final and points the link at
# it, undoing what it did if a step fails. LEFTOVER is the original, which
# only a copy leaves to delete, renamed to .removing-<id>-<pid> so that a
# delete cut short is recognised as a leftover rather than an environment.
# Each whole copy a crash among these renames could leave unlisted is
# recorded first, the new one first, and forgotten once the link is settled,
# so that a sweep links it again: the new one moving out, the old one moving
# home or from one folder elsewhere to another. A failure keeps the lines,
# which a sweep then drops as the link shows.
switch_environment() {
  local guarded previous="" path
  LEFTOVER="$(dirname "$current")/.removing-$ENV_ID-$$"
  DELETE_IN_PLACE=""
  [[ -z "$copied" ]] || note_leftover "$LEFTOVER"
  if [[ "$final" == "$WRAPPER" ]]; then guarded="$current"; else guarded="$final"; fi
  note_leftover "$guarded"
  if [[ "$final" != "$WRAPPER" && -L "$WRAPPER" ]]; then
    previous="$current"
    note_leftover "$previous"
  fi
  if [[ "$final" == "$WRAPPER" ]]; then
    link_home || return 1
  else
    link_away || return 1
  fi
  for path in "$guarded" "$previous"; do
    [[ -z "$path" || "$LEFTOVER" == "$path" ]] || forget_leftover "$path"
  done
}

# Renamed ready beside the link first, so a crash once the link is gone
# leaves a complete copy that the next sweep puts in its place. So does a
# failure once the link is gone and cannot be made again.
link_home() {
  local ready="$ENVIRONMENTS/.$ENV_ID.app.ready-$$"
  mv "$staging" "$ready" || return 1
  if /bin/rm "$WRAPPER"; then
    if mv "$ready" "$WRAPPER"; then
      [[ -z "$copied" ]] || retire_old_copy "$current"
      return 0
    fi
    ln -s "$current" "$WRAPPER" || return 1
  fi
  mv "$ready" "$staging"
  return 1
}

link_away() {
  local original
  mv "$staging" "$final" || return 1
  if [[ -L "$WRAPPER" ]]; then
    if ln -sfn "$final" "$WRAPPER"; then
      [[ -z "$copied" ]] || retire_old_copy "$current"
      return 0
    fi
  elif [[ -e "$WRAPPER" ]]; then
    # The original folder, now copied: renamed away before deleting, as
    # remove_environment does, so nothing writes into it meanwhile. Named
    # apart from a removal's, so that a crash before the link is made puts it
    # back rather than deleting it.
    original="$ENVIRONMENTS/.$ENV_ID.app.original-$$"
    if mv "$WRAPPER" "$original"; then
      if ln -s "$final" "$WRAPPER"; then
        retire_old_copy "$original"
        return 0
      fi
      mv "$original" "$WRAPPER"
    fi
  else
    ln -s "$final" "$WRAPPER" && return 0
  fi
  # A rename is put back; a copy goes.
  if [[ -n "$copied" ]]; then /bin/rm -rf "$final"; else mv "$final" "$current"; fi
  return 1
}

# Renames the copied original to LEFTOVER. Failing that, it is deleted where
# it is, recorded so that a sweep finishes a delete cut short.
retire_old_copy() {
  mv "$1" "$LEFTOVER" && return 0
  LEFTOVER="$1"
  DELETE_IN_PLACE=1
  [[ "$1" == "$guarded" || "$1" == "$previous" ]] || note_leftover "$1"
}

# Checked before anything is built, so a wrong folder fails at once rather
# than after the environment is made.
require_destination() {
  [[ -d "$1" ]] || die "no such folder: $1"
  require_unix_volume "$1"
}

# An environment made before is moved into FOLDER; a new one is made there
# (create_wrapper). Nothing to do without one, or when it is already there,
# elsewhere or FOLDER is the default.
place_environment() {
  [[ -n "$1" ]] || return 0
  if [[ -L "$WRAPPER" ]]; then
    [[ "$(cd "$(dirname "$(readlink "$WRAPPER")")" 2>/dev/null && pwd -P)" != "$(cd "$1" && pwd -P)" ]] || return 0
    printf '%s is already kept in %s; it stays there.\n' "$ENV_ID" "$(dirname "$(readlink "$WRAPPER")")"
    return 0
  fi
  [[ "$(cd "$1" && pwd -P)" != "$(cd "$ENVIRONMENTS" && pwd -P)" ]] || return 0
  move_environment "$1"
}
