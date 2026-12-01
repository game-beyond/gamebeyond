# Identical files share storage. Most of a prefix's Windows folder is the
# engine's own DLLs copied in, and every environment carries the same engine;
# on APFS a file can be replaced by a clone of an identical one, sharing its
# blocks until either is written. Every environment stays a complete folder of
# ordinary files: nothing points elsewhere, so a moved or copied one loses
# nothing. Elsewhere, or without an identical file, nothing changes.
#
# Only the engine and drive_c/windows are walked: that is where the copies
# are. Program Files, users and ProgramData hold games and saves, which no
# other environment has byte for byte, and walking 100 GB of them would cost
# minutes for nothing.

# A crash between clone and rename leaves this beside the file, complete.
COMPACT_SUFFIX='.compacting'

# Compacts the stopped environment at ROOT; callers make sure it is stopped and
# hold its lock. Donors: another environment on the same disk, for the same
# file at the same place, then the environment's own
# engine for its Windows files. In that order, so the Windows files end up
# sharing the blocks the engine shares with the other environment.
compact_environment() {
  local root engine windows donor='' free_before free_after freed
  root=$(cd "$1" && pwd -P) || return 0
  [[ "$(volume_type "$root")" == apfs ]] || return 0
  engine="$root/Contents/SharedSupport/gamebeyond-engine"
  windows="$root/Contents/SharedSupport/prefix/drive_c/windows"
  [[ -d "$engine" && ! -L "$engine" ]] || return 0
  [[ "$(stat -f %d "$engine")" == "$(stat -f %d "$root")" ]] || return 0
  [[ -d "$windows" && ! -L "$windows" ]] || windows=''
  find "$engine" ${windows:+"$windows"} -type f -name ".*$COMPACT_SUFFIX" -delete 2>/dev/null || true
  free_before=$(free_kilobytes "$root") || free_before=0
  COMPACTED_FILES=0
  COMPACTED_BYTES=0
  donor=$(compact_donor "$root") || donor=''
  if [[ -n "$donor" ]]; then
    refuse_if_started "$root"
    printf 'Sharing the engine with another environment on this disk...\n'
    share_identical_files "$root" "$donor" /dev/null \
      <(list_regular_files "$donor/Contents/SharedSupport/gamebeyond-engine") \
      <(list_regular_files "$engine")
  fi
  if [[ -n "$windows" ]]; then
    refuse_if_started "$root"
    printf 'Sharing Windows files with the engine...\n'
    share_identical_files "$root" "$donor" <(list_regular_files "$engine") \
      <([[ -z "$donor" ]] || list_regular_files "$donor/Contents/SharedSupport/prefix/drive_c/windows") \
      <(list_regular_files "$windows")
  fi
  # Free space is the disk's as a whole, so others writing meanwhile blur it,
  # and a local snapshot keeps the replaced blocks until it is deleted.
  free_after=$(free_kilobytes "$root") || free_after=0
  freed=$(( (${free_after:-0} - ${free_before:-0}) / 1024 ))
  (( freed > 0 )) || freed=0
  printf 'Shared %d files (%d MB); the disk has about %d MB more free space.\n' \
    "$COMPACTED_FILES" $(( COMPACTED_BYTES / 1048576 )) "$freed"
}

