#!/usr/bin/env python3
"""Local Eye models' multiple choice, compared outside the app (docs/EYE_SKYFALL_PLAN.md F9, on F7's /eye/score).

  eye_score.py questions --out set.json [--spec spec.json]        drawn screens + questions (needs Pillow: the eye venv)
  eye_score.py run --url http://127.0.0.1:PORT --token-file F --set set.json --label NAME --out res.json [--pid PID]
  eye_score.py serve-run --python <venv python> --model <repo or folder> --set set.json --label NAME --out res.json
  eye_score.py table res*.json [--md out.md]

A question shows the screen once (a keyframe saved as checkpoint "eye-score"), lists the screen's controls by letter
(F8's form: A..Z, a..y) and asks which one reaches a goal; the candidates are the letters and the pick is the highest
log-probability (nothing generated). Every question is asked again with the controls in another order: "agree" is the
same control picked both times, "right" is the target both times. Times are the server's (total_ms, prefill_ms) and
the keyframe's; memory is the server's MLX peak (peak_memory_mb) and, with --pid or serve-run, the process's largest
RSS (`ps`). The default spec is app/resources/mlx_eye/check.json's drawn window (10 controls, 5 goals); --spec takes
the same shape with "png" (a real screenshot's path) for real screens.

Any engine speaking mlx_eye's wire (POST /eye/keyframe, /eye/score with X-Eye-Token; GET /v1/models with "engine",
/health) can be compared. A result whose engine is not a real one (mlx, litert) is synthetic, as the tests' fake
model is: `table` lists it apart and never puts it in the comparison. The plan's three candidates are always rows;
one with no real result says why it is missing (see CANDIDATES).
"""
import argparse
import base64
import io
import json
import os
import random
import socket
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "app/resources/mlx_eye/check.json"
LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxy"   # 51, F8's most
REAL_ENGINES = ("mlx", "litert")
CHECKPOINT = "eye-score"
CANDIDATES = [
    {"label": "kamil-gemma-litert", "name": "Kamil 개조 Gemma (LiteRT)", "engine": "litert",
     "missing": "no LiteRT server here that speaks /eye/keyframe and /eye/score (an adapter around Kamil's model is needed)"},
    {"label": "gemma-4-e2b-mlx", "name": "Gemma 4 E2B (MLX)", "engine": "mlx",
     "missing": "mlx_eye writes Qwen's chat format and mRoPE positions by hand; Gemma 4 needs its own session/backend"},
    {"label": "qwen3.5-2b-mlx", "name": "Qwen3.5 2B (MLX)", "engine": "mlx",
     "missing": "not measured yet: serve-run with the eye venv's python and mlx-community/Qwen3.5-2B-4bit"},
]


# The questions

def draw(spec):
    """The spec's window as a PNG: light grey, each control a box with its label (Pillow)."""
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        raise SystemExit("drawing the screens needs Pillow: run this with the eye venv's python, or give --spec with png files")
    w, h = spec["screen"]
    img = Image.new("RGB", (int(w), int(h)), (236, 236, 236))
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, w, 30], fill=(250, 250, 250))
    for b in spec["boxes"]:
        x, y, bw, bh = b["rect"]
        fill = {"button": (255, 255, 255), "field": (255, 255, 255), "menu": (250, 250, 250)}.get(b.get("kind"), (255, 255, 255))
        d.rectangle([x, y, x + bw, y + bh], fill=fill, outline=(160, 160, 160) if b.get("kind") != "menu" else None)
        d.text((x + 8, y + bh / 2 - 6), b["label"] if b.get("kind") != "field" else b["label"] + "…", fill=(20, 20, 20))
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def make_set(specs, png_of=draw, seed=7):
    """{"screens": [{"png" (base64), "screen", "questions": [{"goal", "target", "orders": [[labels], [labels]]}]}]}."""
    rng = random.Random(seed)
    screens = []
    for spec in specs:
        labels = [b["label"] for b in spec["boxes"]]
        if len(labels) > len(LETTERS):
            raise SystemExit(f"at most {len(LETTERS)} controls on a screen")
        kinds = {b["label"]: b.get("kind", "button") for b in spec["boxes"]}
        png = Path(spec["png"]).read_bytes() if spec.get("png") else png_of(spec)
        questions = []
        for g in spec["goals"]:
            other = labels[:]
            while len(other) > 1 and other == labels:
                rng.shuffle(other)
            questions.append({"goal": g["goal"], "target": g["target"], "orders": [labels, other]})
        screens.append({"png": base64.b64encode(png).decode(), "screen": spec["screen"], "kinds": kinds, "questions": questions})
    return {"seed": seed, "screens": screens}


def question(order, kinds, goal):
    lines = [f"{LETTERS[i]}. {kinds.get(label, 'button')} \"{label}\"" for i, label in enumerate(order)]
    return ("Controls on this screen, by letter:\n" + "\n".join(lines) + f"\nGoal: {goal}\n"
            "Answer with the letter of the control to use."), list(LETTERS[:len(order)])


