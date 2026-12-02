"""Write share/gamebeyond/renderers/renderers.json into a packaged artifact.

This is the artifact's renderer capability descriptor: the one machine-readable
answer to "which Direct3D APIs can this engine serve, on which renderer, in
which bitness, and what does selecting it take". GameBeyond reads it instead of
hardcoding a renderer list, and bin/engine-renderer.sh acts on it.

Two rules keep it honest.

Every DLL name and every WINEDLLOVERRIDES fragment is produced by
scripts/lib/renderer-layers.sh, the same library scripts/gpu-bench.sh drives
its matrix from, so the descriptor cannot claim a composition the harness never
measured. It is queried as a subprocess rather than restated here.

Every payload entry is measured against the staged tree: a renderer is only
"supported" when its DLLs are actually present for that architecture, and when
they carry no Wine builtin marker -- an image that does carry one is refused
under a native load order, so claiming it would
produce a c0000135 at launch rather than a renderer.

usage: renderer-descriptor.py <artifact-dir> <repo-root> <engine-name> <wine-version>
"""
import json
import os
import subprocess
import sys
from datetime import datetime, timezone

ARCHS = [("i386-windows", 32), ("x86_64-windows", 64)]
RENDERERS_REL = os.path.join("share", "gamebeyond", "renderers")

# Per-cell evidence that a caller should see before it turns a renderer on.
# The text is shown to players, so it is plain sentences. A known issue never
# downgrades a status by itself: the beta exposes a path that works and states
# what is unresolved about it, rather than hiding it.
KNOWN_ISSUES = {
    ("wined3d", "d3d9"): "Typical (median) frame time is within 10% of both comparison "
                         "builds. The slowest 1% of frames were slower than theirs in "
                         "five of six comparisons, though repeat runs overlap.",
    ("wined3d", "d3d10"): "As Direct3D 9: typical (median) frame time is within 10% of "
                          "the comparison builds, but the slowest 1% of frames are "
                          "slower in some comparisons.",
    ("wined3d", "d3d11"): "As Direct3D 9: typical (median) frame time is within 10% of "
                          "the comparison builds, but the slowest 1% of frames are "
                          "slower in some comparisons.",
    ("dxvk", "d3d9"): "At 64-bit, faster than the comparison build in both typical "
                      "(median) and slowest 1% frame times. At 32-bit, the slowest 1% "
                      "of frames are 0.5% slower, within the variation between repeat runs.",
    ("dxvk", "d3d10"): "Not compared with another build: the comparison DXVK has no "
                       "Direct3D 10 support, so only our own measurements exist.",
    ("vkd3d", "d3d12"): "Typical (median) frame time is 0.97% better than CrossOver's, "
                        "but the slowest 1% of frames are 4.83% slower (slower in 10 of "
                        "11 paired runs). Neither the MoltenVK build nor the alternate "
                        "vkd3d build explains the difference.",
}

# What a renderer needs in the process environment beyond bin/engine-env.sh.
# Empty for every layer we ship today, and deliberately kept as a field: the
# shim's defaults are the proven configuration and a caller that overrides
# CX_ACTIVE_GRAPHICS_BACKEND silently loses MoltenVK (see ENV_CONTRACT).
LAYER_ENV = {
    "wined3d": {},
    "dxvk": {},
    "vkd3d": {},
    "dxmt": {},
}

DISPLAY = {
    "wined3d": "WineD3D",
    "dxvk": "DXVK",
    "vkd3d": "vkd3d",
    "dxmt": "DXMT",
}

SUMMARY = {
    "wined3d": "Wine's own Direct3D-over-Vulkan implementation, compiled into the "
               "engine. No payload to install; the default when nothing is selected.",
    "dxvk": "DXVK built from the audited source drop for both PE architectures. "
            "Installed into a prefix as native DLLs; removable.",
    "vkd3d": "Wine's bundled vkd3d behind builtin d3d12.dll, running on the "
             "artifact's own MoltenVK. No payload to install.",
    "dxmt": "DXMT's Direct3D 10/11 front ends over Metal.",
}


