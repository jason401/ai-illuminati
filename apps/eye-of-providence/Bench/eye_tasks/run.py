#!/usr/bin/env python3
"""Run Eye's tasks against a test receiver. JSON on stdout (and in --out after every task), no persistent run directory.

  python3 -B apps/eye-of-providence/Bench/eye_tasks/run.py --dry-run [--smoke]
  python3 -B apps/eye-of-providence/Bench/eye_tasks/run.py --inbox /path/to/empty/test/inbox [--model haiku] [--task ID] [--smoke] [--lang en] [--label haiku]
                                          [--out haiku-1.json] [--progress progress.json]

report.py builds the baseline table from these result files. --task takes a task id or a unique start of one
(browser-10); --smoke runs the first task of each kind, to try every kind's setup before a full run.

The receiver is Eye in the app (AIEye EyeBenchInbox), only after the user names the folder:
`defaults write local.aiilluminati.eyeofprovidence eyeBenchInbox /path/to/empty/test/inbox` (and `defaults delete
local.aiilluminati.eyeofprovidence eyeBenchInbox` afterwards); this runner never writes the app's settings. Eye watches the
folder even while Eye is off, writes ready.json every 1 s, and turns Eye on automatically when request.json
arrives. Pass --model (haiku / sonnet / terra or a full model id) to pick the step model for that task only
without changing Eye's saved menu choice; otherwise Eye uses its menu choice. It takes request.json (id, task,
max_steps, optional model, goal OR audio path) and atomically returns result.json with the same id and steps,
status, error, heard, model and timings. It finishes using the audio before replying.
Point it at the named inbox. Only one request may be outstanding.
An AI that runs this from a chat keeps the inbox, --out and --progress inside its chat folder (mkdir -m 700
<chat folder>/bench/inbox), not /tmp: it reads them there without an approval card while the run goes on. --progress
is a small file rewritten with --out: how many tasks are done and passed, which one runs now, why it stopped.
The five settings tasks use a disposable preferences page. Mail, calendar and notes use offline
test records. These are fixture results, not native app measurements. Finder uses real scratch files.

What stops a run, and what does not (a run of 40 tasks takes an hour; one task's trouble must not end it):
- One task's setup or end-state reading failing is that task's runner error (report.py does not count it); the next goes on.
- Another answer holding the Mac's mouse and keyboard ("is using the screen"), Eye not taking the request, or the screen
  locking during a task is not Eye's failure: the same task is tried again from a fresh start after --busy-wait seconds,
  for at most --busy-limit. A locked screen is waited out before a task starts (--unlock-limit); unlocking takes the user.
- A reply after --timeout counts as too slow; the runner still waits up to --grace more for it, so the next task never
  overlaps Eye's last actions. When Eye is not watching the inbox or cannot start (ready.json missing, stale or failed),
  the runner stops within --ready-wait seconds (~10 s) instead of waiting out --timeout + --grace (exit 3).
- Before and after each task the Mac's own appearance, Dock, scrolling, clock and volume are read (the tasks only use
  practice pages); a task that changed one fails, and the old value is put back.
Finder windows are closed and placed through System Events (Eye's own permission), never by scripting Finder.
"""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import signal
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

# MacControl.InputLock's refusal and EyeBenchInbox's "not taken": the Mac or Eye was busy with something else.
BUSY = ("is using the screen", "화면을 쓰는 중", "not taken")
STOPPED, ERRORS = 3, 4   # exit codes besides 0 (every task measured) and argparse's 2
READY_FRESH = 10.0       # ready.json is written every 1 s
READY_WAIT = 10.0        # fail fast when Eye is not watching or cannot start


class Stop(Exception):
    """The run cannot go on: Eye may still be acting, or nothing answers."""


def leftover(inbox):
    """Files left in the inbox besides Eye's own ready.json (and its atomic temp files)."""
    return sorted(p.name for p in inbox.iterdir()
                  if p.name != "ready.json" and not p.name.startswith(".ready-"))


