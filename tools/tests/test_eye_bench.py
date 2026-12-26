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
            expect(runner.exchange(root, req, 1)["steps"] == 3 and not list(root.iterdir()), "matched reply and cleanup")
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


def report():
    """M10 table from made-up result files: causes by rule and by a person's label, what is not counted, what is missing."""
    tool = load("bench_report", TASKS / "report.py")
    row = lambda i, ok, status, kind="browser", why=(), ms=1000, steps=2: {
        "id": i, "kind": kind, "pass": ok, "status": status, "why": list(why), "elapsed_ms": ms, "steps": steps}
    files = {
        "haiku-1": {"results": [row("a", True, "finished"), row("b", False, "finished"), row("c", False, "blocked"),
                                row("d", False, "error", why=["Eye did not reply"]), row("e", False, "failed", kind="voice"),
                                row("f", False, "failed", why=["step limit exceeded"]),
                                row("g", False, "error", why=["missing practice page"]), {"id": "h", "kind": "browser", "pass": None}]},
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
        expect(h["right"] == 3 and h["measured"] == 8 and h["broken"] == 1 and h["causes"]["wrong_target"] == 0,
               f"runner errors (even labelled) and unreached tasks not measured: {h}")
        expect(h["causes"]["false_done"] == 1 and h["causes"]["blocked"] == 1 and h["causes"]["slow"] == 1
               and h["causes"]["repeats"] == 1 and h["causes"]["input_lost"] == 1 and h["causes"]["unclassified"] == 0,
               f"causes by rule and label: {h['causes']}")
        expect(h["false_done"] == 1 and h["claimed"] == 3 and h["kinds"]["voice"] == [0, 1], f"false done over claimed: {h}")
        expect("sonnet: 0 of 2 runs" in out["missing"] and "terra: 0 of 2 runs" in out["missing"]
               and "haiku (haiku-2): 2 of 40 tasks measured" in out["missing"], f"what the baseline lacks: {out['missing']}")
        expect("Dry runs (not counted): sonnet-1" in out["markdown"] and "missing practice page" in out["markdown"],
               "the markdown lists what it did not count")
        before, after, dry = tool.runs(paths)
        expect(tool.diff(before, after) == {"worse": [], "better": ["b"], "only_before": ["c", "d", "e", "f"], "only_after": []},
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
