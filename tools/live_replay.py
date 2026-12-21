"""Compare full frames and incremental MLX Eye decisions from a local JSONL session.
One PNG per row at display points. See docs/EYE.md. Never sends Mac input.
"""
import argparse
import io
import json
import math
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app/resources"))
from mlx_eye import engine


def score(answer, expected):
    if not expected:
        return None
    action = answer["action"]
    if not answer["valid"] or any(action.get(k) != v for k, v in expected.items() if k not in ("box", "drop_box")):
        return False
    for box, point in (("box", "point"), ("drop_box", "destination")):
        if box in expected:
            x, y, right, bottom = expected[box]
            if point not in answer or not (x <= answer[point][0] < right and y <= answer[point][1] < bottom):
                return False
    return True


def summary(rows):
    def percentile(key, q):
        values = sorted(row[key] for row in rows if row.get(key) is not None)
        return values[math.ceil(q * len(values)) - 1] if values else None
    scores = [r["hit"] for r in rows if r["hit"] is not None]
    return {"samples": len(rows), "scored": len(scores), "hits": sum(scores),
            "accuracy": sum(scores) / len(scores) if scores else None,
            "median_ms": percentile("ms", .5), "p95_ms": percentile("ms", .95),
            "execution_p95_ms": percentile("executionMS", .95)}


def compare(session, frames, full, thumbnail=False, budget=1280):
    rows, goal, reset = [], None, True
    for frame in frames:
        if frame.get("goal"):
            goal, reset = frame["goal"], True
        if not goal:
            raise ValueError("The first frame needs a goal")
        if not frame.get("goal") and not frame.get("reset") and not frame["crops"]:
            continue
        t = time.perf_counter()
        fresh = full or reset or frame.get("reset", False)
        if fresh:
            cost = session.keyframe(frame["png"], frame["size"], budget=budget)
        else:
            crops = frame["crops"]
            cost = session.delta(crops, thumbnail=frame["thumb"] if thumbnail else None)
        answer = session.decide(goal, frame.get("note", ""))
        reset = answer["need_keyframe"]
        rows.append(dict(kind="keyframe" if fresh else "delta", hit=score(answer, frame.get("expected")),
                         ms=round(1000 * (time.perf_counter() - t)), vision_ms=cost["vision_ms"],
                         prefill_ms=cost["prefill_ms"] + answer["prefill_ms"], decode_ms=answer["decode_ms"]))
    return rows


def png(image):
    data = io.BytesIO()
    image.save(data, format="PNG")
    return data.getvalue()


def frames(path, context=True):
    from PIL import Image, ImageChops
    previous = None
    for line in path.read_text().splitlines():
        row = json.loads(line)
        with Image.open(path.parent / row["image"]) as source:
            image = source.convert("RGB")
        reset = previous is None or image.size != previous.size or row.get("reset") or bool(row.get("goal"))
        box = None if reset else ImageChops.difference(previous, image).getbbox()
        crops = []
        if box:
            x, y, r, b = box
            margin = min(192, max(32, min(r - x, b - y))) if context else 0
            x, y, r, b = max(0, x - margin), max(0, y - margin), min(image.width, r + margin), min(image.height, b + margin)
            crops.append((png(image.crop((x, y, r, b))), (x, y, r - x, b - y)))
        thumb = image.copy()
        thumb.thumbnail((384, 240))
        yield dict(row, png=png(image), size=image.size, reset=bool(reset), crops=crops, thumb=png(thumb))
        previous = image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--model", default="mlx-community/Qwen3.5-2B-4bit")
    parser.add_argument("--budget", type=int, help="long edge of keyframe (960 for 2B, use 1280 for 4B)")
    parser.add_argument("--timings", action="store_true", help="summarize the app's content-free timing log only")
    parser.add_argument("--thumbnail", action="store_true", help="test unanchored crops with a small overview")
    args = parser.parse_args()
    if args.timings:
        rows = [dict(row, hit=None, ms=row["decisionMS"]) for row in map(json.loads, args.session.read_text().splitlines())]
        print(json.dumps({k: summary([r for r in rows if r["kind"] == k]) for k in ("keyframe", "delta", "direct")}))
        return
    backend = engine.MLXBackend(args.model)
    session = engine.Session(backend, local=True)
    preset = "2B" in args.model.split("-")
    report = {}
    for name in ("full", "delta"):
        rows = compare(session, frames(args.session, preset), name == "full", args.thumbnail, args.budget or (960 if preset else 1280))
        report[name] = dict(summary(rows), steps=rows)
    changed = [i for i, row in enumerate(report["delta"]["steps"]) if row["kind"] == "delta"]
    for run in report.values():
        run["changed"] = summary([run["steps"][i] for i in changed])
    a, b = report["full"], report["delta"]
    if a["scored"] and a["scored"] == b["scored"]:
        report["gap_pp"] = round(100 * (b["accuracy"] - a["accuracy"]), 3)
    if a["changed"]["scored"]:
        report["changed_gap_pp"] = round(100 * (b["changed"]["accuracy"] - a["changed"]["accuracy"]), 3)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
