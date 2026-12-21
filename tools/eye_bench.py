#!/usr/bin/env python3
"""Eye of Providence S0: does appending pieces give what one pass gives, and how long does a tick take on this Mac?

Runs outside the app, in a venv with mlx-vlm (the helper's eye venv, or any):
    ~/.ai-illuminati/mlx/eye-venv-*/bin/python tools/eye_bench.py --model mlx-community/Qwen3.5-2B-4bit [--image screen.png]

Without --image it takes a screenshot (screencapture; Screen Recording permission for the terminal).
1. Same answer: the same keyframe, change and goal through (A) one pass with mlx-vlm's own positions, (B) one pass
   with mlx_eye's positions, (C) mlx_eye's appended pieces. B = A checks the positions, C = B checks the cache.
2. Speed: a keyframe, then ticks of one change and a decision; vision, prefill and decode per tick, median and p95.
Prints a JSON report at the end (--json FILE also writes it).
"""
import argparse
import io
import json
import os
import random
import statistics
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "app", "resources"))
from mlx_eye import engine  # noqa: E402


def screenshot():
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "screen.png")
        subprocess.run(["/usr/sbin/screencapture", "-x", "-C", path], check=True)
        with open(path, "rb") as f:
            return f.read()


def logical(png, scale):
    """The screenshot at 1x (points), as the app sends it."""
    from PIL import Image
    img = Image.open(io.BytesIO(png)).convert("RGB")
    if scale != 1:
        img = img.resize((img.width // scale, img.height // scale), Image.BICUBIC)
    return img


def png_of(img):
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def compare(a, b):
    import mlx.core as mx
    a32, b32 = a.astype(mx.float32), b.astype(mx.float32)
    top = lambda x: [int(v) for v in mx.argsort(-x)[:5].tolist()]
    pa, pb = mx.softmax(a32), mx.softmax(b32)
    kl = float(mx.sum(pa * (mx.log(pa + 1e-12) - mx.log(pb + 1e-12))))
    # bf16 sums in another order move logits by a few tenths; two candidates that close may swap places, so the
    # check is how far the whole distribution moved (KL), with the top candidate as a second look.
    return {"kl": round(kl, 5), "max_abs": round(float(mx.max(mx.abs(a32 - b32))), 4), "top1_same": top(a32)[0] == top(b32)[0],
            "top5_overlap": len(set(top(a32)) & set(top(b32))), "p_top1": [round(float(pa[top(a32)[0]]), 4), round(float(pb[top(a32)[0]]), 4)],
            "ok": kl < 0.02}


def same_answer(backend, frame, crop, crop_rect, goal):
    """A, B, C as in the docstring, for changes placed by mlx-vlm's rule (A, B, C) and on the keyframe's grid (B, C)."""
    import mlx.core as mx
    import numpy as np
    screen = [frame.width, frame.height]
    prompt = "Goal: " + goal + "\n<|im_end|>\n<|im_start|>assistant\n" + engine.THINK_OFF + engine.grammar.START
    head = "<|im_start|>system\n%s<|im_end|>\n<|im_start|>user\nPicture 1, the whole screen:\n" % engine.SYSTEM
    report = {}
    for anchored in (False, True):
        session = engine.Session(backend, anchored=anchored)
        session.keyframe(png_of(frame), screen)
        session.delta([(png_of(crop), crop_rect)])
        c, _ = backend.prompt(prompt)              # C: pieces, as the live engine sends them
        parts = [head, session.key_image(png_of(frame), 1280), "\n", "Change: picture 2, box %s:\n" % engine.box(crop_rect, screen),
                 session.change_image(png_of(crop), crop_rect, 640), "\n", prompt]
        backend.reset()
        b = backend.feed(parts)["_logits"]         # B: the same parts in one pass
        mx.eval(b, c)
        report[("anchored_" if anchored else "") + "pieces_C_vs_B"] = compare(b, c)
        if not anchored:                           # A: mlx-vlm computes the positions itself
            ids, pixels, grids, _ = backend._ids(parts)
            model = backend.model
            arr = mx.array([ids])
            feats = model.get_input_embeddings(input_ids=arr, pixel_values=mx.array(np.concatenate(pixels)), image_grid_thw=mx.array(grids))
            model.language_model._position_ids = None
            model.language_model._rope_deltas = None
            out = model.language_model(arr, inputs_embeds=feats.inputs_embeds, cache=model.language_model.make_cache(),
                                       image_grid_thw=mx.array(grids))
            a = out.logits[0, -1]
            mx.eval(a)
            report["positions_B_vs_A"] = compare(a, b)
            report["tokens"] = len(ids)
        backend.reset()
    return report


def pointing(session, frame, targets, near=40, thumbnail=False):
    """How many goals the first answer clicks within `near` (of 1000) of a right place. targets {"goals": {goal:
    [[x, y], ...]}, "change": [x1, y1, x2, y2], "change_goals": {...}}: goals on the keyframe alone; change goals
    with that box painted over in the keyframe and sent as a change (what appeared since)."""
    from PIL import ImageDraw
    out = {}
    for kind in ("goals", "change_goals"):
        if not targets.get(kind):
            continue
        base, crop = frame, None
        if kind == "change_goals":
            x1, y1, x2, y2 = (round(v / 1000 * (frame.width if i % 2 == 0 else frame.height)) for i, v in enumerate(targets["change"]))
            base = frame.copy()
            ImageDraw.Draw(base).rectangle((x1, y1, x2, y2), fill=(40, 40, 40))
            crop = (frame.crop((x1, y1, x2, y2)), [x1, y1, x2 - x1, y2 - y1])
        out[kind] = _points(session, base, crop, targets[kind], near, png_of(frame) if thumbnail else None)
    return out


def _points(session, frame, crop, targets, near, overview):
    hits, rows = 0, []
    for goal, places in targets.items():
        session.keyframe(png_of(frame), [frame.width, frame.height])
        if crop:
            session.delta([(png_of(crop[0]), crop[1])], thumbnail=overview)
        r = session.decide(goal)
        act = r["action"]
        hit = act["do"] == "click" and "x" in act and any(abs(act["x"] - x) <= near and abs(act["y"] - y) <= near for x, y in places)
        hits += hit
        rows.append({"goal": goal, "answer": r["text"], "hit": hit, "ms": r["total_ms"]})
        print(json.dumps(rows[-1], ensure_ascii=False), flush=True)
    return {"hits": hits, "of": len(targets), "rows": rows}


def pct(values, q):
    values = sorted(values)
    return values[min(len(values) - 1, int(round(q * (len(values) - 1))))] if values else None


def soak(session, frame, goal, seconds):
    """One decision per second at most. Keep only timings and memory, never generated text."""
    import resource
    import mlx.core as mx
    full = png_of(frame)
    w, h = min(320, frame.width), min(192, frame.height)
    x, y = (frame.width - w) // 2, (frame.height - h) // 2
    crop = (png_of(frame.crop((x, y, x+w, y+h))), [x, y, w, h])
    key, ticks, invalid, keys, samples = True, [], 0, 0, []
    start = time.monotonic()
    while time.monotonic() - start < seconds:
        t = time.monotonic()
        if key:
            session.keyframe(full, frame.size)
            keys += 1
        else:
            session.delta([crop])
        answer = session.decide(goal)
        invalid += not answer["valid"]
        if not key:
            ticks.append(round(1000 * (time.monotonic() - t)))
        key = answer["need_keyframe"]
        elapsed = time.monotonic() - start
        if not samples or elapsed - samples[-1]["elapsed"] >= 60 or elapsed >= seconds - 1:
            rss = int(subprocess.check_output(["/bin/ps", "-o", "rss=", "-p", str(os.getpid())]))
            samples.append(dict(elapsed=round(elapsed, 1), ticks=len(ticks), tokens=session.length,
                                rss_mb=round(rss / 1024), peak_rss_mb=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20),
                                active_mb=round(mx.get_active_memory() / 2**20), cache_mb=round(mx.get_cache_memory() / 2**20)))
            print(json.dumps(samples[-1]), flush=True)
        time.sleep(max(0, 1 - (time.monotonic() - t)))
    return dict(seconds=round(time.monotonic() - start, 1), deltas=len(ticks), keys=keys, invalid=invalid,
                median_ms=pct(ticks, .5), p95_ms=pct(ticks, .95), samples=samples)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="mlx-community/Qwen3.5-2B-4bit")
    ap.add_argument("--image", help="a PNG of the screen (Retina is scaled to points with --scale)")
    ap.add_argument("--scale", type=int, default=2)
    ap.add_argument("--goal", default="Open Settings")
    ap.add_argument("--soak", type=int, default=0, metavar="SECONDS", help="repeat a crop without sending input")
    ap.add_argument("--ticks", type=int, default=12)
    ap.add_argument("--unanchored", action="store_true", help="place changes by mlx-vlm's own rule, not on the keyframe's grid")
    ap.add_argument("--local", action="store_true", help="point in the latest crop as in the app")
    ap.add_argument("--thumbnail", action="store_true", help="add a 384 px overview before the crop")
    ap.add_argument("--json", help="also write the report here")
    ap.add_argument("--targets", help='JSON {"goals": {"goal": [[x, y], ...]}, "change": [x1, y1, x2, y2], "change_goals": {...}}: '
                                      'where on this screen (0..1000) each goal should click')
    a = ap.parse_args(argv)
    if a.thumbnail and not a.local:
        ap.error("--thumbnail requires --local")
    import mlx.core as mx
    random.seed(1)
    raw = open(a.image, "rb").read() if a.image else screenshot()
    frame = logical(raw, a.scale)
    t = time.time()
    backend = engine.MLXBackend(a.model)
    report = {"model": a.model, "load_s": round(time.time() - t, 1), "screen": [frame.width, frame.height]}
    if a.soak > 0:
        report["soak"] = soak(engine.Session(backend, local=True), frame, a.goal, a.soak)
        if a.json:
            with open(a.json, "w") as f:
                json.dump(report, f, indent=1)
        return 0
    cw, ch = min(400, frame.width // 3), min(300, frame.height // 3)
    crop_rect = [frame.width // 3, frame.height // 4, cw, ch]
    crop = frame.crop((crop_rect[0], crop_rect[1], crop_rect[0] + cw, crop_rect[1] + ch))
    report["same_answer"] = same_answer(backend, frame, crop, crop_rect, a.goal)
    print(json.dumps(report["same_answer"]), flush=True)

    session = engine.Session(backend, anchored=not a.unanchored, local=a.local)
    k = session.keyframe(png_of(frame), [frame.width, frame.height])
    first = session.decide(a.goal)
    report["keyframe"] = {k2: k[k2] for k2 in ("vision_ms", "prefill_ms", "tokens")}
    report["first_decision"] = {"text": first["text"], "valid": first["valid"], "ms": first["total_ms"], "point": first.get("point")}
    print(json.dumps(report["keyframe"]), json.dumps(report["first_decision"]), flush=True)
    ticks = []
    sizes = [(120, 40), (240, 120), (400, 300), (64, 64)]
    overview = png_of(frame) if a.thumbnail else None
    for i in range(a.ticks):
        w, h = sizes[i % len(sizes)]
        x, y = random.randrange(0, frame.width - w), random.randrange(0, frame.height - h)
        piece = frame.crop((x, y, x + w, y + h))
        t0 = time.time()
        d = session.delta([(png_of(piece), [x, y, w, h])], thumbnail=overview)
        r = session.decide(a.goal if i == 0 else None)
        ticks.append({"crop": [w, h], "vision_ms": d["vision_ms"], "prefill_ms": d["prefill_ms"] + r["prefill_ms"], "decode_ms": r["decode_ms"],
                      "tick_ms": int((time.time() - t0) * 1000), "answer": r["text"], "valid": r["valid"], "tokens": r["tokens"]})
        print(json.dumps(ticks[-1], ensure_ascii=False), flush=True)
    tick = [t2["tick_ms"] for t2 in ticks]
    report["ticks"] = ticks
    report["tick_ms"] = {"median": statistics.median(tick), "p95": pct(tick, 0.95)}
    report["peak_gb"] = round(mx.get_peak_memory() / 1e9, 2)
    same = report["same_answer"]
    report["valid_answers"] = sum(t2["valid"] for t2 in ticks)
    if a.targets:
        report["pointing"] = pointing(session, frame, json.load(open(a.targets)), thumbnail=a.thumbnail)
    report["pass"] = {"same_answer": all(same[k]["ok"] for k in ("pieces_C_vs_B", "positions_B_vs_A", "anchored_pieces_C_vs_B")),
                      "median_le_600ms": report["tick_ms"]["median"] <= 600, "p95_le_900ms": report["tick_ms"]["p95"] <= 900}
    print(json.dumps({k2: report[k2] for k2 in ("model", "load_s", "screen", "keyframe", "tick_ms", "peak_gb", "pass")}, indent=1))
    if a.json:
        with open(a.json, "w") as f:
            json.dump(report, f, indent=1, ensure_ascii=False)
    return 0 if all(report["pass"].values()) else 1


if __name__ == "__main__":
    sys.exit(main())
