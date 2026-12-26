#!/usr/bin/env python3
"""Eye's baseline and comparisons from run.py results (docs/EYE_SKYFALL_PLAN.md M10).

  python3 report.py table results/*.json [--labels labels.json] [--md out.md] [--json out.json]
  python3 report.py diff before.json after.json

`table` gives, per model: success over the measured trials (blocked ones are not in the denominator, and are counted
apart), per kind, step p50/p95, trial p50, and the failure causes (plan M10's seven, plus "error" when the driver
broke and "unclassified" when only the trace can tell); then every task × model, and what the baseline still lacks:
Haiku, Sonnet and Terra × 2 runs of all 40 tasks, real driver on this Mac. A synthetic run (fake driver or fake probe)
is listed but never counted. --labels {"<model>|<task>|<attempt>": cause} puts a person's reading of a trace over the
runner's guess (misread and wrong_target come from there). The markdown is for docs/eye-baseline.md.

`diff` lists, task by task, what passed in one and not the other (same model), e.g. before and after a change.
"""
import argparse
import json
import sys
from pathlib import Path

CAUSES = ("misread", "wrong_target", "loop", "false_done", "slow", "stuck", "input_lost", "error", "unclassified")
CAUSE_KO = {"misread": "오독", "wrong_target": "잘못된 대상", "loop": "반복", "false_done": "거짓 완료", "slow": "느림",
            "stuck": "막힘", "input_lost": "입력 안 들어감", "error": "driver 오류", "unclassified": "미분류"}
BASELINE = (("Haiku", "haiku"), ("Sonnet", "sonnet"), ("Terra", "terra"))
RUNS, TASKS = 2, 40


def load(paths):
    return [dict(json.loads(Path(p).read_text(encoding="utf-8")), path=str(p)) for p in paths]


def percentile(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))] if values else None


def gather(results, labels=None):
    """{model: {"trials": [...], "files": [...]}} of the real runs, and the synthetic runs apart."""
    labels = labels or {}
    real, synthetic = {}, []
    for res in results:
        run = res["run"]
        if run.get("synthetic"):
            synthetic.append({"path": res["path"], "model": run.get("model"), "why": run.get("synthetic_why", []),
                              "passed": res["summary"]["passed"], "measured": res["summary"]["measured"]})
            continue
        m = real.setdefault(run["model"], {"trials": [], "files": []})
        m["files"].append(res["path"])
        for t in res["trials"]:
            t = dict(t)
            if t.get("pass") is False and t["key"] in labels:
                t["cause"] = labels[t["key"]]
            m["trials"].append(t)
    return real, synthetic


def model_row(trials):
    measured = [t for t in trials if t.get("pass") is not None]
    passed = sum(1 for t in measured if t["pass"])
    kinds = {}
    for t in measured:
        k = kinds.setdefault(t["kind"], [0, 0])
        k[0] += bool(t["pass"])
        k[1] += 1
    causes = {c: 0 for c in CAUSES}
    for t in measured:
        if not t["pass"]:
            causes[t.get("cause") if t.get("cause") in causes else "unclassified"] += 1
    steps = [ms for t in measured for ms in t.get("step_ms") or []]
    return {"measured": len(measured), "passed": passed, "blocked": len(trials) - len(measured),
            "rate": passed / len(measured) if measured else None, "kinds": kinds, "causes": causes,
            "runs": sorted({t["attempt"] for t in measured}), "tasks": sorted({t["task"] for t in measured}),
            "step_p50": percentile(steps, 50), "step_p95": percentile(steps, 95),
            "trial_p50": percentile([t["ms"] for t in measured if t.get("ms") is not None], 50)}


def missing(real):
    """What the baseline (BASELINE × RUNS × TASKS, real runs) still lacks, one line each."""
    out = []
    for name, needle in BASELINE:
        models = [m for m in real if needle in m.lower()]
        if not models:
            out.append(f"{name}: no real run")
            continue
        for m in models:
            row = model_row(real[m]["trials"])
            if len(row["runs"]) < RUNS:
                out.append(f"{name} ({m}): {len(row['runs'])} of {RUNS} runs")
            per_run = {a: {t["task"] for t in real[m]["trials"] if t["attempt"] == a and t.get("pass") is not None} for a in row["runs"]}
            for a, tasks in sorted(per_run.items()):
                if len(tasks) < TASKS:
                    out.append(f"{name} ({m}) run {a}: {len(tasks)} of {TASKS} tasks measured")
    return out


def pct(x):
    return "—" if x is None else f"{100 * x:.0f}%"


def sec(ms):
    return "—" if ms is None else f"{ms / 1000:.1f}"


