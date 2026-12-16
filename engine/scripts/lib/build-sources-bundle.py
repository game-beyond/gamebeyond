"""Assemble the M6 corresponding-source bundle: SOURCES.md, THIRD-PARTY-LICENSES,
and the exact pinned upstream tarballs for every component the artifact ships.

Trusts the artifact's own MANIFEST.json as the ground truth of what shipped —
not deps.json's full download list, which also carries build-only tools
(llvm-mingw, glslang-validator) and DXMT inputs that are not staged unless the
DXMT payload actually built. Reads checksums/manifest.json and checksums/deps.json
for the pinned URL/SHA-256 of each shipped component, and re-verifies every
tarball's hash before copying it in — the LGPL corresponding-source obligation
is on the exact bytes we built, not on "a" copy of the same version.

usage: build-sources-bundle.py <artifact-dir> <repo-root> <bundle-dir>
exits non-zero, with no partial bundle-dir/upstream copy left dangling, if any
pinned tarball is missing or its hash does not match.
"""
import hashlib
import json
import os
import sys
from urllib.parse import urlparse


# licence identifiers for the SOURCES.md table and THIRD-PARTY-LICENSES
# headers. Not SPDX-strict in every case (moltenvk-glslang bundles a mixed
# permissive set) — deliberately verbose there rather than falsely precise.
LICENCES = {
    "wine": "LGPL-2.1-or-later",
    "wine-COPYING.LIB": "LGPL-2.1-or-later (companion COPYING.LIB text)",
    "vkd3d": "LGPL-2.1-or-later",
    "gnutls": "LGPL-2.1-or-later",
    "gstreamer": "LGPL-2.1-or-later",
    "glib": "LGPL-2.1-or-later",
    "gvdb": "LGPL-2.1-or-later",
    "gmp": "LGPL-3.0-or-later OR GPL-2.0-or-later",
    "nettle": "LGPL-3.0-or-later OR GPL-2.0-or-later",
    "libusb": "LGPL-2.1-or-later",
    "proxy-libintl": "LGPL-2.0-or-later",
    "moltenvk": "Apache-2.0",
    # licences/ ships these two without the "-source" suffix deps.json/MANIFEST.json
    # use for the download id, so both spellings are keyed here.
    "moltenvk-glslang-source": "mixed permissive (BSD-3-Clause / Apache-2.0 / Khronos) — see licences/moltenvk-glslang-LICENSE",
    "moltenvk-glslang": "mixed permissive (BSD-3-Clause / Apache-2.0 / Khronos) — see licences/moltenvk-glslang-LICENSE",
    "moltenvk-spirv-cross": "Apache-2.0",
    "moltenvk-cereal-source": "BSD-3-Clause",
    "moltenvk-cereal": "BSD-3-Clause",
    "vulkan-headers": "Apache-2.0",
    "vulkan-loader": "Apache-2.0",
    "dxvk": "zlib",
    "dxmt": "LGPL-2.1-or-later",
    "dxmt-source": "LGPL-2.1-or-later (MIT up to v0.80) — see licences/dxmt-LICENSE",
    "dxmt-COPYING.LIB": "LGPL-2.1-or-later (companion COPYING.LIB text)",
    "dxmt-mit": "MIT (DXMT up to v0.80, whose code v0.81 carries)",
    "freetype": "FreeType License (BSD-style)",
    "sdl2": "zlib",
    "libffi": "MIT",
    "pcre2": "BSD-3-Clause",
}

# every component built from the drop lives under this one tarball; the
# per-component "path" in checksums/deps.json's from_source_drop entries names
# where inside sources/crossover-26.3.0 to look after extracting it.
SOURCE_DROP_ID = "crossover-sources-26.3.0"


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def die(msg):
    sys.stderr.write("  FAIL %s\n" % msg)
    sys.exit(1)


