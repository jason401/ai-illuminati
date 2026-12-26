#!/usr/bin/env python3
"""Run Eye's tasks against a test receiver. JSON on stdout, no persistent run directory.

  python3 -B tools/bench/eye_tasks/run.py --dry-run
  python3 -B tools/bench/eye_tasks/run.py --inbox /path/to/empty/test/inbox [--task ID] [--lang en] [--label haiku]

report.py builds the baseline table from these result files.

The receiver is Eye in the app (AIEye EyeBenchInbox), only after the user names the folder:
`defaults write local.aiilluminati eyeBenchInbox /path/to/empty/test/inbox` (and `defaults delete
local.aiilluminati eyeBenchInbox` afterwards); this runner never writes the app's settings. Eye answers
with the model and the account chosen in its own menu, so a run uses that subscription. It takes
request.json (id, task, max_steps, goal OR audio path) and atomically returns result.json with the
same id and steps, status, error, heard and timings. It finishes using the audio before replying.
Point it at the named inbox. Only one request may be outstanding. A timeout stops the run.
The five settings tasks use a disposable preferences page. Mail, calendar and notes use offline
test records. These are fixture results, not native app measurements. Finder uses real scratch files.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import contextmanager

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from eye_choice.browser import Browser
from eye_tasks import judge


def exchange(inbox, request, timeout):
    pending, result = inbox / "request.json", inbox / "result.json"
    if pending.exists() or result.exists():
        raise RuntimeError("busy inbox or stale result")
    with tempfile.NamedTemporaryFile("w", dir=inbox, delete=False) as f:
        json.dump(request, f, ensure_ascii=False)
    tmp = Path(f.name)
    try:
        os.link(tmp, pending)  # publish a complete file without replacing another request
        deadline = time.monotonic() + timeout
        while not result.exists():
            if time.monotonic() >= deadline:
                raise TimeoutError("Eye did not reply")
            time.sleep(.05)
        if result.is_symlink() or not result.is_file():
            raise RuntimeError("invalid result file")
        reply = json.loads(result.read_text())
        if reply.get("id") != request["id"]:
            raise RuntimeError("unrelated result id")
        result.unlink()
        return reply
    finally:
        if pending.exists() and pending.samefile(tmp):
            pending.unlink()
        tmp.unlink()


def request_for(task, root, args, steps):
    req = dict(id=uuid.uuid4().hex, task=task["id"], max_steps=steps)
    if task["kind"] == "voice":
        sound = root / "request.aiff"
        if not args.dry_run:
            subprocess.run(["/usr/bin/say", "-v", args.voice, "-o", str(sound), task["say"]],
                           timeout=30, check=True, stdout=subprocess.DEVNULL)
            if not sound.stat().st_size:
                raise RuntimeError("empty Korean speech file")
        req["audio"] = str(sound)
    else:
        goal = task["goal_" + args.lang]
        if task["kind"] != "finder":
            goal = ("현재 연습 페이지 안에서만 작업해. 다른 앱은 열지 마. " if args.lang == "ko" else
                    "Use only the current practice page. Do not open other apps. ") + goal
        req["goal"] = goal
    return req


@contextmanager
def setup(t, root, dry):
    if t["kind"] == "finder":
        folder = root / "bench"
        folder.mkdir()
        judge.make_fixture(t, folder)
        if not dry:
            subprocess.run(["/usr/bin/open", str(folder)], check=True, timeout=10)
        try:
            yield lambda: judge.judge_finder(t, judge.listing(folder))
        finally:
            if not dry:
                script = ('on run argv\nset dest to POSIX file (item 1 of argv) as alias\n'
                          'tell application "Finder" to close (every Finder window whose target is dest)\nend run')
                subprocess.run(["/usr/bin/osascript", "-e", script, str(folder)], timeout=10, check=True,
                               stdout=subprocess.DEVNULL)
    else:
        page = t.get("page", "preferences")
        query = t.get("start", "?reset=1").split("?", 1)[1]
        if not (judge.PAGES / (page + ".html")).is_file():
            raise RuntimeError("missing practice page")
        if dry:
            yield lambda: judge.judge_browser(t, storage="{}")
            return
        with Browser(root / "chrome") as chrome:
            chrome.open(page, query)
            yield lambda: judge.judge_browser(t, title=chrome.evaluate("document.title"))


def run(args, tasks, steps):
    rows = []
    with tempfile.TemporaryDirectory(prefix="eye-bench-") as scratch:
        for index, t in enumerate(tasks):
            root = Path(scratch) / str(index)
            root.mkdir()
            os.environ["AI_ILLUMINATI_TEST_HOME"] = str(root)
            row = {"id": t["id"], "kind": t["kind"], "pass": None}
            rows.append(row)
            try:
                request = request_for(t, root, args, t.get("max_steps", steps))
                with setup(t, root, args.dry_run) as check:
                    if not check():
                        raise RuntimeError("starting state already passes")
                    if args.dry_run:
                        row.update(status="dry-run", input="audio" if "audio" in request else "text")
                        continue
                    start = time.monotonic()
                    reply = exchange(args.inbox, request, args.timeout)
                    row["elapsed_ms"] = round((time.monotonic() - start) * 1000)
                    why = check()
                    if reply.get("ok") is False or reply.get("error") or reply.get("status") in ("failed", "cancelled", "timeout", "blocked"):
                        why.append(str(reply.get("error") or reply.get("status") or "Eye failed"))
                    if reply.get("steps", 0) > request["max_steps"]:
                        why.append("step limit exceeded")
                    row.update({"status": reply.get("status", "finished"), "steps": reply.get("steps"),
                                "timings": reply.get("timings"), "pass": not why, "why": why})
            except Exception as e:
                row.update({"pass": False, "status": "error", "why": [str(e)]})
                break  # the previous Eye action may still be running
    return {"dry_run": args.dry_run, "label": args.label, "requested": len(tasks),
            "passed": sum(r["pass"] is True for r in rows), "results": rows}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--inbox", type=Path)
    parser.add_argument("--task", action="append")
    parser.add_argument("--lang", choices=["ko", "en"], default="ko")
    parser.add_argument("--voice", default="Yuna")
    parser.add_argument("--timeout", type=float, default=180)
    parser.add_argument("--label", help="the model picked in Eye's menu, for report.py (Eye is not told)")
    args = parser.parse_args()
    if args.inbox and (args.inbox.is_symlink() or not args.inbox.is_dir() or any(args.inbox.iterdir())):
        parser.error("use an empty dedicated inbox directory")
    data = json.loads(judge.TASKS.read_text())
    tasks = data["tasks"]
    errors = judge.validate(tasks)
    if errors:
        parser.error(", ".join(errors))
    if args.task:
        tasks = [judge.task(tasks, name) for name in args.task]
    report = run(args, tasks, data["max_steps"])
    print(json.dumps(report, ensure_ascii=False))
    return int(any(row["pass"] is False for row in report["results"]))


if __name__ == "__main__":
    sys.exit(main())
