# remove-all: everything GameBeyond put on this Mac. Each game goes the way
# remove-env removes one, so a moved game's files on a connected disk go too;
# then the rest of the data root. A game on a disk that is not connected keeps
# its link, to be removed once the disk is back, and is named in the report.
# Nothing outside the data root is deleted but the folders its games link to
# and the copies of a base kept beside them (lib/bases.sh).
#
# Not shielded from a cancel, which deleting 100 GB would make unresponsive:
# every step leaves what running it again finishes. A game goes by remove-env,
# renamed away before it is deleted, and REMOVAL_MARKER, written before
# anything goes, marks the folder as GameBeyond's until nothing of it is left:
# Environments may be gone while your files, or covers the open app wrote
# again, keep the folder.
REMOVAL_MARKER='.gamebeyond-removing'

remove_everything() {
  [[ "${1:-}" == --yes && $# -eq 1 ]] ||
    die "remove-all deletes every game and all of GameBeyond's data; confirm with: gamebeyond remove-all --yes"
  local root path id failed="" kept=() copies="" line
  root=$(removable_data_root) || exit 1
  [[ -n "$root" ]] || { printf 'Nothing to remove.\n'; return 0; }
  require_nothing_running
  # first, as it may link a copy again: that one is then removed like any other
  sweep_leftovers "$ENVIRONMENTS"
  require_own_links "$root"
  : > "$root/$REMOVAL_MARKER"
  # what a move left on a disk that is not connected, told before the record goes
  while IFS= read -r line; do
    [[ -z "$line" || -d "$(dirname "/${line#*/}")" ]] ||
      copies+="Left as it is: /${line#*/}"$'\n'
  done < <(cat "$LEFTOVER_RECORD" 2>/dev/null)

  for path in "$root/Environments"/*.app; do
    id=$(basename "$path" .app)
    [[ "$id" == "$(environment_id "$id")" ]] || continue
    if environment_offline "$path"; then
      kept+=("$id")
      continue
    fi
    [[ -d "$path" ]] || continue
    # its own process, so a refusal stops this game only and errexit holds
    GAMEBEYOND_ROOT="$PROJECT_ROOT" GAMEBEYOND_DATA="$root" \
      "$GAMEBEYOND_LIB/../bin/gamebeyond" remove-env "$id" 2>&1 || failed+=" $id"
  done
  [[ -z "$failed" ]] ||
    die "could not remove:$failed; the engine and GameBeyond's other files were left"

  # again: a game may have been started or added meanwhile
  require_nothing_running
  for path in "$root/Environments"/*.app; do
    id=$(basename "$path" .app)
    [[ ! -d "$path" || "$id" != "$(environment_id "$id")" ]] || die "$id was added meanwhile; remove again"
  done
  remove_disk_bases
  remove_data_root_contents "$root" ${kept[@]+"${kept[@]}"}
  printf "Removed the engines, any D3DMetal copy and GameBeyond's other files in %s.\n" "$root"
  printf '%s' "$copies"
  for id in ${kept[@]+"${kept[@]}"}; do
    printf '%s is on a disk that is not connected: %s\n' \
      "$(offline_environment_label "$id" "$root")" "$(readlink "$root/Environments/$id.app")"
  done
  if [[ ${#kept[@]} -eq 0 && -e "$root" ]]; then
    printf "GameBeyond's files are removed; %s stays, holding the files above that it did not make.\n" "$root"
  elif [[ ${#kept[@]} -eq 0 ]]; then
    printf 'Everything GameBeyond put on this Mac is removed.\n'
  elif [[ ${#kept[@]} -eq 1 ]]; then
    printf 'Everything else is removed; 1 game on a disk that is not connected was kept.\n'
  else
    printf 'Everything else is removed; %d games on disks that are not connected were kept.\n' "${#kept[@]}"
  fi
}

# The data root's real path, printed only when it is safe to empty: not /, a
# whole disk, the home folder or above it, nor the folder holding this
# program. Nothing printed when there is no data root or nothing of GameBeyond's
# in it: its own folders, or the marker of a removal cut short.
removable_data_root() {
  local root home program
  [[ "$DATA_ROOT" == /?* ]] || die "refusing to remove an unclear data folder: '$DATA_ROOT'"
  [[ -e "$DATA_ROOT" ]] || return 0
  root=$(cd "$DATA_ROOT" 2>/dev/null && pwd -P) || die "cannot open $DATA_ROOT"
  home=$(cd "$HOME" 2>/dev/null && pwd -P) || home="$HOME"
  program=$(cd "$GAMEBEYOND_LIB/.." && pwd -P)
  [[ -n "$root" && "$root" != / && "$(stat -f %d "$root")" == "$(stat -f %d "$root/..")" ]] ||
    die "refusing to remove $root: it is a whole disk"
  [[ "$home/" != "$root/"* && "$program/" != "$root/"* ]] ||
    die "refusing to remove $root: it holds your home folder or GameBeyond itself"
  [[ -d "$root/Environments" || -d "$root/Engines" || -f "$root/$REMOVAL_MARKER" ]] || return 0
  [[ ! -e "$root/.git" ]] || die "refusing to remove $root: it is a checkout"
  [[ ! -L "$root/Environments" ]] || die "refusing to remove $root: its Environments is a link"
  printf '%s\n' "$root"
}

# Refuses when a link is not one a move makes, to a folder <id>.app holding an
# environment, or a name is not an id: remove-env would follow the first and
# refuse the second. Checked before anything is removed.
require_own_links() {
  local path id real
  for path in "$1/Environments"/*.app; do
    [[ -d "$path" ]] || continue
    id=$(basename "$path" .app)
    if [[ "$id" != "$(environment_id "$id")" ]]; then
      [[ ! -L "$path" ]] || die "refusing to follow $path: it is not an environment"
      continue
    fi
    [[ -L "$path" ]] || continue
    real=$(cd "$path" && pwd -P) || die "cannot open $path"
    [[ "${real##*/}" == "$id.app" && -f "$real/Contents/Info.plist" ]] ||
      die "refusing to follow $path: $real is not an environment"
  done
}

# Refuses while any game, base or command is running, naming them.
require_nothing_running() {
  local running="" path id holder lock lsof_running
  lsof_running=" $(running_environment_ids | tr '\n' ' ') "
  for path in "$ENVIRONMENTS"/*.app "$ENVIRONMENTS"/.base*.app; do
    [[ -d "$path" ]] || continue
    id=$(basename "$path" .app)
    WRAPPER="$path"
    if [[ "$lsof_running" == *" $id "* ]] || environment_running; then running+=" $id"; fi
  done
  for lock in "$ENVIRONMENTS"/.*.lock; do
    holder=$(cat "$lock" 2>/dev/null) || continue
    if [[ "$holder" != "$$" ]] && owner_alive "$lock" "$holder"; then
      id=${lock##*/.}
      running+=" ${id%.app.lock}"
    fi
  done
  WRAPPER="$ENVIRONMENTS/$ENV_ID.app"
  [[ -z "$running" ]] || die "stop these first, then remove again:$running"
}

offline_environment_label() {
  cat "$2/Environments/.$1.name" 2>/dev/null || client_name "$1" 2>/dev/null || printf '%s\n' "$1"
}

# What GameBeyond itself makes in the data root and in its Environments: the
# runtime (bin/gamebeyond, lib/) and the app's covers. GAMEBEYOND_DATA may be a
# folder shared with other files, so nothing else there is touched.
# .DS_Store is Finder's note of how the folder was last shown.
DATA_ROOT_NAMES='Environments Engines D3DMetal Covers Cache .DS_Store'

# Bases and the list of their copies on other disks, downloads, mounted
# discs, the leftover record, locks, kept names and what a move or removal
# cut short left behind; games go by remove-env.
gamebeyond_environments_entry() {
  case "$1" in
    .base.app|.base-*.app|.disk-bases|.disk-bases.*|artifacts|.discs|.leftovers|.leftovers.*|.*.name|\
    .*.lock|.*.lock.*|.removing-*|.*.app.moving-*|.*.app.original-*|.*.app.ready-*|.DS_Store) return 0 ;;
  esac
  return 1
}

# GameBeyond's entries in ROOT and its Environments, except the links (and
# names) of the games given; anything else is named and left. rm -x never
# crosses into another disk, such as a game's disc image still mounted; a link
# is removed, never followed. ROOT itself goes only once empty.
remove_data_root_contents() {
  local root="$1" entry name id mount_point keep=" " status=0
  shift
  for id in "$@"; do keep+=".$id.name $id.app "; done
  for mount_point in "$root/Environments/.discs"/*; do
    [[ ! -L "$root/Environments/.discs" && -d "$mount_point" ]] && hdiutil detach "$mount_point" -quiet 2>/dev/null || true
  done
  for entry in "$root"/* "$root"/.[!.]* "$root"/..?* \
    "$root/Environments"/* "$root/Environments"/.[!.]* "$root/Environments"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    [[ "$entry" != "$root/Environments" ]] || continue
    name=${entry##*/}
    if [[ "$entry" == "$root/Environments/"* ]]; then
      [[ "$keep" != *" $name "* ]] || continue
      if ! gamebeyond_environments_entry "$name"; then
        printf 'Left as it is, not made by GameBeyond: %s\n' "$entry"
        continue
      fi
    elif [[ "$name" == "$REMOVAL_MARKER" ]]; then
      continue
    elif [[ " $DATA_ROOT_NAMES " != *" $name "* ]]; then
      printf 'Left as it is, not made by GameBeyond: %s\n' "$entry"
      continue
    fi
    /bin/rm -rfx -- "$entry" 2>/dev/null || true
    if [[ -e "$entry" || -L "$entry" ]]; then printf 'Could not remove %s\n' "$entry"; status=1; fi
  done
  [[ "$status" -eq 0 ]] || die "some files in $root could not be removed"
  rmdir "$root/Environments" 2>/dev/null || true
  # the marker last, and only with the folder: kept, it lets a rerun finish
  [[ -n "$(ls -A "$root" | grep -vx "$REMOVAL_MARKER")" ]] && return 0
  /bin/rm -f "$root/$REMOVAL_MARKER"
  if rmdir "$root" 2>/dev/null && [[ -L "$DATA_ROOT" ]]; then
    /bin/rm -f "$DATA_ROOT"
  fi
  return 0
}
