#!/usr/bin/env python3
"""Aggregate one gpu-bench run into the M5 gate table.

    scripts/lib/aggregate-bench.py <run-dir-or-summary.tsv> [--markdown]

Stdlib only, reads nothing but the summary it is given, writes nothing.

Aggregation. Rows are grouped by (stack, api, bits, layer). Only rows whose
status is `ok` contribute. Each reported metric is the median of that metric
across the repeats. With an odd repeat count this is always an actual measured
value, never an average or an invented run; with an even one the lower of the
two middle measurements is taken, which is still a value that was measured.
Metrics are aggregated
independently: choosing a repeat by p50 would let that repeat's unrelated tail
hitch decide the p99 gate. Spread is reported as min-max for both p50 and p99,
so an outlier remains visible beside the robust median.

A cell with no successful repeat keeps its status. `fail:` and `n/a:` rows are
carried through verbatim and never acquire a number. Mixed successful/failed
repeats and cells with fewer than three successes are incomplete gate evidence,
so they also remain non-numeric and make the report exit nonzero.

A p99 verdict is additionally annotated when the two stacks' per-repeat p99
min-max ranges overlap. This is a descriptive spread warning, not a significance
test: overlapping ranges can coexist with a statistically resolved shift. The
annotation changes no verdict -- a cell worse on p99 fails with or without it.

Gate. `ours` is compared only against a reference that succeeded on the *same*
api, bits, layer, schema, workload, draws, pixel-iters, target, GPU anchor and
frame count;
a mismatch in any of those is an incomparable cell, not a slow one. Of the
eligible references the best -- the lowest median frame time -- is the
comparand, exactly as §5.6 words it: `ours` is within 10% of the better
reference's median frame time and no worse on p99.

Exit status: 0 every applicable ours cell rendered and every comparison passed;
1 an applicable ours cell failed/was incomplete or a comparison failed; 2 the
summary is unusable. A successful cell with no legal comparand, or an explicitly
non-applicable proprietary D3DMetal cell, is informational, matching the gate's
"where both render" scope without allowing a broken shippable layer to pass.
"""

import csv
import os
import sys

OK = "ok"
# The run settings a comparison is only valid within. Two cells that differ in
# any of these measured different work and must not be put in the same ratio.
FIXED = ("schema", "workload", "draws", "pixel_iters", "target",
         "gpu_anchor", "frames")
NUMERIC = ("first_frame_ms", "mean_ms", "p50_ms", "p99_ms", "worst1_ms",
           "submit_mean_ms", "wait_mean_ms", "cpu_s", "peak_rss_mb",
           "gpu_util_max", "gpu_util_mean")
RESOURCE_NUMERIC = ("wineserver_cpu_s", "wineserver_peak_rss_mb")
RESOURCE_COLUMNS = RESOURCE_NUMERIC + ("resource_accounting",)
RESOURCE_METHOD = "probe-win32+wineserver-time-fg-v1"
REFERENCES = ("ref-cx", "ref-gb")
POLICY = 1.10  # the gate's 10% margin
MIN_GATE_REPEATS = 3
# GameBeyond cannot ship Apple's proprietary D3DMetal. These cells belong in
# the reference matrix but are structurally non-applicable to `ours`; every
# other ours n/a is an incomplete milestone cell and must keep exit status 1.
NON_APPLICABLE_OURS = {
    ("d3d11", "64", "d3dmetal"),
    ("d3d12", "64", "d3dmetal"),
}


