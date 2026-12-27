#!/usr/bin/env python3
"""Eye's practice pages and 40 tasks, (docs/EYE_SKYFALL_PLAN.md M5–M8): the judges' pure parts.

tools/bench/eye_pages/judge.py reads a page's end state from its title or localStorage and checks it;
tools/bench/eye_tasks/judge.py checks the 40 tasks of tasks.json (browser 15 on those pages, Finder 5 in a bench folder,
settings 5, offline office 8 and Korean voice 7). Here: the title format, every check, the task list, the pages (local only, each state key a task
reads is one its page writes, a scripted solution for every browser task), and the Finder and settings judges on
made-up folders (mktemp) and values: never the Mac's own settings, the user's files or the app's data.
With EYE_BENCH_CHROME=1 and Google Chrome installed, each browser task's scripted solution (eye_pages/selftest) also
runs in headless Chrome with a throwaway profile, and the judge must pass its end title; that is not part of run_mode2.
"""
import html
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PAGES = ROOT / "tools/bench/eye_pages"
TASKS = ROOT / "tools/bench/eye_tasks"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


pages = load("eye_pages_judge", PAGES / "judge.py")
tasks_judge = load("eye_tasks_judge", TASKS / "judge.py")
FAILS = []


def expect(ok, message):
    if not ok:
        FAILS.append(message)
        print("FAIL: " + message)


def js_escape(value):
    return re.sub(r"[|;=,%\[\]]", lambda m: "%%%02X" % ord(m.group(0)), value)


def title_parts():
    # The format bench.js writes: escapes for its own marks, lists in brackets, keys sorted.
    title = "Mail · EB|mail|opened=m2;reply=" + js_escape("Thanks, got it; 100% [ok]") + ";starred=[m3,m5];empty=[]"
    page, state = pages.parse_title(title)
    expect(page == "mail" and state == {"opened": "m2", "reply": "Thanks, got it; 100% [ok]", "starred": ["m3", "m5"], "empty": []},
           f"a title reads back: {page} {state}")
    expect(pages.parse_title("Mail") is None and pages.parse_title("EB|mail") is None, "a title without state is none")
    expect(pages.parse_title("a | EB|x| b · EB|chat|sent=hi")[1] == {"sent": "hi"}, "the last EB| mark is the page's")
    stored = pages.parse_storage(json.dumps({"saved": 2, "starred": ["m3"], "ok": True, "volume": 30.0}))
    expect(stored == {"saved": "2", "starred": ["m3"], "ok": "true", "volume": "30"}, f"localStorage reads like the title: {stored}")


def checks():
    state = {"sent": "On  my way", "starred": ["m3", "m5"], "count": "1", "price": "652", "cheapest": "652", "lang": "한국어", "none": []}
    passing = {
        "lang": "한국어", "sent": {"ieq": "on my way"}, "count": {"num": 1, "min": 1, "max": 1}, "starred": {"set": ["m5", "m3"], "has": "m3"},
        "price": {"same_as": "cheapest"}, "none": {"absent": True}, "missing": {"absent": True},
    }
    expect(pages.check(state, passing) == [], f"every check passes: {pages.check(state, passing)}")
    expect(pages.check(state, {"sent": {"contains": "MY WAY"}, "lang": {"in": ["English", "한국어"]}}) == [], "contains and in")
    failing = [
        {"sent": "on my way"}, {"sent": {"ieq": "on my way!"}}, {"starred": {"set": ["m3"]}}, {"starred": {"has": "m1"}},
        {"count": {"num": 2}}, {"count": {"min": 2}}, {"price": {"same_as": "nothing"}}, {"sent": {"absent": True}},
        {"missing": "x"}, {"missing": {"ieq": "x"}}, {"starred": "m3"}, {"sent": {"what": 1}},
    ]
    for want in failing:
        expect(len(pages.check(state, want)) == 1, f"fails once: {want} → {pages.check(state, want)}")
    result = pages.judge("chat", {"sent": "hi"}, title="Mail · EB|mail|sent=hi")
    expect(not result["pass"] and "not chat" in result["why"][0], "another page is not this task's")
    expect(not pages.judge("chat", {}, title="Some site")["pass"], "a page without state fails")
    expect(pages.judge("chat", {"sent": "hi"}, storage='{"sent": "hi"}')["pass"], "localStorage judges too")


def page_files():
    want = ["chat", "mail", "settings", "form", "rows", "popup", "date", "search"]   # the plan's eight, plus repo and article
    found = sorted(p.stem for p in PAGES.glob("*.html") if p.stem != "index")
    expect(set(want) <= set(found) and len(found) >= 8, f"the practice pages: {found}")
    for name in found:
        text = (PAGES / f"{name}.html").read_text(encoding="utf-8")
        expect(f'data-page="{name}"' in text, f"{name}: data-page names the file")
        head = text.split("</head>")[0]
        expect('<script src="bench.js"></script>' in head, f"{name}: bench.js loads in <head>, before the page's script")
        # Local only: no address outside this folder, no network call.
        outside = re.findall(r'(?:src|href)\s*=\s*"(?!#|[\w./-]+(?:\?[^"]*)?")[^"]*"', text) + re.findall(r'(?:src|href)\s*=\s*"(?:https?:)?//[^"]*"', text)
        expect(not outside, f"{name}: only local files: {outside}")
        for call in ["fetch(", "XMLHttpRequest", "WebSocket", "EventSource", "import(", "sendBeacon", "<iframe", "<form action"]:
            expect(call not in text, f"{name}: no network ({call})")
    js = (PAGES / "bench.js").read_text(encoding="utf-8")
    expect("'eye-bench:' + page" in js and "localStorage.setItem(storeKey" in js and "' · EB|' + page" in js, "bench.js writes localStorage and the title")
    for call in ["fetch(", "XMLHttpRequest", "WebSocket", "http://", "https://"]:
        expect(call not in js, f"bench.js: no network ({call})")


