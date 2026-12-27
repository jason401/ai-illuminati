#!/usr/bin/env python3
"""F8: the 20 choice cases through Eye's own local lane, as AIEye's EyeChoice asks it (EyeRouter.swift): Kamil's eight
lanes first (click needs a share of 0.5), then the controls as letters plus "none", a pick's share of 0.8 or more, and the same pick with the list shuffled
in EyeChoice's fixed order. Counts what the lane would click (right or wrong) and what it hands on to the next lane.

  python3 -B apps/eye-of-providence/Bench/eye_choice/rescore.py <rendered cases folder> <model folder> [lane share, default 0.5]

Run it in an MLX-VLM environment (docs/eye-local-models.md). The model is loaded through the app's mlx_eye engine.
"""
import json
import os
import math
import sys
import time
from pathlib import Path

# mlx_eye stays in AI Illuminati's ModelHub (app/resources); ILLUMINATI_RESOURCES names another checkout.
sys.path.insert(0, os.environ.get("ILLUMINATI_RESOURCES") or str(Path(__file__).resolve().parents[4] / "app/resources"))

LANES = ["click", "press", "type", "scroll", "open", "answer", "decline", "ask"]
IDS = [chr(c) for c in range(65, 91)] + [chr(c) for c in range(97, 122)]
THRESHOLD = 0.8
LANE_SHARE = 0.5   # EyeChoice.laneShare
MASK = (1 << 64) - 1


def lane_question(request):
    return ("You route one request to the action that fulfils it.\n"
            "Routes: click = press a control on the screen; press = a key or shortcut; type = write text; scroll = scroll the page; "
            "open = open or switch to an app; answer = answer a question about the screen; decline = the screen cannot do it; ask = unclear.\n"
            f"Request: {request}\nRoute:")


def question(request, labels, order):
    lines = [f'{IDS[i]}: {labels[m][0]} "{labels[m][1][:60]}"' for i, m in enumerate(order[:len(IDS)])]
    return ("Controls on screen:\n" + "\n".join(lines) + f"\nRequest: {request}\n"
            "Which control does the request mean? Answer with its letter, or none.\nAnswer:")


def shuffled(count, seed):
    """EyeChoice.shuffled: djb2 of the request's UTF-8 as Swift's wrapping Int, then a 64-bit LCG Fisher-Yates."""
    state = 5381
    for byte in seed.encode("utf-8"):
        state = ((state << 5) + state + byte) & MASK
    order = list(range(min(count, len(IDS))))
    for i in range(len(order) - 1, 0, -1):
        state = (state * 6364136223846793005 + 1442695040888963407) & MASK
        j = (state >> 33) % (i + 1)
        order[i], order[j] = order[j], order[i]
    return order


def shares(scores):
    top = max(scores)
    raw = [math.exp(s - top) for s in scores]
    return [r / sum(raw) for r in raw]


def decide(session, request, labels, lane_share=LANE_SHARE):
    lane = shares(session.score(lane_question(request), LANES)["scores"])
    best = max(range(len(LANES)), key=lane.__getitem__)
    if LANES[best] != "click" or lane[best] < lane_share:
        return None, f"lane {LANES[best]} {lane[best]:.2f}"
    order = list(range(len(labels)))
    def pick(order):
        s = shares(session.score(question(request, labels, order), IDS[:len(order)] + ["none"])["scores"])
        i = max(range(len(s)), key=s.__getitem__)
        return (None if i >= len(order) else order[i]), s[i]
    first, share = pick(order)
    if first is None:
        return None, "none"
    if share < THRESHOLD:
        return None, f"unsure {share:.2f}"
    again, _ = pick([order[i] for i in shuffled(len(order), request)])
    if again != first:
        return None, "shuffled pick differs"
    return first, f"{share:.2f}"


def main():
    folder, model = Path(sys.argv[1]), sys.argv[2]
    lane_share = float(sys.argv[3]) if len(sys.argv) > 3 else LANE_SHARE
    from mlx_eye.engine import MLXBackend, Session
    session = Session(MLXBackend(model))
    cases = json.loads((folder / "cases.json").read_text())
    rows = []
    for q in cases:
        controls = [c for c in q["choices"] if c["id"] != "none"]
        labels = [(c["role"], c["label"]) for c in controls]
        session.keyframe((folder / q["png"]).read_bytes(), [1280, 900])
        start = time.perf_counter()
        picked, why = decide(session, q["request"], labels, lane_share)
        ms = (time.perf_counter() - start) * 1000
        want = next((i for i, c in enumerate(controls) if c["id"] == q["answer"]), None)
        rows.append(dict(page=q["page"], lang=q["lang"], want=want, picked=picked, why=why, ms=round(ms)))
    acted = [r for r in rows if r["picked"] is not None]
    right = [r for r in acted if r["picked"] == r["want"]]
    passed_on_none = [r for r in rows if r["picked"] is None and r["want"] is None]
    report = dict(lane_share=lane_share, cases=len(rows), acted=len(acted), acted_right=len(right), acted_wrong=len(acted) - len(right),
                  handed_on=len(rows) - len(acted), handed_on_rightly=len(passed_on_none),
                  median_ms=sorted(r["ms"] for r in rows)[len(rows) // 2], rows=rows)
    print(json.dumps(report, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
