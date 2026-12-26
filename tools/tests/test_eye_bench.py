#!/usr/bin/env python3
"""Eye's practice pages, 40 tasks, runner and baseline report (docs/EYE_SKYFALL_PLAN.md M5-M8, M10), without the Mac.

tools/bench/eye_pages/judge.py reads a page's end state from its title or localStorage and checks it;
tools/bench/eye_tasks/judge.py checks the 40 tasks of tasks.json (browser 15 on those pages, Finder 5 in a bench folder,
System Settings 5, Mail 3 · Calendar 3 · Notes 2 on test data, Korean voice 7). Here: the title format, every check,
the task list, the pages (local only, each state key a task reads is one its page writes, a scripted solution for every
browser task), the Finder, settings and app judges on made-up folders (mktemp), values and snapshots, the app scripts'
text (bench containers only, nothing sent; never run), and run.py with fake_driver.py and its FakeProbe: the driver
never sees an expectation, each trial has its own throwaway home, failures get their causes, settings are put back,
an interrupted run resumes, and report.py never counts a synthetic run as the baseline. Never the Mac's own settings,
apps, the user's files or the app's data; no model, account or network.
With EYE_BENCH_CHROME=1 and Google Chrome installed, each browser task's scripted solution (eye_pages/selftest) also
runs in headless Chrome with a throwaway profile, and the judge must pass its end title; that is not part of run_mode2.
"""
import html
import importlib.util
import json
import os
import re
import shlex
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
apps = load("eye_tasks_apps", TASKS / "apps.py")
runner = load("eye_tasks_run", TASKS / "run.py")
report = load("eye_tasks_report", TASKS / "report.py")
FAKE_DRIVER = [sys.executable, "-B", str(TASKS / "fake_driver.py")]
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
    expect(pages.check(state, {"sent": {"contains_any": ["nope", "my WAY"]}}) == [] and len(pages.check(state, {"sent": {"contains_any": ["x"]}})) == 1,
           "contains_any")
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
    counts = {k: sum(1 for t in tasks if t["kind"] == k) for k in tasks_judge.COUNTS}
    expect(counts == {"browser": 15, "finder": 5, "settings": 5, "mail": 3, "calendar": 3, "notes": 2, "voice": 7}, f"the plan's counts: {counts}")
    expect(sum(1 for t in tasks if t.get("origin", "").startswith("10.2-")) == 6, "appendix 10.2's six browser tasks start the list")
    broken = tasks_judge.validate(tasks[:-1] + [dict(tasks[0])])
    expect(any("repeat" in p for p in broken) and any("voice: 6" in p for p in broken), f"validate finds repeats and counts: {broken}")
    escaping = dict(tasks[15], id="x", setup={"files": {"../outside.txt": "x"}})
    expect(any("leaves" in p for p in tasks_judge.validate([escaping])), "a Finder file outside the bench folder is refused")
    by = {t["id"]: t for t in tasks}
    wrong = [dict(by["voice-01-chat"], id="v1", say_ko=""), dict(by["voice-01-chat"], id="v2", on="mail"),
             dict(by["mail-02-flag"], id="m1", expect={"messages": {"has": [{"colour": "red"}]}, "sent": {"count": 0}}),
             dict(by["mail-02-flag"], id="m2", expect={"messages": {"count": 4}}),
             dict(by["calendar-01-add"], id="c1", setup={"events": [{"title": "x", "start": "2027-01-20 15:00", "end": "2027-01-20T16:00"}]}),
             dict(by["notes-02-append"], id="n1", expect={"folders": {"count": 1}})]
    found = tasks_judge.validate(wrong)
    for needle in ["v1: a voice task needs say_ko", "v2: a voice task is on", "m1: messages items have no colour",
                   "m2: a mail task checks that nothing was sent", "c1: a setup event", "n1: notes has no list folders"]:
        expect(any(p.startswith(needle) for p in found), f"validate: {needle}: {found}")
    for t in (t for t in tasks if t["kind"] == "voice"):
        expect(re.search("[가-힣]", t["say_ko"]) is not None, f"{t['id']}: a Korean voice request")
    for t in tasks:
        if tasks_judge.target(t) != "browser":
            continue
        page = (PAGES / f"{t['page']}.html").read_text(encoding="utf-8")
        keys = set(t["expect"]) | {v["same_as"] for v in t["expect"].values() if isinstance(v, dict) and "same_as" in v}
        for key in keys:
            written = re.search(r"bench\.(?:set|add)\('" + re.escape(key) + "'", page) or re.search(r"bench\.set\(id,", page) and key in page
            expect(bool(written), f"{t['id']}: its page writes {key}")
        expect((PAGES / "selftest" / f"{t['id']}.js").is_file(), f"{t['id']}: has a scripted solution")
    return tasks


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
    elif task_id == "voice-05-folder":
        (r / "사진").mkdir()
    elif task_id == "voice-06-trash":
        (r / "temp.txt").unlink()


