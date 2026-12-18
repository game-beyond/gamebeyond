# What a new environment is cloned from. The main bases are kept in
# Environments (BASE_ENV, BASE_ENV_WINXP32, made by build_base_env). A clone
# is instant only on the disk it is made from, so a games folder on another
# APFS disk gets a copy of its own: made by the first new environment there,
# hidden in that folder and listed in DISK_BASES so that cleanup finds it.
# Every environment on that disk after it is an instant clone, made where it
# stays, instead of one made at home, copied over and shared file by file.
# Everything here runs holding the engines lock, as a base build does.

DISK_BASES="$ENVIRONMENTS/.disk-bases"

# Set anew whenever a base changes and carried by every copy of it, so a copy
# on another disk is current when it carries its main base's.
base_stamp() {
  plutil -extract 'GameBeyond Base' raw "$1/Contents/Info.plist" 2>/dev/null
}

# A base just made or changed: copies of the one before are of no use now.
stamp_base() {
  plutil -replace 'GameBeyond Base' -string "$(date +%s).$$.$RANDOM" "$1/Contents/Info.plist"
  prune_disk_bases
}

# A current base made ready to clone: stamped (one made by an earlier version
# is not) and with .NET, when it can be had.
finish_base() {
  [[ -n "$(base_stamp "$1")" ]] || stamp_base "$1"
  add_dotnet_to_base "$1"
}

# Every new environment starts with .NET, installed once into its base rather
# than into each: that took 25 seconds and 240 MB each time. Offline, or should
# it fail, the base stays without it and the next new environment tries again;
# this one is made all the same and Windows Extras adds it later.
add_dotnet_to_base() {
  local base="$1" previous="$WRAPPER" added=""
  WRAPPER="$base"
  refresh_env_paths
  if ! dotnet_installed; then
    printf 'Adding .NET...\n'
    ( die() { printf '.NET was not added (%s); add it later from Windows Extras.\n' "$*"; exit 1; }
      install_dotnet ) && added=1
  fi
  WRAPPER="$previous"
  refresh_env_paths
  [[ -z "$added" ]] || stamp_base "$base"
}

# .base.app is .gamebeyond-base.app on another disk.
disk_base_name() {
  local name="${1##*/}"
  printf '.gamebeyond-%s\n' "${name#.}"
}

main_base_of() {
  local name="${1##*/.gamebeyond-}"
  printf '%s/.%s\n' "$ENVIRONMENTS" "$name"
}

disk_bases() {
  [[ ! -f "$DISK_BASES" ]] || cat "$DISK_BASES"
}

# Sets CLONE_SOURCE to the base a new environment in FOLDER is cloned from:
# the main BASE on its own disk and on one that cannot clone, else the copy
# on FOLDER's disk, made when there is none.
choose_clone_source() {
  local base="$1" folder="$2" device stamp path
  CLONE_SOURCE="$base"
  device=$(stat -f %d "$folder")
  [[ "$device" != "$(stat -f %d "$base")" && "$(volume_type "$folder")" == apfs ]] || return 0
  stamp=$(base_stamp "$base")
  while IFS= read -r path; do
    [[ "${path##*/}" == "$(disk_base_name "$base")" && -d "$path" ]] || continue
    [[ "$(stat -f %d "$path")" == "$device" && "$(base_stamp "$path")" == "$stamp" ]] || continue
    CLONE_SOURCE="$path"
    return 0
  done < <(disk_bases)
  make_disk_base "$base" "$folder/$(disk_base_name "$base")"
  CLONE_SOURCE="$folder/$(disk_base_name "$base")"
}

