"""Write MANIFEST.json into a packaged engine artifact.

Every field is read back out of the tracked pins or measured from the tree, so
the manifest cannot drift from what was actually built.

usage: artifact-manifest.py <artifact-dir> <repo-root> <wine-version> <drop-version>
"""
import json
import os
import platform
import sys
from datetime import datetime, timezone


# Pinned downloads that only ever run on the build host. They are recorded as
# toolchain, not as components, because no part of them enters the artifact.
BUILD_ONLY = {"llvm-mingw", "glslang-validator"}
DXMT_INPUTS = {"dxmt-source", "dxmt-directx-headers", "llvm15-source"}


def tree_stats(root):
    files = 0
    total = 0
    for dirpath, _, names in os.walk(root):
        for n in names:
            p = os.path.join(dirpath, n)
            if os.path.islink(p):
                continue
            files += 1
            total += os.path.getsize(p)
    return files, total


def pe_dirs(root):
    wine = os.path.join(root, "lib", "wine")
    if not os.path.isdir(wine):
        return []
    return sorted(d for d in os.listdir(wine) if os.path.isdir(os.path.join(wine, d)))


def main():
    dest, repo, wine_version, drop_version = sys.argv[1:5]

    engine_version = open(os.path.join(repo, "VERSION")).read().strip()
    source = json.load(open(os.path.join(repo, "checksums", "manifest.json")))
    deps = json.load(open(os.path.join(repo, "checksums", "deps.json")))
    primary = next(a for a in source["artifacts"] if a["role"] == "primary")

    files, total = tree_stats(dest)
    icd_path = os.path.join(dest, "share", "vulkan", "icd.d", "MoltenVK_icd.json")
    icd = json.load(open(icd_path)) if os.path.exists(icd_path) else None
    has_dxmt = os.path.isdir(
        os.path.join(dest, "share", "gamebeyond", "renderers", "dxmt")
    )

    manifest = {
        "schema": 1,
        "name": os.path.basename(dest),
        "engine_version": engine_version,
        "built_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "wine_version": wine_version,
        # Provenance, and required by the LGPL corresponding-source obligation:
        # the artifact's name is GameBeyond's, but what it was built from is
        # CodeWeavers' published CrossOver source drop, pinned by hash.
        "source_drop": {
            "id": primary["id"],
            "version": drop_version,
            "url": primary["url"],
            "sha256": primary["sha256"],
            "vendor": "CodeWeavers",
        },
        # The Windows-side identity of a prefix this engine creates. CodeWeavers'
        # drop hardcodes "crossover"; patches/wine-11.0-drop-hardcoded-username.patch
        # removes that and bin/engine-env.sh pins GameBeyond's own name instead,
        # so C:\users\<name> is the same on every host.
        "identity": {
            "windows_user": "gamebeyond",
            "user_profile": "C:\\users\\gamebeyond",
            "set_by": "bin/engine-env.sh (WINEUSERNAME)",
        },
        "target": {
            "unix_side": deps["target"]["unix_side"],
            "pe_archs": deps["target"]["pe_archs"],
            "wine_arch_dirs": pe_dirs(dest),
        },
        "build_host": {
            "os": "macOS " + platform.mac_ver()[0],
            "kernel": platform.release(),
            "machine": platform.machine(),
            "note": "the unix side is x86_64 and runs under Rosetta 2 on this host",
        },
        "components": [
            {"id": d["id"], "version": d["version"]}
            for d in deps["downloads"]
            if d["id"] not in BUILD_ONLY and d["id"] not in DXMT_INPUTS
        ] + [
            {"id": d["id"], "version": d["version"], "from": "source drop"}
            for d in deps["from_source_drop"]
        ] + ([
            {"id": d["id"], "version": d["version"], "used_by": "dxmt renderer"}
            for d in deps["downloads"]
            if d["id"] in DXMT_INPUTS
        ] if has_dxmt else []),
        "toolchain": [
            {"id": d["id"], "version": d["version"]}
            for d in deps["downloads"]
            if d["id"] in BUILD_ONLY
        ],
        # Build provenance only. What the artifact can actually render, per API
        # and per bitness, is the descriptor named here -- keeping the two apart
        # stops a version string being mistaken for a capability.
        "renderers": {
            "wined3d": wine_version,
            "vkd3d": next(d["version"] for d in deps["from_source_drop"] if d["id"] == "vkd3d"),
            "dxvk": next(d["version"] for d in deps["from_source_drop"] if d["id"] == "dxvk"),
            "dxmt": (next(d["version"] for d in deps["downloads"] if d["id"] == "dxmt-source")
                     if has_dxmt else None),
            "descriptor": "share/gamebeyond/renderers/renderers.json",
            "selector": "bin/engine-renderer.sh",
        },
        "vulkan": {
            "loader": next(d["version"] for d in deps["downloads"] if d["id"] == "vulkan-loader"),
            "icd": next(d["version"] for d in deps["from_source_drop"] if d["id"] == "moltenvk"),
            "icd_origin": "built from the pinned source drop by scripts/build-moltenvk.sh",
            "icd_manifest": "share/vulkan/icd.d/MoltenVK_icd.json",
            "icd_library_path": icd["ICD"]["library_path"] if icd else None,
            "discovery": "the loader is dlopened by bare soname and the ICD manifest "
                         "is not on a default search path, so bin/engine-env.sh sets "
                         "DYLD_LIBRARY_PATH and VK_DRIVER_FILES from the artifact's "
                         "own location",
        },
        "size": {"files": files, "bytes": total},
        "licenses": sorted(os.listdir(os.path.join(dest, "licenses")))
        if os.path.isdir(os.path.join(dest, "licenses")) else [],
    }

    out = os.path.join(dest, "MANIFEST.json")
    with open(out, "w") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    print("  ok   MANIFEST.json — %d files, %.1f MB" % (files, total / 1048576.0))


if __name__ == "__main__":
    main()