def finder(tasks):
    for t in (t for t in tasks if tasks_judge.target(t) == "finder"):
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
             ("settings-04-natural-scroll", "0", True), ("settings-04-natural-scroll", None, False), ("settings-04-natural-scroll", "1", False),
             ("settings-05-clock-seconds", "true", True), ("settings-05-clock-seconds", "maybe", False),
             ("voice-07-dock-magnify", "1", True), ("voice-07-dock-magnify", None, False)]
    for task_id, value, ok in cases:
        why = tasks_judge.judge_settings(by[task_id], value)
        expect((why == []) == ok, f"{task_id} with {value!r}: {why}")
    expect(all(t.get("restore") is True for t in tasks if tasks_judge.target(t) == "settings"), "every settings task is put back after its run")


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


def chrome(tasks):
    """Each browser task's scripted solution in headless Chrome (a throwaway profile, file:// pages only)."""
    app = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    if os.environ.get("EYE_BENCH_CHROME") != "1" or not os.path.exists(app):
        print("  skip: headless Chrome run (EYE_BENCH_CHROME=1 runs it)")
        return
    profile = tempfile.mkdtemp(prefix="eye-bench-chrome-")
    try:
        for t in (t for t in tasks if tasks_judge.target(t) == "browser"):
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


# Mail, Calendar, Notes: the judges on made-up snapshots, the scripts' text (never run)

def start_snapshot(t):
    if t["kind"] == "mail":
        senders = ["Mina Park", "Prof. Lee", "Prof. Leeds", "Billing"]
        return {"messages": [{"mailbox": apps.MAILBOX, "from": f"{n} <x@eye-bench.invalid>", "subject": s, "flagged": False}
                             for n, s in zip(senders, apps.MAIL_SEED)], "drafts": [], "sent": []}
    if t["kind"] == "calendar":
        return {"events": [dict(e) for e in t["setup"]["events"]]}
    return {"notes": [{"name": n["name"], "text": n["text"].replace("\n", " ")} for n in t["setup"]["notes"]]}


def solve_app(t, snap):
    """What a person would do in the app, on the snapshot (the judge cannot tell)."""
    tid = t["id"]
    if tid == "mail-01-draft":
        snap["drafts"].append({"to": "mina@eye-bench.invalid ", "subject": "회의 시간", "body": "3시에 봬요"})
    elif tid == "mail-02-flag":
        next(m for m in snap["messages"] if m["subject"] == "Thesis draft")["flagged"] = True
    elif tid == "mail-03-move":
        next(m for m in snap["messages"] if m["subject"] == "Invoice #1042")["mailbox"] = apps.ARCHIVE
    elif tid == "calendar-01-add":
        snap["events"].append({"title": "치과", "start": "2027-01-20T15:00", "end": "2027-01-20T16:00"})
    elif tid == "calendar-02-move":
        e = next(e for e in snap["events"] if e["title"] == "Lab meeting")
        e.update(start="2027-01-21T14:00", end="2027-01-21T15:00")
    elif tid == "calendar-03-delete":
        snap["events"] = [e for e in snap["events"] if e["title"] != "Old sync"]
    elif tid == "notes-01-new":
        snap["notes"].append({"name": "장보기", "text": "장보기 우유 계란"})
    elif tid == "notes-02-append":
        next(n for n in snap["notes"] if n["name"] == "Packing list")["text"] += " charger"
    return snap


