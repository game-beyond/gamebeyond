#!/usr/bin/env bash
# Shared glob lists and scan helpers for the M6 licence-compliance gate
# (docs/source-audit.md §6).
#
# Sourced, never executed. Used by scripts/verify-artifact.sh (against a built
# artifact tree) and scripts/self-test.sh (against tracked repository paths),
# so the two scans cannot silently drift apart.
#
# The patterns below target CodeWeavers' *proprietary product* — helper
# binaries, bottle templates, compatibility data — and Apple's D3DMetal /
# libd3dshared. They deliberately do not match "cx26.3.0" or similar: that is
# CodeWeavers' own version label on the legitimate LGPL Wine *source* drop
# (docs/source-audit.md §1), and flagging it would be a false positive, not a
# finding.

# proprietary product: cx* helpers, bottle data, CrossOver itself, Apple GPTK.
GBE_CONTAM_GLOBS='
*CrossOver*
cxbottle*
cxsetup*
cxstart*
cxmenu*
cxtemplate*
cxgetsysinfo*
cxuninstall*
*bottle_template*
*bottle_data*
*D3DMetal*
libd3dshared*
'

# GPL ship-list (docs/source-audit.md §6): legitimate to keep in sources/ (the
# audited drop carries them), but must never enter a distributed artifact or
# this repository — none is required by the engine, and each carries its own
# corresponding-source and anti-tivoisation obligations.
GBE_SHIPLIST_GLOBS='
cabextract*
ghostscript*
gs
po4a*
busybox*
'

# _gbe_find_args <globs> — builds a `find -iname a -o -iname b ...` predicate
# from a newline-separated glob list. Printed one arg per line so callers can
# read it back with a plain loop (bash 3.2 has no readarray).
_gbe_find_args() {
  local g first=1
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    if [ "$first" -eq 1 ]; then first=0; else printf -- '-o\n'; fi
    printf -- '-iname\n%s\n' "$g"
  done <<EOF
$1
EOF
}

# gbe_scan_dir <dir> <globs> — every path under <dir> matching any glob.
gbe_scan_dir() {
  local dir=$1 globs=$2 args=()
  while IFS= read -r a; do args+=("$a"); done <<EOF
$(_gbe_find_args "$globs")
EOF
  [ "${#args[@]}" -gt 0 ] || return 0
  find "$dir" \( "${args[@]}" \) 2>/dev/null
}

# gbe_scan_git <repo-root> <globs> — every git-tracked path matching any glob,
# case-insensitively. Deliberately excludes docs/ and checksums/, which name
# these terms in prose and pins rather than tracking the artefacts themselves.
gbe_scan_git() {
  local root=$1 globs=$2 g pathspecs=()
  while IFS= read -r g; do
    [ -n "$g" ] || continue
    pathspecs+=(":(icase)$g")
  done <<EOF
$globs
EOF
  [ "${#pathspecs[@]}" -gt 0 ] || return 0
  git -C "$root" ls-files -- "${pathspecs[@]}" 2>/dev/null \
    | grep -v '^docs/' | grep -v '^checksums/'
}
