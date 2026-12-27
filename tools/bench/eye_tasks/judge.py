#!/usr/bin/env python3
"""Judge the end state of Eye's 40 tasks (docs/EYE_SKYFALL_PLAN.md M6–M8): tasks.json here.

  python3 judge.py list                                  the tasks, one line each
  python3 judge.py fixture <task> <empty folder>         a Finder task's starting files, in a folder made for the run
  python3 judge.py check <task> --title "<window title>" a browser task (or --front chrome|safari, --storage JSON)
  python3 judge.py check <task> --folder <bench folder>  a Finder task
  python3 judge.py check <task>                          a System Settings task: reads its value with `defaults read`

`check` prints one JSON line {"id", "pass", "why"} and exits 0 or 1. The runner (M8) makes the bench folder with mktemp,
sets up, runs Eye, checks, and discards the scratch preferences. This only judges. The pure parts (validate,
judge_finder, judge_settings, browser checks through eye_pages/judge.py) are tested in tools/tests/test_eye_bench.py,
with made-up folders and values, never the Mac's own settings.
"""
import argparse
import json
import os
import subprocess
import sys
import importlib.util
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("eye_pages_judge", HERE.parent / "eye_pages" / "judge.py")
pages = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pages)

TASKS = HERE / "tasks.json"
COUNTS = {"browser": 15, "finder": 5, "settings": 5, "mail": 2, "calendar": 3, "notes": 3, "voice": 7}
PAGE_KINDS = {"browser", "mail", "calendar", "notes", "voice"}
PAGES = HERE.parent / "eye_pages"


def load(path=TASKS):
    return json.loads(Path(path).read_text(encoding="utf-8"))["tasks"]


def task(tasks, task_id):
    for t in tasks:
        if t["id"] == task_id:
            return t
    raise SystemExit(f"no task {task_id}")


def validate(tasks):
    """What is wrong with the task list; empty when it is right."""
    problems = []
    ids = [t.get("id") for t in tasks]
    if len(set(ids)) != len(ids):
        problems.append("task ids repeat")
    for kind, n in COUNTS.items():
        have = sum(1 for t in tasks if t.get("kind") == kind)
        if have != n:
            problems.append(f"{kind}: {have} tasks, want {n}")
    for t in tasks:
        name = t.get("id", "?")
        if not t.get("goal_ko") or not t.get("goal_en"):
            problems.append(f"{name}: needs goal_ko and goal_en")
        if not isinstance(t.get("expect"), dict) or not t["expect"]:
            problems.append(f"{name}: needs expect")
            continue
        kind = t.get("kind")
        if kind in PAGE_KINDS:
            if kind == "voice" and (not t.get("say") or t["say"] != t.get("goal_ko")):
                problems.append(f"{name}: needs a Korean say matching the goal")
            if kind in ("mail", "calendar", "notes") and (
                    t.get("start") != f"../eye_pages/office.html?reset=1&kind={kind}"
                    or t["expect"].get("kind") != kind or not t["expect"].get("record")):
                problems.append(f"{name}: needs isolated test data and record")
            page = PAGES / (str(t.get("page")) + ".html")
            if not page.is_file():
                problems.append(f"{name}: no page {page.name}")
            elif not str(t.get("start", "")).startswith(f"../eye_pages/{t['page']}.html"):
                problems.append(f"{name}: start is not its page")
        elif kind == "finder":
            files = (t.get("setup") or {}).get("files") or {}
            if not files:
                problems.append(f"{name}: needs setup files")
            for rel in list(files) + list(t.get("setup", {}).get("dirs", [])) + [p for k in ("exists", "absent", "dirs") for p in t["expect"].get(k, [])]:
                if rel.startswith("/") or ".." in Path(rel).parts:
                    problems.append(f"{name}: {rel} leaves the bench folder")
        elif kind == "settings":
            read = t.get("read") or {}
            if not read.get("domain") or not read.get("key") or t.get("restore") is not True:
                problems.append(f"{name}: needs read.domain, read.key and restore")
        else:
            problems.append(f"{name}: unknown kind {kind}")
    return problems


# Finder

def make_fixture(t, root):
    """A Finder task's starting files in `root`, which must be an empty folder (made for this run)."""
    root = Path(root)
    if not root.is_dir() or any(root.iterdir()):
        raise SystemExit(f"{root} is not an empty folder")
    for rel, text in t["setup"]["files"].items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    for rel in t["setup"].get("dirs", []):
        (root / rel).mkdir(parents=True, exist_ok=True)