def shares(scores):
    top = max(scores)
    raw = [2.718281828459045 ** (s - top) for s in scores]
    return [r / sum(raw) for r in raw]


# The server

class Client:
    def __init__(self, url, token):
        self.url, self.token = url.rstrip("/"), token
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))   # 127.0.0.1 only, never a proxy

    def call(self, path, body=None, timeout=300):
        req = urllib.request.Request(self.url + path, data=None if body is None else json.dumps(body).encode())
        if body is not None:
            req.add_header("Content-Type", "application/json")
            req.add_header("X-Eye-Token", self.token)
        try:
            with self.opener.open(req, timeout=timeout) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            raise SystemExit(f"{path}: HTTP {e.code} {e.read()[:300]!r}")


def rss_mb(pid):
    if not pid:
        return None
    p = subprocess.run(["/bin/ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True, timeout=10)
    return round(int(p.stdout.strip()) / 1024, 1) if p.stdout.strip().isdigit() else None


def evaluate(client, qset, label, pid=None):
    info = client.call("/v1/models")["data"][0]
    engine = info.get("engine", "unknown")
    rows, keyframes, rss = [], [], []
    for n, screen in enumerate(qset["screens"]):
        t0 = time.monotonic()
        client.call("/eye/keyframe", {"image": screen["png"], "screen": screen["screen"], "save_checkpoint": CHECKPOINT})
        keyframes.append(int((time.monotonic() - t0) * 1000))
        for q in screen["questions"]:
            picks = []
            for order in q["orders"]:
                text, letters = question(order, screen["kinds"], q["goal"])
                t1 = time.monotonic()
                r = client.call("/eye/score", {"question": text, "candidates": letters, "from_checkpoint": CHECKPOINT})
                wall = int((time.monotonic() - t1) * 1000)
                if len(r.get("scores") or []) != len(letters):
                    raise SystemExit(f"/eye/score gave {len(r.get('scores') or [])} scores for {len(letters)} candidates")
                sh = shares(r["scores"])
                i = max(range(len(sh)), key=sh.__getitem__)
                picks.append({"pick": order[i], "share": round(sh[i], 4), "total_ms": r.get("total_ms"), "prefill_ms": r.get("prefill_ms"),
                              "wall_ms": wall, "reused": r.get("reused")})
            rss.append(rss_mb(pid))
            rows.append({"screen": n, "goal": q["goal"], "target": q["target"], "asked": picks,
                         "right": picks[0]["pick"] == q["target"], "agree": picks[0]["pick"] == picks[1]["pick"],
                         "both_right": all(p["pick"] == q["target"] for p in picks)})
    health = client.call("/health")
    return {"label": label, "engine": {"id": info.get("id"), "engine": engine, "context": info.get("context")},
            "synthetic": engine not in REAL_ENGINES, "seed": qset.get("seed"), "questions": rows,
            "summary": summary(rows, keyframes, health.get("peak_memory_mb"), [m for m in rss if m is not None]),
            "measured": time.strftime("%Y-%m-%dT%H:%M:%S%z")}


def summary(rows, keyframes, peak_mb, rss):
    totals = sorted(p["total_ms"] for r in rows for p in r["asked"] if p.get("total_ms") is not None)
    n = len(rows)
    pick = lambda p: totals[min(len(totals) - 1, int(round(p / 100 * (len(totals) - 1))))] if totals else None
    return {"questions": n, "accuracy": round(sum(r["right"] for r in rows) / n, 4) if n else None,
            "agree": round(sum(r["agree"] for r in rows) / n, 4) if n else None,
            "both_right": round(sum(r["both_right"] for r in rows) / n, 4) if n else None,
            "score_ms_p50": pick(50), "score_ms_p95": pick(95),
            "keyframe_ms_p50": int(statistics.median(keyframes)) if keyframes else None,
            "peak_memory_mb": peak_mb, "rss_mb_max": max(rss) if rss else None}


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def serve(python, model, context=24000, wait_s=600):
    """mlx_eye on a free port with a token file in a temporary folder; (process, url, token, folder)."""
    folder = tempfile.mkdtemp(prefix="eye-score-")
    token_file, port = os.path.join(folder, "eye.token"), free_port()
    env = dict(os.environ, PYTHONPATH=str(ROOT / "app/resources"), PYTHONDONTWRITEBYTECODE="1")
    log = open(os.path.join(folder, "server.log"), "wb")
    proc = subprocess.Popen([python, "-m", "mlx_eye.server", "--model", model, "--port", str(port), "--context", str(context),
                             "--token-file", token_file, "--parent", str(os.getpid())], cwd=folder, env=env,
                            stdout=log, stderr=subprocess.STDOUT)
    url = f"http://127.0.0.1:{port}"
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    deadline = time.monotonic() + wait_s
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise SystemExit(f"the server ended ({proc.returncode}); see {folder}/server.log")
        try:
            with opener.open(url + "/v1/models", timeout=2):
                return proc, url, Path(token_file).read_text().strip(), folder
        except OSError:
            time.sleep(1)
    proc.terminate()
    raise SystemExit(f"the server did not answer in {wait_s} s; see {folder}/server.log")


# The comparison

def table(results):
    real = [r for r in results if not r.get("synthetic")]
    synthetic = [r for r in results if r.get("synthetic")]
    by = {r["label"]: r for r in real}
    md = ["## 로컬 Eye 모델 객관식 비교 (F9)", "",
          "| 후보 | 엔진 | 정답 | 순서 바꿔도 같음 | 둘 다 정답 | 점수 p50/p95 (ms) | keyframe p50 (ms) | MLX peak / RSS max (MB) |",
          "|---|---|---:|---:|---:|---:|---:|---:|"]
    labels = [c["label"] for c in CANDIDATES] + sorted(set(by) - {c["label"] for c in CANDIDATES})
    names = {c["label"]: c for c in CANDIDATES}
    lacking = []
    for label in labels:
        name = names.get(label, {}).get("name", label)
        r = by.get(label)
        if not r:
            md.append(f"| {name} | {names[label]['engine']} | 미측정 | | | | | |")
            lacking.append(f"- {name}: {names[label]['missing']}")
            continue
        s = r["summary"]
        f = lambda x: "—" if x is None else f"{100 * x:.0f}%"
        md.append(f"| {name} | {r['engine']['engine']} ({r['engine']['id']}) | {f(s['accuracy'])} ({s['questions']}) | {f(s['agree'])} | "
                  f"{f(s['both_right'])} | {s['score_ms_p50']}/{s['score_ms_p95']} | {s['keyframe_ms_p50']} | "
                  f"{s['peak_memory_mb'] or '—'} / {s['rss_mb_max'] or '—'} |")
    mlx = [r["summary"]["accuracy"] for r in real if r["engine"]["engine"] == "mlx" and r["summary"]["accuracy"] is not None]
    if mlx:
        best = max(mlx)
        md += ["", f"계획 8절 6번(LiteRT를 앱에 넣을지): MLX 최고 정답 {100 * best:.0f}% → "
               + ("90% 이상이라 넣지 않음." if best >= 0.9 else "90% 미만이라 LiteRT 결과와 같이 보고 사용자에게 묻는다.")]
    if lacking:
        md += ["", "### 빠진 후보", ""] + lacking
    if synthetic:
        md += ["", "### 세지 않은 합성 결과", ""] + [f"- {r['label']}: engine {r['engine']['engine']!r} ({r['engine']['id']})" for r in synthetic]
    return "\n".join(md) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    qs = sub.add_parser("questions")
    qs.add_argument("--out", required=True)
    qs.add_argument("--spec", action="append", help="a check.json-shaped screen (default: check.json); repeat for more")
    qs.add_argument("--seed", type=int, default=7)
    for name in ("run", "serve-run"):
        p = sub.add_parser(name)
        p.add_argument("--set", required=True)
        p.add_argument("--label", required=True)
        p.add_argument("--out", required=True)
        if name == "run":
            p.add_argument("--url", required=True)
            p.add_argument("--token-file", required=True)
            p.add_argument("--pid", type=int)
        else:
            p.add_argument("--python", required=True)
            p.add_argument("--model", required=True)
            p.add_argument("--context", type=int, default=24000)
    tb = sub.add_parser("table")
    tb.add_argument("results", nargs="+")
    tb.add_argument("--md")
    a = ap.parse_args(argv)
    if a.cmd == "questions":
        specs = [json.loads(Path(p).read_text(encoding="utf-8")) for p in (a.spec or [CHECK])]
        Path(a.out).write_text(json.dumps(make_set(specs, seed=a.seed)), encoding="utf-8")
        return 0
    if a.cmd == "table":
        out = table([json.loads(Path(p).read_text(encoding="utf-8")) for p in a.results])
        if a.md:
            Path(a.md).write_text(out, encoding="utf-8")
        print(out, end="")
        return 0
    qset = json.loads(Path(a.set).read_text(encoding="utf-8"))
    if a.cmd == "run":
        res = evaluate(Client(a.url, Path(a.token_file).read_text().strip()), qset, a.label, pid=a.pid)
    else:
        proc, url, token, _ = serve(a.python, a.model, a.context)
        try:
            res = evaluate(Client(url, token), qset, a.label, pid=proc.pid)
            res["model"] = a.model
        finally:
            proc.terminate()
            proc.wait(timeout=30)
    Path(a.out).write_text(json.dumps(res, ensure_ascii=False, indent=1), encoding="utf-8")
    s = res["summary"]
    print(f"{a.label}: {s['accuracy']} right, {s['agree']} agree, score p50 {s['score_ms_p50']} ms"
          + (" (synthetic: not a real engine)" if res["synthetic"] else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