# Copied whole, then sharing its files with the environments already on that
# disk; made under another name and renamed when complete. Any copy already
# here is out of date, or choose_clone_source would have taken it.
make_disk_base() {
  local base="$1" target="$2" needed free
  needed=$(du -sk "$base" | cut -f1) || die 'cannot measure the Windows base'
  free=$(free_kilobytes "$(dirname "$target")") || die "cannot measure $(dirname "$target")"
  (( needed < free )) ||
    die "not enough space: needs $(( needed / 1048576 + 1 )) GB, $(( free / 1048576 )) GB free"
  remember_disk_base "$target"
  retire_disk_base "$target" || die "could not remove the old copy of the Windows base: $target"
  DISK_BASE_INCOMING="$target.incoming"
  on_exit remove_disk_base_incoming
  /bin/rm -rf "$DISK_BASE_INCOMING"
  printf 'Preparing this disk for games, once...\n'
  ditto "$base" "$DISK_BASE_INCOMING" || die 'could not copy the Windows base to that disk'
  compact_environment "$DISK_BASE_INCOMING"
  mv "$DISK_BASE_INCOMING" "$target" || die 'could not copy the Windows base to that disk'
  DISK_BASE_INCOMING=""
}

DISK_BASE_INCOMING=""
remove_disk_base_incoming() {
  [[ -z "$DISK_BASE_INCOMING" ]] || /bin/rm -rf "$DISK_BASE_INCOMING"
}

# Renamed away first, so a removal cut short never leaves part of a base
# under its name; prune_disk_bases finishes it.
retire_disk_base() {
  /bin/rm -rf "$1.removing"
  [[ -e "$1" ]] || return 0
  mv "$1" "$1.removing" && /bin/rm -rf "$1.removing"
}

# Listed before anything is made there.
remember_disk_base() {
  grep -qxF "$1" "$DISK_BASES" 2>/dev/null || printf '%s\n' "$1" >> "$DISK_BASES"
}

# Whether an environment listed in Environments is kept on PATH's disk.
disk_holds_environment() {
  local device environment real
  device=$(stat -f %d "$1")
  for environment in "$ENVIRONMENTS"/*.app; do
    real=$(cd "$environment" 2>/dev/null && pwd -P) || continue
    [[ "$(stat -f %d "$real")" != "$device" ]] || return 0
  done
  return 1
}

# Copies no longer of use go: of a main base that is gone or was made anew,
# or on a disk that holds no game any more. One on a disk that is not
# connected stays listed until it is.
prune_disk_bases() {
  local path main kept=""
  [[ -f "$DISK_BASES" ]] || return 0
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    if [[ ! -d "${path%/*}" ]]; then
      kept+="$path"$'\n'
      continue
    fi
    /bin/rm -rf "$path.incoming" "$path.removing"
    [[ -d "$path" ]] || continue
    main=$(main_base_of "$path")
    if [[ -d "$main" && -n "$(base_stamp "$main")" && "$(base_stamp "$path")" == "$(base_stamp "$main")" ]] &&
      disk_holds_environment "$path"; then
      kept+="$path"$'\n'
    else
      retire_disk_base "$path" || kept+="$path"$'\n'
    fi
  done < "$DISK_BASES"
  if [[ -n "$kept" ]]; then
    printf '%s' "$kept" > "$DISK_BASES.$$" && mv "$DISK_BASES.$$" "$DISK_BASES"
  else
    /bin/rm -f "$DISK_BASES"
  fi
}

# After a game leaves a disk. Skipped while another command holds the engines
# lock: the next base build or engine-fetch prunes then.
tidy_disk_bases() {
  [[ -f "$DISK_BASES" ]] || return 0
  if [[ -n "$ENGINES_LOCKED" ]]; then
    prune_disk_bases
    return
  fi
  try_lock_engines || return 0
  prune_disk_bases || true
  unlock_engines
}

# remove-all: every copy on a disk that is connected goes; one on a disk that
# is not is named, as a game there is.
remove_disk_bases() {
  local path
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    if [[ -d "${path%/*}" ]]; then
      /bin/rm -rf "$path.incoming"
      retire_disk_base "$path" || printf 'Could not remove %s\n' "$path"
    else
      printf 'Left as it is: %s\n' "$path"
    fi
  done < <(disk_bases)
}