def task_list():
    data = json.loads((TASKS / "tasks.json").read_text(encoding="utf-8"))
    tasks = data["tasks"]
    expect(len(tasks) == 40 and tasks_judge.validate(tasks) == [], f"40 tasks, valid: {tasks_judge.validate(tasks)}")
    expect(sum(1 for t in tasks if t.get("origin", "").startswith("10.2-")) == 6, "appendix 10.2's six browser tasks start the list")
    broken = tasks_judge.validate(tasks[:-1] + [dict(tasks[0])])
    expect(any("repeat" in p for p in broken) and any("voice: 6" in p for p in broken), f"validate finds repeats and counts: {broken}")
    escaping = dict(tasks[15], id="x", setup={"files": {"../outside.txt": "x"}})
    expect(any("leaves" in p for p in tasks_judge.validate([escaping])), "a Finder file outside the bench folder is refused")
    for t in tasks:
        if t["kind"] != "browser":
            continue
        page = (PAGES / f"{t['page']}.html").read_text(encoding="utf-8")
        keys = set(t["expect"]) | {v["same_as"] for v in t["expect"].values() if isinstance(v, dict) and "same_as" in v}
        for key in keys:
            written = re.search(r"bench\.(?:set|add)\('" + re.escape(key) + "'", page) or re.search(r"bench\.set\(id,", page) and key in page
            expect(bool(written), f"{t['id']}: its page writes {key}")
        expect((PAGES / "selftest" / f"{t['id']}.js").is_file(), f"{t['id']}: has a scripted solution")
    return tasks


def added_tasks(tasks):
    cases = [
        dict(kind="mail", record="new", title="Budget", body="Review by Friday"),
        dict(kind="mail", record="Picnic", title="Picnic", body="Bring water"),
        dict(kind="calendar", record="new", title="Demo", date="2027-03-02", time="10:00"),
        dict(kind="calendar", record="Lunch", title="Lunch", date="2027-03-03", time="13:30"),
        dict(kind="calendar", record="Standup", title="Sync", date="2027-03-04", time="09:00"),
        dict(kind="notes", record="new", title="Garden", body="Plant basil"),
        dict(kind="notes", record="Packing", title="Packing", body="Boots hat"),
        dict(kind="notes", record="Ideas", title="Plans", body="Visit museum"),
        dict(open="Mina Park"), dict(section="research"), dict(volume=40, saved=1), dict(popup="rejected"),
        dict(query="stanford", searched=1), dict(opened="m4"), dict(dark="on", notify="off", saved=1),
    ]
    for t, state in zip(tasks[25:], cases):
        if t["kind"] == "voice":
            expect(re.search("[가-힣]", t["say"]) and t["say"] == t["goal_ko"], "Korean say")
        else:
            state["saved"] = 1
        check = lambda s: tasks_judge.judge_browser(t, storage=json.dumps(s))
        expect(check({}) and not check(state), f"{t['id']}: empty fails, solved passes")
        state[next(iter(state))] = "wrong"
        expect(check(state), f"{t['id']}: wrong record or value fails")
    expect(tasks_judge.validate(tasks[:-1] + [dict(tasks[-1], say="")]), "missing speech rejected")
    for t in tasks[20:25]:
        key = t["read"]["key"]
        value = t["expect"].get("eq", t["expect"].get("bool"))
        expect(not tasks_judge.judge_browser(t, storage=json.dumps({key: value})), "preference fixture")
        expect(tasks_judge.judge_browser(t, storage="{}"), "missing preference fails even for false")