def layers_sh(root, func, *args):
    """Answer from scripts/lib/renderer-layers.sh rather than restating it."""
    lib = os.path.join(root, "scripts", "lib", "renderer-layers.sh")
    script = '. "$1"; shift; ' + func + ' "$@"'
    out = subprocess.run(
        ["bash", "-c", script, "bash", lib] + list(args),
        capture_output=True, text=True,
    )
    return out.stdout.strip()


def payload_dir(dest, layer, arch):
    return os.path.join(dest, RENDERERS_REL, layer, arch)


def builtin_marked(root, path):
    return subprocess.run(
        ["bash", "-c",
         '. "$1"; pe_has_builtin_marker "$2"',
         "bash", os.path.join(root, "scripts", "lib", "renderer-layers.sh"), path],
    ).returncode == 0


def payload_apis(dest, root, layer):
    """One entry per (api, arch) a staged payload layer can actually serve."""
    entries = []
    for api in layers_sh(root, "layer_apis", layer).split():
        for arch, bits in ARCHS:
            d = payload_dir(dest, layer, arch)
            cell = {"api": api, "arch": arch, "bits": bits}
            if not os.path.isdir(d):
                cell.update(status="unavailable", dlls=[], dll_overrides="",
                            reason="this artifact stages no %s payload for %s"
                                   % (layer, arch))
                entries.append(cell)
                continue
            dlls = layers_sh(root, "dir_dlls", d, api).split()
            reason = layers_sh(root, "layer_entry_reason", layer, api, d)
            marked = [n for n in dlls if builtin_marked(root, os.path.join(d, n + ".dll"))]
            if not dlls:
                cell.update(status="unavailable", dlls=[], dll_overrides="",
                            reason="the staged %s payload ships no %s DLL for %s"
                                   % (layer, api, arch))
            elif reason:
                cell.update(status="unavailable", dlls=dlls, dll_overrides="",
                            reason=reason)
            elif marked:
                cell.update(status="unavailable", dlls=dlls, dll_overrides="",
                            reason="staged %s (%s) carries the Wine builtin marker, so a "
                                   "native load order would be refused with c0000135"
                                   % (", ".join(marked), arch))
            else:
                cell.update(status="supported", dlls=dlls,
                            dll_overrides=layers_sh(root, "layer_overrides", layer, api, d))
            entries.append(cell)
    return entries


def builtin_apis(dest, root, layer):
    """A builtin layer serves an api on an arch when the engine ships its DLL."""
    entries = []
    for api in layers_sh(root, "layer_apis", layer).split():
        entry = layers_sh(root, "api_entry_dll", api)
        for arch, bits in ARCHS:
            cell = {"api": api, "arch": arch, "bits": bits,
                    "dlls": [], "dll_overrides": ""}
            if not os.path.isfile(os.path.join(dest, "lib", "wine", arch, entry + ".dll")):
                cell.update(status="unavailable",
                            reason="the engine ships no %s/%s.dll" % (arch, entry))
            elif layer == "vkd3d" and bits == 32:
                # d3d12.dll exists for i386 because Wine builds it, but no
                # 32-bit Direct3D 12 runtime exists on Windows either, so no
                # title can reach it. Declaring it would be a false capability.
                cell.update(status="unavailable",
                            reason="no 32-bit Direct3D 12 runtime exists; the i386 "
                                   "d3d12.dll is built but has no caller")
            else:
                cell.update(status="supported")
            entries.append(cell)
    return entries


