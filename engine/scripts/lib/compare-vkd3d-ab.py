#!/usr/bin/env python3
"""Validate and compare a gpu-bench --vkd3d-ab run.

This experiment changes the vkd3d source snapshot, link topology and build
flags together. The report must therefore say "alternate build shape", never
claim that shared linkage alone caused an observed result.
"""

import csv
import itertools
import os
import statistics
import sys


BASE = "ours"
ALT = "ours-alt-vkd3d"
SETTINGS = ("api", "bits", "layer", "schema", "workload", "draws",
            "pixel_iters", "target", "gpu_anchor", "frames")


def die(message):
    print("compare-vkd3d-ab: " + message, file=sys.stderr)
    raise SystemExit(2)


def exact_sign_flip(deltas):
    """Two-sided exact paired randomisation p-value, mean statistic."""
    observed = abs(sum(deltas) / len(deltas))
    extreme = 0
    total = 0
    for signs in itertools.product((-1.0, 1.0), repeat=len(deltas)):
        value = abs(sum(sign * delta for sign, delta in zip(signs, deltas))
                    / len(deltas))
        extreme += value >= observed - 1e-12
        total += 1
    return extreme / total


def main():
    if len(sys.argv) != 2:
        die("usage: compare-vkd3d-ab.py RUN-DIR")
    run = os.path.realpath(sys.argv[1])
    summary = os.path.join(run, "summary.tsv")
    provenance = os.path.join(run, "vkd3d-ab.provenance")
    if not os.path.isfile(provenance):
        die("run has no vkd3d-ab.provenance marker")
    with open(provenance) as handle:
        fields = dict(line.rstrip("\n").split("=", 1)
                      for line in handle if "=" in line)
    if fields.get("mode") != "vkd3d-ab":
        die("provenance has the wrong mode")
    if "source snapshot" not in fields.get("causal-limit", ""):
        die("provenance omits the multi-variable causal limit")
    try:
        with open(summary, newline="") as handle:
            rows = list(csv.DictReader(handle, delimiter="\t"))
    except OSError as exc:
        die(str(exc))
    relevant = [row for row in rows if row.get("stack") in (BASE, ALT)]
    cells = {(row.get("api"), row.get("bits"), row.get("layer"))
             for row in relevant}
    if cells != {("d3d12", "64", "vkd3d-mvk")}:
        die("A/B rows must be exactly D3D12/64 over direct MoltenVK")
    if fields.get("cell") != "d3d12:64:vkd3d-mvk":
        die("summary cell does not match provenance")

    mapping = os.path.join(
        run, "ours-alt-vkd3d.d3d12.64.vkd3d-mvk.modules.vkd3d")
    try:
        mapped = [line.strip() for line in open(mapping) if line.strip()]
    except OSError:
        die("missing alternate module-mapping record")
    overlay = fields.get("alternate", "")
    expected = {
        os.path.join(overlay, "lib/wine/x86_64-windows", name)
        for name in ("wined3d.dll", "libvkd3d-1.dll",
                     "libvkd3d-shader-1.dll", "libvkd3d-utils-1.dll")
    }
    if set(mapped) != expected:
        die("alternate module-mapping record does not name the four overlay DLLs")
    for arm in (BASE, ALT):
        selection = os.path.join(
            run, "%s.d3d12.64.vkd3d-mvk.modules.vulkan" % arm)
        try:
            value = open(selection).read().strip()
        except OSError:
            die("missing MoltenVK selection record for " + arm)
        artifact = fields.get("baseline" if arm == BASE else "alternate", "")
        if value != "direct-moltenvk:%s/lib/libMoltenVK.dylib" % artifact:
            die("wrong MoltenVK selection for " + arm)

    arms = {BASE: {}, ALT: {}}
    for row in relevant:
        if row.get("status") != "ok":
            die("%s repeat %s is not successful: %s" %
                (row["stack"], row.get("repeat", "?"), row.get("status", "missing")))
        try:
            repeat = int(row["repeat"])
        except (KeyError, ValueError):
            die("invalid repeat number")
        if repeat in arms[row["stack"]]:
            die("duplicate %s repeat %d" % (row["stack"], repeat))
        arms[row["stack"]][repeat] = row
    if not arms[BASE] or set(arms[BASE]) != set(arms[ALT]):
        die("arms do not contain the same non-empty repeat set")
    repeats = sorted(arms[BASE])
    if len(repeats) < 3:
        die("need at least three matched repeats")
    first = arms[BASE][repeats[0]]
    for repeat in repeats:
        for arm in (BASE, ALT):
            row = arms[arm][repeat]
            if tuple(row[key] for key in SETTINGS) != tuple(first[key] for key in SETTINGS):
                die("repeat settings differ at %s/%d" % (arm, repeat))

    print("vkd3d build-shape paired A/B — %s" % os.path.basename(run))
    print("  baseline  Wine-bundled vkd3d in our source-built engine")
    print("  alternate standalone shared vkd3d overlay (four mapped DLLs proven)")
    print("  caution   source snapshot, linkage topology and build flags change together")
    print("  repeats   %d, matched by repeat number; harness rotates the leading arm" % len(repeats))
    for metric in ("first_frame_ms", "p50_ms", "p99_ms", "submit_mean_ms", "wait_mean_ms"):
        try:
            base = [float(arms[BASE][repeat][metric]) for repeat in repeats]
            alt = [float(arms[ALT][repeat][metric]) for repeat in repeats]
        except (KeyError, ValueError):
            die("missing or invalid metric " + metric)
        deltas = [alternate - baseline for baseline, alternate in zip(base, alt)]
        ratios = [(alternate / baseline - 1.0) * 100.0
                  for baseline, alternate in zip(base, alt)]
        print("  %-16s baseline %.4f ms  alternate %.4f ms  alternate %+0.2f%%  paired p=%.4f" %
              (metric, statistics.median(base), statistics.median(alt),
               statistics.median(ratios), exact_sign_flip(deltas)))
        print("                   paired alternate delta range %+0.4f..%+0.4f ms" %
              (min(deltas), max(deltas)))
    for metric, label in (("load_mean", "mean"), ("load_max", "max")):
        try:
            base = [float(arms[BASE][repeat][metric]) for repeat in repeats]
            alt = [float(arms[ALT][repeat][metric]) for repeat in repeats]
        except (KeyError, ValueError):
            die("missing or invalid host-load field " + metric)
        combined = base + alt
        print("  load %-4s baseline median %.2f  alternate median %.2f  observed %.2f..%.2f" %
              (label, statistics.median(base), statistics.median(alt),
               min(combined), max(combined)))


if __name__ == "__main__":
    main()