def table(results, labels=None):
    real, synthetic = gather(results, labels)
    rows = {m: model_row(v["trials"]) for m, v in sorted(real.items())}
    kinds = sorted({k for r in rows.values() for k in r["kinds"]})
    md = ["## Eye 40과제 기준선", ""]
    if rows:
        md += ["| 모델 | 성공 | 측정/막힘 | 회차 | " + " | ".join(kinds) + " | 걸음 p50/p95 (초) | 과제 p50 (초) |",
               "|---|---:|---:|---:|" + "---:|" * len(kinds) + "---:|---:|"]
        for m, r in rows.items():
            md.append(f"| {m} | {r['passed']}/{r['measured']} = {pct(r['rate'])} | {r['measured']}/{r['blocked']} | {len(r['runs'])} | "
                      + " | ".join(f"{r['kinds'][k][0]}/{r['kinds'][k][1]}" if k in r["kinds"] else "—" for k in kinds)
                      + f" | {sec(r['step_p50'])} / {sec(r['step_p95'])} | {sec(r['trial_p50'])} |")
        md += ["", "| 실패 원인 | " + " | ".join(rows) + " |", "|---|" + "---:|" * len(rows)]
        for c in CAUSES:
            md.append(f"| {CAUSE_KO[c]} ({c}) | " + " | ".join(str(r["causes"][c]) for r in rows.values()) + " |")
        tasks = sorted({t["task"] for v in real.values() for t in v["trials"]})
        md += ["", "| 과제 | " + " | ".join(rows) + " |", "|---|" + "---:|" * len(rows)]
        for task in tasks:
            cells = []
            for m in rows:
                ts = [t for t in real[m]["trials"] if t["task"] == task]
                measured = [t for t in ts if t.get("pass") is not None]
                cells.append(f"{sum(bool(t['pass']) for t in measured)}/{len(measured)}" if measured else ("막힘" if ts else "—"))
            md.append(f"| {task} | " + " | ".join(cells) + " |")
    else:
        md.append("실제 driver로 잰 결과가 없다. 아래 합성 결과는 기준선이 아니다.")
    lack = missing(real)
    md += ["", "### 기준선에 아직 없는 것", ""] + ([f"- {x}" for x in lack] or ["- 없음 (Haiku·Sonnet·Terra × 2회 × 40과제)"])
    if synthetic:
        md += ["", "### 세지 않은 합성 결과", ""]
        md += [f"- {s['path']}: {s['model']} {s['passed']}/{s['measured']} — " + "; ".join(s["why"]) for s in synthetic]
    return {"models": rows, "missing": lack, "synthetic": synthetic, "markdown": "\n".join(md) + "\n"}


def diff(before, after):
    def by_task(res):
        out = {}
        for t in res["trials"]:
            if t.get("pass") is not None:
                out.setdefault(t["task"], []).append(bool(t["pass"]))
        return out
    a, b = by_task(before), by_task(after)
    lines, worse, better = [], [], []
    for task in sorted(set(a) | set(b)):
        x, y = a.get(task), b.get(task)
        ra = sum(x) / len(x) if x else None
        rb = sum(y) / len(y) if y else None
        if ra is None or rb is None or ra == rb:
            continue
        (worse if rb < ra else better).append(task)
        lines.append(f"{task}: {sum(x)}/{len(x)} → {sum(y)}/{len(y)}")
    notes = [f"{p['path']}: synthetic, not comparable" for p in (before, after) if p["run"].get("synthetic")]
    return {"worse": worse, "better": better, "lines": lines, "notes": notes}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    tb = sub.add_parser("table")
    tb.add_argument("results", nargs="+")
    tb.add_argument("--labels")
    tb.add_argument("--md")
    tb.add_argument("--json")
    df = sub.add_parser("diff")
    df.add_argument("before")
    df.add_argument("after")
    a = ap.parse_args(argv)
    if a.cmd == "table":
        labels = json.loads(Path(a.labels).read_text(encoding="utf-8")) if a.labels else None
        bad = sorted(set((labels or {}).values()) - set(CAUSES))
        if bad:
            raise SystemExit(f"unknown causes in labels: {', '.join(bad)}")
        out = table(load(a.results), labels)
        if a.md:
            Path(a.md).write_text(out["markdown"], encoding="utf-8")
        if a.json:
            Path(a.json).write_text(json.dumps({k: v for k, v in out.items() if k != "markdown"}, ensure_ascii=False, indent=1), encoding="utf-8")
        print(out["markdown"], end="")
        return 0
    before, after = load([a.before, a.after])
    out = diff(before, after)
    print("\n".join(out["notes"] + out["lines"]) or "no task changed")
    return 1 if out["worse"] else 0


if __name__ == "__main__":
    sys.exit(main())
