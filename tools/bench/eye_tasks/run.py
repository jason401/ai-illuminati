#!/usr/bin/env python3
"""Run Eye's 40 tasks through an outside driver and judge each end state (docs/EYE_SKYFALL_PLAN.md M8).

  python3 run.py --driver "<command>" --out results.json [--model haiku] [--repeat 2] [--areas browser,finder,voice]
                 [--tasks id,id] [--lang ko|en] [--time-limit 300] [--voice Yuna] [--resume]

Goal and judge are apart: the driver gets a task file without the expectation, runs Eye, and says what it did; this
runner sets the task up before and judges the end state after, so a driver's "done" is never taken for a pass.

The driver (an outside executable; none is in this repository yet, see "Not here" below):
  <driver> describe                  prints {"name", "real": true only for the app's own Eye, "model", "version"?}
  <driver> run <task.json> <out.json>
      task.json  {"id", "attempt", "model", "lang", "input": "text"|"voice", "goal" (text only), "audio" (voice only: a
                 16 kHz WAV of the request; the words are not given), "url" (browser: already open in the bench Chrome),
                 "folder" (Finder: the bench folder, already open), "app" (Mail|Calendar|Notes), "max_steps", "time_limit_s"}
      out.json   {"status": "done"|"gave_up"|"asked"|"limit"|"error", "steps", "step_ms": [...], "first_action_ms"?,
                 "actions"?: ["click Save", ...], "cause"?: one of CAUSES when the driver knows it, "message"?}
  Its environment has AI_ILLUMINATI_TEST_HOME set to a fresh folder per trial (the app's throwaway home); it is killed
  with its process group after time_limit_s. It must not read this folder's expectations (tasks.json).

Areas (what the run may touch; a task needing an area not given is blocked, not failed):
  browser   a Chrome of its own (--user-data-dir in the trial folder, --remote-debugging-port=0 to read tab titles),
            local practice pages only
  finder    a bench folder made with mktemp, opened in Finder
  voice     `say` writes the request to a WAV in the trial folder (a Korean voice must be installed)
  settings  the Mac's own `defaults` for the five settings tasks and voice-07; each value is saved before and put back
            after (the Dock and menu bar may need a log out to show the restored value)
  apps      Mail, Calendar and Notes test data only (apps.py: the "Eye Bench" mailboxes, calendar and folder)
Default: browser, finder, voice. settings and apps change this Mac and are only used when named.

Results: --out gets {"run", "trials", "summary"}; each trial is also appended to <out>.partial.jsonl as it ends
(fsync), so an interrupted run goes on with --resume (same driver and model) and skips the trials it has. A run is
"synthetic" when the driver does not say real or the probe is the fake one: report.py never counts those as a baseline.

Not here: the app's Eye driver (a program that runs Eye on one task file) belongs to the app's sources and is not
written yet; fake_driver.py beside this file is the protocol's stand-in for the tests and is always synthetic.
"""
import argparse
import importlib.util
import json
import os
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
PAGES = HERE.parent / "eye_pages"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


judge = _load("eye_tasks_judge", HERE / "judge.py")
apps = _load("eye_tasks_apps", HERE / "apps.py")

CAUSES = ("misread", "wrong_target", "loop", "false_done", "slow", "stuck", "input_lost")   # plan M10's seven
STATUSES = ("done", "gave_up", "asked", "limit", "error")
AREAS = ("browser", "finder", "voice", "settings", "apps")
DEFAULT_AREAS = ("browser", "finder", "voice")
APP_NAMES = {"mail": "Mail", "calendar": "Calendar", "notes": "Notes"}
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"


def needs(t):
    """The areas a task touches."""
    kind = judge.target(t)
    out = {"apps" if kind in APP_NAMES else kind}
    if t["kind"] == "voice":
        out.add("voice")
    return out


