#!/usr/bin/env bash
# Select a Direct3D renderer for a Wine prefix built by this engine.
#
# This file ships inside the artifact as bin/engine-renderer.sh and is the
# supported way for GameBeyond to turn a renderer on and off. It carries no
# renderer knowledge of its own: every DLL name, every WINEDLLOVERRIDES
# fragment and every supported/unavailable verdict is read out of
# share/gamebeyond/renderers/renderers.json, which the packaging step generates
# from the same library scripts/gpu-bench.sh drives its matrix from. A caller
# that reimplements this logic will drift from the measured configuration; a
# caller that shells out to this will not.
#
# Nothing here writes into the engine tree or outside the prefix. A renderer is
# installed by copying its DLLs into the prefix's own system directory and
# asking for them by name in WINEDLLOVERRIDES. Every change is all-or-nothing,
# one at a time per prefix, and recorded in a receipt inside the prefix, so
# removal restores exactly what was displaced, also in a copied prefix.
#
#   engine-renderer.sh list [--json]
#   engine-renderer.sh capabilities
#   engine-renderer.sh env      --api <api> [--renderer <id>]
#   engine-renderer.sh install  --api <api> --renderer <id> --prefix <dir>
#   engine-renderer.sh remove   --prefix <dir> [--api <api>]
#   engine-renderer.sh status   --prefix <dir> [--json]
#   engine-renderer.sh reset    --prefix <dir>
#
# `env` prints one `WINEDLLOVERRIDES=…` line and nothing else, so a launcher can
# read it without parsing anything. It is the only command that does not need a
# prefix, and the fragment it prints must be joined to any existing value.
# install, remove and reset print indented notes, then that line for the api
# asked for, then `WINEDLLOVERRIDES_<api>=…` for every api whose selection
# changed. Warnings and errors go to stderr. `reset` puts back every backup and
# deletes every payload DLL with none, for when the receipt cannot be read.

set -uo pipefail

SELF=${BASH_SOURCE:-$0}
ROOT=$(cd "$(dirname "$SELF")/.." 2>/dev/null && pwd -P)
DESCRIPTOR="$ROOT/share/gamebeyond/renderers/renderers.json"
RECEIPT_NAME=.gamebeyond-renderer.json
LOCK_NAME=.gamebeyond-renderer.lock
BACKUP_SUFFIX=.gbe-displaced
PERL=/usr/bin/perl

die()  { printf 'engine-renderer: %s\n' "$1" >&2; exit 2; }
warn() { printf 'engine-renderer: warning: %s\n' "$1" >&2; }
note() { printf '  %s\n' "$1"; }

JQ=/usr/bin/jq
[ -x "$JQ" ] || JQ=$(command -v jq) \
  || die "jq is required (the descriptor and the receipt are JSON; macOS 15 and later ship it)"
[ -f "$DESCRIPTOR" ] \
  || die "no renderer descriptor at ${DESCRIPTOR#$ROOT/} — this artifact predates renderer selection"

# ---------------------------------------------------------------- descriptor --
# query <jq-args...> <filter>  ->  the filter's raw output over the descriptor
query() { "$JQ" -r "$@" "$DESCRIPTOR"; }

