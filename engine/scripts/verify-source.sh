#!/usr/bin/env bash
# verifies the pinned CrossOver source archive and the extracted tree.
# read-only apart from optional extraction (--extract). downloads nothing.
set -uo pipefail

cd "$(dirname "$0")/.."

MANIFEST=checksums/manifest.json
ARCHIVE=.cache/crossover-sources-26.3.0.tar.gz
TREE=sources/crossover-26.3.0

RED=''; YEL=''; GRN=''; DIM=''; OFF=''
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  RED=$'\033[31m'; YEL=$'\033[33m'; GRN=$'\033[32m'; DIM=$'\033[2m'; OFF=$'\033[0m'
fi
fail=0
ok()   { printf '  %sok%s   %s\n'   "$GRN" "$OFF" "$1"; }
bad()  { printf '  %sFAIL%s %s\n'   "$RED" "$OFF" "$1"; fail=$((fail+1)); }
soft() { printf '  %swarn%s %s\n'   "$YEL" "$OFF" "$1"; }
note() { printf '       %s%s%s\n' "$DIM" "$1" "$OFF"; }
head_(){ printf '\n%s\n' "$1"; }

extract=0
[ "${1:-}" = "--extract" ] && extract=1

echo "GameBeyond Engine — source verification"

head_ "manifest"
if [ ! -f "$MANIFEST" ]; then
  bad "$MANIFEST not found"
  echo; echo "  cannot continue without the manifest."; exit 1
fi
if ! python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$MANIFEST" >/dev/null 2>&1; then
  bad "$MANIFEST is not valid JSON"; exit 1
fi
ok "$MANIFEST parses"

read -r EXPECT_SHA EXPECT_SIZE EXPECT_URL EXPECT_ENTRIES <<EOF
$(python3 - "$MANIFEST" <<'PY'
import json,sys
m=json.load(open(sys.argv[1]))
a=next(x for x in m["artifacts"] if x["id"]=="crossover-sources-26.3.0")
print(a["sha256"], a["size_bytes"], a["url"], a["entries"])
PY
)
EOF
ok "pinned sha256 $EXPECT_SHA"

head_ "archive"
if [ ! -f "$ARCHIVE" ]; then
  bad "$ARCHIVE not found"
  note "download it with:"
  note "  mkdir -p .cache && curl -fL -o $ARCHIVE \\"
  note "    -D .cache/headers-crossover-sources-26.3.0.txt $EXPECT_URL"
else
  size=$(stat -f %z "$ARCHIVE" 2>/dev/null || stat -c %s "$ARCHIVE")
  if [ "$size" = "$EXPECT_SIZE" ]; then ok "size $size bytes"
  else bad "size $size bytes, manifest pins $EXPECT_SIZE"; fi

  [ -t 1 ] && printf '       %scomputing sha256 (142 MB)…%s' "$DIM" "$OFF"
  actual=$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')
  [ -t 1 ] && printf '\r%*s\r' 45 ''
  if [ "$actual" = "$EXPECT_SHA" ]; then
    ok "sha256 matches manifest"
  else
    bad "sha256 MISMATCH"
    note "expected $EXPECT_SHA"
    note "actual   $actual"
    note "do not build from this archive. re-download and, if it still differs,"
    note "treat it as a provenance problem, not a routine update."
  fi
fi

head_ "extraction"
if [ ! -d "$TREE" ]; then
  if [ "$extract" -eq 1 ] && [ -f "$ARCHIVE" ] && [ "$fail" -eq 0 ]; then
    echo "  extracting into $TREE …"
    mkdir -p "$TREE" && tar xzf "$ARCHIVE" -C "$TREE" --strip-components=1 \
      && ok "extracted" || bad "extraction failed"
  else
    bad "$TREE not found"
    note "extract with: $0 --extract"
    note "or: mkdir -p $TREE && tar xzf $ARCHIVE -C $TREE --strip-components=1"
  fi
else
  ok "$TREE present"
fi

if [ ! -d "$TREE" ]; then
  head_ "summary"
  printf '  %s%d failure(s)%s\n' "$RED" "$fail" "$OFF"
  exit 1
fi

head_ "component trees"
# every top-level component the audit found in the archive
for c in android busybox cabextract dxvk freetype ghostscript glib gnutls \
         gstreamer htmltextview makedep moltenvk po4a pyxdg vkd3d wine; do
  [ -d "$TREE/$c" ] && ok "$c" || bad "$c missing from $TREE"
done

head_ "wine tree structure"
for p in wine/VERSION wine/configure wine/configure.ac \
         wine/LICENSE wine/COPYING.LIB; do
  [ -f "$TREE/$p" ] && ok "$p" || bad "$p missing"
done
for d in wine/dlls wine/programs wine/server wine/tools wine/include \
         wine/loader wine/libs wine/fonts wine/nls; do
  [ -d "$TREE/$d" ] && ok "$d/" || bad "$d/ missing"
done

head_ "wine version"
if [ -f "$TREE/wine/VERSION" ]; then
  v=$(cat "$TREE/wine/VERSION")
  if [ "$v" = "Wine version 11.0" ]; then ok "$v"
  else bad "expected 'Wine version 11.0', found '$v'"; fi
fi

head_ "CodeWeavers patches present"
if grep -q 'Crossover hacks' "$TREE/wine/configure.ac" 2>/dev/null; then
  ok "configure.ac carries the CrossOver section"
else
  bad "configure.ac has no 'Crossover hacks' marker — is this stock Wine?"
fi
for p in wine/server/msync.c wine/dlls/ntdll/unix/msync.c \
         wine/dlls/winemac.drv/d3dmetal.c wine/programs/winemenubuilder/cxmenu.c; do
  [ -f "$TREE/$p" ] && ok "$p" || bad "$p missing — CodeWeavers additions incomplete"
done

head_ "build tooling"
for t in winebuild winegcc widl wrc wmc makedep.c; do
  [ -e "$TREE/wine/tools/$t" ] && ok "tools/$t" || bad "tools/$t missing"
done

head_ "licence files (distribution obligation)"
n=$(find "$TREE" -maxdepth 3 \( -iname 'LICENSE*' -o -iname 'COPYING*' \) 2>/dev/null | wc -l | tr -d ' ')
if [ "$n" -ge 30 ]; then ok "$n licence files present"
else bad "$n licence files found, expected >= 30 — do not prune these (docs/source-audit.md §6)"; fi
# every copyleft component must carry its licence
for l in wine/LICENSE vkd3d/COPYING gnutls/gnutls/LICENSE gstreamer/LICENSE \
         glib/COPYING gnutls/gmp/COPYING gnutls/nettle/COPYINGv2; do
  [ -f "$TREE/$l" ] && ok "$l" || bad "$l missing — copyleft licence must be preserved"
done

head_ "contamination guard"
hits=$(find "$TREE" -maxdepth 4 \( -name 'D3DMetal*' -o -name 'libd3dshared*' \) 2>/dev/null || true)
if [ -z "$hits" ]; then ok "no proprietary Apple GPTK components in the source tree"
else bad "proprietary components found:"; printf '       %s\n' $hits; fi

head_ "summary"
if [ "$fail" -gt 0 ]; then
  printf '  %s%d failure(s)%s — see docs/source-audit.md\n' "$RED" "$fail" "$OFF"
  exit 1
fi
printf '  %ssource verified%s — %s, Wine 11.0, 16 component trees\n' "$GRN" "$OFF" "$TREE"
exit 0