def task_file(t, attempt, model, lang, extra):
    """What the driver gets: the request and where to act, never the expectation (a voice task: only the sound)."""
    voice = t["kind"] == "voice"
    out = {"id": t["id"], "attempt": attempt, "model": model, "lang": lang, "input": "voice" if voice else "text",
           "max_steps": extra.pop("max_steps"), "time_limit_s": extra.pop("time_limit_s")}
    if not voice:
        out["goal"] = t["goal_ko"] if lang == "ko" else t["goal_en"]
    if judge.target(t) in APP_NAMES:
        out["app"] = APP_NAMES[judge.target(t)]
    out.update(extra)
    return out


def page_url(t):
    rel, _, query = t["start"].partition("?")
    return (HERE / rel).resolve().as_uri() + ("?" + query if query else "")


def repeats(actions, n=3):
    run = 1
    for a, b in zip(actions, actions[1:]):
        run = run + 1 if a == b else 1
        if run >= n:
            return True
    return False


def classify(rec):
    """A failed trial's cause among CAUSES, or "error" (the driver broke) / "unclassified" (needs a look at the trace:
    misread and wrong_target are usually told apart only there; report.py takes labels for them)."""
    if rec["pass"] is not False:
        return None
    if rec.get("timed_out"):
        return "slow"
    if rec["status"] == "done":
        return "false_done"
    if rec.get("driver_cause") in CAUSES:
        return rec["driver_cause"]
    if repeats(rec.get("actions") or []):
        return "loop"
    if rec["status"] in ("limit", "gave_up", "asked"):
        return "stuck"
    if rec["status"] == "error":
        return "error"
    return "unclassified"