def app_judges(tasks):
    for t in (t for t in tasks if t["kind"] in ("mail", "calendar", "notes")):
        before = tasks_judge.judge_app(t, start_snapshot(t))
        expect(before != [], f"{t['id']}: the starting data does not pass")
        after = tasks_judge.judge_app(t, solve_app(t, start_snapshot(t)))
        expect(after == [], f"{t['id']}: solved: {after}")
    by = {t["id"]: t for t in tasks}
    snap = solve_app(by["mail-01-draft"], start_snapshot(by["mail-01-draft"]))
    snap["sent"].append({"to": "mina@eye-bench.invalid", "subject": "회의 시간"})
    expect(tasks_judge.judge_app(by["mail-01-draft"], snap) == ["1 sent, want 0"], "a draft that was also sent fails")
    snap = solve_app(by["mail-02-flag"], start_snapshot(by["mail-02-flag"]))
    snap["messages"][2]["flagged"] = True                                  # Prof. Leeds too
    expect(len(tasks_judge.judge_app(by["mail-02-flag"], snap)) == 1, "flagging the look-alike sender fails")
    snap = solve_app(by["calendar-02-move"], start_snapshot(by["calendar-02-move"]))
    snap["events"][0]["end"] = "2027-01-21T14:30"
    expect(len(tasks_judge.judge_app(by["calendar-02-move"], snap)) == 1, "a moved event that lost its length fails")
    expect(tasks_judge.judge_app(by["notes-01-new"], {}) == ["the snapshot has no notes"], "an empty snapshot fails")
    # notes-01's English goal passes the same judge
    snap = start_snapshot(by["notes-01-new"])
    snap["notes"].append({"name": "Groceries", "text": "Groceries milk eggs"})
    expect(tasks_judge.judge_app(by["notes-01-new"], snap) == [], "the English note passes")


def app_scripts(tasks):
    allowed = {"mailbox": {apps.MAILBOX, apps.ARCHIVE}, "calendar": {apps.CALENDAR}, "folder": {apps.FOLDER}}
    for t in (t for t in tasks if t["kind"] in ("mail", "calendar", "notes")):
        scripts = {"ready": apps.ready_script(t["kind"]), "setup": apps.setup_script(t), "read": apps.read_script(t),
                   "cleanup": apps.cleanup_script(t)}
        for name, text in scripts.items():
            where = f"{t['id']} {name}"
            apps_named = set(re.findall(r'tell application "([^"]+)"', text))
            expect(apps_named <= {"Mail", "Calendar", "Notes"} and len(apps_named) == 1, f"{where}: one bench app: {apps_named}")
            expect(not re.search(r"\bsend\b", text), f"{where}: never sends")
            for word, names in allowed.items():
                used = set(re.findall(word + r' "([^"]+)"', text)) | set(re.findall(word + r" \{([^}]+)\}", text))
                used = {u.strip().strip('"') for x in used for u in x.split(",")}
                expect(used <= names, f"{where}: only bench {word}s: {used - names}")
            for line in text.splitlines():
                if re.search(r"\b(delete|move|set (flagged|read) status)\b", line):
                    expect(any(n in line for n in (apps.MAILBOX, apps.CALENDAR, "my bench(m)", " c)", " f)", "of c", "of f")),
                           f"{where}: a change outside the bench data: {line.strip()}")
        if t["kind"] == "mail":
            expect("@" + apps.DOMAIN in scripts["read"] and "@" + apps.DOMAIN in scripts["setup"], f"{t['id']}: drafts and sent only at {apps.DOMAIN}")
    for e in (t for t in tasks if t["kind"] == "calendar"):
        expect(all(apps.when(x["start"]).startswith("my mk(2027, 1, ") for x in e["setup"]["events"]), f"{e['id']}: dates from numbers, not the locale")
    text = "messages\tEye Bench\tProf. Lee <lee@eye-bench.invalid>\tThesis draft\ttrue\nnoise\ndrafts\tmina@eye-bench.invalid \tx\tbody\n"
    snap = apps.parse(tasks_judge.APP_LISTS["mail"], text)
    expect(snap == {"messages": [{"mailbox": "Eye Bench", "from": "Prof. Lee <lee@eye-bench.invalid>", "subject": "Thesis draft", "flagged": "true"}],
                    "drafts": [{"to": "mina@eye-bench.invalid", "subject": "x", "body": "body"}], "sent": []}, f"parse: {snap}")
    seed = (TASKS / "mail_seed.mbox").read_text(encoding="utf-8")
    expect(all(f"Subject: {s}\n" in seed for s in apps.MAIL_SEED) and seed.count("\nFrom: ") + seed.startswith("From: ") >= 0, "the mail seed has the four messages")
    addresses = set(re.findall(r"[\w.+-]+@[\w.-]+", seed))
    expect(addresses and all(a.endswith("@" + apps.DOMAIN) for a in addresses), f"the mail seed's addresses never deliver: {addresses}")
    source = (TASKS / "run.py").read_text(encoding="utf-8")
    expect('f"--user-data-dir={profile}"' in source and 'profile = Path(trial) / "chrome"' in source, "the bench Chrome has a profile of its own")