def inbox():
    from unittest.mock import patch
    runner = load("bench_runner", TASKS / "run.py")
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        req = {"id": "one", "goal": "Test"}
        def respond(_):
            expect(json.loads((root / "request.json").read_text()) == req, "complete request")
            (root / "result.json").write_text(json.dumps({"id": "one", "steps": 3}))
        with patch.object(runner.time, "sleep", respond):
            reply, late = runner.exchange(root, req, 1)
            expect(reply["steps"] == 3 and not late and not list(root.iterdir()), "matched reply and cleanup")
            reply, late = runner.exchange(root, req, 0, grace=5)
            expect(reply["steps"] == 3 and late and not list(root.iterdir()), "a reply after the limit, within the grace, is late")
        try:
            runner.exchange(root, req, 0)
            expect(False, "missing response should time out")
        except TimeoutError:
            expect(not list(root.iterdir()), "timeout removes only own request")
        (root / "result.json").write_text('{"id":"old"}')
        try:
            runner.exchange(root, req, 1)
            expect(False, "stale response must fail")
        except RuntimeError:
            expect((root / "result.json").is_file(), "stale response untouched")
        (root / "result.json").unlink()

        # ready.json: allowed by leftover(), parsed with freshness, fails fast when missing/stale/failed.
        now = 1_700_000_000.0
        ready_path = root / "ready.json"
        ready_path.write_text(json.dumps({"at": "2023-11-14T22:13:19Z", "eye": "off", "state": "off", "model": "Haiku", "why": None, "busy": False}))
        (root / ".ready-tmp.json").write_text("{}")
        expect(runner.leftover(root) == [], f"ready.json and temp ready files are not leftover: {runner.leftover(root)}")
        (root / "request.json").write_text("{}")
        expect(runner.leftover(root) == ["request.json"], "stale request.json is still flagged")
        (root / "request.json").unlink()
        (root / ".ready-tmp.json").unlink()
        parsed = runner.read_ready(root, now=now)
        expect(parsed is not None and parsed[1] and parsed[0]["eye"] == "off", f"fresh ready.json parsed: {parsed}")
        stale = runner.read_ready(root, now=now + 30)
        expect(stale is not None and not stale[1], f"stale ready.json detected: {stale}")

        # check_ready: fails fast when failed (without --model), allows off or failed-with-model, fails when missing.
        fresh_at = runner.datetime.now(runner.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        ready_path.write_text(json.dumps({"at": fresh_at, "eye": "off", "state": "off", "model": "Haiku", "why": None, "busy": False}))
        expect(runner.check_ready(root, model=None, wait=0.5) is None, "eye off is ready (auto-on)")
        ready_path.write_text(json.dumps({"at": fresh_at, "eye": "failed", "state": "failed", "model": None, "why": "no screen permission", "busy": False}))
        why_failed = runner.check_ready(root, model=None, wait=0.5)
        expect(why_failed and "no screen permission" in why_failed, f"failed eye without --model fails at once: {why_failed}")
        expect(runner.check_ready(root, model="haiku", wait=0.5) is None, "failed eye with --model retries via request.json")
        ready_path.unlink()
        why_missing = runner.check_ready(root, model=None, wait=0.05)
        expect(why_missing and "ready.json" in why_missing, f"missing ready.json fails fast: {why_missing}")

        # exchange: fails fast when ready.json is missing past ready_wait, or when result.json + ready.json both report failed.
        clock = [0.0]
        def tick_sleep(dt):
            clock[0] += dt
        with patch.object(runner.time, "monotonic", lambda: clock[0]), patch.object(runner.time, "sleep", tick_sleep):
            try:
                runner.exchange(root, req, timeout=240, grace=600, ready_wait=10)
                expect(False, "missing ready.json must fail within ready_wait, not timeout + grace")
            except TimeoutError as e:
                expect("ready.json" in str(e) and clock[0] < 15, f"failed fast at {clock[0]} s: {e}")

        ready_path.write_text(json.dumps({"at": fresh_at, "eye": "failed", "state": "failed", "model": None, "why": "Screen Recording off", "busy": False}))
        def respond_failed(_):
            (root / "result.json").write_text(json.dumps({"id": "one", "status": "failed", "error": "Screen Recording off"}))
        with patch.object(runner.time, "sleep", respond_failed):
            try:
                runner.exchange(root, req, timeout=240, grace=600, ready_wait=10)
                expect(False, "failed startup reply with eye=failed must stop the run")
            except TimeoutError as e:
                expect("Screen Recording off" in str(e) and ready_path.is_file(), f"startup failure stops fast and preserves ready.json: {e}")

        # request_for passes --model into request.json when provided and omits it when absent.
        from types import SimpleNamespace
        t = {"id": "browser-01-x", "kind": "browser", "goal_ko": "저장", "goal_en": "Save"}
        with_model = runner.request_for(t, root, SimpleNamespace(dry_run=True, lang="en", voice="Yuna", model="sonnet"), 15)
        without_model = runner.request_for(t, root, SimpleNamespace(dry_run=True, lang="en", voice="Yuna", model=None), 15)
        expect(with_model.get("model") == "sonnet" and "model" not in without_model, f"--model passed into request.json: {with_model} / {without_model}")


def runner():
    """The run loop with Eye, the pages and the Mac replaced: one task's trouble never ends a run of 40, nothing is lost."""
    from contextlib import contextmanager
    from types import SimpleNamespace
    from unittest.mock import patch
    run = load("bench_runner_loop", TASKS / "run.py")
    task = lambda i: {"id": i, "kind": "browser", "goal_ko": i, "goal_en": i}
    busy_line = "Could not · ② Click · Another AI (Claude (학교)) is using the screen. Try again after its answer ends."
    expect(run.busy({"status": "failed", "error": busy_line}) and run.busy({"status": "failed", "error": "다른 AI(Claude)가 화면을 쓰는 중이에요."})
           and run.busy({"status": "failed", "error": "not taken"}) and not run.busy({"status": "failed", "error": "Out of time (3 min)."}),
           "another answer holding the screen, or Eye not taking the request, is not Eye's failure")
    all_tasks = json.loads((TASKS / "tasks.json").read_text())["tasks"]
    expect(run.pick(all_tasks, "browser-10")["id"] == "browser-10-settings", "a unique start of an id picks the task")
    for name in ("voice-0", "nothing"):
        try:
            run.pick(all_tasks, name)
            expect(False, f"{name} picks no single task")
        except SystemExit as e:
            expect("voice-01-chat" in str(e), f"the refusal lists the candidates: {e}")
    expect([t["kind"] for t in run.smoke(all_tasks)] == list(tasks_judge.COUNTS), "the smoke run tries every kind once")
    progressed = []   # --progress at the end of each go()

    def go(tasks, replies, ends=None, state=None, busy_limit=60):
        """run() over fake tasks: replies[id] lists Eye's replies (or an exception) in order; ends[id] the end state's misses."""
        replies = {k: list(v) for k, v in replies.items()}
        ends, calls, saved, put_back, acted = ends or {}, [], [], [], []
        reads = iter((state or {}).get("reads", []))
        locks = iter((state or {}).get("locked", []))

        @contextmanager
        def setup(t, root, dry, notes):
            if t["id"] == "broken-setup":
                raise RuntimeError("Chrome did not start")
            locked = root / "locked"   # a folder the clean-up cannot empty, as Finder's late .DS_Store
            locked.mkdir()
            (locked / ".DS_Store").write_text("x")
            locked.chmod(0o500)
            acted.clear()
            def check():
                if not acted:
                    return ["not yet"]
                end = ends.get(t["id"], [])
                if isinstance(end, Exception):
                    raise end
                return list(end)
            yield check
            if t["id"] == "noted":
                notes.append("Finder window not closed: test")

        def exchange(inbox, request, timeout, grace=0):
            calls.append(request["task"])
            reply = replies[request["task"]].pop(0)
            if isinstance(reply, BaseException):   # SystemExit too: job_stop's SIGTERM ends the run so
                raise reply
            acted.append(1)
            reply = dict(reply, id=request["id"])
            return reply, bool(reply.pop("late", False))

        args = SimpleNamespace(dry_run=False, inbox=Path("/nonexistent"), timeout=1, grace=0, busy_wait=1,
                               busy_limit=busy_limit, unlock_limit=30, label="test", lang="ko", voice="Yuna")
        make = tempfile.mkdtemp
        with tempfile.TemporaryDirectory() as work:
            out = Path(work) / "out.json"
            save = run.writer(out, Path(work) / "progress.json")
            def saving(report):
                save(report)
                saved.append(json.loads(out.read_text()))
                progressed.append(json.loads((Path(work) / "progress.json").read_text()))
            with patch.object(run, "setup", setup), patch.object(run, "exchange", exchange), \
                    patch.object(run.tempfile, "mkdtemp", lambda prefix: make(prefix=prefix, dir=work)), \
                    patch.object(run, "real_state", lambda: next(reads, {"volume": "20"})), \
                    patch.object(run, "restore", lambda name, old: put_back.append((name, old))), \
                    patch.object(run, "locked", lambda: next(locks, False)), \
                    patch.object(run.time, "sleep", lambda s: None), patch.object(run.sys, "stderr", io.StringIO()):
                report = run.run(args, tasks, 15, saving)
            on_disk = json.loads(out.read_text())
            for left in Path(work).glob("eye-bench-*/*/locked"):
                left.chmod(0o700)   # left by the run as Finder's file would be; the test removes its own
        return report, on_disk, saved, calls, put_back

    ok = {"status": "finished", "steps": 2, "model": "claude-haiku"}
    tasks = [task("busy-then-ok"), task("broken-setup"), task("page-gone"), task("slow"), task("noted"), task("last")]
    report, on_disk, saved, calls, _ = go(tasks, {
        "busy-then-ok": [{"status": "failed", "error": busy_line, "steps": 1}, ok],
        "page-gone": [ok], "slow": [dict(ok, late=True)], "noted": [ok], "last": [ok]},
        ends={"page-gone": RuntimeError("Chrome closed the DevTools pipe")})
    rows = {r["id"]: r for r in report["results"]}
    expect(report["stopped"] is None and len(rows) == 6 and calls[:2] == ["busy-then-ok", "busy-then-ok"],
           f"the run goes through every task: {report}")
    expect(rows["busy-then-ok"]["pass"] is True and rows["busy-then-ok"]["tries"] == 2 and rows["busy-then-ok"]["model"] == "claude-haiku",
           f"a busy screen: the same task again (and the row names Eye's model): {rows['busy-then-ok']}")
    expect(rows["broken-setup"]["status"] == "error" and rows["broken-setup"]["why"] == ["Chrome did not start"],
           f"a setup failure is that task's runner error only: {rows['broken-setup']}")
    expect(rows["page-gone"]["pass"] is False and rows["page-gone"]["status"] == "finished"
           and "end state unreadable" in rows["page-gone"]["why"][0], f"an end state that cannot be read fails the task: {rows['page-gone']}")
    expect(rows["slow"]["status"] == "timeout" and rows["slow"]["eye_status"] == "finished" and not rows["slow"]["pass"],
           f"a late reply is slow, and the run waits for it: {rows['slow']}")
    expect(rows["noted"]["pass"] is True and rows["noted"]["notes"] == ["Finder window not closed: test"], f"notes kept: {rows['noted']}")
    expect(on_disk == report and len(saved) >= 12 and saved[1]["results"][0]["pass"] is True,
           "the result file is rewritten after every task (a crash keeps what was measured)")
    last = progressed[-1]
    expect(last["done"] == 6 and last["requested"] == 6 and last["passed"] == report["passed"] and last["current"] is None
           and last["over"] and set(last["failed"]) == {"broken-setup", "page-gone", "slow"} and last["label"] == "test",
           f"--progress says how far the run is, without reading the whole result: {last}")
    middle = run.progress({"label": "x", "requested": 3, "passed": 1, "stopped": None,
                           "results": [{"id": "a", "pass": True}, {"id": "b", "pass": None}]})
    expect(middle["done"] == 1 and middle["current"] == "b" and not middle["over"], f"a run in the middle names its task: {middle}")
    tool = load("bench_report_runner", TASKS / "report.py")
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "haiku-1.json"
        path.write_text(json.dumps(report))
        measured = tool.runs([path])[0]
        expect(len(measured["rows"]) == 5 and [r["id"] for r in measured["broken"]] == ["broken-setup"],
               f"report.py counts only what Eye did: {measured}")

    report, on_disk, _, calls, _ = go([task("first"), task("stuck"), task("never")],
                                      {"first": [ok], "stuck": [TimeoutError("Eye did not reply")], "never": [ok]})
    expect(progressed[-1]["over"] and progressed[-1]["stopped"] == "stuck: Eye did not reply", f"a stopped run says why: {progressed[-1]}")
    try:
        go([task("cut"), task("after")], {"cut": [SystemExit(3)], "after": [ok]})
        expect(False, "job_stop ends the run")
    except SystemExit:
        pass
    expect(progressed[-1]["over"] and "from outside" in (progressed[-1]["stopped"] or "") and progressed[-1]["current"] == "cut",
           f"after job_stop --progress says it stopped and where, not still running: {progressed[-1]}")
    expect(report["stopped"] == "stuck: Eye did not reply" and [r["id"] for r in on_disk["results"]] == ["first", "stuck"]
           and calls == ["first", "stuck"] and on_disk["results"][0]["pass"] is True,
           f"no reply stops the run (Eye may still act), what was measured is kept: {on_disk}")

    report, _, _, calls, _ = go([task("held"), task("after")], {"held": [{"status": "failed", "error": busy_line}] * 5, "after": [ok]},
                                busy_limit=2)
    expect(report["stopped"] and "stayed busy" in report["stopped"] and calls == ["held"] * 3,
           f"a screen held past --busy-limit stops the run: {report}")

    report, _, _, _, put_back = go([task("mac")], {"mac": [ok]},
                                   state={"reads": [{"dark mode": None, "volume": "20"}, {"dark mode": "Dark", "volume": "20"}]})
    row = report["results"][0]
    expect(row["pass"] is False and "changed the Mac's own dark mode: None → 'Dark' (put back)" in row["why"]
           and put_back == [("dark mode", None)], f"a task that changed the Mac itself fails and the setting goes back: {row} {put_back}")
    why = run.guard({"volume": "20", "muted": "false"}, {"volume": "20", "muted": "false"})
    expect(why == [], "an unchanged Mac passes the guard")

    # The Mac changed during a busy try or before a stop: put back at once, so the next try starts from the Mac's own value.
    report, _, _, _, put_back = go([task("busy-changed")], {"busy-changed": [{"status": "failed", "error": busy_line}, ok]},
                                   state={"reads": [{"dark mode": None}, {"dark mode": "Dark"}, {"dark mode": None}, {"dark mode": None}]})
    expect(report["results"][0]["pass"] is True and put_back == [("dark mode", None)],
           f"a busy try's change is put back before the next try: {report} {put_back}")
    report, _, _, _, put_back = go([task("stop-changed")], {"stop-changed": [TimeoutError("Eye did not reply")]},
                                   state={"reads": [{"volume": "20"}, {"volume": "70"}]})
    expect(report["stopped"] and put_back == [("volume", "20")], f"and before a stop: {report} {put_back}")

    # A locked screen: waited out before a try (no request sent), and a lock during a task tries it again.
    report, _, _, calls, _ = go([task("after-unlock")], {"after-unlock": [ok, ok]}, state={"locked": [True, True, False, True, False]})
    row = report["results"][0]
    expect(row["pass"] is True and row["tries"] == 2 and calls == ["after-unlock"] * 2,
           f"waits for the unlock, and a lock during the task means another try: {row} {calls}")
    report, _, _, calls, _ = go([task("never-unlocked"), task("next")], {"never-unlocked": [ok], "next": [ok]},
                                state={"locked": [True] * 5})
    expect(report["stopped"] == "never-unlocked: the screen stayed locked for 30 s" and calls == [],
           f"a screen locked past --unlock-limit stops the run before any request: {report}")

    def broken_read(*_):
        raise subprocess.TimeoutExpired("defaults", 10)
    def broken_run(*_, **__):
        raise OSError("no osascript")
    with patch.object(run.judge, "read_default", broken_read), patch.object(run.subprocess, "run", broken_run):
        state = run.real_state()
        expect(state["volume"] is None and all(str(state[k]).startswith("unreadable") for k in run.REAL_DEFAULTS),
               f"settings that cannot be read never end the run: {state}")
        expect(run.guard(state, run.real_state()) == [] and run.restore("volume", "missing value") == "no volume 'missing value'"
               and run.restore("dark mode", "unreadable: x") == "unknown before", "and are never written back")


def report():
    """M10 table from made-up result files: causes by rule and by a person's label, what is not counted, what is missing."""
    tool = load("bench_report", TASKS / "report.py")
    row = lambda i, ok, status, kind="browser", why=(), ms=1000, steps=2: {
        "id": i, "kind": kind, "pass": ok, "status": status, "why": list(why), "elapsed_ms": ms, "steps": steps}
    files = {
        "haiku-1": {"results": [row("a", True, "finished"), row("b", False, "finished"), row("c", False, "blocked"),
                                row("d", False, "error", why=["Eye did not reply"]), row("e", False, "failed", kind="voice"),
                                row("f", False, "failed", why=["step limit exceeded"]),
                                row("g", False, "error", why=["missing practice page"]), {"id": "h", "kind": "browser", "pass": None},
                                row("i", False, "timeout", why=["over the 240 s limit"])]},
        "haiku-2": {"label": "haiku", "results": [row("a", True, "unverified", ms=3000), row("b", True, "finished")]},
        "sonnet-1": {"dry_run": True, "results": [row("a", None, "dry-run")]},
    }
    with tempfile.TemporaryDirectory() as work:
        paths = []
        for name, data in files.items():
            paths.append(Path(work) / f"{name}.json")
            paths[-1].write_text(json.dumps(data))
        out = tool.table(tool.runs(paths, {"haiku-1|e": "input_lost", "haiku-1|g": "wrong_target"}))
        h = out["models"].get("haiku", {})
        expect(list(out["models"]) == ["haiku"] and h["runs"] == 2, f"one model from label and file name, dry run left out: {out['models']}")
        expect(h["right"] == 3 and h["measured"] == 8 and h["broken"] == 2 and h["causes"]["wrong_target"] == 0,
               f"runner errors (even labelled), no reply at all and unreached tasks not measured: {h}")
        expect(h["causes"]["false_done"] == 1 and h["causes"]["blocked"] == 1 and h["causes"]["slow"] == 1
               and h["causes"]["repeats"] == 1 and h["causes"]["input_lost"] == 1 and h["causes"]["unclassified"] == 0,
               f"causes by rule and label: {h['causes']}")
        expect(h["false_done"] == 1 and h["claimed"] == 3 and h["kinds"]["voice"] == [0, 1], f"false done over claimed: {h}")
        expect("sonnet: 0 of 2 runs" in out["missing"] and "terra: 0 of 2 runs" in out["missing"]
               and "haiku (haiku-2): 2 of 40 tasks measured" in out["missing"], f"what the baseline lacks: {out['missing']}")
        expect("Dry runs (not counted): sonnet-1" in out["markdown"] and "missing practice page" in out["markdown"],
               "the markdown lists what it did not count")
        before, after, dry = tool.runs(paths)
        expect(tool.diff(before, after) == {"worse": [], "better": ["b"], "only_before": ["c", "e", "f", "i"], "only_after": []},
               f"diff by task, and what only one run measured: {tool.diff(before, after)}")
        flagged = subprocess.run([sys.executable, "-B", str(TASKS / "report.py"), "diff", str(paths[1]), str(paths[2])],
                                 capture_output=True, text=True, timeout=30)
        expect(flagged.returncode == 1 and "not measured after: a" in flagged.stdout, f"a dry run after is an incomplete diff: {flagged.stdout}")
        labels = Path(work) / "labels.json"
        labels.write_text(json.dumps({"haiku-1|e": "typo"}))
        bad = subprocess.run([sys.executable, "-B", str(TASKS / "report.py"), "table", str(paths[0]), "--labels", str(labels)],
                             capture_output=True, text=True, timeout=30)
        expect(bad.returncode == 2 and "unknown causes in labels: typo" in bad.stderr, f"labels must be known causes: {bad.stderr}")
        labels.write_text(json.dumps({"haiku-1|e": "misread"}))
        good = subprocess.run([sys.executable, "-B", str(TASKS / "report.py"), "table", *map(str, paths), str(labels), "--labels", str(labels)],
                              capture_output=True, text=True, timeout=30)
        expect(good.returncode == 0 and good.stdout.startswith("| Model |") and "| misread | 1 |" in good.stdout,
               f"the table from the command line, the labels file among the results skipped: {good.stdout}{good.stderr}")
        stray = Path(work) / "notes.json"
        stray.write_text("{}")
        odd = subprocess.run([sys.executable, "-B", str(TASKS / "report.py"), "table", str(stray)], capture_output=True, text=True, timeout=30)
        expect(odd.returncode == 2 and "not a run.py result file" in odd.stderr, f"other JSON is refused: {odd.stderr}")


def solve_finder(task_id, root):
    """What a person would do in Finder, done with file calls (the judge cannot tell)."""
    r = Path(root)
    if task_id == "finder-01-folder":
        (r / "Receipts").mkdir()
        for n in ["receipt-jan.pdf", "receipt-feb.pdf"]:
            shutil.move(str(r / n), str(r / "Receipts" / n))
    elif task_id == "finder-02-rename":
        (r / "draft.txt").rename(r / "final.txt")
    elif task_id == "finder-03-trash":
        (r / "old-photo.jpg").unlink()
    elif task_id == "finder-04-duplicate":
        shutil.copy(r / "report.txt", r / "report 복사본.txt")   # Korean Finder's name: the copy is found by content
    elif task_id == "finder-05-zip":
        with zipfile.ZipFile(r / "photos.zip", "w") as z:
            for n in ["a.jpg", "b.jpg"]:
                z.write(r / "photos" / n, f"photos/{n}")
            z.writestr("__MACOSX/photos/._a.jpg", "")


def finder(tasks):
    for t in (t for t in tasks if t["kind"] == "finder"):
        root = tempfile.mkdtemp(prefix="eye-bench-")
        try:
            tasks_judge.make_fixture(t, root)
            before = tasks_judge.judge_finder(t, tasks_judge.listing(root))
            expect(before != [], f"{t['id']}: the starting folder does not pass")
            solve_finder(t["id"], root)
            after = tasks_judge.judge_finder(t, tasks_judge.listing(root))
            expect(after == [], f"{t['id']}: solved: {after}")
            try:
                tasks_judge.make_fixture(t, root)
                expect(False, f"{t['id']}: a fixture never fills a folder that is not empty")
            except SystemExit:
                pass
        finally:
            shutil.rmtree(root, ignore_errors=True)
    t = next(t for t in tasks if t["id"] == "finder-05-zip")
    bad = {"photos": {"dir": True, "text": None, "zip": None}, "photos.zip": {"dir": False, "text": None, "zip": ["photos/a.jpg"]}}
    expect(tasks_judge.judge_finder(t, bad) == ["photos.zip lacks photos/b.jpg"], "a zip without every file fails")


def settings(tasks):
    by = {t["id"]: t for t in tasks}
    cases = [("settings-01-dark", "Dark", True), ("settings-01-dark", None, False), ("settings-01-dark", "Light", False),
             ("settings-02-dock-hide", "1", True), ("settings-02-dock-hide", None, False), ("settings-02-dock-hide", "0", False),
             ("settings-03-scrollbars", "Always\n", True), ("settings-03-scrollbars", "Automatic", False),
             ("settings-04-natural-scroll", "0", True), ("settings-04-natural-scroll", None, True), ("settings-04-natural-scroll", "1", False),
             ("settings-05-clock-seconds", "true", True), ("settings-05-clock-seconds", "maybe", False)]
    for task_id, value, ok in cases:
        why = tasks_judge.judge_settings(by[task_id], value)
        expect((why == []) == ok, f"{task_id} with {value!r}: {why}")
    expect(all(t.get("restore") is True for t in tasks if t["kind"] == "settings"), "every settings task is put back after its run")


def choice_set():
    from eye_choice.build import IDS, QUESTIONS
    questions = json.loads(QUESTIONS.read_text())
    expect(len(questions) == 20 and len({q["request"] for q in questions}) == 20, "20 unique choice questions")
    expect(len(IDS) == len(set(IDS)) == 51 and "n" not in IDS, "single letter IDs, reserve none")
    expect(sum(q["target"] is None for q in questions) == 2, "both positive and no-match cases")
    groups = {q["page"] for q in questions}
    expect(len(groups) == 10, "10 screenshots")
    for page in groups:
        expect((PAGES / (page + ".html")).is_file(), "local practice page")
        expect(sorted(q["lang"] for q in questions if q["page"] == page) == ["en", "ko"], "both languages")


def model_metrics():
    import eye_models
    from types import SimpleNamespace
    class Fake:
        mx = SimpleNamespace(get_peak_memory=lambda: 123)
        def prepare(self, png, labels):
            self.calls = 0
            expect(labels == 'A button "Save"\nnone other "none of these"', "labels do not include the answer key")

        def score(self, request, ids):
            expect(ids == ["A", "none"], "only candidate IDs are scored")
            self.calls += 1
            return [0, -1] if self.calls == 1 else [-1, 0]

    choices = [dict(id="A", role="button", label="Save"), dict(id="none", role="other", label="none of these")]
    cases = [dict(page="fixture", png="fixture.png", choices=choices, request="저장", lang="ko", answer="A"),
             dict(page="fixture", png="fixture.png", choices=choices, request="Print", lang="en", answer="none")]
    summary = eye_models.measure(Fake(), PAGES, cases)
    expect((summary["correct"], summary["ko_correct"], summary["en_correct"], summary["changed"]) == (1, 1, 0, 2),
           "first accuracy by language, separate repeat consistency")
    expect(summary["mlx_peak_bytes"] == 123, "backend high-water mark")


def command_line():
    tool = [sys.executable, "-B", str(TASKS / "judge.py")]
    ok = subprocess.run(tool + ["check", "browser-07-chat", "--title", "Chat · EB|chat|count=1;sent=On my way;sentTo=Mina Park"],
                        capture_output=True, text=True, timeout=30)
    expect(ok.returncode == 0 and json.loads(ok.stdout)["pass"], f"check passes from the command line: {ok.stdout}{ok.stderr}")
    bad = subprocess.run(tool + ["check", "browser-07-chat", "--title", "Chat · EB|chat|count=2;sent=On my way;sentTo=Mina Lee"],
                         capture_output=True, text=True, timeout=30)
    why = json.loads(bad.stdout)["why"] if bad.stdout else []
    expect(bad.returncode == 1 and len(why) == 2, f"and fails with the reasons: {bad.stdout}{bad.stderr}")
    page = subprocess.run([sys.executable, "-B", str(PAGES / "judge.py"), "--page", "repo", "--expect", '{"copied": {"contains": "https://"}}',
                           "--title", "x · EB|repo|copied=https://code.example/eye-bench/practice-repo.git"], capture_output=True, text=True, timeout=30)
    expect(page.returncode == 0 and page.stdout.startswith("PASS"), f"the page judge's command line: {page.stdout}{page.stderr}")


def replay():
    """M4/B4 replay tool without a CLI: Eye's prompt read from EyePrompt.swift, variants, first actions and judging."""
    replay = load("eye_replay", ROOT / "tools/bench/eye_replay.py")
    build = replay.swift_prompt()
    text = build("Save the file", "#1 AXButton \"Save\"\n", (1280, 900))
    expect("1280×900 points" in text and text.endswith("Goal: Save the file") and "\\(" not in text and "at most 4 lines" in text,
           "the replay sends Eye's own cloud prompt")
    v = replay.parse_variant("nothink=haiku:low:0")
    expect(v["model"] == "haiku" and v["effort"] == "low" and v["thinking"] == 0, f"a variant: {v}")
    expect(replay.first_action('noise\n{"action": "click", "mark": 3}\n{"action": "done"}') == ("click", 3), "the first action of a reply")
    case = dict(kind="case", want=3)
    expect(replay.judge(case, dict(action="click", mark=3)) and not replay.judge(case, dict(action="click", mark=2))
           and replay.judge(dict(kind="case", want=None), dict(action="ask", mark=None))
           and not replay.judge(case, dict(action="click", mark=3, error=True)), "a case is right only for its answer")
    folder = Path(tempfile.mkdtemp(prefix="eye-replay-test-"))
    try:
        (folder / "a.png").write_bytes(b"\x89PNG")
        (folder / "cases.json").write_text(json.dumps([{"page": "p", "png": "a.png", "lang": "en", "request": "Open Issues",
                                                         "choices": [{"id": "A", "role": "button", "label": "Code"},
                                                                     {"id": "B", "role": "a", "label": "Issues"},
                                                                     {"id": "none", "role": "", "label": ""}], "answer": "B"}]))
        steps = replay.case_steps(str(folder))
        expect(len(steps) == 1 and steps[0]["want"] == 2 and '#2 AXButton "Issues"' in steps[0]["prompt"], f"a case as Eye's marks: {steps}")
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def chrome(tasks):
    """Each browser task's scripted solution in headless Chrome (a throwaway profile, file:// pages only)."""
    app = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    if os.environ.get("EYE_BENCH_CHROME") != "1" or not os.path.exists(app):
        print("  skip: headless Chrome run (EYE_BENCH_CHROME=1 runs it)")
        return
    profile = tempfile.mkdtemp(prefix="eye-bench-chrome-")
    try:
        for t in (t for t in tasks if t["kind"] == "browser"):
            url = (PAGES / f"{t['page']}.html").as_uri() + f"?reset=1&selftest={t['id']}"
            run = subprocess.run([app, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
                                  f"--user-data-dir={profile}/{t['id']}", "--virtual-time-budget=4000", "--dump-dom", url],
                                 capture_output=True, text=True, timeout=60)
            found = re.search(r"<title>(.*?)</title>", run.stdout, re.S)
            title = html.unescape(found.group(1)) if found else ""
            why = tasks_judge.judge_browser(t, title=title)
            expect(why == [], f"{t['id']} in Chrome: {title} → {why}")
    finally:
        shutil.rmtree(profile, ignore_errors=True)


title_parts()
checks()
page_files()
all_tasks = task_list()
added_tasks(all_tasks)
inbox()
runner()
report()
choice_set()
model_metrics()
finder(all_tasks)
settings(all_tasks)
command_line()
replay()
chrome(all_tasks)
if FAILS:
    sys.exit(f"FAIL: {len(FAILS)} eye bench checks")
print("PASS: eye bench (page titles, checks, 40 tasks, offline office, voice, inbox, baseline report, Finder and settings judges, command lines)")