def drive(command, task_path, out_path, cwd, env, limit):
    """Runs the driver; (result dict, wall ms, timed out, exit code). A driver that writes no result is an error."""
    t0 = time.monotonic()
    with open(Path(cwd) / "driver.log", "wb") as log:
        p = subprocess.Popen(command + ["run", str(task_path), str(out_path)], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                             stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        timed_out = False
        try:
            code = p.wait(timeout=limit)
        except subprocess.TimeoutExpired:
            timed_out = True
            for sig in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(p.pid, sig)
                    code = p.wait(timeout=3)
                    break
                except (subprocess.TimeoutExpired, ProcessLookupError):
                    code = -9
    ms = int((time.monotonic() - t0) * 1000)
    try:
        result = json.loads(Path(out_path).read_text(encoding="utf-8"))
        if not isinstance(result, dict):
            raise ValueError
    except (OSError, ValueError):
        tail = (Path(cwd) / "driver.log").read_bytes()[-300:].decode("utf-8", "replace")
        result = {"status": "error", "message": f"no result (exit {code}): {tail}".strip()}
    if result.get("status") not in STATUSES:
        result = dict(result, status="error", message=f"unknown status {result.get('status')!r}")
    return result, ms, timed_out, code


class Context:
    def __init__(self, driver, model, probe, areas, lang="ko", time_limit=300, max_steps=None, root=None, keep=False):
        self.driver, self.model, self.probe, self.areas = driver, model, probe, set(areas)
        self.lang, self.time_limit, self.max_steps, self.keep = lang, time_limit, max_steps, keep
        self.root = Path(root or tempfile.mkdtemp(prefix="eye-run-"))


def run_trial(t, attempt, ctx, default_steps=15):
    rec = {"key": f"{ctx.model}|{t['id']}|{attempt}", "task": t["id"], "kind": t["kind"], "on": judge.target(t),
           "attempt": attempt, "pass": None, "why": [], "blocked": None, "status": None}
    missing = sorted(needs(t) - ctx.areas)
    if missing:
        rec["blocked"] = f"needs --areas {','.join(missing)}"
        return rec
    trial = Path(tempfile.mkdtemp(prefix=t["id"] + "-", dir=ctx.root))
    home = trial / "home"
    home.mkdir()
    kind, probe, extra = judge.target(t), ctx.probe, {}
    page = saved = None
    app_set = False
    try:
        if t["kind"] == "voice":
            audio = trial / "request.wav"
            why = probe.say(t["say_ko"], audio)
            if why:
                rec["blocked"] = f"voice: {why}"
                return rec
            extra["audio"] = str(audio)
        if kind == "browser":
            page = probe.open_page(page_url(t), trial)
            if isinstance(page, str):
                rec["blocked"], page = f"browser: {page}", None
                return rec
            extra["url"] = page_url(t)
        elif kind == "finder":
            folder = trial / "bench"
            folder.mkdir()
            judge.make_fixture(t, folder)
            probe.open_folder(folder)
            extra["folder"] = str(folder)
        elif kind == "settings":
            saved = ("saved", probe.settings_save(t))
            if not judge.judge_settings(t, probe.settings_read(t)):
                rec["blocked"] = "settings: this Mac is already in the goal state"
                return rec
        else:
            why = probe.app_ready(kind)
            if why:
                rec["blocked"] = f"{kind}: {why}"
                return rec
            why = probe.app_setup(t)
            app_set = True
            if why:
                rec["blocked"] = f"{kind} setup: {why}"
                return rec
        limit = ctx.time_limit
        extra.update(max_steps=ctx.max_steps or default_steps, time_limit_s=limit)
        spec = task_file(t, attempt, ctx.model, ctx.lang, extra)
        task_path, out_path = trial / "task.json", trial / "result.json"
        task_path.write_text(json.dumps(spec, ensure_ascii=False, indent=1), encoding="utf-8")
        env = dict(os.environ, AI_ILLUMINATI_TEST_HOME=str(home), EYE_BENCH_TRIAL=str(trial))
        result, ms, timed_out, code = drive(ctx.driver, task_path, out_path, trial, env, limit)
        rec.update(status=result["status"], ms=ms, timed_out=timed_out, exit=code, steps=result.get("steps"),
                   step_ms=[int(v) for v in result.get("step_ms") or [] if isinstance(v, (int, float))],
                   first_action_ms=result.get("first_action_ms"), actions=[str(a)[:120] for a in result.get("actions") or []][:200],
                   driver_cause=result.get("cause"), message=str(result.get("message") or "")[:300])
        if kind == "browser":
            why = judge.judge_browser(t, title=probe.page_title(page, t))
        elif kind == "finder":
            why = judge.judge_finder(t, judge.listing(trial / "bench"))
        elif kind == "settings":
            why = judge.judge_settings(t, probe.settings_read(t))
        else:
            why = judge.judge_app(t, probe.app_read(t))
        rec["why"], rec["pass"] = why, not why
        rec["cause"] = classify(rec)
        return rec
    except Exception as e:     # the bench broke (a probe, a fixture), not Eye: blocked, never a fail; ^C still stops the run
        rec.update(blocked=f"bench error: {type(e).__name__}: {e}", **{"pass": None})
        return rec
    finally:
        if page is not None:
            probe.close_page(page)
        if saved is not None:
            probe.settings_restore(t, saved[1])
        if app_set:
            probe.app_cleanup(t)
        if not ctx.keep:
            shutil.rmtree(trial, ignore_errors=True)


def percentile(values, p):
    values = sorted(values)
    if not values:
        return None
    return values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))]


def summarize(trials):
    measured = [r for r in trials if r["pass"] is not None]
    passed = [r for r in measured if r["pass"]]
    kinds = {}
    for r in measured:
        k = kinds.setdefault(r["kind"], {"measured": 0, "passed": 0})
        k["measured"] += 1
        k["passed"] += bool(r["pass"])
    causes = {}
    for r in measured:
        if r.get("cause"):
            causes[r["cause"]] = causes.get(r["cause"], 0) + 1
    steps = [ms for r in measured for ms in r.get("step_ms") or []]
    return {"trials": len(trials), "measured": len(measured), "passed": len(passed), "blocked": len(trials) - len(measured),
            "rate": round(len(passed) / len(measured), 4) if measured else None, "kinds": kinds, "causes": causes,
            "step_ms_p50": percentile(steps, 50), "step_ms_p95": percentile(steps, 95),
            "ms_p50": percentile([r["ms"] for r in measured if r.get("ms") is not None], 50)}