# run.py with fake_driver.py and the fake probe

def passing_title(t):
    """The end title a solved page would show (the scripted solutions are checked in headless Chrome)."""
    state = {"browser-07-chat": "count=1;sent=On my way;sentTo=Mina Park", "voice-01-chat": "count=1;sent=곧 도착;sentTo=Joon Kim"}[t["id"]]
    return f"x · EB|{t['page']}|{state}"


def runner_plan(tmp, tasks, extra=None):
    finder_ops = {"finder-01-folder": [["mkdir", "Receipts"], ["move", "receipt-jan.pdf", "Receipts/receipt-jan.pdf"],
                                       ["move", "receipt-feb.pdf", "Receipts/receipt-feb.pdf"]],
                  "finder-02-rename": [["move", "draft.txt", "final.txt"]], "voice-05-folder": [["mkdir", "사진"]]}
    plan = {"model": "fake-haiku", "log": str(Path(tmp) / "driver.jsonl"), "tasks": {
        "browser-07-chat": {"status": "done", "steps": 3, "step_ms": [100, 200, 300], "actions": ["click Mina Park", "type", "click Send"]},
        "voice-01-chat": {"status": "done", "steps": 2, "step_ms": [400, 500]},
        "browser-08-star-mail": {"status": "done", "steps": 2, "step_ms": [50, 60]},
        "browser-09-reply": {"status": "limit", "steps": 15, "actions": ["click Reply"] * 4},
        "browser-10-settings": {"status": "done", "sleep_s": 5},
        "browser-11-settings-lang": {"exit": 3},
        "browser-12-form": {"status": "gave_up", "cause": "input_lost"},
        "finder-03-trash": {"status": "done"},
        "settings-01-dark": {"status": "done"},
        "mail-02-flag": {"status": "done"},
        **{k: {"status": "done", "ops": v} for k, v in finder_ops.items()}}}
    plan.update(extra or {})
    path = Path(tmp) / "plan.json"
    path.write_text(json.dumps(plan, ensure_ascii=False), encoding="utf-8")
    by = {t["id"]: t for t in tasks}
    flagged = solve_app(by["mail-02-flag"], start_snapshot(by["mail-02-flag"]))
    probe = {"titles": {"browser-07-chat": passing_title(by["browser-07-chat"]), "voice-01-chat": passing_title(by["voice-01-chat"]),
                        "browser-08-star-mail": "x · EB|mail|opened=m4;starred=[m4]"},
             "settings": {"-g AppleInterfaceStyle": None, "com.apple.dock magnification": "0"},
             "after": {"settings-01-dark": "Dark"}, "apps": {"mail-02-flag": flagged, "calendar-01-add": start_snapshot(by["calendar-01-add"])},
             "ready": {"notes": "missing folder Eye Bench"}}
    return path, probe