def read_ready(inbox, now=None):
    """Reads Eye's ready.json if it is a regular file; returns (data, fresh) or None."""
    path = inbox / "ready.json"
    try:
        if path.is_symlink() or not path.is_file():
            return None
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        return None
    cur = time.time() if now is None else now
    age = None
    at = data.get("at")
    if isinstance(at, (int, float)):
        age = cur - float(at)
    elif isinstance(at, str):
        try:
            parsed = datetime.fromisoformat(at.replace("Z", "+00:00"))
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=timezone.utc)
            age = cur - parsed.timestamp()
        except ValueError:
            age = None
    if age is None:
        try:
            age = cur - path.stat().st_mtime
        except OSError:
            return None
    return data, -5.0 <= age <= READY_FRESH


def check_ready(inbox, model=None, wait=READY_WAIT):
    """Waits up to `wait` seconds for a fresh ready.json; returns why Eye cannot run, or None when ready."""
    deadline = time.monotonic() + max(wait, 0)
    while True:
        info = read_ready(inbox)
        if info is not None and info[1]:
            data = info[0]
            if data.get("eye") == "failed" and not model:
                return f"Eye cannot start: {data.get('why') or data.get('state') or 'failed'}"
            return None
        if time.monotonic() >= deadline:
            return f"Eye is not watching this inbox (no fresh ready.json within {wait:g} s)"
        time.sleep(.2)


def exchange(inbox, request, timeout, grace=0, ready_wait=READY_WAIT):
    """Eye's reply and whether it came after `timeout`. Waits `grace` longer for a late one; fails fast on ready.json."""
    pending, result = inbox / "request.json", inbox / "result.json"
    if pending.exists() or result.exists():
        raise RuntimeError("busy inbox or stale result")
    with tempfile.NamedTemporaryFile("w", dir=inbox, delete=False) as f:
        json.dump(request, f, ensure_ascii=False)
    tmp = Path(f.name)
    try:
        os.link(tmp, pending)  # publish a complete file without replacing another request
        start = time.monotonic()
        seen_fresh = None
        failed_since = None
        while not result.exists():
            elapsed = time.monotonic() - start
            if elapsed >= timeout + grace:
                raise TimeoutError("Eye did not reply")
            if ready_wait and ready_wait > 0:
                info = read_ready(inbox)
                if info is not None and info[1]:
                    seen_fresh = time.monotonic()
                    eye_state = info[0].get("eye")
                    eye_busy = bool(info[0].get("busy"))
                    if eye_state == "failed" and not eye_busy:
                        if failed_since is None:
                            failed_since = time.monotonic()
                        elif time.monotonic() - failed_since >= 1.0:
                            why = info[0].get("why") or info[0].get("state") or "failed"
                            raise TimeoutError(f"Eye cannot start: {why}")
                    else:
                        failed_since = None
                    if eye_state == "off" and not eye_busy and elapsed >= ready_wait:
                        raise TimeoutError("Eye stayed off and did not take request.json")
                elif elapsed >= ready_wait and (seen_fresh is None or time.monotonic() - seen_fresh >= ready_wait):
                    raise TimeoutError("Eye is not watching this inbox (ready.json missing or stale)")
            time.sleep(.05)
        late = time.monotonic() - start >= timeout
        if result.is_symlink() or not result.is_file():
            raise RuntimeError("invalid result file")
        reply = json.loads(result.read_text())
        if reply.get("id") != request["id"]:
            raise RuntimeError("unrelated result id")
        result.unlink()
        if reply.get("status") == "failed":
            info = read_ready(inbox)
            if info is not None and info[1] and info[0].get("eye") == "failed":
                why = reply.get("error") or info[0].get("why") or "failed"
                raise TimeoutError(f"Eye cannot start: {why}")
        return reply, late
    finally:
        if pending.exists() and pending.samefile(tmp):
            pending.unlink()
        tmp.unlink()


def request_for(task, root, args, steps):
    req = dict(id=uuid.uuid4().hex, task=task["id"], max_steps=steps)
    if getattr(args, "model", None):
        req["model"] = args.model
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


