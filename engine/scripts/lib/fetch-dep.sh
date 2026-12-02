# Pinned-download helpers, shared by scripts/setup-deps.sh and
# scripts/build-dxmt.sh. Sourced, never executed.
#
# The caller must define, before sourcing:
#   MANIFEST  path to checksums/deps.json
#   DEPS      download cache directory
#   die       fatal-error function
#   say       informational function (stdout)
#
# fetch() writes the verified path to stdout and everything else to stderr, so
# `path=$(fetch id)` stays usable.

# dep_field <id> <field>
dep_field() {
  python3 - "$MANIFEST" "$1" "$2" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
for d in m["downloads"]:
    if d["id"] == sys.argv[2]:
        print(d.get(sys.argv[3], ""))
        break
else:
    sys.exit("no such download: " + sys.argv[2])
PY
}

# fetch <id> -> echoes the verified local path
fetch() {
  local id=$1 url file sha size path actual got_size
  url=$(dep_field "$id" url) || die "$id not in $MANIFEST"
  file=$(dep_field "$id" file)
  sha=$(dep_field "$id" sha256)
  size=$(dep_field "$id" size_bytes)
  path="$DEPS/$file"
  mkdir -p "$DEPS"

  if [ ! -f "$path" ]; then
    say "  downloading $file" >&2
    curl -fL --retry 3 -o "$path.part" -D "$DEPS/$file.headers" "$url" \
      || { rm -f "$path.part"; die "download failed: $url"; }
    mv "$path.part" "$path"
  fi

  got_size=$(stat -f %z "$path" 2>/dev/null || stat -c %s "$path")
  [ "$got_size" = "$size" ] || die "$file is $got_size bytes, manifest pins $size"
  actual=$(shasum -a 256 "$path" | awk '{print $1}')
  if [ "$actual" != "$sha" ]; then
    die "$file SHA-256 MISMATCH
       expected $sha
       actual   $actual
       refusing to build from it. delete it and re-run to re-download."
  fi
  printf '%s\n' "$path"
}
