#!/usr/bin/env bash
# Sourced, never executed. The engine tree a script uses when none is named.
#
#   gbe_pick_artifact <repo-root> [first]
#
# Prints artifacts/gamebeyond-engine-$(cat VERSION) when it exists, else the
# only tree under artifacts/. Returns 1 when there is none and 2 when there
# are several and VERSION names none of them (with "first", prints the first).
gbe_pick_artifact() {
  local root=$1 mode=${2:-} version dir count=0 first=""
  version=$({ tr -d '[:space:]' <"$root/VERSION"; } 2>/dev/null)
  if [ -n "$version" ] && [ -d "$root/artifacts/gamebeyond-engine-$version" ]; then
    printf '%s\n' "$root/artifacts/gamebeyond-engine-$version"
    return 0
  fi
  for dir in "$root"/artifacts/*/; do
    [ -d "$dir" ] || continue
    [ -n "$first" ] || first=${dir%/}
    count=$((count + 1))
  done
  [ "$count" -ge 1 ] || return 1
  if [ "$count" -gt 1 ] && [ "$mode" != first ]; then
    printf '%s\n' "$count"
    return 2
  fi
  printf '%s\n' "$first"
}