def main():
    dest, root, engine, wine_version = sys.argv[1:5]
    deps = json.load(open(os.path.join(root, "checksums", "deps.json")))

    def version(dep_id, table):
        return next((d["version"] for d in deps[table] if d["id"] == dep_id), None)

    versions = {
        "wined3d": wine_version,
        "vkd3d": version("vkd3d", "from_source_drop"),
        "dxvk": version("dxvk", "from_source_drop"),
        "dxmt": version("dxmt-source", "downloads"),
    }
    origins = {
        "wined3d": "built from the pinned source drop, part of the engine",
        "vkd3d": "Wine's bundled copy, built from the pinned source drop, "
                 "part of the engine",
        "dxvk": "built from the pinned source drop by scripts/build-dxvk.sh",
        "dxmt": "built from pinned upstream by scripts/build-dxmt.sh",
    }

    renderers = []
    for layer in ("wined3d", "vkd3d", "dxvk", "dxmt"):
        kind = layers_sh(root, "layer_kind", layer)
        staged = os.path.isdir(os.path.join(dest, RENDERERS_REL, layer))
        if kind == "payload" and not staged:
            # Named with its reason rather than omitted: a caller that shows a
            # renderer it cannot offer should be able to say why.
            apis = [{"api": api, "arch": arch, "bits": bits, "status": "unavailable",
                     "dlls": [], "dll_overrides": "",
                     "reason": "not built on the packaging host, so this artifact "
                               "carries no %s payload" % layer}
                    for api in layers_sh(root, "layer_apis", layer).split()
                    for arch, bits in ARCHS]
        elif kind == "payload":
            apis = payload_apis(dest, root, layer)
        else:
            apis = builtin_apis(dest, root, layer)

        for cell in apis:
            issue = KNOWN_ISSUES.get((layer, cell["api"]))
            if issue and cell["status"] == "supported":
                cell["known_issues"] = issue

        renderers.append({
            "id": layer,
            "name": DISPLAY[layer],
            "kind": kind,
            "version": versions[layer],
            "origin": origins[layer],
            "summary": SUMMARY[layer],
            "payload": (os.path.join(RENDERERS_REL, layer)
                        if kind == "payload" and staged else None),
            "checksums": (os.path.join(RENDERERS_REL, layer, "SHA256SUMS")
                          if kind == "payload" and staged else None),
            "env": LAYER_ENV[layer],
            "apis": apis,
            "supported": any(c["status"] == "supported" for c in apis),
        })

    descriptor = {
        "schema": 1,
        "engine": engine,
        "generated_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "default_renderer": {"d3d9": "wined3d", "d3d10": "wined3d",
                             "d3d11": "wined3d", "d3d12": "vkd3d"},
        "install": {
            "method": "copy the api's DLLs into the prefix's system directory for "
                      "that bitness and add the api's dll_overrides to "
                      "WINEDLLOVERRIDES; nothing in the engine tree is modified",
            "system_dir": {
                "64": "drive_c/windows/system32",
                "32": "drive_c/windows/syswow64",
                "note": "under new-WoW64 a win64 prefix keeps 64-bit modules in "
                        "system32 and 32-bit modules in syswow64. A win32-only "
                        "prefix has no syswow64 and keeps its i386 modules in "
                        "system32.",
            },
            "tool": "bin/engine-renderer.sh",
        },
        "env_contract": {
            "source_first": "bin/engine-env.sh",
            "do_not_override": ["CX_ACTIVE_GRAPHICS_BACKEND"],
            "why": "CX_LIBVULKAN is honoured only while CX_ACTIVE_GRAPHICS_BACKEND "
                   "reads exactly \"wined3d\" (dlls/win32u/vulkan.c, CW HACK 25909). "
                   "It is the name of the hook, not of the selected renderer. "
                   "Setting it to \"dxvk\" or \"vkd3d\" drops the engine back to the "
                   "Khronos loader, which hides MoltenVK from any caller that does "
                   "not request VK_KHR_portability_enumeration — DXVK 1.10.x and "
                   "Wine's vkd3d both do not, so the device disappears.",
            "append_dll_overrides": "the api's dll_overrides fragment must be joined "
                                    "to any existing WINEDLLOVERRIDES with ';'",
        },
        "renderers": renderers,
    }

    out_dir = os.path.join(dest, RENDERERS_REL)
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "renderers.json"), "w") as f:
        json.dump(descriptor, f, indent=2)
        f.write("\n")

    served = sorted({"%s/%s" % (r["id"], c["api"])
                     for r in renderers for c in r["apis"]
                     if c["status"] == "supported"})
    print("  ok   renderers.json — %d supported cells: %s"
          % (len(served), ", ".join(served)))


if __name__ == "__main__":
    main()
