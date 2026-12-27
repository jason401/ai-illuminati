#!/usr/bin/env python3
"""The M10 baseline table from run.py's result files (docs/eye-baseline.md). Reads JSON only, runs nothing.

  python3 -B apps/eye-of-providence/Bench/eye_tasks/report.py table haiku-1.json haiku-2.json sonnet-1.json ... [--labels causes.json]
  python3 -B apps/eye-of-providence/Bench/eye_tasks/report.py diff before.json after.json

One file is one run of the tasks. Its model is the file's `label` (run.py --label) or the file name without a
trailing "-<n>" (haiku-2.json → haiku). Per model: right over the measured runs of tasks, per kind, how often a
claimed "finished" was wrong, run time and steps p50, and one cause per failure: the first rule that applies to the
result row (false done, blocked, slow, repeats), else "unclassified" until a person reads the trace. --labels
{"<file stem>|<task id>": cause} puts that reading over the rule (wrong target, input lost and misread come only
from there). Not measured: dry runs, tasks after the runner stopped, and runner errors (listed apart, never counted).
The baseline is Haiku, Sonnet and Terra, two runs of all 40 tasks each; what is still missing is listed.

`diff` lists the tasks whose result changed between two runs and those measured in only one (exit 1 when a task got
worse or the comparison is incomplete).
"""
import argparse
import json
import re
import sys
from pathlib import Path

CAUSES = ("false_done", "wrong_target", "input_lost", "repeats", "misread", "blocked", "slow", "unclassified")
BASELINE = ("haiku", "sonnet", "terra")
RUNS, TASKS = 2, 40


def label(data, path):
    return data.get("label") or re.sub(r"-\d+$", "", Path(path).stem)


def cause(row):
    """The doc's first cause that a result row alone shows; None when the runner (not Eye) broke."""
    why = " ".join(row.get("why") or [])
    status = row.get("status")
    if status == "error":   # no reply at all (Eye off or stuck; run.py stops) is not a speed: runner errors
        return None
    if status == "finished":
        return "false_done"
    if status == "blocked":
        return "blocked"
    if status == "timeout":
        return "slow"
    if "step limit exceeded" in why:
        return "repeats"
    return "unclassified"


def runs(paths, labels=None):
    """[{label, stem, rows: measured rows with cause, broken: runner errors, dry}] in the order given."""
    labels = labels or {}
    out = []
    for path in paths:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        if not isinstance(data, dict) or not isinstance(data.get("results"), list):
            raise ValueError(f"not a run.py result file: {path}")
        stem = Path(path).stem
        run = {"label": label(data, path), "stem": stem, "path": str(path), "dry": bool(data.get("dry_run")),
               "rows": [], "broken": []}
        for row in [] if run["dry"] else data.get("results", []):
            if row.get("pass") is None:
                continue
            row = dict(row)
            if row["pass"] is False:
                if cause(row) is None:  # the runner broke: no label makes it Eye's
                    run["broken"].append(row)
                    continue
                row["cause"] = labels.get(f"{stem}|{row['id']}") or cause(row)
            run["rows"].append(row)
        out.append(run)
    return out