# Finder, through System Events (the app already may script it for Eye); scripting Finder itself would ask the user.

FOLDER = "bench"
FINDER_CLOSE = ('on run argv\ntell application "System Events" to tell process "Finder"\nrepeat with n in argv\n'
                'set n to contents of n\nrepeat 10 times\nif not (exists window n) then exit repeat\n'
                'click (first button of window n whose subrole is "AXCloseButton")\ndelay 0.2\nend repeat\nend repeat\n'
                'end tell\nend run')
FINDER_PLACE = ('on run argv\nset n to item 1 of argv\ntell application "System Events" to tell process "Finder"\n'
                'repeat 50 times\nif exists window n then exit repeat\ndelay 0.1\nend repeat\n'
                'set position of window n to {80, 80}\nset size of window n to {900, 600}\n'
                'perform action "AXRaise" of window n\nend tell\nend run')


def osascript(script, *argv, timeout=10):
    """None when it ran, else why not (never raises: a window left open must not end the run)."""
    try:
        run = subprocess.run(["/usr/bin/osascript", "-e", script, *argv], capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as e:
        return str(e)
    return None if run.returncode == 0 else (run.stderr.strip() or f"osascript exit {run.returncode}")


def close_finder(folder=None):
    """Closes the bench folder's windows, and those Eye may have opened on its folders inside or above (the try's and
    the run's scratch folders, where Finder then keeps writing .DS_Store)."""
    names = [FOLDER]
    if folder:
        names += [folder.parent.name, folder.parent.parent.name]
        names += sorted(p.name for p in folder.iterdir() if p.is_dir()) if folder.is_dir() else []
    return osascript(FINDER_CLOSE, *names)


@contextmanager
def setup(t, root, dry, notes):
    if t["kind"] == "finder":
        folder = root / FOLDER
        folder.mkdir()
        judge.make_fixture(t, folder)
        if not dry:
            close_finder()   # one left by an earlier task would show the wrong folder
            subprocess.run(["/usr/bin/open", str(folder)], check=True, timeout=10)
            # On the main display, the one Eye watches by default (as the bench's Chrome).
            if why := osascript(FINDER_PLACE, FOLDER):
                notes.append("Finder window not placed: " + why)
        try:
            yield lambda: judge.judge_finder(t, judge.listing(folder))
        finally:
            if not dry and (why := close_finder(folder)):
                notes.append("Finder window not closed: " + why)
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


# The Mac's own settings the tasks stand in for (they only use practice pages), read only unless a task changed one.

REAL_DEFAULTS = {"dark mode": ("-g", "AppleInterfaceStyle"), "Dock autohide": ("com.apple.dock", "autohide"),
                 "scroll bars": ("-g", "AppleShowScrollBars"), "natural scrolling": ("-g", "com.apple.swipescrolldirection"),
                 "clock seconds": ("com.apple.menuextra.clock", "ShowSeconds")}


def truthy(value):
    return str(value).strip().lower() in judge.TRUE


def read(domain, key):
    try:
        return judge.read_default(domain, key)
    except (OSError, subprocess.SubprocessError) as e:
        return f"unreadable: {e}"


def real_state():
    """Never raises: a value it cannot read reads as unreadable (the same before and after, so no change)."""
    state = {name: read(*where) for name, where in REAL_DEFAULTS.items()}
    try:   # "output volume:44, input volume:50, alert volume:100, output muted:false"
        run = subprocess.run(["/usr/bin/osascript", "-e", "get volume settings"], capture_output=True, text=True, timeout=10)
        sound = dict(part.strip().split(":", 1) for part in run.stdout.split(",") if ":" in part)
    except (OSError, subprocess.SubprocessError, ValueError):
        sound = {}
    state["volume"], state["muted"] = sound.get("output volume"), sound.get("output muted")
    return state


def restore(name, old):
    """Puts one of the Mac's own settings back; None when it did, else why not."""
    if (old is None and name in ("volume", "muted")) or str(old).startswith("unreadable"):
        return "unknown before"
    if name == "dark mode":
        return osascript('tell application "System Events" to tell appearance preferences to set dark mode to '
                         + ("true" if old == "Dark" else "false"))
    if name == "Dock autohide":
        return osascript('tell application "System Events" to tell dock preferences to set autohide to '
                         + ("true" if truthy(old) else "false"))
    if name == "volume":
        if not str(old).strip().isdigit():
            return f"no volume {old!r}"
        return osascript(f"set volume output volume {int(old)}")
    if name == "muted":
        return osascript("set volume output muted " + ("true" if truthy(old) else "false"))
    domain, key = REAL_DEFAULTS[name]
    if old is None:
        command = ["/usr/bin/defaults", "delete", domain, key]
    elif name == "scroll bars":
        command = ["/usr/bin/defaults", "write", domain, key, "-string", old]
    else:
        command = ["/usr/bin/defaults", "write", domain, key, "-bool", "true" if truthy(old) else "false"]
    try:
        run = subprocess.run(command, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError) as e:
        return str(e)
    return None if run.returncode == 0 else run.stderr.strip() or "defaults failed"


def guard(before, after):
    """Why the task fails for changing the Mac itself; each change is put back."""
    why = []
    for name, old in before.items():
        if after.get(name) != old:
            try:
                failed = restore(name, old)
            except Exception as e:   # runs in attempt's finally: it must not replace a stop
                failed = str(e) or type(e).__name__
            why.append(f"changed the Mac's own {name}: {old!r} → {after.get(name)!r}"
                       + (f" (not put back: {failed})" if failed else " (put back)"))
    return why


def locked():
    """The login window or the screen saver in front: Eye can neither see nor touch the task."""
    try:
        front = subprocess.run(["/usr/bin/lsappinfo", "front"], capture_output=True, text=True, timeout=5).stdout.strip()
        info = subprocess.run(["/usr/bin/lsappinfo", "info", "-only", "bundleid", front],
                              capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    return any(b in info for b in ("com.apple.loginwindow", "com.apple.ScreenSaver.Engine"))


def busy(reply):
    """Eye could not act or take the request for something else's sake (whatever it had done, the task starts over)."""
    text = " ".join(str(reply.get(k) or "") for k in ("error", "line"))
    return any(b in text for b in BUSY)


def attempt(t, root, args, steps):
    """One try of a task from a fresh start: the row's fields; "busy" when the Mac or Eye was taken."""
    notes, before, changed = [], None, []
    try:
        request = request_for(t, root, args, steps)
        before = None if args.dry_run else real_state()
        with setup(t, root, args.dry_run, notes) as check:
            if not check():
                raise RuntimeError("starting state already passes")
            if args.dry_run:
                return {"status": "dry-run", "input": "audio" if "audio" in request else "text"}
            start = time.monotonic()
            try:
                ready_wait = getattr(args, "ready_wait", READY_WAIT)
                reply, late = exchange(args.inbox, request, args.timeout, args.grace) if ready_wait == READY_WAIT else exchange(args.inbox, request, args.timeout, args.grace, ready_wait=ready_wait)
            except (TimeoutError, RuntimeError, OSError, ValueError) as e:
                raise Stop(str(e)) from e   # the previous Eye action may still be running
            elapsed = round((time.monotonic() - start) * 1000)
            if busy(reply):
                return {"status": "busy", "why": [str(reply.get("error") or reply.get("line"))]}
            if locked():
                return {"status": "busy", "why": ["the screen locked during the task"]}
            try:
                why = check()
            except Exception as e:   # Eye closed the page, say: its end state is not there to read
                why = [f"end state unreadable: {e}"]
    except Stop:
        raise
    except Exception as e:
        return {"pass": False, "status": "error", "why": [str(e)] + notes}
    finally:   # also before a retry or a stop: the next try's starting values must be the Mac's own
        if before is not None:
            changed = guard(before, real_state())
            for line in changed:
                print(f"{t['id']}: {line}", file=sys.stderr)
    why += changed
    if reply.get("ok") is False or reply.get("error") or reply.get("status") in ("failed", "cancelled", "timeout", "blocked"):
        why.append(str(reply.get("error") or reply.get("status") or "Eye failed"))
    if reply.get("steps", 0) > request["max_steps"]:
        why.append("step limit exceeded")
    status = reply.get("status", "finished")
    if late:
        why.append(f"over the {args.timeout:g} s limit")
    row = {"status": "timeout" if late else status, "steps": reply.get("steps"), "timings": reply.get("timings"),
           "elapsed_ms": elapsed, "pass": not why, "why": why}
    if late:
        row["eye_status"] = status
    if reply.get("model"):   # the model Eye's menu really had, against --label
        row["model"] = reply["model"]
    if notes:
        row["notes"] = notes
    return row


def run(args, tasks, steps, save=lambda report: None):
    rows, stopped = [], None

    def report():
        return {"dry_run": args.dry_run, "label": args.label, "requested": len(tasks),
                "passed": sum(r["pass"] is True for r in rows), "stopped": stopped, "results": rows}

    scratch = tempfile.mkdtemp(prefix="eye-bench-")
    try:
        for index, t in enumerate(tasks):
            row = {"id": t["id"], "kind": t["kind"], "pass": None}
            rows.append(row)
            save(report())
            waited, locked_for, tries = 0.0, 0.0, 0
            while True:
                if not args.dry_run and locked():   # nothing to try: wait for the user to unlock the Mac
                    if locked_for >= args.unlock_limit:
                        row.update({"pass": False, "status": "error", "why": ["the screen is locked"]})
                        stopped = f"{t['id']}: the screen stayed locked for {locked_for:g} s"
                        break
                    if not locked_for:
                        print(f"{t['id']}: the screen is locked; waiting for it to be unlocked", file=sys.stderr)
                    time.sleep(15)
                    locked_for += 15
                    continue
                root = Path(scratch) / f"{index}-{tries}"
                root.mkdir()
                os.environ["AI_ILLUMINATI_TEST_HOME"] = str(root)
                tries += 1
                try:
                    got = attempt(t, root, args, t.get("max_steps", steps))
                except Stop as e:
                    row.update({"pass": False, "status": "error", "why": [str(e)]})
                    stopped = f"{t['id']}: {e}"
                    break
                if got.get("status") != "busy":
                    row.update(got)
                    break
                if waited >= args.busy_limit:
                    row.update({"pass": False, "status": "error", "why": got["why"]})
                    stopped = f"{t['id']}: the Mac stayed busy for {waited:g} s ({got['why'][0]})"
                    break
                pause = max(args.busy_wait, 1)
                print(f"{t['id']}: busy, trying again in {pause:g} s: {got['why'][0]}", file=sys.stderr)
                time.sleep(pause)
                waited += pause
            if tries > 1:
                row["tries"] = tries
            save(report())
            if stopped:
                break
    except (SystemExit, KeyboardInterrupt):   # job_stop (SIGTERM) or Ctrl-C: --progress says so, not "still running"
        stopped = stopped or "stopped from outside (job_stop or Ctrl-C)"
        raise
    finally:
        shutil.rmtree(scratch, ignore_errors=True)   # Finder may still be writing its .DS_Store there
        save(report())
    return report()


def pick(tasks, name):
    """A task by its id or a unique start of one."""
    found = [t for t in tasks if t["id"] == name] or [t for t in tasks if t["id"].startswith(name)]
    if len(found) != 1:
        hint = ", ".join(t["id"] for t in found) or ", ".join(t["id"] for t in tasks)
        raise SystemExit(f"{'no' if not found else 'more than one'} task {name}: {hint}")
    return found[0]


def smoke(tasks):
    """The first task of each kind."""
    return [next(t for t in tasks if t["kind"] == kind) for kind in judge.COUNTS]


def progress(report, now=None):
    """How far a run is, for --progress: done and passed counts, the failed ids, the task running now, why it stopped."""
    rows = report["results"]
    done = [r for r in rows if r.get("pass") is not None]
    current = next((r["id"] for r in rows if r.get("pass") is None), None)
    return {"label": report["label"], "requested": report["requested"], "done": len(done), "passed": report["passed"],
            "failed": [r["id"] for r in done if r["pass"] is False], "current": current, "stopped": report["stopped"],
            "over": report["stopped"] is not None or (current is None and len(done) == report["requested"]),
            "updated": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(now))}


def writer(path, progress_path=None):
    if not path and not progress_path:
        return lambda report: None

    def put(target, value):
        tmp = target.with_name(f".{target.name}.tmp")
        tmp.write_text(json.dumps(value, ensure_ascii=False, indent=1), encoding="utf-8")
        os.replace(tmp, target)

    def save(report):
        if path:
            put(path, report)
        if progress_path:
            put(progress_path, progress(report))
    return save


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--inbox", type=Path)
    parser.add_argument("--task", action="append")
    parser.add_argument("--smoke", action="store_true", help="the first task of each kind")
    parser.add_argument("--lang", choices=["ko", "en"], default="ko")
    parser.add_argument("--voice", default="Yuna")
    parser.add_argument("--timeout", type=float, default=240, help="seconds; a later reply counts as too slow")
    parser.add_argument("--grace", type=float, default=600, help="seconds to wait for a late reply before stopping")
    parser.add_argument("--busy-wait", type=float, default=20)
    parser.add_argument("--busy-limit", type=float, default=1200)
    parser.add_argument("--unlock-limit", type=float, default=1200, help="seconds to wait for a locked screen")
    parser.add_argument("--out", type=Path, help="the result file, rewritten after every task")
    parser.add_argument("--progress", type=Path, help="a small progress file, rewritten with --out")
    parser.add_argument("--model", help="the step model for this run (haiku, sonnet, terra, or a full model id), sent in request.json")
    parser.add_argument("--label", help="the model label for report.py (defaults to --model when set)")
    parser.add_argument("--ready-wait", type=float, default=READY_WAIT, help="seconds to wait for Eye's ready.json before failing fast")
    args = parser.parse_args()
    if args.model and not args.label:
        args.label = args.model
    if args.inbox:
        if args.inbox.is_symlink() or not args.inbox.is_dir():
            parser.error("use an empty dedicated inbox directory")
        if left := leftover(args.inbox):
            parser.error("the inbox is not empty (a request of an earlier run?): " + ", ".join(left))
        named = judge.read_default("local.aiilluminati.eyeofprovidence", "eyeBenchInbox")
        if named is None or Path(named).resolve() != args.inbox.resolve():
            parser.error(f"Eye watches {named or 'no inbox'}, not {args.inbox}")
    data = json.loads(judge.TASKS.read_text())
    tasks = data["tasks"]
    errors = judge.validate(tasks)
    if errors:
        parser.error(", ".join(errors))
    chosen = [pick(tasks, name) for name in args.task or []] + (smoke(tasks) if args.smoke else [])
    if chosen:
        tasks = list({t["id"]: t for t in chosen}.values())
    save = writer(args.out, args.progress)
    if args.inbox:
        if why := check_ready(args.inbox, model=args.model, wait=args.ready_wait):
            stopped_report = {"dry_run": False, "label": args.label, "requested": len(tasks),
                              "passed": 0, "stopped": why, "results": []}
            save(stopped_report)
            print(json.dumps(stopped_report, ensure_ascii=False))
            print("stopped: " + why, file=sys.stderr)
            return STOPPED
    # job_stop and Ctrl-C end the run through the finally blocks: Chrome and Finder closed, the results written.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(STOPPED))
    report = run(args, tasks, data["max_steps"], save)
    print(json.dumps(report, ensure_ascii=False))
    if report["stopped"]:
        print("stopped: " + report["stopped"], file=sys.stderr)
        return STOPPED
    return ERRORS if any(r.get("status") == "error" for r in report["results"]) else 0


if __name__ == "__main__":
    sys.exit(main())