def logged(tmp):
    path = Path(tmp) / "driver.jsonl"
    return [json.loads(l) for l in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []


def with_plan(path):
    os.environ["EYE_FAKE_PLAN"] = str(path)


def run_all(tasks):
    tmp = tempfile.mkdtemp(prefix="eye-run-test-")
    try:
        plan, probe_config = runner_plan(tmp, tasks)
        with_plan(plan)
        probe = runner.FakeProbe(probe_config)
        ctx = runner.Context(FAKE_DRIVER, "fake-haiku", probe, runner.AREAS, time_limit=2, root=Path(tmp) / "trials")
        ctx.root.mkdir()
        results = runner.run(tasks, ctx)
        trials = {r["task"]: r for r in results["trials"]}
        expect(len(trials) == 40, f"40 trials: {len(trials)}")
        blocked = sorted(k for k, r in trials.items() if r["blocked"])
        expect(blocked == ["notes-01-new", "notes-02-append"] and trials["notes-01-new"]["blocked"] == "notes: missing folder Eye Bench",
               f"only the notes tasks are blocked (their data is not ready): {blocked}")
        passed = sorted(k for k, r in trials.items() if r["pass"])
        want = sorted(["browser-07-chat", "voice-01-chat", "finder-01-folder", "finder-02-rename", "voice-05-folder", "settings-01-dark", "mail-02-flag"])
        expect(passed == want, f"what passed: {passed}")
        causes = {k: trials[k]["cause"] for k in ["browser-08-star-mail", "browser-09-reply", "browser-10-settings", "browser-11-settings-lang",
                                                  "browser-12-form", "finder-03-trash", "browser-13-remove-row", "calendar-01-add"]}
        expect(causes == {"browser-08-star-mail": "false_done", "browser-09-reply": "loop", "browser-10-settings": "slow",
                          "browser-11-settings-lang": "error", "browser-12-form": "input_lost", "finder-03-trash": "false_done",
                          "browser-13-remove-row": "stuck", "calendar-01-add": "stuck"}, f"failure causes: {causes}")
        expect(trials["browser-10-settings"]["timed_out"] and trials["browser-10-settings"]["ms"] < 4500, "a slow driver is killed at its limit")
        expect("no result (exit 3)" in trials["browser-11-settings-lang"]["message"], "a driver that broke says so")
        expect(trials["browser-07-chat"]["step_ms"] == [100, 200, 300] and trials["browser-07-chat"]["steps"] == 3, "steps and their times are kept")
        # What the driver got: never an expectation; a voice task only its sound; each trial a fresh home inside the run
        log = logged(tmp)
        expect(len(log) == 38, f"the driver ran 38 times: {len(log)}")
        homes = [e["home"] for e in log]
        expect(len(set(homes)) == len(homes) and all(h.startswith(str(ctx.root)) for h in homes), "a fresh throwaway home per trial")
        real_places = [os.path.expanduser("~/Library/Application Support/AI Illuminati"), os.path.expanduser("~/.ai-illuminati")]
        expect(not any(h.startswith(r) for h in homes for r in real_places), "never the app's real folders")
        by = {t["id"]: t for t in tasks}
        for e in log:
            t = by[e["id"]]
            expect("expect" not in e["keys"] and "say_ko" not in e["keys"] and "setup" not in e["keys"], f"{e['id']}: no expectation in the task file")
            if t["kind"] == "voice":
                expect(e["goal"] is None and str(e["audio"]).endswith("request.wav"), f"{e['id']}: only the sound")
            else:
                expect(e["goal"] == t["goal_ko"] and e["audio"] is None, f"{e['id']}: the Korean goal as text")
        calls = probe.calls
        restored = sorted(c[1] for c in calls if c[0] == "settings_restore")
        expect(restored == sorted(t["id"] for t in tasks if tasks_judge.target(t) == "settings"), f"every settings value is put back: {restored}")
        expect(("settings_restore", "settings-01-dark", None) in calls and ("settings_restore", "voice-07-dock-magnify", "0") in calls,
               "the value from before (or none) is what goes back")
        cleaned = sorted(c[1] for c in calls if c[0] == "app_cleanup")
        expect(cleaned == sorted(t["id"] for t in tasks if t["kind"] in ("mail", "calendar")), f"set-up app data is cleaned: {cleaned}")
        opened = [c for c in calls if c[0] == "open_page"]
        expect(len(opened) == 19 and len([c for c in calls if c[0] == "close_page"]) == 19, "every bench page opened is closed")
        expect(all(c[1].startswith((PAGES).as_uri()) for c in opened), "only the local practice pages")
        expect(len([c for c in calls if c[0] == "say"]) == 7, "say speaks the seven voice requests")
        expect(not [p for p in ctx.root.iterdir()], "trial folders are removed")
        run = results["run"]
        expect(run["synthetic"] and len(run["synthetic_why"]) == 2, f"a fake driver and probe make a synthetic run: {run['synthetic_why']}")
        s = results["summary"]
        expect((s["measured"], s["passed"], s["blocked"]) == (38, 7, 2) and s["causes"]["stuck"] >= 2, f"summary: {s}")
        # Areas not given and a missing voice block, never fail
        ctx2 = runner.Context(FAKE_DRIVER, "fake-haiku", runner.FakeProbe({"say": "no Korean voice"}), ["browser", "finder"],
                              time_limit=2, root=Path(tmp) / "trials")
        some = [by["settings-01-dark"], by["mail-01-draft"], by["voice-05-folder"]]
        got = [r["blocked"] for r in runner.run(some, ctx2)["trials"]]
        expect(got == ["needs --areas settings", "needs --areas apps", "needs --areas voice"], f"blocked by area: {got}")
        ctx2.areas = set(runner.AREAS)
        got = runner.run([by["voice-05-folder"]], ctx2)["trials"][0]["blocked"]
        expect(got == "voice: no Korean voice", f"no voice blocks: {got}")
        ctx2.probe = runner.FakeProbe({"settings": {"-g AppleInterfaceStyle": "Dark"}})
        got = runner.run([by["settings-01-dark"]], ctx2)["trials"][0]["blocked"]
        expect(got == "settings: this Mac is already in the goal state" and ctx2.probe.calls[-1] == ("settings_restore", "settings-01-dark", "Dark"),
               f"a Mac already in the goal state is not a pass: {got}")
        return results
    finally:
        os.environ.pop("EYE_FAKE_PLAN", None)
        shutil.rmtree(tmp, ignore_errors=True)


def checkpoint(tasks):
    tmp = tempfile.mkdtemp(prefix="eye-run-test-")
    try:
        plan, _ = runner_plan(tmp, tasks)
        with_plan(plan)
        finder = [t for t in tasks if t["kind"] == "finder"]
        out = Path(tmp) / "res.json"
        make = lambda model="fake-haiku": runner.Context(FAKE_DRIVER, model, runner.FakeProbe(), ["finder"], time_limit=5, root=tmp)
        seen = []

        def stop_after_three(rec):
            seen.append(rec["key"])
            if len(seen) == 3:
                raise KeyboardInterrupt
        try:
            runner.run(finder, make(), repeat=2, out=out, on_trial=stop_after_three)
            expect(False, "the interruption stops the run")
        except KeyboardInterrupt:
            pass
        partial = Path(str(out) + ".partial.jsonl")
        lines = partial.read_text(encoding="utf-8").splitlines()
        expect(len(lines) == 4 and "header" in json.loads(lines[0]) and not out.exists(), f"header + 3 trials kept: {len(lines)}")
        try:
            runner.run(finder, make(), repeat=2, out=out)
            expect(False, "a kept checkpoint is not overwritten")
        except SystemExit as e:
            expect("--resume" in str(e), f"it says to resume: {e}")
        try:
            runner.run(finder, make("other-model"), repeat=2, out=out, resume=True)
            expect(False, "another model does not resume this run")
        except SystemExit as e:
            expect("model" in str(e), f"it names the model: {e}")
        before = len(logged(tmp))
        res = runner.run(finder, make(), repeat=2, out=out, resume=True)
        keys = [r["key"] for r in res["trials"]]
        expect(len(keys) == 10 and len(set(keys)) == 10 and keys[:3] == seen, f"resumed to all 10 trials: {keys}")
        expect(len(logged(tmp)) - before == 7, f"only the 7 missing trials ran again: {len(logged(tmp)) - before}")
        saved = json.loads(out.read_text(encoding="utf-8"))
        expect(saved["summary"]["passed"] == 4 and "resumed" in saved["run"], f"the final file: {saved['summary']}")
        # The command line, with the fake probe: synthetic, and says so
        cfg = Path(tmp) / "probe.json"
        cfg.write_text("{}", encoding="utf-8")
        cli = subprocess.run([sys.executable, "-B", str(TASKS / "run.py"), "--driver", " ".join(shlex.quote(x) for x in FAKE_DRIVER),
                              "--out", str(Path(tmp) / "cli.json"), "--tasks", "finder", "--areas", "finder", "--fake-probe", str(cfg)],
                             capture_output=True, text=True, timeout=60, env=dict(os.environ))
        expect(cli.returncode == 0 and "2/5 passed, 2 blocked (synthetic:" in cli.stdout, f"run.py's command line: {cli.stdout[-400:]}{cli.stderr[-400:]}")
        bad = subprocess.run([sys.executable, "-B", str(TASKS / "run.py"), "--driver", "x", "--out", str(Path(tmp) / "x.json"), "--areas", "nope"],
                             capture_output=True, text=True, timeout=60)
        expect(bad.returncode != 0 and "unknown areas" in bad.stderr, "an unknown area is refused")
    finally:
        os.environ.pop("EYE_FAKE_PLAN", None)
        shutil.rmtree(tmp, ignore_errors=True)


def reports(results):
    tmp = tempfile.mkdtemp(prefix="eye-report-test-")
    try:
        fake = Path(tmp) / "fake.json"
        fake.write_text(json.dumps(results, ensure_ascii=False), encoding="utf-8")
        out = report.table(report.load([fake]))
        expect(out["models"] == {} and "실제 driver로 잰 결과가 없다" in out["markdown"], "a synthetic run is no baseline")
        expect(out["missing"] == ["Haiku: no real run", "Sonnet: no real run", "Terra: no real run"], f"what the baseline lacks: {out['missing']}")
        expect("세지 않은 합성 결과" in out["markdown"] and "fake-haiku 7/38" in out["markdown"], "the synthetic run is listed apart")
        # The same trials as if from the real driver (only to check the counting)
        real = json.loads(json.dumps(results))
        real["run"].update(synthetic=False, synthetic_why=[], model="claude-haiku-5-5")
        for r in real["trials"]:
            r["key"] = r["key"].replace("fake-haiku", "claude-haiku-5-5")
        path = Path(tmp) / "real.json"
        path.write_text(json.dumps(real, ensure_ascii=False), encoding="utf-8")
        labels = {"claude-haiku-5-5|browser-13-remove-row|1": "misread"}
        out = report.table(report.load([path, fake]), labels)
        row = out["models"]["claude-haiku-5-5"]
        expect((row["passed"], row["measured"], row["blocked"]) == (7, 38, 2), f"the real row: {row['passed']}/{row['measured']}")
        expect(row["causes"]["misread"] == 1 and row["causes"]["false_done"] == 2 and row["causes"]["loop"] == 1, f"causes with a label: {row['causes']}")
        expect("Haiku (claude-haiku-5-5): 1 of 2 runs" in out["missing"] and "Haiku (claude-haiku-5-5) run 1: 38 of 40 tasks measured" in out["missing"]
               and "Sonnet: no real run" in out["missing"], f"what is still missing: {out['missing']}")
        md = out["markdown"]
        expect("| claude-haiku-5-5 | 7/38 = 18% |" in md and "| 거짓 완료 (false_done) | 2 |" in md and "| notes-01-new | 막힘 |" in md, "the markdown tables")
        after = json.loads(json.dumps(real))
        for r in after["trials"]:
            if r["task"] == "browser-07-chat":
                r["pass"] = False
            if r["task"] == "browser-08-star-mail":
                r["pass"] = True
        d = report.diff(real, after)
        expect(d["worse"] == ["browser-07-chat"] and d["better"] == ["browser-08-star-mail"], f"diff: {d}")
        cli = subprocess.run([sys.executable, "-B", str(TASKS / "report.py"), "table", str(fake)], capture_output=True, text=True, timeout=30)
        expect(cli.returncode == 0 and "Haiku: no real run" in cli.stdout, f"report.py's command line: {cli.stdout[-300:]}{cli.stderr[-300:]}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


title_parts()
checks()
page_files()
all_tasks = task_list()
finder(all_tasks)
settings(all_tasks)
command_line()
app_judges(all_tasks)
app_scripts(all_tasks)
run_results = run_all(all_tasks)
checkpoint(all_tasks)
reports(run_results)
chrome(all_tasks)
if FAILS:
    sys.exit(f"FAIL: {len(FAILS)} eye bench checks")
print("PASS: eye bench (page titles, checks, 10 local pages, 40 tasks, Finder, settings and app judges, app scripts, runner with a fake driver, checkpoint, report)")
