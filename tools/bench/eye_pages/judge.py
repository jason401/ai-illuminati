#!/usr/bin/env python3
"""Judge an Eye practice page's end state (docs/EYE_SKYFALL_PLAN.md M5).

A page (bench.js) writes its state at the end of its title, "<title> · EB|<page>|key=value;list=[a,b]", and as JSON in
localStorage["eye-bench:<page>"]. This reads either and checks it against an expectation:

  python3 judge.py --page chat --expect '{"sentTo": "Mina Park", "sent": {"ieq": "on my way"}}' --title "<window title>"
  python3 judge.py --page chat --expect '...' --front chrome     # the front Chrome (or Safari) tab's title, via osascript

It prints PASS or FAIL with the reasons and exits 0 or 1. Expectation values:
  "text"                 exactly this (spaces at the ends ignored)
  {"ieq": "text"}        the same ignoring case and repeated spaces
  {"contains": "text"}   contains it, ignoring case;  {"contains_any": ["a", "b"]}: contains one of them
  {"in": ["a", "b"]}     one of these
  {"has": "x"}           a list that has x;  {"set": ["x", "y"]}: a list of exactly these, in any order
  {"num": 30}            this number;  {"min": 1} / {"max": 3}: at least / at most
  {"same_as": "key"}     the same as another key's value
  {"absent": true}       not set (or an empty list)
Pure parts (parse_title, parse_storage, check) are tested in tools/tests/test_eye_bench.py.
"""
import argparse
import json
import re
import subprocess
import sys

MARK = "EB|"


def unescape(text):
    return re.sub(r"%([0-9A-F]{2})", lambda m: chr(int(m.group(1), 16)), text)


def parse_title(title):
    """(page, state) from a window title; state values are strings or lists of strings. None when it has no state."""
    at = title.rfind(MARK)
    if at < 0:
        return None
    parts = title[at + len(MARK):].split("|", 1)
    if len(parts) != 2:
        return None
    page, body = parts[0].strip(), parts[1].strip()
    state = {}
    for item in filter(None, body.split(";")):
        key, _, value = item.partition("=")
        if value.startswith("[") and value.endswith("]"):
            state[unescape(key)] = [unescape(v) for v in value[1:-1].split(",") if v != ""]
        else:
            state[unescape(key)] = unescape(value)
    return page, state


def normal(value):
    if isinstance(value, list):
        return [normal(v) for v in value]
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, float) and value.is_integer():
        return str(int(value))
    return str(value)


def parse_storage(text):
    """The state from localStorage's JSON, with values as the title would give them."""
    data = json.loads(text) if text else {}
    return {k: normal(v) for k, v in data.items()}


def squeeze(text):
    return " ".join(str(text).split()).lower()


def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def check(state, expect):
    """The reasons the state misses the expectation; an empty list passes."""
    misses = []
    for key, want in expect.items():
        got = state.get(key)
        if isinstance(want, dict):
            for op, arg in want.items():
                ok = True
                if op == "absent":
                    ok = (got is None or got == [] or got == "") == bool(arg)
                elif got is None:
                    ok = False
                elif op == "ieq":
                    ok = not isinstance(got, list) and squeeze(got) == squeeze(arg)
                elif op == "contains":
                    ok = squeeze(arg) in squeeze(got if not isinstance(got, list) else " ".join(got))
                elif op == "contains_any":
                    text = squeeze(got if not isinstance(got, list) else " ".join(got))
                    ok = any(squeeze(a) in text for a in arg)
                elif op == "in":
                    ok = got in [normal(a) for a in arg]
                elif op == "has":
                    ok = isinstance(got, list) and normal(arg) in got
                elif op == "set":
                    ok = isinstance(got, list) and sorted(got) == sorted(normal(a) for a in arg)
                elif op in ("num", "min", "max"):
                    n = number(got)
                    ok = n is not None and (n == arg if op == "num" else n >= arg if op == "min" else n <= arg)
                elif op == "same_as":
                    ok = state.get(arg) is not None and got == state.get(arg)
                else:
                    ok = False
                    misses.append(f"{key}: unknown check {op}")
                    continue
                if not ok:
                    misses.append(f"{key}: {json.dumps(got, ensure_ascii=False)} fails {op} {json.dumps(arg, ensure_ascii=False)}")
        else:
            if got is None or isinstance(got, list) or got.strip() != normal(want).strip():
                misses.append(f"{key}: {json.dumps(got, ensure_ascii=False)} is not {json.dumps(want, ensure_ascii=False)}")
    return misses


def judge(page, expect, title=None, storage=None):
    """{"pass": bool, "why": [...]} for a page's state read from a title or localStorage JSON."""
    if storage is not None:
        state = parse_storage(storage)
    else:
        parsed = parse_title(title or "")
        if parsed is None:
            return {"pass": False, "why": ["the title has no bench state (is it an Eye practice page?)"]}
        if parsed[0] != page:
            return {"pass": False, "why": [f"the front page is {parsed[0]}, not {page}"]}
        state = parsed[1]
    why = check(state, expect)
    return {"pass": not why, "why": why, "state": state}


def front_title(browser):
    """The front tab's title of Chrome or Safari (an explicit bench run only; never in the automatic tests)."""
    script = {"chrome": 'tell application "Google Chrome" to get title of active tab of front window',
              "safari": 'tell application "Safari" to get name of current tab of front window'}[browser]
    return subprocess.run(["/usr/bin/osascript", "-e", script], capture_output=True, text=True, timeout=10).stdout.strip()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--page", required=True)
    ap.add_argument("--expect", required=True, help="JSON object: key -> expected value")
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--title")
    src.add_argument("--storage", help="localStorage JSON")
    src.add_argument("--front", choices=["chrome", "safari"])
    a = ap.parse_args(argv)
    title = front_title(a.front) if a.front else a.title
    result = judge(a.page, json.loads(a.expect), title=title, storage=a.storage)
    print(("PASS" if result["pass"] else "FAIL") + "".join("\n  " + w for w in result["why"]))
    return 0 if result["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
