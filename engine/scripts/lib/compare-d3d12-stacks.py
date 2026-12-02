#!/usr/bin/env python3
"""Validate and compare a targeted ours/CrossOver D3D12 gpu-bench run."""

import csv
import itertools
import os
import statistics
import sys


ARMS = ("ours", "ref-cx")
CELL = ("d3d12", "64", "vkd3d-mvk")
SETTINGS = ("api", "bits", "layer", "schema", "workload", "draws",
            "pixel_iters", "target", "gpu_anchor", "frames")


def die(message):
    print("compare-d3d12-stacks: " + message, file=sys.stderr)
    raise SystemExit(2)


def exact_sign_flip(deltas):
    """Return a two-sided exact paired randomisation p-value."""
    observed = abs(sum(deltas) / len(deltas))
    values = itertools.product((-1.0, 1.0), repeat=len(deltas))
    extreme = total = 0
    for signs in values:
        candidate = abs(sum(sign * delta for sign, delta in zip(signs, deltas))
                        / len(deltas))
        extreme += candidate >= observed - 1e-12
        total += 1
    return extreme / total


def command_field(path, name):
    try:
        with open(path) as handle:
            fields = dict(line.rstrip("\n").split("=", 1)
                          for line in handle if "=" in line)
    except OSError as exc:
        die(str(exc))
    if not fields.get(name):
        die("missing %s in %s" % (name, os.path.basename(path)))
    return fields[name]


def require_selection(run, arm, expected):
    path = os.path.join(
        run, "%s.d3d12.64.vkd3d-mvk.modules.vulkan" % arm)
    try:
        actual = open(path).read().strip()
    except OSError:
        die("missing MoltenVK selection record for " + arm)
    if actual != expected:
        die("wrong MoltenVK selection for %s: %s" % (arm, actual or "empty"))


def main():
    if len(sys.argv) != 2:
        die("usage: compare-d3d12-stacks.py RUN-DIR")
    run = os.path.realpath(sys.argv[1])
    try:
        with open(os.path.join(run, "summary.tsv"), newline="") as handle:
            rows = list(csv.DictReader(handle, delimiter="\t"))
    except OSError as exc:
        die(str(exc))
    if not rows:
        die("summary has no rows")
    if any(row.get("stack") not in ARMS for row in rows):
        die("summary contains a stack outside ours/ref-cx")
    cells = {(row.get("api"), row.get("bits"), row.get("layer")) for row in rows}
    if cells != {CELL}:
        die("rows must be exactly D3D12/64 over direct MoltenVK")

    arms = {arm: {} for arm in ARMS}
    order = {}
    for row in rows:
        if row.get("status") != "ok":
            die("%s repeat %s is not successful: %s" %
                (row["stack"], row.get("repeat", "?"), row.get("status", "missing")))
        try:
            repeat = int(row["repeat"])
        except (KeyError, ValueError):
            die("invalid repeat number")
        arm = row["stack"]
        if repeat in arms[arm]:
            die("duplicate %s repeat %d" % (arm, repeat))
        arms[arm][repeat] = row
        order.setdefault(repeat, []).append(arm)
    if not arms["ours"] or set(arms["ours"]) != set(arms["ref-cx"]):
        die("arms do not contain the same non-empty repeat set")
    repeats = sorted(arms["ours"])
    if len(repeats) < 3:
        die("need at least three matched repeats")
    for repeat in repeats:
        expected_order = list(ARMS if repeat % 2 else reversed(ARMS))
        if order[repeat] != expected_order:
            die("repeat %d does not follow lead-arm rotation" % repeat)
    first = arms["ours"][repeats[0]]
    for repeat in repeats:
        for arm in ARMS:
            row = arms[arm][repeat]
            if tuple(row[key] for key in SETTINGS) != tuple(first[key] for key in SETTINGS):
                die("repeat settings differ at %s/%d" % (arm, repeat))

    ours_wine = command_field(os.path.join(
        run, "ours.d3d12.64.vkd3d-mvk.%d.cmd" % repeats[0]), "wine")
    cx_wine = command_field(os.path.join(
        run, "ref-cx.d3d12.64.vkd3d-mvk.%d.cmd" % repeats[0]), "wine")
    ours_root = os.path.dirname(os.path.dirname(ours_wine))
    cx_root = os.path.dirname(os.path.dirname(cx_wine))
    require_selection(run, "ours", "direct-moltenvk:%s" %
                      os.path.join(ours_root, "lib/libMoltenVK.dylib"))
    require_selection(run, "ref-cx", "direct-moltenvk:lsof:%s" %
                      os.path.join(cx_root, "lib64/libMoltenVK.dylib"))

    print("D3D12 stack paired comparison — %s" % os.path.basename(run))
    print("  baseline  source-built GameBeyond Engine")
    print("  reference installed CrossOver, read-only")
    print("  repeats   %d, matched by repeat number; lead arm rotates" % len(repeats))
    for metric in ("first_frame_ms", "p50_ms", "p99_ms",
                   "submit_mean_ms", "wait_mean_ms"):
        try:
            ours = [float(arms["ours"][repeat][metric]) for repeat in repeats]
            cx = [float(arms["ref-cx"][repeat][metric]) for repeat in repeats]
        except (KeyError, ValueError):
            die("missing or invalid metric " + metric)
        deltas = [a - b for a, b in zip(ours, cx)]
        ratios = [(a / b - 1.0) * 100.0 for a, b in zip(ours, cx)]
        print("  %-16s ours %.4f ms  ref-cx %.4f ms  ours %+0.2f%%  paired p=%.4f" %
              (metric, statistics.median(ours), statistics.median(cx),
               statistics.median(ratios), exact_sign_flip(deltas)))
        print("                   paired ours delta range %+0.4f..%+0.4f ms; better %d/%d" %
              (min(deltas), max(deltas), sum(delta < 0 for delta in deltas), len(deltas)))
    for metric, label in (("load_mean", "mean"), ("load_max", "max")):
        ours = [float(arms["ours"][repeat][metric]) for repeat in repeats]
        cx = [float(arms["ref-cx"][repeat][metric]) for repeat in repeats]
        combined = ours + cx
        print("  load %-4s ours median %.2f  ref-cx median %.2f  observed %.2f..%.2f" %
              (label, statistics.median(ours), statistics.median(cx),
               min(combined), max(combined)))


if __name__ == "__main__":
    main()