# Another environment kept on ROOT's disk, base ones first: one with the same
# engine, or else any. Engines built days apart are mostly the same files, and
# every file is compared before it is shared.
compact_donor() {
  local root="$1" device candidate real other=''
  device=$(stat -f %d "$root")
  for candidate in "$ENVIRONMENTS"/.base*.app "$ENVIRONMENTS"/*.app; do
    real=$(cd "$candidate" 2>/dev/null && pwd -P) || continue
    [[ "$real" != "$root" && "$(stat -f %d "$real")" == "$device" ]] || continue
    [[ -f "$real/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json" ]] || continue
    if cmp -s "$real/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json" \
      "$root/Contents/SharedSupport/gamebeyond-engine/MANIFEST.json"; then
      printf '%s\n' "$real"
      return 0
    fi
    [[ -n "$other" ]] || other="$real"
  done
  [[ -n "$other" ]] && printf '%s\n' "$other"
}

# Before replacing files after a walk that can take a while: the selected
# environment, when ROOT is it, must still not be running. A game started
# just before compact took the lock passed its busy check unseen.
refuse_if_started() {
  [[ "$(cd "$WRAPPER" 2>/dev/null && pwd -P)" == "$1" ]] || return 0
  ! environment_running ||
    die "$ENV_ID started while it was being compacted; files shared so far stay as they are, quit it to share the rest"
}

free_kilobytes() {
  df -k "$1" | awk 'NR == 2 { print $4 }'
}

# size, link count, mode (setuid, setgid and sticky too) and path of every
# regular file; symlinks are not followed.
list_regular_files() {
  [[ -d "$1" ]] || return 0
  find "$1" -type f -exec stat -f '%z%t%l%t%Mp%Lp%t%N' {} + 2>/dev/null || true
}

# Pairs each target with its candidate donors of the same size, best first,
# and replaces it with a clone of the first that proves identical. Lists, as
# list_regular_files prints them: files to match by name (the engine), DONOR's
# files to match by place, and the targets. A file with other hard links is
# left alone: replacing it would split it from them.
share_identical_files() {
  local root="$1" donor="$2" target candidate size mode shared=''
  while IFS=$'\t' read -r target candidate size mode; do
    [[ "$target" != "$shared" ]] || continue
    if share_file "$target" "$candidate" "$mode"; then
      shared="$target"
      COMPACTED_FILES=$(( COMPACTED_FILES + 1 ))
      COMPACTED_BYTES=$(( COMPACTED_BYTES + size ))
    fi
  done < <(awk -F '\t' -v root="$root" -v donor="$donor" '
    FILENAME == ARGV[1] {
      name = $4; sub(/.*\//, "", name)
      by_name[name SUBSEP $1] = by_name[name SUBSEP $1] "\t" $4
      next
    }
    FILENAME == ARGV[2] { size_at[substr($4, length(donor) + 2)] = $1; next }
    $1 > 0 && $2 == 1 {
      name = $4; sub(/.*\//, "", name)
      # syswow64 holds the 32-bit side; elsewhere it is 64-bit but in a 32-bit prefix.
      preferred = ($4 ~ /\/syswow64\//) ? "/i386-windows/" : "/x86_64-windows/"
      count = split(substr(by_name[name SUBSEP $1], 2), candidates, "\t")
      for (i = 1; i <= count; i++) if (index(candidates[i], preferred)) print $4 "\t" candidates[i] "\t" $1 "\t" $3
      for (i = 1; i <= count; i++) if (!index(candidates[i], preferred)) print $4 "\t" candidates[i] "\t" $1 "\t" $3
      relative = substr($4, length(root) + 2)
      if ((relative in size_at) && size_at[relative] == $1) print $4 "\t" donor "/" relative "\t" $1 "\t" $3
    }' "$3" "$4" "$5")
}

# Clones CANDIDATE beside TARGET, gives it TARGET's MODE and times, and renames
# it over TARGET only if it then matches TARGET in content and metadata: the
# whole mode, so a special bit chmod cannot set leaves it alone, and no ACL on
# either, which the clone would not carry over. The rename is atomic: TARGET
# is at every moment either the old file or the verified clone. Anything
# unexpected leaves TARGET as it was.
share_file() {
  local target="$1" candidate="$2" mode="$3" temporary metadata listing
  temporary="${target%/*}/.${target##*/}$COMPACT_SUFFIX"
  [[ -f "$target" && ! -L "$target" && -f "$candidate" && ! -L "$candidate" ]] || return 1
  if [[ -e "$temporary" || -L "$temporary" ]]; then
    /bin/rm -f "$temporary"
    [[ ! -e "$temporary" && ! -L "$temporary" ]] || return 1
  fi
  if cp -c "$candidate" "$temporary" 2>/dev/null &&
    chmod "$mode" "$temporary" &&
    touch -r "$target" "$temporary" &&
    metadata=$(stat -f '%Mp%Lp %u %g %f %l %Fm' "$temporary" "$target") &&
    [[ "${metadata%%$'\n'*}" == "${metadata#*$'\n'}" ]] &&
    listing=$(/bin/ls -lde "$temporary" "$target") &&
    [[ "$listing" != *$'\n '[0-9]*:* ]] &&
    same_extended_attributes "$temporary" "$target" &&
    cmp -s "$temporary" "$target" &&
    mv -f "$temporary" "$target" 2>/dev/null; then
    return 0
  fi
  /bin/rm -f "$temporary"
  return 1
}

# Every extended attribute but provenance, which names the app that wrote the
# file rather than anything about its content, and which cannot be set. Most
# files have none other, which one listing of both shows.
same_extended_attributes() {
  local line
  while IFS= read -r line; do
    [[ "$line" == *': com.apple.provenance' ]] && continue
    [[ "$(extended_attributes "$1")" == "$(extended_attributes "$2")" ]]
    return
  done < <(xattr "$1" "$2" 2>/dev/null)
  return 0
}

extended_attributes() {
  local name
  while IFS= read -r name; do
    [[ "$name" == com.apple.provenance ]] || printf '%s=%s\n' "$name" "$(xattr -px "$name" "$1")"
  done < <(xattr "$1" 2>/dev/null)
}

compact_current_environment() {
  require_wrapper
  lock_environment "$ENV_ID"
  require_stopped
  compact_environment "$WRAPPER"
}