def listing(root):
    """{relative path: {"dir": bool, "text": small file's text or None, "zip": [member names] or None}}."""
    root = Path(root)
    out = {}
    for dirpath, dirnames, filenames in os.walk(root):
        for name in dirnames:
            out[str((Path(dirpath) / name).relative_to(root))] = {"dir": True, "text": None, "zip": None}
        for name in filenames:
            if name == ".DS_Store":   # Finder's own, written while its window shows the folder
                continue
            path = Path(dirpath) / name
            entry = {"dir": False, "text": None, "zip": None}
            if path.is_symlink() or not path.is_file():
                continue
            if path.suffix == ".zip":
                try:
                    with zipfile.ZipFile(path) as z:
                        entry["zip"] = z.namelist()
                except zipfile.BadZipFile:
                    entry["zip"] = []
            elif path.stat().st_size <= 64 * 1024:
                try:
                    entry["text"] = path.read_text(encoding="utf-8")
                except UnicodeDecodeError:
                    pass
            out[str(path.relative_to(root))] = entry
    return out


def judge_finder(t, files):
    """Why a bench folder's listing misses the task; empty passes."""
    e, why = t["expect"], []
    for rel in e.get("exists", []):
        if rel not in files:
            why.append(f"{rel} is missing")
    for rel in e.get("absent", []):
        if rel in files:
            why.append(f"{rel} is still there")
    for rel in e.get("dirs", []):
        if not files.get(rel, {}).get("dir"):
            why.append(f"{rel} is not a folder")
    for rel, text in e.get("content", {}).items():
        if files.get(rel, {}).get("text") != text:
            why.append(f"{rel} does not hold {text!r}")
    for rel, n in e.get("copies", {}).items():
        text = files.get(rel, {}).get("text")
        same = [p for p, f in files.items() if text is not None and f.get("text") == text]
        if len(same) < n:
            why.append(f"{rel}: {len(same)} files with its content, want {n}")
    for rel, members in e.get("zip", {}).items():
        names = files.get(rel, {}).get("zip")
        if names is None:
            why.append(f"{rel} is not a zip")
        else:
            lost = [m for m in members if m not in names]
            if lost:
                why.append(f"{rel} lacks {', '.join(lost)}")
    return why


# System Settings

TRUE, FALSE = {"1", "true", "yes"}, {"0", "false", "no"}


def judge_settings(t, value):
    """Why a setting's value (`defaults read`'s text, None when unset) misses the task; empty passes."""
    e = t["expect"]
    if "eq" in e:
        return [] if value is not None and value.strip() == e["eq"] else [f"{t['read']['key']} is {value!r}, want {e['eq']!r}"]
    if "bool" in e:
        v = None if value is None else value.strip().lower()
        got = True if v in TRUE else False if v in FALSE or v is None else None
        return [] if got == e["bool"] else [f"{t['read']['key']} is {value!r}, want {e['bool']}"]
    return [f"{t['id']}: unknown settings check"]


def read_default(domain, key):
    """`defaults read <domain> <key>`; None when it is not set. Only for an explicit bench run."""
    run = subprocess.run(["/usr/bin/defaults", "read", domain, key], capture_output=True, text=True, timeout=10)
    return run.stdout.strip() if run.returncode == 0 else None


# Browser

def judge_browser(t, title=None, storage=None):
    if t["kind"] == "settings":
        result = pages.judge("preferences", {}, title=title, storage=storage)
        if result["why"]:
            return result["why"]
        key = t["read"]["key"]
        if key not in result["state"]:
            return [f"missing {key}"]
        return judge_settings(t, result["state"][key])
    result = pages.judge(t["page"], t["expect"], title=title, storage=storage)
    return result["why"]


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    fx = sub.add_parser("fixture")
    fx.add_argument("task")
    fx.add_argument("folder")
    ck = sub.add_parser("check")
    ck.add_argument("task")
    ck.add_argument("--title")
    ck.add_argument("--storage")
    ck.add_argument("--front", choices=["chrome", "safari"])
    ck.add_argument("--folder")
    a = ap.parse_args(argv)
    tasks = load()
    if a.cmd == "list":
        for t in tasks:
            print(f"{t['id']:28} {t['kind']:8} {t['goal_en']}")
        return 0
    t = task(tasks, a.task)
    if a.cmd == "fixture":
        if t["kind"] != "finder":
            raise SystemExit(f"{t['id']} is not a Finder task")
        make_fixture(t, a.folder)
        return 0
    if t["kind"] in PAGE_KINDS or (t["kind"] == "settings" and (a.title or a.storage or a.front)):
        title = pages.front_title(a.front) if a.front else a.title
        why = judge_browser(t, title=title, storage=a.storage)
    elif t["kind"] == "finder":
        if not a.folder:
            raise SystemExit("a Finder task needs --folder")
        why = judge_finder(t, listing(a.folder))
    else:
        why = judge_settings(t, read_default(t["read"]["domain"], t["read"]["key"]))
    print(json.dumps({"id": t["id"], "pass": not why, "why": why}, ensure_ascii=False))
    return 0 if not why else 1


if __name__ == "__main__":
    sys.exit(main())
