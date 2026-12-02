#!/usr/bin/env python3
"""Compare the two repeat-matched arms emitted by gpu-bench --moltenvk-ab.

This is diagnostic output, not the M5 cross-stack gate.  The arms use the same
Wine and renderer build and differ only in the MoltenVK selected by the ICD.
"""

import csv
import itertools
import os
import statistics
import sys

BASE = "ours"
ALT = "ours-alt-mvk"
SETTINGS = ("api", "bits", "layer", "schema", "workload", "draws",
            "pixel_iters", "target", "gpu_anchor", "frames")


def die(message):
    print("compare-moltenvk-ab: " + message, file=sys.stderr)
    raise SystemExit(2)


def exact_sign_flip(deltas):
    """Two-sided exact paired randomisation p-value, mean difference statistic."""
    observed = abs(sum(deltas) / len(deltas))
    extreme = 0
    total = 0
    for signs in itertools.product((-1.0, 1.0), repeat=len(deltas)):
        value = abs(sum(s * d for s, d in zip(signs, deltas)) / len(deltas))
        extreme += value >= observed - 1e-12
        total += 1
    return extreme / total


def main():
    if len(sys.argv) != 2:
        die("usage: compare-moltenvk-ab.py RUN-DIR")
    run = os.path.realpath(sys.argv[1])
    summary = os.path.join(run, "summary.tsv")
    provenance = os.path.join(run, "moltenvk-ab.provenance")
    if not os.path.isfile(provenance):
        die("run has no moltenvk-ab.provenance marker")
    with open(provenance) as fh:
        provenance_fields = dict(line.rstrip("\n").split("=", 1)
                                 for line in fh if "=" in line)
    try:
        with open(summary, newline="") as fh:
            rows = list(csv.DictReader(fh, delimiter="\t"))
    except OSError as exc:
        die(str(exc))
    relevant = [row for row in rows if row.get("stack") in (BASE, ALT)]
    cells = {(row.get("api"), row.get("bits"), row.get("layer"))
             for row in relevant}
    if len(cells) != 1 or any(not field for field in next(iter(cells), ())):
        die("A/B rows must describe exactly one complete API/bitness/layer cell")
    api, bits, layer = next(iter(cells))
    cell = "%s:%s:%s" % (api, bits, layer)
    recorded_cell = provenance_fields.get("cell")
    if recorded_cell and recorded_cell != cell:
        die("summary cell %s does not match provenance %s" % (cell, recorded_cell))
    cell_dot = "%s.%s.%s" % (api, bits, layer)
    selections = {}
    for arm, field in ((BASE, "baseline"), (ALT, "alternate")):
        path = os.path.join(run, "%s.%s.modules.moltenvk" % (arm, cell_dot))
        try:
            with open(path) as fh:
                selections[arm] = fh.read().strip()
        except OSError:
            die("missing driver-selection record for %s" % arm)
        if selections[arm] != provenance_fields.get(field):
            die("%s selection does not match provenance %s" % (arm, field))
    if selections[BASE] == selections[ALT]:
        die("both arms selected the same MoltenVK path")
    arms = {BASE: {}, ALT: {}}
    for row in rows:
        if row.get("stack") not in arms:
            continue
        if row.get("status") != "ok":
            die("%s repeat %s is not successful: %s" %
                (row["stack"], row.get("repeat", "?"), row.get("status", "missing")))
        key = int(row["repeat"])
        if key in arms[row["stack"]]:
            die("duplicate %s repeat %d" % (row["stack"], key))
        arms[row["stack"]][key] = row
    if not arms[BASE] or set(arms[BASE]) != set(arms[ALT]):
        die("arms do not contain the same non-empty repeat set")
    repeats = sorted(arms[BASE])
    if len(repeats) < 3:
        die("need at least three matched repeats")
    first = arms[BASE][repeats[0]]
    for rep in repeats:
        for arm in (BASE, ALT):
            row = arms[arm][rep]
            if tuple(row[k] for k in SETTINGS) != tuple(first[k] for k in SETTINGS):
                die("repeat settings differ at %s/%d" % (arm, rep))

    print("MoltenVK isolated A/B — %s" % os.path.basename(run))
    print("  baseline  our source-built MoltenVK")
    print("  alternate installed dylib selected through scratch ICD (see provenance)")
    print("  repeats   %d, matched by repeat number; harness rotates the leading arm" % len(repeats))
    for metric in ("p50_ms", "p99_ms"):
        base = [float(arms[BASE][r][metric]) for r in repeats]
        alt = [float(arms[ALT][r][metric]) for r in repeats]
        deltas = [b - a for b, a in zip(base, alt)]
        ratios = [(a / b - 1.0) * 100.0 for b, a in zip(base, alt)]
        print("  %-6s baseline %.4f ms  alternate %.4f ms  alternate %+0.2f%%  paired p=%.4f" %
              (metric[:-3], statistics.median(base), statistics.median(alt),
               statistics.median(ratios), exact_sign_flip(deltas)))
        print("         paired alternate delta range %+0.4f..%+0.4f ms" %
              (min(-d for d in deltas), max(-d for d in deltas)))
    for metric, label in (("load_mean", "mean"), ("load_max", "max")):
        try:
            base = [float(arms[BASE][r][metric]) for r in repeats]
            alt = [float(arms[ALT][r][metric]) for r in repeats]
        except (KeyError, ValueError):
            die("missing or invalid host-load field %s" % metric)
        combined = base + alt
        print("  load %-4s baseline median %.2f  alternate median %.2f  observed %.2f..%.2f" %
              (label, statistics.median(base), statistics.median(alt),
               min(combined), max(combined)))


if __name__ == "__main__":
    main()