class Cell(object):
    """One (stack, api, bits, layer) cell: its repeats and its verdict."""

    def __init__(self, key):
        self.key = key
        self.rows = []
        self.median = None      # a successful-run sentinel, or None
        self.status = None      # why there is no median run, if there is none
        self.settings = None

    def resolve(self):
        good = [r for r in self.rows if r["status"] == OK]
        if not good:
            # Every repeat said the same thing in this run; if they ever differ,
            # say so rather than picking one.
            seen = []
            for r in self.rows:
                if r["status"] not in seen:
                    seen.append(r["status"])
            self.status = seen[0] if len(seen) == 1 else " / ".join(seen)
            return
        failed = [r for r in self.rows if r["status"] != OK]
        if failed:
            self.status = "partial:%d/%d successful; %s" % (
                len(good), len(self.rows),
                " / ".join(sorted(set(r["status"] for r in failed))))
            return
        if len(good) < MIN_GATE_REPEATS:
            self.status = "insufficient:%d successful repeat(s); need at least %d" % (
                len(good), MIN_GATE_REPEATS)
            return
        self.settings = tuple(good[0][k] for k in FIXED)
        for r in good[1:]:
            if tuple(r[k] for k in FIXED) != self.settings:
                raise ValueError("%s: successful repeats disagree on %s"
                                 % (":".join(self.key), ", ".join(FIXED)))
        good.sort(key=lambda r: (float(r["p50_ms"]), int(r["repeat"])))
        self.median = good[(len(good) - 1) // 2]
        self.repeats = good

    def spread(self, column):
        vals = [float(r[column]) for r in self.repeats]
        return min(vals), max(vals)

    def value(self, column):
        vals = sorted(float(r[column]) for r in self.repeats)
        return vals[(len(vals) - 1) // 2]


def load(path):
    with open(path, "r") as fh:
        reader = csv.DictReader(fh, delimiter="\t")
        if not reader.fieldnames or reader.fieldnames[0] != "stack":
            raise ValueError("%s is not a gpu-bench summary.tsv" % path)
        missing = [c for c in (("status", "repeat", "p50_ms") + FIXED + NUMERIC
                               + RESOURCE_COLUMNS)
                   if c not in reader.fieldnames]
        if missing:
            raise ValueError("%s lacks column(s): %s" % (path, ", ".join(missing)))
        rows = list(reader)
    if not rows:
        raise ValueError("%s has no rows" % path)
    width = len(reader.fieldnames)
    cells = {}
    order = []
    for n, row in enumerate(rows, start=2):
        if any(v is None for v in row.values()) or None in row:
            raise ValueError("%s line %d is not %d columns wide" % (path, n, width))
        key = (row["stack"], row["api"], row["bits"], row["layer"])
        if row["status"] == OK:
            if row["workload"] != "shaded" or int(row["draws"]) <= 0:
                raise ValueError("%s line %d is a compatibility workload, not gate evidence"
                                 % (path, n))
            if row["gpu_anchor"] not in ("event-query", "fence"):
                raise ValueError("%s line %d has no GPU-completion anchor"
                                 % (path, n))
            for column in NUMERIC:
                try:
                    float(row[column])
                except ValueError:
                    raise ValueError("%s line %d: status ok but %s is %r"
                                     % (path, n, column, row[column]))
            for column in RESOURCE_NUMERIC:
                try:
                    value = float(row[column])
                except ValueError:
                    raise ValueError("%s line %d: status ok but %s is %r"
                                     % (path, n, column, row[column]))
                if value < 0:
                    raise ValueError("%s line %d: %s is negative" %
                                     (path, n, column))
            if row["resource_accounting"] != RESOURCE_METHOD:
                raise ValueError("%s line %d has unknown resource accounting %r" %
                                 (path, n, row["resource_accounting"]))
        if key not in cells:
            cells[key] = Cell(key)
            order.append(key)
        cells[key].rows.append(row)
    for key in order:
        cells[key].resolve()
    return cells, order


def compare(cells, order):
    """Ours against the best eligible reference, per api/bits/layer."""
    out = []
    for key in order:
        stack, api, bits, layer = key
        if stack != "ours":
            continue
        ours = cells[key]
        eligible, rejected = [], []
        for ref in REFERENCES:
            cell = cells.get((ref, api, bits, layer))
            if cell is None:
                continue
            if cell.median is None:
                rejected.append((ref, cell.status))
            elif ours.median is not None and cell.settings != ours.settings:
                rejected.append((ref, "different workload settings"))
            else:
                eligible.append((ref, cell))
        if ours.median is None:
            cell_id = (api, bits, layer)
            verdict = ("n/a" if (ours.status or "").startswith("n/a:")
                       and cell_id in NON_APPLICABLE_OURS else "not-run")
            out.append({"key": key, "verdict": verdict, "detail": ours.status,
                        "rejected": rejected})
            continue
        if not eligible:
            out.append({"key": key, "verdict": "uncompared",
                        "detail": "no reference rendered this cell",
                        "rejected": rejected})
            continue
        best_ref, best = min(eligible, key=lambda pair: pair[1].value("p50_ms"))
        ratio = ours.value("p50_ms") / best.value("p50_ms")
        p99_ratio = ours.value("p99_ms") / best.value("p99_ms")
        # §5.6 is a conjunction: within 10% of the better reference's median
        # frame time AND no worse on p99. Both clauses are read against that
        # same better reference, and the p99 clause carries no tolerance.
        p99_worse = ours.value("p99_ms") > best.value("p99_ms")
        # Diagnostic only, and deliberately not part of the verdict: does the
        # p99 gap even exceed the spread the estimator showed within each
        # stack? This is descriptive only: min-max overlap is not an inferential
        # test, and can coexist with a significant shift over enough repeats.
        # The literal gate verdict is unchanged.
        olo, ohi = ours.spread("p99_ms")
        rlo, rhi = best.spread("p99_ms")
        p99_separated = olo > rhi or ohi < rlo
        broke = []
        if ratio > POLICY:
            broke.append("median")
        if p99_worse:
            broke.append("p99")
        out.append({
            "key": key, "verdict": "fail" if broke else "pass", "broke": broke,
            "ref": best_ref, "ref_cell": best, "ours": ours,
            "ratio": ratio, "p99_ratio": p99_ratio, "p99_worse": p99_worse,
            "p99_separated": p99_separated, "rejected": rejected,
        })
    return out


def cellname(key):
    return "%s/%s/%s" % (key[1], key[2], key[3])


def report(cells, order, results, run_id):
    print("gpu-bench aggregation — run %s" % run_id)
    settings = sorted(set(c.settings for c in cells.values() if c.settings))
    for s in settings:
        print("  settings  " + " ".join("%s=%s" % kv for kv in zip(FIXED, s)))
    print()
    print("  %-7s %-16s %-3s %8s %8s %8s %8s %8s  %s"
          % ("stack", "cell", "n", "p50", "p99", "worst1", "submit", "wait",
             "p50 spread; p99 spread"))
    for key in order:
        cell = cells[key]
        if cell.median is None:
            print("  %-7s %-16s %-3s %8s %8s %8s %8s %8s  %s"
                  % (key[0], cellname(key), len(cell.rows), "-", "-", "-", "-",
                     "-", cell.status))
            continue
        lo, hi = cell.spread("p50_ms")
        p99lo, p99hi = cell.spread("p99_ms")
        print("  %-7s %-16s %-3d %8.4f %8.4f %8.4f %8.4f %8.4f  %.4f-%.4f; %.4f-%.4f"
              % (key[0], cellname(key), len(cell.repeats),
                 cell.value("p50_ms"), cell.value("p99_ms"),
                 cell.value("worst1_ms"), cell.value("submit_mean_ms"),
                 cell.value("wait_mean_ms"), lo, hi, p99lo, p99hi))
    print()
    print("startup — window creation through first GPU-complete frame")
    print("  %-7s %-16s %-3s %10s  %s" %
          ("stack", "cell", "n", "first-ms", "spread"))
    for key in order:
        cell = cells[key]
        if cell.median is None:
            continue
        lo, hi = cell.spread("first_frame_ms")
        print("  %-7s %-16s %-3d %10.4f  %.4f-%.4f" %
              (key[0], cellname(key), len(cell.repeats),
               cell.value("first_frame_ms"), lo, hi))
    print()
    print("resources — exact tagged PE and exact-prefix foreground wineserver")
    print("  %-7s %-16s %-3s %10s %10s %10s %10s" %
          ("stack", "cell", "n", "probe-cpu", "probe-rss", "server-cpu", "server-rss"))
    for key in order:
        cell = cells[key]
        if cell.median is None:
            continue
        print("  %-7s %-16s %-3d %10.2f %10.1f %10.2f %10.1f" %
              (key[0], cellname(key), len(cell.repeats),
               cell.value("cpu_s"), cell.value("peak_rss_mb"),
               cell.value("wineserver_cpu_s"),
               cell.value("wineserver_peak_rss_mb")))
    print()
    print("gate — ours vs. the best eligible reference (<=%d%% median frame "
          "time, no worse on p99)" % int(round((POLICY - 1) * 100)))
    failed = 0
    for r in results:
        name = cellname(r["key"])
        if r["verdict"] in ("not-run", "uncompared", "n/a"):
            if r["verdict"] == "not-run":
                failed += 1
            print("  --   %-16s %s" % (name, r["detail"]))
        else:
            if r["verdict"] == "fail":
                failed += 1
            print("  %-4s %-16s ours %.4f vs %s %.4f — %+.1f%% median; "
                  "p99 %.4f vs %.4f (%+.1f%%, %s)%s"
                  % ("ok" if r["verdict"] == "pass" else "FAIL", name,
                     r["ours"].value("p50_ms"), r["ref"],
                     r["ref_cell"].value("p50_ms"), (r["ratio"] - 1) * 100,
                     r["ours"].value("p99_ms"), r["ref_cell"].value("p99_ms"),
                     (r["p99_ratio"] - 1) * 100,
                     "worse" if r["p99_worse"] else "no worse",
                     "" if not r["broke"] else
                     "  [fails: %s%s]"
                     % (", ".join(r["broke"]),
                        "" if "p99" not in r["broke"] or r["p99_separated"]
                        else "; p99 repeat ranges overlap")))
        for ref, why in r["rejected"]:
            print("       %-16s %s not eligible: %s" % ("", ref, why))
    return failed


def markdown(cells, order, results):
    apis = []
    for key in order:
        cellkey = (key[1], key[2], key[3])
        if cellkey not in apis:
            apis.append(cellkey)
    print()
    print("| API | bits | layer | CrossOver 26.3 | GameBeyond reference | ours |")
    print("| --- | ---: | --- | --- | --- | --- |")
    for api, bits, layer in apis:
        row = []
        for stack in ("ref-cx", "ref-gb", "ours"):
            cell = cells.get((stack, api, bits, layer))
            if cell is None:
                row.append("not run")
            elif cell.median is None:
                row.append(cell.status)
            else:
                row.append("%.3f / %.3f" % (cell.value("p50_ms"),
                                            cell.value("p99_ms")))
        print("| %s | %s | %s | %s |" % (api.upper(), bits, layer, " | ".join(row)))
    print()
    print("| API | bits | layer | CrossOver first frame | GameBeyond first frame | ours first frame |")
    print("| --- | ---: | --- | ---: | ---: | ---: |")
    for api, bits, layer in apis:
        row = []
        for stack in ("ref-cx", "ref-gb", "ours"):
            cell = cells.get((stack, api, bits, layer))
            if cell is None or cell.median is None:
                row.append("—")
            else:
                row.append("%.3f ms" % cell.value("first_frame_ms"))
        print("| %s | %s | %s | %s |" % (api.upper(), bits, layer, " | ".join(row)))
    print()
    print("| cell | ours p50 | best reference p50 | delta | ours p99 | "
          "reference p99 | verdict |")
    print("| --- | ---: | --- | ---: | ---: | ---: | --- |")
    for r in results:
        if r["verdict"] in ("not-run", "uncompared", "n/a"):
            continue
        print("| %s | %.3f | %s %.3f | %+.1f%% | %.3f | %.3f | %s |"
              % (cellname(r["key"]), r["ours"].value("p50_ms"), r["ref"],
                 r["ref_cell"].value("p50_ms"), (r["ratio"] - 1) * 100,
                 r["ours"].value("p99_ms"), r["ref_cell"].value("p99_ms"),
                 "pass" if r["verdict"] == "pass"
                 else "fail (%s)" % ", ".join(r["broke"])))


def main(argv):
    args = [a for a in argv[1:] if not a.startswith("--")]
    flags = [a for a in argv[1:] if a.startswith("--")]
    for flag in flags:
        if flag not in ("--markdown",):
            sys.stderr.write("unknown option %s\n" % flag)
            return 2
    if len(args) != 1:
        sys.stderr.write(__doc__.splitlines()[2].strip() + "\n")
        return 2
    path = args[0]
    if os.path.isdir(path):
        run_id = os.path.basename(os.path.normpath(path))
        path = os.path.join(path, "summary.tsv")
    else:
        run_id = os.path.basename(os.path.dirname(os.path.abspath(path)))
    # A --trace run is deliberately untimed and runs under WINEDEBUG, so any
    # frame time in it measures the tracing. gpu-bench.sh drops TRACE-ONLY next
    # to the summary; refuse the whole directory rather than let a gate table be
    # produced from it.
    if os.path.exists(os.path.join(os.path.dirname(os.path.abspath(path)),
                                   "TRACE-ONLY")):
        sys.stderr.write("%s is a --trace diagnostic run, not timing evidence: "
                         "refusing to aggregate it\n" % run_id)
        return 2
    try:
        cells, order = load(path)
    except (IOError, OSError) as exc:
        sys.stderr.write("%s\n" % exc)
        return 2
    except ValueError as exc:
        sys.stderr.write("%s\n" % exc)
        return 2
    results = compare(cells, order)
    failed = report(cells, order, results, run_id)
    if "--markdown" in flags:
        markdown(cells, order, results)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
