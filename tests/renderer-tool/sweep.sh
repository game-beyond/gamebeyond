#!/usr/bin/env bash
# regression sweep: the same flows through old and new tool, transcripts diffed.
#   sweep.sh <old|new> <workdir>  -> transcript on stdout
set -u
S=$(cd "$(dirname "$0")" && pwd -P)
TOOL="$S/$1/bin/engine-renderer.sh"; W=$2; mkdir -p "$W"
. <(sed -n '/^mkprefix()/,/^}/p' "$S/harness.sh")

tree() {   # files with mode and hash, receipt normalised to prefix-relative paths without schema
  (cd "$1" && find . -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' f; do
    [ "$f" = ./.gamebeyond-renderer.lock ] && continue
    if [ "$f" = ./.gamebeyond-renderer.json ]; then
      echo "receipt: $(/usr/bin/jq -c 'del(.schema) | .entries[].files[] |= del(.prefix_path) | .entries[].files[].path |= sub(".*/drive_c/"; "drive_c/")' "$f")"
    elif [ -d "$f" ]; then echo "D $f $(stat -f %Lp "$f")"
    else echo "F $f $(stat -f %Lp "$f") $(shasum -a 256 < "$f" | cut -c1-16)"; fi
  done)
}

step() {   # step <prefix> <args...>: one command's output, exit code and resulting tree
  local p=$1; shift
  echo "## $*"
  /bin/bash "$TOOL" "$@" --prefix "$p" >"$W/out" 2>"$W/err"; echo "exit $?"
  sed 's/^/out: /' "$W/out"; sed 's/^/err: /' "$W/err"
  /bin/bash "$TOOL" status --prefix "$p" | sed 's/^/status: /'
  /bin/bash "$TOOL" status --prefix "$p" --json | /usr/bin/jq -c . | sed 's/^/json: /'
  tree "$p"
}

n=0
fresh() { n=$((n + 1)); P="$W/p$n"; mkprefix "$P" "$1"; echo; echo "=== $1 $2"; }

for arch in win64 win32; do
  for cell in "wined3d d3d9" "wined3d d3d10" "wined3d d3d11" "vkd3d d3d12" \
              "dxvk d3d9" "dxvk d3d10" "dxvk d3d11" "dxmt d3d10" "dxmt d3d11"; do
    set -- $cell
    fresh $arch "$1 $2"
    step "$P" install --api $2 --renderer $1
    step "$P" install --api $2 --renderer $1
    step "$P" remove --api $2
  done
  for pair in "d3d11 dxvk dxmt" "d3d11 dxmt dxvk" "d3d10 dxvk dxmt" "d3d10 dxmt dxvk" \
              "d3d11 dxvk wined3d" "d3d9 wined3d dxvk" "d3d9 dxvk wined3d"; do
    set -- $pair
    fresh $arch "re-install $1: $2 then $3"
    step "$P" install --api $1 --renderer $2
    step "$P" install --api $1 --renderer $3
    step "$P" remove --api $1
  done
  fresh $arch "several, then remove all"
  step "$P" install --api d3d9 --renderer dxvk
  step "$P" install --api d3d11 --renderer dxmt
  step "$P" install --api d3d12 --renderer vkd3d
  step "$P" remove
  step "$P" remove
  fresh $arch "unavailable cells"
  step "$P" install --api d3d12 --renderer vkd3d
  step "$P" install --api d3d12 --renderer dxvk
  step "$P" install --api d3d9 --renderer dxmt
  step "$P" remove --api d3d10
done
echo; echo "=== prefix-free commands"
for args in "list" "list --json" "capabilities" "env --api d3d10 --renderer dxvk" "env --api d3d11" \
            "env --api d3d12" "help" "install --api d3d11" "env --api d3d13" "bogus"; do
  echo "## $args"; /bin/bash "$TOOL" $args 2>&1 | shasum -a 256 | cut -c1-16; echo "exit ${PIPESTATUS[0]}"
done
for args in "remove" "status" "install --api d3d11 --renderer dxvk --prefix /nonexistent"; do
  echo "## $args"; /bin/bash "$TOOL" $args 2>&1; echo "exit $?"
done