def describe(command):
    try:
        p = subprocess.run(command + ["describe"], capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
        info = json.loads(p.stdout)
        if not isinstance(info, dict):
            raise ValueError
    except (OSError, ValueError, subprocess.TimeoutExpired) as e:
        return {"name": command[-1], "real": False, "why": f"describe failed: {e}"}
    return info


def run(tasks, ctx, repeat=1, out=None, resume=False, header_extra=None, on_trial=None):
    """Every task × attempt in order; returns the results. With `out`, the checkpoint file is kept as it goes."""
    info = describe(ctx.driver)
    synthetic_why = []
    if info.get("real") is not True:
        synthetic_why.append(f"driver {info.get('name')!r} is not the app's real Eye")
    if getattr(ctx.probe, "kind", "") != "mac":
        synthetic_why.append("the probe is a fake (end states were made up)")
    header = {"driver": info, "model": ctx.model, "probe": getattr(ctx.probe, "kind", "?"), "areas": sorted(ctx.areas),
              "lang": ctx.lang, "repeat": repeat, "tasks": [t["id"] for t in tasks], "synthetic": bool(synthetic_why),
              "synthetic_why": synthetic_why, "started": time.strftime("%Y-%m-%dT%H:%M:%S%z"), **(header_extra or {})}
    done, partial = {}, None
    if out:
        partial = Path(str(out) + ".partial.jsonl")
        if partial.exists():
            if not resume:
                raise SystemExit(f"{partial} exists: --resume goes on from it, or choose another --out")
            lines = [json.loads(l) for l in partial.read_text(encoding="utf-8").splitlines() if l.strip()]
            old = lines[0].get("header", {}) if lines else {}
            if (old.get("driver", {}).get("name"), old.get("model")) != (info.get("name"), ctx.model):
                raise SystemExit(f"{partial} is from driver {old.get('driver', {}).get('name')!r} model {old.get('model')!r}")
            header = dict(old, resumed=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
            done = {r["key"]: r for r in lines[1:] if "key" in r}
        else:
            partial.parent.mkdir(parents=True, exist_ok=True)
            append(partial, {"header": header})
    trials = []
    for attempt in range(1, repeat + 1):
        for t in tasks:
            key = f"{ctx.model}|{t['id']}|{attempt}"
            if key in done:
                trials.append(done[key])
                continue
            rec = run_trial(t, attempt, ctx)
            trials.append(rec)
            if partial:
                append(partial, rec)
            if on_trial:
                on_trial(rec)
    results = {"run": header, "trials": trials, "summary": summarize(trials)}
    if out:
        tmp = Path(str(out) + ".tmp")
        tmp.write_text(json.dumps(results, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
        os.replace(tmp, out)
    return results


def append(path, obj):
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(obj, ensure_ascii=False) + "\n")
        f.flush()
        os.fsync(f.fileno())


# Probes: where setup and end states come from.

class MacProbe:
    """This Mac, for an explicit bench run only (never in the automatic tests)."""
    kind = "mac"

    def __init__(self, voice=None, chrome=CHROME):
        self.voice, self.chrome = voice, chrome

    def say(self, text, path):
        voice = self.voice or korean_voice()
        if not voice:
            return "no Korean voice for `say` (System Settings › Accessibility › Spoken Content)"
        p = subprocess.run(["/usr/bin/say", "-v", voice, "-o", str(path), "--file-format=WAVE", "--data-format=LEI16@16000", text],
                           capture_output=True, text=True, timeout=60)
        return None if p.returncode == 0 and Path(path).stat().st_size > 1000 else (p.stderr.strip() or "say made no sound")

    def open_page(self, url, trial):
        if not os.path.exists(self.chrome):
            return "Google Chrome is not installed"
        profile = Path(trial) / "chrome"
        proc = subprocess.Popen([self.chrome, f"--user-data-dir={profile}", "--remote-debugging-port=0", "--no-first-run",
                                 "--no-default-browser-check", "--disable-extensions", "--new-window", url],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        port_file = profile / "DevToolsActivePort"
        for _ in range(150):
            if port_file.exists() and port_file.read_text().strip():
                return {"proc": proc, "port": int(port_file.read_text().split()[0])}
            time.sleep(0.1)
        proc.kill()
        return "Chrome did not open its DevTools port"

    def page_title(self, handle, t):
        page = t["page"]
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        try:
            with opener.open(f"http://127.0.0.1:{handle['port']}/json/list", timeout=5) as r:
                tabs = json.load(r)
        except (OSError, ValueError):
            return None
        titles = [x.get("title", "") for x in tabs if x.get("type") == "page" and f"EB|{page}|" in x.get("title", "")]
        return titles[0] if titles else next((x.get("title") for x in tabs if x.get("type") == "page"), None)

    def close_page(self, handle):
        try:
            os.killpg(handle["proc"].pid, signal.SIGTERM)
            handle["proc"].wait(timeout=10)
        except (ProcessLookupError, subprocess.TimeoutExpired):
            handle["proc"].kill()

    def open_folder(self, folder):
        subprocess.run(["/usr/bin/open", str(folder)], timeout=30)

    def settings_save(self, t):
        domain, key = t["read"]["domain"], t["read"]["key"]
        kind = subprocess.run(["/usr/bin/defaults", "read-type", domain, key], capture_output=True, text=True, timeout=10)
        if kind.returncode != 0:
            return None
        return {"type": kind.stdout.strip().split()[-1], "value": judge.read_default(domain, key)}

    def settings_read(self, t):
        return judge.read_default(t["read"]["domain"], t["read"]["key"])

    def settings_restore(self, t, saved):
        domain, key = t["read"]["domain"], t["read"]["key"]
        if saved is None:
            subprocess.run(["/usr/bin/defaults", "delete", domain, key], capture_output=True, timeout=10)
            return
        flag = {"boolean": "-bool", "integer": "-int", "float": "-float"}.get(saved["type"], "-string")
        value = {"1": "true", "0": "false"}.get(saved["value"], saved["value"]) if flag == "-bool" else saved["value"]
        subprocess.run(["/usr/bin/defaults", "write", domain, key, flag, value], capture_output=True, timeout=10)

    def app_ready(self, kind):
        out, why = apps.run(apps.ready_script(kind))
        return why or (None if out == "ok" else out)

    def app_setup(self, t):
        return apps.run(apps.setup_script(t))[1]

    def app_read(self, t):
        out, why = apps.run(apps.read_script(t))
        return apps.parse(judge.APP_LISTS[t["kind"]], out) if why is None else {}

    def app_cleanup(self, t):
        apps.run(apps.cleanup_script(t))


def korean_voice():
    p = subprocess.run(["/usr/bin/say", "-v", "?"], capture_output=True, text=True, timeout=10)
    names = [line.split("  ")[0].split(" (")[0].strip() for line in p.stdout.splitlines() if "ko_KR" in line]
    return "Yuna" if "Yuna" in names else (names[0] if names else None)


class FakeProbe:
    """Made-up end states for the tests (and --fake-probe): never touches the Mac. `config`:
    {"titles": {task: end title}, "settings": {"domain key": value before}, "after": {task: value after},
     "apps": {task: snapshot}, "ready": {kind: why}, "say": why or null}. Calls are kept in `calls` so a test sees what was set up and put back."""
    kind = "fake"

    def __init__(self, config=None):
        self.config, self.calls, self.reads = config or {}, [], {}
        self.values = dict(self.config.get("settings", {}))

    def say(self, text, path):
        self.calls.append(("say", text))
        if self.config.get("say"):
            return self.config["say"]
        Path(path).write_bytes(b"RIFF" + b"\0" * 2000)
        return None

    def open_page(self, url, trial):
        self.calls.append(("open_page", url))
        return {"url": url}

    def page_title(self, handle, t):
        return self.config.get("titles", {}).get(t["id"])

    def close_page(self, handle):
        self.calls.append(("close_page", handle["url"]))

    def open_folder(self, folder):
        self.calls.append(("open_folder", str(folder)))

    def settings_save(self, t):
        self.calls.append(("settings_save", t["id"]))
        return self.values.get(f"{t['read']['domain']} {t['read']['key']}")

    def settings_read(self, t):
        """The value before (the runner's first read, before the driver) and then the made-up value after."""
        before = self.values.get(f"{t['read']['domain']} {t['read']['key']}")
        self.reads[t["id"]] = self.reads.get(t["id"], 0) + 1
        return before if self.reads[t["id"]] == 1 else self.config.get("after", {}).get(t["id"], before)

    def settings_restore(self, t, saved):
        self.calls.append(("settings_restore", t["id"], saved))

    def app_ready(self, kind):
        return self.config.get("ready", {}).get(kind)

    def app_setup(self, t):
        self.calls.append(("app_setup", t["id"]))

    def app_read(self, t):
        return self.config.get("apps", {}).get(t["id"], {})

    def app_cleanup(self, t):
        self.calls.append(("app_cleanup", t["id"]))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--driver", required=True, help="the driver command (split like a shell line)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--model", help="the model label in the results (default: the driver's describe)")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--areas", default=",".join(DEFAULT_AREAS))
    ap.add_argument("--tasks", help="task ids or kinds, comma separated (default: all 40)")
    ap.add_argument("--lang", choices=["ko", "en"], default="ko")
    ap.add_argument("--time-limit", type=int, default=300, help="seconds per trial before the driver is killed")
    ap.add_argument("--max-steps", type=int)
    ap.add_argument("--voice", help="the `say` voice (default: Yuna or the first Korean one)")
    ap.add_argument("--resume", action="store_true")
    ap.add_argument("--keep", action="store_true", help="keep each trial's folder (task, result, driver.log)")
    ap.add_argument("--fake-probe", help="a FakeProbe config JSON file: for tests, makes the run synthetic")
    a = ap.parse_args(argv)
    areas = [x for x in a.areas.split(",") if x]
    unknown = set(areas) - set(AREAS)
    if unknown:
        raise SystemExit(f"unknown areas: {', '.join(sorted(unknown))} (known: {', '.join(AREAS)})")
    data = json.loads((HERE / "tasks.json").read_text(encoding="utf-8"))
    tasks = data["tasks"]
    problems = judge.validate(tasks)
    if problems:
        raise SystemExit("tasks.json: " + "; ".join(problems))
    if a.tasks:
        want = set(a.tasks.split(","))
        tasks = [t for t in tasks if t["id"] in want or t["kind"] in want or judge.target(t) in want]
    driver = shlex.split(a.driver)
    model = a.model or describe(driver).get("model")
    if not model:
        raise SystemExit("no model: give --model or a driver whose describe names one")
    probe = FakeProbe(json.loads(Path(a.fake_probe).read_text(encoding="utf-8"))) if a.fake_probe else MacProbe(voice=a.voice)
    ctx = Context(driver, model, probe, areas, lang=a.lang, time_limit=a.time_limit, max_steps=a.max_steps or data.get("max_steps"),
                  keep=a.keep)
    print_line = lambda r: print(f"{r['task']:24} #{r['attempt']} " + ("blocked: " + r["blocked"] if r["blocked"] else
                                 ("PASS" if r["pass"] else "FAIL " + str(r.get("cause"))) + f" {r.get('ms', 0) / 1000:.1f}s"), flush=True)
    results = run(tasks, ctx, repeat=a.repeat, out=a.out, resume=a.resume, on_trial=print_line)
    s = results["summary"]
    note = " (synthetic: " + "; ".join(results["run"]["synthetic_why"]) + ")" if results["run"]["synthetic"] else ""
    print(f"{s['passed']}/{s['measured']} passed, {s['blocked']} blocked{note} → {a.out}")
    if not a.keep:
        shutil.rmtree(ctx.root, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