def p50(values):
    values = sorted(v for v in values if v is not None)
    return values[(len(values) - 1) // 2] if values else None


def summary(group):
    rows = [r for run in group for r in run["rows"]]
    kinds = {}
    for r in rows:
        k = kinds.setdefault(r["kind"], [0, 0])
        k[0] += r["pass"]
        k[1] += 1
    claims = [r for r in rows if r.get("status") == "finished"]
    return {"runs": len(group), "measured": len(rows), "right": sum(r["pass"] for r in rows), "kinds": kinds,
            "claimed": len(claims), "false_done": sum(not r["pass"] for r in claims),
            "causes": {c: sum(r.get("cause") == c for r in rows) for c in CAUSES},
            "run_p50_ms": p50(r.get("elapsed_ms") for r in rows), "steps_p50": p50(r.get("steps") for r in rows),
            "broken": sum(len(run["broken"]) for run in group)}


def missing(models):
    out = []
    for name in BASELINE:
        group = [run for m, g in models.items() if name in m.lower() for run in g]
        if len(group) < RUNS:
            out.append(f"{name}: {len(group)} of {RUNS} runs")
        for run in group:
            n = len({r["id"] for r in run["rows"]})
            if n < TASKS:
                out.append(f"{name} ({run['stem']}): {n} of {TASKS} tasks measured")
    return out


def table(all_runs):
    dry = [run for run in all_runs if run["dry"]]
    models = {}
    for run in all_runs:
        if not run["dry"]:
            models.setdefault(run["label"], []).append(run)
    rows = {m: summary(g) for m, g in models.items()}
    kinds = sorted({k for s in rows.values() for k in s["kinds"]})
    sec = lambda ms: "—" if ms is None else f"{ms / 1000:.1f}"
    md = ["| Model | Runs | Right | " + " | ".join(kinds) + " | False done / claimed | Run p50 s | Steps p50 |",
          "|---|---:|---:|" + "---:|" * len(kinds) + "---:|---:|---:|"]
    for m, s in rows.items():
        md.append(f"| {m} | {s['runs']} | {s['right']}/{s['measured']} | "
                  + " | ".join(f"{s['kinds'][k][0]}/{s['kinds'][k][1]}" if k in s["kinds"] else "—" for k in kinds)
                  + f" | {s['false_done']}/{s['claimed']} | {sec(s['run_p50_ms'])} | {s['steps_p50'] if s['steps_p50'] is not None else '—'} |")
    md += ["", "| Cause | " + " | ".join(rows) + " |", "|---|" + "---:|" * len(rows)]
    md += [f"| {c} | " + " | ".join(str(s["causes"][c]) for s in rows.values()) + " |" for c in CAUSES]
    tasks = sorted({r["id"] for g in models.values() for run in g for r in run["rows"]})
    md += ["", "| Task | " + " | ".join(rows) + " |", "|---|" + "---:|" * len(rows)]
    for t in tasks:
        cells = []
        for g in models.values():
            got = [r["pass"] for run in g for r in run["rows"] if r["id"] == t]
            cells.append(f"{sum(got)}/{len(got)}" if got else "—")
        md.append(f"| {t} | " + " | ".join(cells) + " |")
    lack = missing(models)
    md += ["", "Still missing for the baseline: " + ("; ".join(lack) if lack else "nothing")]
    broken = [f"{run['stem']}|{r['id']}: {' '.join(r.get('why') or [])}" for g in models.values() for run in g for r in run["broken"]]
    if broken:
        md += ["", "Runner errors (not counted): " + "; ".join(broken)]
    if dry:
        md += ["", "Dry runs (not counted): " + ", ".join(run["stem"] for run in dry)]
    return {"models": rows, "missing": lack, "markdown": "\n".join(md) + "\n"}


def diff(before, after):
    def results(run):
        return {r["id"]: r["pass"] for r in run["rows"]}
    a, b = results(before), results(after)
    changed = {t: (a[t], b[t]) for t in sorted(set(a) & set(b)) if a[t] != b[t]}
    return {"worse": [t for t, (x, y) in changed.items() if x and not y],
            "better": [t for t, (x, y) in changed.items() if y and not x],
            "only_before": sorted(set(a) - set(b)), "only_after": sorted(set(b) - set(a))}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    tb = sub.add_parser("table")
    tb.add_argument("results", nargs="+")
    tb.add_argument("--labels", type=Path, help="kept outside the results (a labels file given as a result is skipped)")
    df = sub.add_parser("diff")
    df.add_argument("before")
    df.add_argument("after")
    a = ap.parse_args(argv)
    if a.cmd == "table":
        labels = json.loads(a.labels.read_text(encoding="utf-8")) if a.labels else {}
        bad = sorted({str(v) for v in labels.values()} - set(CAUSES))
        if bad:
            ap.error("unknown causes in labels: " + ", ".join(bad))
        paths = [p for p in a.results if not (a.labels and Path(p).resolve() == a.labels.resolve())]
        try:
            print(table(runs(paths, labels))["markdown"], end="")
        except ValueError as e:
            ap.error(str(e))
        return 0
    try:
        before, after = runs([a.before, a.after])
    except ValueError as e:
        ap.error(str(e))
    out = diff(before, after)
    lines = ([f"worse: {t}" for t in out["worse"]] + [f"better: {t}" for t in out["better"]]
             + [f"not measured after: {t}" for t in out["only_before"]] + [f"not measured before: {t}" for t in out["only_after"]])
    print("\n".join(lines) or "no task changed")
    return 1 if out["worse"] or out["only_before"] or out["only_after"] else 0


if __name__ == "__main__":
    sys.exit(main())