# cell <renderer> <api> <bits> -> "status<TAB>overrides<TAB>dlls<TAB>reason"
cell() {
  query --arg r "$1" --arg a "$2" --arg b "$3" '
    (first(.renderers[] | select(.id == $r) | .apis[]
           | select(.api == $a and (.bits | tostring) == $b)) // null) as $c
    | [($c.status // "unknown"), ($c.dll_overrides // ""),
       (($c.dlls // []) | join(" ")), ($c.reason // "")] | join("\t")'
}

renderer_payload() {
  query --arg r "$1" 'first(.renderers[] | select(.id == $r) | .payload // "") // ""'
}

known_renderer() {
  query --arg r "$1" 'any(.renderers[]; .id == $r)' | grep -qx true
}

known_api() {
  case "$1" in d3d9|d3d10|d3d11|d3d12) return 0 ;; *) return 1 ;; esac
}

arch_for_bits() { [ "$1" = 32 ] && echo i386-windows || echo x86_64-windows; }

# Under new-WoW64 a win64 prefix keeps 64-bit modules in system32 and 32-bit
# modules in syswow64. A win32-only prefix is marked by `#arch=win32` in its
# system.reg; Wine still creates an empty syswow64 there, so that directory
# proves nothing.
prefix_is_win32() {
  grep -qx '#arch=win32' "$1/system.reg" 2>/dev/null
}

# system_dir <prefix> <bits> -> the system directory, relative to the prefix
system_dir() {
  local prefix=$1 bits=$2
  if [ "$bits" = 32 ] && ! prefix_is_win32 "$prefix" && \
     [ -d "$prefix/drive_c/windows/syswow64" ]; then
    printf 'drive_c/windows/syswow64\n'
  else
    printf 'drive_c/windows/system32\n'
  fi
}

# Which bitnesses a prefix can actually host. A win32-only prefix hosts no
# 64-bit modules, so installing a 64-bit payload into it would overwrite the
# 32-bit one in system32 while being reported as success.
prefix_bits() {
  local prefix=$1
  [ -d "$prefix/drive_c/windows/system32" ] || { printf '\n'; return; }
  if prefix_is_win32 "$prefix"; then printf '32\n'; else printf '32 64\n'; fi
}

# a system directory reached through a link is refused: nothing is read or
# changed outside the prefix
require_prefix() {
  local directory
  [ -n "$1" ] || die "--prefix is required"
  [ -d "$1/drive_c/windows" ] || die "not a Wine prefix: $1"
  for directory in "$1/drive_c/windows/system32" "$1/drive_c/windows/syswow64"; do
    present "$directory" || continue
    [ "$(cd "$directory" 2>/dev/null && pwd -P)" = "$directory" ] \
      || die "refusing: ${directory#"$1"/} leads outside the prefix"
  done
}

present() { [ -e "$1" ] || [ -L "$1" ]; }
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }

# sha256 <file> -> its hash; an empty or malformed hash is a failure, and only
# a regular file is read: a pipe or a device would never end
sha256() {
  local sum
  regular "$1" || return 1
  sum=$({ shasum -a 256 < "$1" | cut -d' ' -f1; } 2>/dev/null)
  case "$sum" in ''|*[!0-9a-f]*) return 1 ;; esac
  [ ${#sum} -eq 64 ] || return 1
  printf '%s\n' "$sum"
}

# same_hash <file> <sha256>: the file exists and hashes to a valid sha256
same_hash() {
  local sum
  sum=$(sha256 "$1") || return 1
  [ "$sum" = "$2" ]
}

payload_hashes() { cat "$ROOT"/share/gamebeyond/renderers/*/SHA256SUMS 2>/dev/null | cut -d' ' -f1; }

# lock_prefix <prefix>: one change at a time per prefix. A perl process takes
# the flock and holds it until this script's process is gone, however it ends,
# so a dead run never leaves it held and no child of this script holds it.
lock_prefix() {
  local lock="$1/$LOCK_NAME" state
  [ -x "$PERL" ] || die "$PERL is missing; it is needed to lock the prefix"
  if [ -L "$lock" ] || { present "$lock" && [ ! -f "$lock" ]; }; then
    die "refusing: $lock is not a regular file"
  fi
  exec 8< <("$PERL" -e '
    use Fcntl qw(:DEFAULT :flock); $| = 1;
    $SIG{$_} = "IGNORE" for qw(INT TERM HUP PIPE);
    my ($path, $owner) = @ARGV;
    sysopen(my $lock, $path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK)
      or do { print "error: $!\n"; exit };
    for (1..600) {
      if (flock($lock, LOCK_EX | LOCK_NB)) {
        print "locked\n"; close STDOUT;
        select(undef, undef, undef, 0.2) while kill 0, $owner;
        exit;
      }
      $!{EWOULDBLOCK} or do { print "error: $!\n"; exit };
      select(undef, undef, undef, 0.1);
    }
    print "busy\n"' "$lock" "$$")
  IFS= read -r state <&8; exec 8<&-
  case "$state" in
    locked) ;;
    busy) die "another engine-renderer.sh has been changing this prefix for a minute; try again" ;;
    *) die "cannot lock $lock: ${state#error: }" ;;
  esac
}

# sweep_leftovers <prefix>: temporary files of a run killed outright. A file
# moved aside whose place is empty goes back, any other is deleted, and a
# backup whose DLL is missing is the original that run had renamed: it goes
# back too. Only regular files with this tool's own names are touched.
sweep_leftovers() {
  local directory file name pattern
  for directory in "$1/drive_c/windows/system32" "$1/drive_c/windows/syswow64" "$1"; do
    [ -d "$directory" ] && [ ! -L "$directory" ] || continue
    pattern='^\.gbe-(stage|hold)\.[0-9]+\.([A-Za-z0-9_]+\.dll(\.gbe-displaced)?)$'
    [ "$directory" = "$1" ] && pattern='^\.gbe-(stage|hold)\.[0-9]+\.(\.gamebeyond-renderer\.json)$'
    for file in "$directory"/.gbe-*; do
      name=${file##*/}
      [[ $name =~ $pattern ]] && regular "$file" || continue
      if [ "${BASH_REMATCH[1]}" = hold ] && ! present "$directory/${BASH_REMATCH[2]}"; then
        mv "$file" "$directory/${BASH_REMATCH[2]}"
      else
        rm -f "$file"
      fi
    done
    [ "$directory" = "$1" ] && continue
    for file in "$directory"/*.dll"$BACKUP_SUFFIX"; do
      regular "$file" && ! present "${file%"$BACKUP_SUFFIX"}" && mv "$file" "${file%"$BACKUP_SUFFIX"}"
    done
  done
}

# renderer_dlls [api]: every DLL name a renderer installs, for one api or all
renderer_dlls() {
  query --arg a "${1:-}" '[.renderers[].apis[] | select($a == "" or .api == $a) | .dlls[]] | unique[]'
}

# sweep_unrecorded <prefix> <receipt>: a renderer DLL the receipt does not list
# was left by a run killed before its commit, or is what reset clears: its
# backup goes back over it, or it is deleted if it is one of this engine's
# payloads. Each is reported.
sweep_unrecorded() {
  local prefix=$1 listed known name directory rel sum
  listed=$(printf '%s\n' "$2" | "$JQ" -r '.entries[].files[].path')
  known=$(payload_hashes)
  for name in $(renderer_dlls); do
    for directory in drive_c/windows/system32 drive_c/windows/syswow64; do
      rel="$directory/$name.dll"
      [ -d "$prefix/$directory" ] && [ ! -L "$prefix/$directory" ] || continue
      printf '%s\n' "$listed" | grep -qxF "$rel" && continue
      # never over a link or a folder: mv would follow it out of the prefix
      if regular "$prefix/$rel$BACKUP_SUFFIX" && [ -s "$prefix/$rel$BACKUP_SUFFIX" ] \
         && { regular "$prefix/$rel" || ! present "$prefix/$rel"; }; then
        mv -f "$prefix/$rel$BACKUP_SUFFIX" "$prefix/$rel" || die "could not restore $rel"
        note "restored $rel"
      elif regular "$prefix/$rel" && sum=$(sha256 "$prefix/$rel") && printf '%s\n' "$known" | grep -qxF "$sum"; then
        rm -f "$prefix/$rel" || die "could not delete $rel"
        note "deleted the unrecorded payload $rel"
      fi
    done
  done
}

# ------------------------------------------------------------------- receipt --
# Each recorded file's `path` is relative to the prefix, so a copied or moved
# prefix acts on its own files. A recorded path is only ever acted on if it
# names a dll directly in the prefix's system32 or syswow64; any other is
# ignored with a warning.
RECEIPT_SCHEMA=2
JQ_RECEIPT='
  def inside: type == "string"
              and test("\\Adrive_c/windows/(system32|syswow64)/[A-Za-z0-9_]+\\.dll\\z");
  def valid_files: [.files[] | select(.path | inside)];
  def dropped($drop; $entries):
    .api as $api | any($drop[]; . == $api) or any($entries[]; .api == $api);
  def overlaps($paths): any(valid_files[]; .path as $path | any($paths[]; . == $path));'

# receipt_read <prefix>: the receipt; a missing one reads as empty, anything
# but one schema 2 document of the expected shape is refused
receipt_read() {
  local path="$1/$RECEIPT_NAME"
  present "$path" || { printf '{"schema":%s,"entries":[]}\n' "$RECEIPT_SCHEMA"; return 0; }
  "$JQ" -c -s --argjson schema "$RECEIPT_SCHEMA" '
    if length == 1 and (.[0] | type) == "object" and .[0].schema == $schema
       and (.[0].entries | type) == "array"
       and all(.[0].entries[]; type == "object" and (.api | IN("d3d9", "d3d10", "d3d11", "d3d12"))
               and (.renderer | type) == "string" and (.files | type) == "array"
               and all(.files[]; type == "object" and (.path | type) == "string"))
    then .[0] else error("bad receipt") end' "$path" 2>/dev/null \
    || die "$path is not a receipt this tool reads; run: $SELF reset --prefix $1, then choose the graphics setting again"
}

# receipt_checked <prefix>: as receipt_read, warning about ignored paths
receipt_checked() {
  local receipt ignored
  receipt=$(receipt_read "$1") || exit 2
  ignored=$(printf '%s\n' "$receipt" | "$JQ" -r "$JQ_RECEIPT"'[.entries[].files[] | select(.path | inside | not)] | length')
  [ "$ignored" = 0 ] || warn "ignoring $ignored receipt path(s) outside the prefix's system directories; those files are left as they are"
  printf '%s\n' "$receipt"
}

# ------------------------------------------------------------------ changes ---
# apply_change <prefix> <receipt> <apis-to-drop-json> <new-entries-json>
#
# The one way a prefix is changed, under lock_prefix. Every file the change
# touches is decided and every new file is copied beside its target under a
# temporary name, verified and fsynced, so a missing permission, a full disk or
# a bad copy fails before anything visible moves. Then files are renamed into
# place, and last the new receipt over the old one: that rename is the commit
# point. Before it, any failure or INT, TERM or HUP renames everything back,
# which leaves the prefix exactly as it was. The displaced original is renamed,
# not copied, so a backup is never a partial copy.
#
# A run killed outright (SIGKILL, power loss) is not undone. Killed before the
# receipt rename, the old receipt stays and the files renamed so far are new:
# `status` reports those apis unverified. Killed after it, the change is done.
# Either way the next install, remove or reset puts back files left aside
# (sweep_leftovers), so no system DLL stays missing; choosing the graphics
# setting again makes the prefix consistent.
UNDO_COUNT=0; STAGED_COUNT=0; HOLD_COUNT=0
UNDO_FROM=(); UNDO_TO=(); STAGED=(); HOLDS=()

# move <from> <to>: rename, never over an existing file, remembering the undo
move() {
  present "$2" && return 1
  UNDO_FROM[UNDO_COUNT]=$2; UNDO_TO[UNDO_COUNT]=$1; UNDO_COUNT=$((UNDO_COUNT + 1))
  mv "$1" "$2"
}

# hold <file>: move a file aside; it is deleted once the change is committed
hold() {
  local held; held="$(dirname "$1")/.gbe-hold.$$.$(basename "$1")"
  HOLDS[HOLD_COUNT]=$held; HOLD_COUNT=$((HOLD_COUNT + 1))
  move "$1" "$held"
}

# stage <source> <target> <sha256>: a verified copy beside target, in STAGED_PATH,
# with the mode of the file it replaces
stage() {
  STAGED_PATH="$(dirname "$2")/.gbe-stage.$$.$(basename "$2")"
  present "$STAGED_PATH" && return 1
  STAGED[STAGED_COUNT]=$STAGED_PATH; STAGED_COUNT=$((STAGED_COUNT + 1))
  cp "$1" "$STAGED_PATH" && same_hash "$STAGED_PATH" "$3" || return 1
  [ -f "$2" ] || return 0
  chmod "$(stat -f %Lp "$2")" "$STAGED_PATH"
}

discard_staged() {
  local index=0
  while [ "$index" -lt "$STAGED_COUNT" ]; do
    rm -f "${STAGED[index]}"; index=$((index + 1))
  done
}

rollback() {
  local index=$UNDO_COUNT failed=0
  while [ "$index" -gt 0 ]; do
    index=$((index - 1))
    if present "${UNDO_FROM[index]}" && ! present "${UNDO_TO[index]}"; then
      mv "${UNDO_FROM[index]}" "${UNDO_TO[index]}" || failed=1
    fi
  done
  UNDO_COUNT=0
  discard_staged
  return $failed
}

fail() {
  trap '' INT TERM HUP
  rollback || die "$1; undoing the partial change also failed, check the prefix"
  die "$1; the prefix is unchanged"
}

interrupted() {
  trap '' INT TERM HUP
  rollback || { printf 'engine-renderer: interrupted; undoing the partial change failed\n' >&2; exit "$1"; }
  printf 'engine-renderer: interrupted; the prefix is unchanged\n' >&2
  exit "$1"
}

# space_for <dir> <bytes>: the directory's volume has room for bytes and slack
space_for() {
  local available
  available=$(df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print $4 }')
  case "$available" in ''|*[!0-9]*) return 1 ;; esac
  [ "$available" -ge $(( $2 / 1024 + 1024 )) ]
}

apply_change() {
  local prefix=$1 receipt=$2 drop=$3 entries=$4
  local rel action source sum trusted removed_displaced current
  local full backup usable backup_op hold_current drop_backup
  local known displaced_lines="" bytes=0 count=0 index
  local -a path_rel path_source path_sum path_backup path_hold path_drop

  known=$(payload_hashes; printf '%s\n' "$receipt" | "$JQ" -r '.entries[].files[].sha256 // empty')

  # decide every path the change touches; nothing is written yet
  while IFS= read -r -d '' rel && IFS= read -r -d '' action && IFS= read -r -d '' source \
     && IFS= read -r -d '' sum && IFS= read -r -d '' trusted && IFS= read -r -d '' removed_displaced; do
    full="$prefix/$rel"; backup="$full$BACKUP_SUFFIX"
    backup_op=none; hold_current=0; drop_backup=0
    usable=0; [ -s "$backup" ] && usable=1      # an empty backup is never an original
    if [ "$action" = new ]; then
      if [ "$trusted" = true ] && [ "$usable" = 1 ]; then
        backup_op=keep
      elif present "$full" && ! { current=$(sha256 "$full") && printf '%s\n' "$known" | grep -qxF "$current"; }; then
        backup_op=create       # what is there now is not ours: it is the original
        present "$backup" && drop_backup=1
      elif [ "$usable" = 1 ]; then
        backup_op=keep
      else
        present "$backup" && drop_backup=1
      fi
      [ "$backup_op" != create ] && present "$full" && hold_current=1
      if [ "$backup_op" = none ]; then displaced_lines="$displaced_lines$rel false
"
      else displaced_lines="$displaced_lines$rel true
"
      fi
      bytes=$(( bytes + $(stat -f %z "$source") ))
    elif [ "$usable" = 1 ]; then
      backup_op=restore
      present "$full" && hold_current=1
    else
      present "$backup" && drop_backup=1
      [ "$removed_displaced" != true ] && present "$full" && hold_current=1
    fi
    path_rel[count]=$rel; path_source[count]=$source; path_sum[count]=$sum
    path_backup[count]=$backup_op; path_hold[count]=$hold_current; path_drop[count]=$drop_backup
    count=$((count + 1))
  done < <(printf '%s\n' "$receipt" | "$JQ" -j --argjson drop "$drop" --argjson entries "$entries" "$JQ_RECEIPT"'
    .entries as $all
    | [$all[] | select(dropped($drop; $entries))] as $removed
    | ([$removed[] | valid_files[].path] + [$entries[].files[].path] | unique)[] as $path
    | (first($entries[].files[] | select(.path == $path)) // null) as $new
    | [$path, (if $new then "new" else "original" end), ($new.src // ""), ($new.sha256 // ""),
       any($all[] | valid_files[]; .path == $path and .displaced == true),
       any($removed[] | valid_files[]; .path == $path and .displaced == true)]
    | map(tostring | gsub("\u0000"; "")) | join("\u0000") + "\u0000"')

  local updated
  updated=$(printf '%s\n' "$receipt" | "$JQ" -a --argjson drop "$drop" --argjson entries "$entries" \
      --arg displaced "$displaced_lines" "$JQ_RECEIPT"'
    ($displaced | split("\n") | map(select(. != "") | split(" ") | {key: .[0], value: (.[1] == "true")})
     | from_entries) as $flags
    | .entries = ([.entries[] | select(dropped($drop; $entries) | not)]
                  + [$entries[] | .files |= map(.displaced = ($flags[.path] // false) | del(.src))]
                  | sort_by([.api, .bits]))') || die "could not build the receipt"

  # everything that can be checked before a change: directories and space
  local directory checked=""
  index=0
  while [ "$index" -le "$count" ]; do
    if [ "$index" -lt "$count" ]; then directory=$(dirname "$prefix/${path_rel[index]}")
    else directory=$prefix; fi
    index=$((index + 1))
    case "$checked" in *"<$directory>"*) continue ;; esac
    checked="$checked<$directory>"
    [ -d "$directory" ] && [ -w "$directory" ] && [ -x "$directory" ] \
      || die "cannot write to ${directory#"$prefix"/}; nothing was changed"
    case "$(cd "$directory" && pwd -P)/" in
      "$prefix"/*) ;;
      *) die "refusing: ${directory#"$prefix"/} leads outside the prefix" ;;
    esac
    space_for "$directory" "$bytes" || die "not enough free space in ${directory#"$prefix"/}; nothing was changed"
  done

  trap 'interrupted 130' INT; trap 'interrupted 143' TERM; trap 'interrupted 129' HUP

  # stage: copies under temporary names, each verified against its hash
  local -a path_staged
  local receipt_staged="$prefix/.gbe-stage.$$.$RECEIPT_NAME"
  index=0
  while [ "$index" -lt "$count" ]; do
    path_staged[index]=""
    if [ -n "${path_source[index]}" ]; then
      stage "${path_source[index]}" "$prefix/${path_rel[index]}" "${path_sum[index]}" \
        || fail "could not copy ${path_rel[index]}"
      path_staged[index]=$STAGED_PATH
    fi
    index=$((index + 1))
  done
  present "$receipt_staged" && fail "a stale $receipt_staged is in the way"
  STAGED[STAGED_COUNT]=$receipt_staged; STAGED_COUNT=$((STAGED_COUNT + 1))
  printf '%s\n' "$updated" > "$receipt_staged" && "$JQ" -e .entries "$receipt_staged" >/dev/null \
    || fail "could not write the receipt"
  "$PERL" -e 'use IO::Handle; for (@ARGV) { open(my $file, "<", $_) or exit 1; $file->sync or exit 1 }' \
    "${STAGED[@]}" || fail "could not flush the new files to disk"

  # commit: renames only; per file the old one goes aside before the new one
  # comes in, and the receipt rename comes last
  index=0
  while [ "$index" -lt "$count" ]; do
    full="$prefix/${path_rel[index]}"; backup="$full$BACKUP_SUFFIX"
    if [ "${path_drop[index]}" = 1 ]; then hold "$backup" || fail "could not move $backup aside"; fi
    if [ "${path_hold[index]}" = 1 ]; then hold "$full" || fail "could not move $full aside"; fi
    case "${path_backup[index]}" in
      create)  move "$full" "$backup" || fail "could not back up $full" ;;
      restore) move "$backup" "$full" || fail "could not restore $full" ;;
    esac
    if [ -n "${path_staged[index]}" ]; then
      move "${path_staged[index]}" "$full" || fail "could not install $full"
    fi
    index=$((index + 1))
  done
  trap '' INT TERM HUP
  mv -f "$receipt_staged" "$prefix/$RECEIPT_NAME" || fail "could not replace the receipt"

  index=0
  while [ "$index" -lt "$HOLD_COUNT" ]; do
    rm -f "${HOLDS[index]}" || warn "could not delete ${HOLDS[index]}"
    index=$((index + 1))
  done
  UNDO_COUNT=0; HOLD_COUNT=0; STAGED_COUNT=0
  trap - INT TERM HUP
}

# --------------------------------------------------------------- commands ----
cmd_list() {
  if [ "${1:-}" = --json ]; then cat "$DESCRIPTOR"; return 0; fi
  query .engine | sed 's/^/engine: /'
  printf '\n%-9s %-6s %-5s %-12s %s\n' renderer api bits status detail
  query '.renderers[] | .id as $id | .apis[]
         | [$id, .api, .bits, .status,
            (first(.reason, .known_issues | select(. != null and . != "")) // "" | gsub("\n"; " "))]
         | map(tostring) | join("\t")' \
    | awk -F'\t' '{ printf "%-9s %-6s %-5s %-12s %s\n", $1, $2, $3, $4, $5 }'
  printf '\ndefaults: %s\n' "$(query '.default_renderer | to_entries | map("\(.key)=\(.value)") | join(", ")')"
  printf 'select with: %s\n' "$(query .install.tool)"
}

cmd_capabilities() { cat "$DESCRIPTOR"; }

# fragment <api> [renderer]: the WINEDLLOVERRIDES fragment a selection needs.
# Both bitnesses name the same DLLs when both are supported, and Wine takes
# one WINEDLLOVERRIDES for the process either way; the union is what a
# launcher needs, because it does not know the title's bitness in advance.
fragment() {
  local api=$1 renderer=${2:-} bits frag out=""
  known_api "$api" || die "unknown api: $api"
  [ -n "$renderer" ] || renderer=$(query --arg a "$api" '.default_renderer[$a] // ""')
  known_renderer "$renderer" || die "unknown renderer: $renderer"
  for bits in 32 64; do
    frag=$(cell "$renderer" "$api" "$bits" | cut -f2)
    [ -n "$frag" ] && [ "$out" != "$frag" ] && out=${out:+$out;}$frag
  done
  printf '%s\n' "$out"
}

cmd_env() { local out; out=$(fragment "$1" "$2") || exit 2; printf 'WINEDLLOVERRIDES=%s\n' "$out"; }

# changed <renderer|""> <api...>: one line per api whose selection changed
changed() {
  local renderer=$1 api out; shift
  for api in "$@"; do out=$(fragment "$api" "$renderer") || exit 2; printf 'WINEDLLOVERRIDES_%s=%s\n' "$api" "$out"; done
}

cannot_serve() {
  local renderer=$1 api=$2 bits_list=$3 bits
  printf 'engine-renderer: %s cannot serve %s in this prefix:\n' "$renderer" "$api" >&2
  for bits in $bits_list; do
    printf '  %s-bit: %s\n' "$bits" "$(cell "$renderer" "$api" "$bits" | cut -f4)" >&2
  done
  exit 1
}

# plan <renderer> <api> <prefix> <bits_list>: the receipt entry for a renderer
# in PLAN_ENTRY, its bitnesses in PLAN_BITS and its lines of output in
# PLAN_NOTES; fails when no bitness is supported
plan() {
  local renderer=$1 api=$2 prefix=$3 bits_list=$4 payload bits arch src dir status dlls d sum
  local files_json="[]" kind=payload
  payload=$(renderer_payload "$renderer")
  [ -n "$payload" ] || kind=builtin
  PLAN_BITS=""; PLAN_NOTES=""
  for bits in $bits_list; do
    IFS=$'\t' read -r status _ dlls _ < <(cell "$renderer" "$api" "$bits")
    [ "$status" = supported ] || continue
    PLAN_BITS="$PLAN_BITS $bits"
    [ "$kind" = payload ] || continue
    arch=$(arch_for_bits "$bits")
    src="$ROOT/$payload/$arch"
    [ -d "$src" ] || die "descriptor names a payload this artifact does not carry: $payload/$arch"
    dir=$(system_dir "$prefix" "$bits")
    for d in $dlls; do
      [ -f "$src/$d.dll" ] || die "payload is incomplete: $payload/$arch/$d.dll"
      sum=$(sha256 "$src/$d.dll") || die "cannot hash $payload/$arch/$d.dll"
      files_json=$("$JQ" -c --argjson bits "$bits" --arg path "$dir/$d.dll" --arg dll "$d.dll" \
        --arg sha256 "$sum" --arg src "$src/$d.dll" '
        if any(.[]; .path == $path) then error("both bitnesses map to \($path)") else . end
        | . + [{bits: $bits, path: $path, dll: $dll, sha256: $sha256, displaced: false, src: $src}]' \
        <<<"$files_json") || die "this prefix has no syswow64 for 32-bit modules: $prefix"
    done
    PLAN_NOTES="$PLAN_NOTES$api ${bits}-bit → $renderer: $(echo "$dlls" | wc -w | tr -d ' ') DLLs into $dir
"
  done
  [ -n "$PLAN_BITS" ] || return 1
  [ "$kind" = payload ] || PLAN_NOTES="$api → $renderer (builtin; nothing installed, nothing overridden)
"
  PLAN_ENTRY=$("$JQ" -n -c --arg r "$renderer" --arg a "$api" --arg b "${PLAN_BITS# }" --arg k "$kind" \
       --argjson files "$files_json" \
       '{renderer: $r, api: $a, bits: ($b | split(" ") | map(tonumber)), kind: $k, files: $files}')
}

# recorded_paths <receipt> <api>: the valid paths recorded for an api, as json
recorded_paths() {
  printf '%s\n' "$1" | "$JQ" -c --arg a "$2" "$JQ_RECEIPT"'[.entries[] | select(.api == $a) | valid_files[].path]'
}

# sharing <receipt> <api> <paths-json>: other recorded apis whose files overlap
sharing() {
  printf '%s\n' "$1" | "$JQ" -r --arg a "$2" --argjson paths "$3" "$JQ_RECEIPT"'
    .entries[] | select(.api != $a and overlaps($paths)) | .api'
}

# APIs that share DLLs (D3D10 and D3D11) cannot be on different renderers, so
# they change as one unit. Installing a renderer for an api also moves every
# api it shares files with to that renderer: any api the receipt records with
# files this change touches, and any other api whose files under this renderer
# overlap; if the renderer cannot serve a recorded one, nothing changes.
# Selecting a builtin renderer, or removing, does the same for every api whose
# recorded files overlap this api's.
cmd_install() {
  local api=$1 renderer=$2 prefix=$3 other
  known_api "$api" || die "unknown api: $api"
  known_renderer "$renderer" || die "unknown renderer: $renderer"
  require_prefix "$prefix"
  lock_prefix "$prefix"
  sweep_leftovers "$prefix"

  local receipt; receipt=$(receipt_checked "$prefix") || exit 2
  sweep_unrecorded "$prefix" "$receipt"
  local bits_list; bits_list=$(prefix_bits "$prefix")
  [ -n "$bits_list" ] || die "prefix has no system directory: $prefix"

  plan "$renderer" "$api" "$prefix" "$bits_list" || cannot_serve "$renderer" "$api" "$bits_list"
  local entries="[$PLAN_ENTRY]" notes=$PLAN_NOTES installed_bits=" $PLAN_BITS " apis=$api
  local touched; touched=$(printf '%s\n' "$PLAN_ENTRY" | "$JQ" -c --argjson old "$(recorded_paths "$receipt" "$api")" \
                           '[.files[].path] + $old | unique')
  local recorded; recorded=$(sharing "$receipt" "$api" "$touched")

  for other in d3d9 d3d10 d3d11 d3d12; do
    [ "$other" = "$api" ] && continue
    if plan "$renderer" "$other" "$prefix" "$bits_list"; then
      case " $(echo $recorded) " in *" $other "*) ;; *)
        printf '%s\n' "$PLAN_ENTRY" | "$JQ" -e --argjson touched "$touched" \
          'any(.files[].path; . as $path | any($touched[]; . == $path))' >/dev/null || continue ;;
      esac
    else
      case " $(echo $recorded) " in *" $other "*)
        printf 'engine-renderer: %s shares DLLs with %s, which is selected as %s here, and %s cannot serve %s; nothing was changed\n' \
          "$api" "$other" "$(printf '%s\n' "$receipt" | "$JQ" -r --arg a "$other" 'first(.entries[] | select(.api == $a) | .renderer)')" \
          "$renderer" "$other" >&2
        exit 1 ;;
      esac
      continue
    fi
    entries=$(printf '%s\n' "$entries" | "$JQ" -c --argjson entry "$PLAN_ENTRY" '. + [$entry]')
    notes="$notes$other → $renderer as well: it shares DLLs with $api
"
    apis="$apis $other"
  done

  apply_change "$prefix" "$receipt" '[]' "$entries"
  printf '%s' "$notes" | sed 's/^/  /'

  # A cell supported in only one bitness is a trap for a launcher, which does
  # not know a title's bitness in advance: the override string names DLLs that
  # exist for one side of WoW64 and not the other, and the other side's load
  # fails outright rather than falling back.
  local bits
  for bits in $bits_list; do
    case "$installed_bits" in
      *" $bits "*) ;;
      *) warn "$renderer is not available on $bits-bit here ($(cell "$renderer" "$api" "$bits" | cut -f4)); a $bits-bit title in this prefix will fail to load $api" ;;
    esac
  done

  cmd_env "$api" "$renderer"
  changed "$renderer" $apis
}

cmd_remove() {
  local prefix=$1 api=$2 receipt drop
  require_prefix "$prefix"
  [ -n "$api" ] && { known_api "$api" || die "unknown api: $api"; }
  lock_prefix "$prefix"
  sweep_leftovers "$prefix"
  receipt=$(receipt_checked "$prefix") || exit 2
  sweep_unrecorded "$prefix" "$receipt"
  if [ -n "$api" ]; then
    drop=$( { echo "$api"; sharing "$receipt" "$api" "$(recorded_paths "$receipt" "$api")"; } \
            | "$JQ" -R -s -c --argjson receipt "$receipt" \
                'split("\n") | map(select(. != "")) as $apis | [$receipt.entries[].api | select(. as $a | any($apis[]; . == $a))] | unique')
  else
    drop=$(printf '%s\n' "$receipt" | "$JQ" -c '[.entries[].api] | unique')
  fi
  if [ "$drop" != "[]" ]; then
    apply_change "$prefix" "$receipt" "$drop" '[]'
    printf '%s\n' "$receipt" | "$JQ" -r --argjson drop "$drop" \
      '.entries[] | select(.api as $api | any($drop[]; . == $api))
       | "  \(.api): removed \(.renderer), restored builtin"'
  fi
  cmd_env "${api:-d3d11}" ""
  changed "" $(printf '%s\n' "$drop" | "$JQ" -r '.[]')
}

# reset: for a receipt that cannot be read. Every renderer DLL gets its backup
# back or, if it is one of this engine's payloads, is deleted; then the
# receipt goes.
cmd_reset() {
  local prefix=$1
  require_prefix "$prefix"
  lock_prefix "$prefix"
  sweep_leftovers "$prefix"
  sweep_unrecorded "$prefix" '{"entries":[]}'
  if present "$prefix/$RECEIPT_NAME"; then
    rm -f "$prefix/$RECEIPT_NAME" || die "could not remove the receipt"
    note "removed the receipt"
  fi
  cmd_env d3d11 ""
  changed "" d3d9 d3d10 d3d11 d3d12
}

# status_json <prefix>: selection per api, and whether each selected
# renderer's files still hash to what the receipt recorded; an api with no
# selection is unverified if one of its DLLs is a payload nobody recorded
status_json() {
  local prefix=$1 receipt index path sha256 api name directory known
  receipt=$(receipt_read "$prefix") || exit 2
  known=$(payload_hashes)
  {
    printf '%s\n' "$receipt" | "$JQ" -j "$JQ_RECEIPT"'
        .entries | to_entries[] | .key as $index | .value.files[]
        | "\($index)\u0000\(if .path | inside then .path else "" end)\u0000\(.sha256 // "" | tostring)\u0000"' \
      | while IFS= read -r -d '' index && IFS= read -r -d '' path && IFS= read -r -d '' sha256; do
          [ -n "$path" ] && same_hash "$prefix/$path" "$sha256" || printf 'entry %s\n' "$index"
        done
    for api in d3d9 d3d10 d3d11 d3d12; do
      printf '%s\n' "$receipt" | "$JQ" -e --arg a "$api" 'any(.entries[]; .api == $a)' >/dev/null && continue
      for name in $(renderer_dlls "$api"); do
        for directory in system32 syswow64; do
          path="$prefix/drive_c/windows/$directory/$name.dll"
          regular "$path" && sha256=$(sha256 "$path") && printf '%s\n' "$known" | grep -qxF "$sha256" \
            && printf 'api %s\n' "$api"
        done
      done
    done
  } | "$JQ" -R -n -a --slurpfile desc "$DESCRIPTOR" --argjson receipt "$receipt" '
    $desc[0] as $d
    | [inputs | split(" ")] as $failed
    | {engine: $d.engine, selected: {}, verified: {}}
    | reduce ($d.default_renderer | to_entries[]) as $kv (.;
        .selected[$kv.key] = $kv.value | .verified[$kv.key] = (any($failed[]; . == ["api", $kv.key]) | not))
    | reduce ($receipt.entries | to_entries[]) as $e (.;
        .selected[$e.value.api] = $e.value.renderer
        | .verified[$e.value.api] = (any($failed[]; . == ["entry", ($e.key | tostring)]) | not))'
}

cmd_status() {
  local prefix=$1 json=$2
  require_prefix "$prefix"
  if [ "$json" = 1 ]; then
    status_json "$prefix"
    return 0
  fi
  local api default sel receipt
  receipt=$(receipt_read "$prefix") || exit 2
  for api in d3d9 d3d10 d3d11 d3d12; do
    default=$(query --arg a "$api" '.default_renderer[$a] // "-"')
    sel=$(printf '%s\n' "$receipt" | "$JQ" -r --arg a "$api" '.entries[] | select(.api == $a) | .renderer')
    printf '  %-6s %s%s\n' "$api" "${sel:-$default}" \
      "$([ -z "$sel" ] && echo ' (default, nothing installed)')"
  done
}

# ------------------------------------------------------------------- main -----
API=""; RENDERER=""; PREFIX=""; JSON=0
CMD=${1:-}; [ $# -gt 0 ] && shift
while [ $# -gt 0 ]; do
  case "$1" in
    --api)      shift; API=${1:-} ;;
    --renderer) shift; RENDERER=${1:-} ;;
    --prefix)   shift; PREFIX=${1:-} ;;
    --json)     JSON=1 ;;
    -h|--help)  CMD=help ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
# one physical spelling of the prefix, so a trailing slash, `//` or a symlink
# cannot change any path derived from it (the x keeps a trailing newline)
if [ -n "$PREFIX" ] && [ -d "$PREFIX" ]; then
  PREFIX=$(cd "$PREFIX" && pwd -P && echo x) || die "cannot read $PREFIX"
  PREFIX=${PREFIX%$'\n'x}
fi

case "$CMD" in
  list)         [ "$JSON" = 1 ] && cmd_list --json || cmd_list ;;
  capabilities) cmd_capabilities ;;
  env)          [ -n "$API" ] || die "env needs --api"; cmd_env "$API" "$RENDERER" ;;
  install)      [ -n "$API" ] || die "install needs --api"
                [ -n "$RENDERER" ] || die "install needs --renderer"
                cmd_install "$API" "$RENDERER" "$PREFIX" ;;
  remove)       cmd_remove "$PREFIX" "$API" ;;
  reset)        cmd_reset "$PREFIX" ;;
  status)       cmd_status "$PREFIX" "$JSON" ;;
  help|-h|--help|"") sed -n '2,33p' "$SELF" | sed 's/^# \{0,1\}//' ;;
  *) die "unknown command: $CMD (try: help)" ;;
esac