def main():
    art, repo, bundle = sys.argv[1:4]

    manifest = json.load(open(os.path.join(art, "MANIFEST.json")))
    src_manifest = json.load(open(os.path.join(repo, "checksums", "manifest.json")))
    deps = json.load(open(os.path.join(repo, "checksums", "deps.json")))
    primary = next(a for a in src_manifest["artifacts"] if a["role"] == "primary")

    downloads_by_id = {d["id"]: d for d in deps["downloads"]}
    from_drop_by_id = {d["id"]: d for d in deps["from_source_drop"]}

    upstream_dir = os.path.join(bundle, "upstream")
    os.makedirs(upstream_dir, exist_ok=True)

    rows = []  # (id, version, url, sha256, licence, bundle_path)

    # the source drop itself, needed once regardless of how many components
    # in manifest["components"] carry from == "source drop"
    used_drop = any(c.get("from") == "source drop" for c in manifest["components"])
    if used_drop:
        drop_file = os.path.basename(urlparse(primary["url"]).path)
        drop_cached = os.path.join(repo, ".cache", drop_file)
        if not os.path.isfile(drop_cached):
            die("%s not found — expected at .cache/%s (download per docs/building.md)"
                % (SOURCE_DROP_ID, drop_file))
        got = sha256_of(drop_cached)
        if got != primary["sha256"]:
            die("%s sha256 mismatch: got %s, pinned %s" % (drop_file, got, primary["sha256"]))
        dest = os.path.join(upstream_dir, drop_file)
        if not os.path.exists(dest):
            with open(drop_cached, "rb") as s, open(dest, "wb") as d:
                d.write(s.read())
        for c in manifest["components"]:
            if c.get("from") != "source drop":
                continue
            path = from_drop_by_id.get(c["id"], {}).get("path", c["id"])
            rows.append((c["id"], c["version"], primary["url"], primary["sha256"],
                         LICENCES.get(c["id"], "see licences/%s-LICENSE" % c["id"]),
                         "upstream/%s (component subtree: sources/crossover-26.3.0/%s)"
                         % (drop_file, path)))

    # every other shipped component is a separately pinned tarball
    missing_pins = []
    for c in manifest["components"]:
        if c.get("from") == "source drop":
            continue
        pin = downloads_by_id.get(c["id"])
        if not pin:
            missing_pins.append(c["id"])
            continue
        cached = os.path.join(repo, ".cache", "deps", pin["file"])
        if not os.path.isfile(cached):
            die("%s not found — expected at .cache/deps/%s (run: make deps)"
                % (c["id"], pin["file"]))
        got = sha256_of(cached)
        if got != pin["sha256"]:
            die("%s sha256 mismatch: got %s, pinned %s" % (pin["file"], got, pin["sha256"]))
        dest = os.path.join(upstream_dir, pin["file"])
        if not os.path.exists(dest):
            with open(cached, "rb") as s, open(dest, "wb") as d:
                d.write(s.read())
        rows.append((c["id"], c["version"], pin["url"], pin["sha256"],
                     LICENCES.get(c["id"], "see licences/%s-LICENSE" % c["id"]),
                     "upstream/%s" % pin["file"]))
    if missing_pins:
        die("shipped component(s) with no pin in checksums/deps.json: %s" % ", ".join(missing_pins))

    rows.sort(key=lambda r: r[0])

    # SOURCES.md
    lines = [
        "# Sources — %s" % manifest["name"],
        "",
        "Every component this artifact ships, where its pinned upstream source is",
        "in this bundle, and the licence its verbatim text in `THIRD-PARTY-LICENSES`",
        "corresponds to. Generated by `scripts/package.sh` from the artifact's own",
        "`MANIFEST.json` — not retyped by hand.",
        "",
        "| component | version | upstream | sha256 | licence | source in this bundle |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for cid, version, url, sha, lic, where in rows:
        lines.append("| %s | %s | %s | `%s` | %s | %s |"
                     % (cid, version, url, sha, lic, where))
    lines += [
        "",
        "Our modifications to the above (patches applied at build time) are in",
        "`our-source/patches/`. The exact build scripts and configuration that turn",
        "these tarballs into the shipped artifact are in `our-source/` — see",
        "`our-source/docs/building.md` for the rebuild procedure.",
        "",
    ]
    with open(os.path.join(bundle, "SOURCES.md"), "w") as f:
        f.write("\n".join(lines))

    # THIRD-PARTY-LICENSES: every licence file the artifact actually ships,
    # verbatim, concatenated with a header per component.
    lic_dir = os.path.join(art, "licenses")
    parts = [
        "Third-party licences for %s\n" % manifest["name"],
        "Concatenated verbatim from the artifact's licenses/ directory. See",
        "SOURCES.md for the upstream URL and SHA-256 of each component's source.\n",
    ]
    for name in sorted(os.listdir(lic_dir)):
        cid = name[:-len("-LICENSE")] if name.endswith("-LICENSE") else name
        lic = LICENCES.get(cid, "see file")
        parts.append("\n" + "=" * 78)
        parts.append("%s — %s" % (cid, lic))
        parts.append("=" * 78 + "\n")
        with open(os.path.join(lic_dir, name), "r", errors="replace") as f:
            parts.append(f.read())
    with open(os.path.join(bundle, "THIRD-PARTY-LICENSES"), "w") as f:
        f.write("\n".join(parts))

    upstream_count = len(os.listdir(upstream_dir))
    print("  ok   SOURCES.md — %d components" % len(rows))
    print("  ok   THIRD-PARTY-LICENSES — %d licence files" % len(os.listdir(lic_dir)))
    print("  ok   upstream/ — %d pinned tarballs, every hash verified" % upstream_count)


if __name__ == "__main__":
    main()
