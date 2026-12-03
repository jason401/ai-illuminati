#!/usr/bin/env python3
"""SearXNG on this Mac for AI Illuminati's local models (web_search), on 127.0.0.1 only.

The app runs this helper; it adds no server of its own. It installs SearXNG from its official git repository into its
own venv under the app's home (~/.ai-illuminati/searxng; a test's home in tests), writes its settings.yml (127.0.0.1:8888,
JSON on, a random secret, no limiter, not a public instance, a few engines) and runs `python -m searx.webapp` in its own
process group. Whatever it started ends when it is stopped, when the app's process is gone (--parent) and, for serve,
after no search came for --idle seconds (the app touches `used` at every search).

Commands (state in JSON files in the home, which the app reads):
  install [--parent PID]                 git clone + venv + pip (minutes); install.json says how it goes, .ready when done
  serve [--parent PID] [--idle S]        runs SearXNG until stopped; run.json while it runs, serve.json says why it ended
  stop                                   ends a serve and an install of this home
  status [--json]                        installed, installing, running, answering
  settings                               (re)writes settings.yml

Only the Python standard library, and Python 3.9 (macOS's own python3) must run it.
"""
import argparse
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import time
import urllib.request


def _home():
    given = os.environ.get("SEARXNG_HELPER_HOME")
    if given:
        return os.path.expanduser(given)
    test = os.environ.get("AI_ILLUMINATI_TEST_HOME")   # a test's home, never the real one
    return os.path.join(os.path.expanduser(test) if test else os.path.expanduser("~"), ".ai-illuminati", "searxng")


HOME = _home()
PORT = int(os.environ.get("SEARXNG_HELPER_PORT") or 8888)   # tests use another port; the app always 8888
REPO = os.environ.get("SEARXNG_HELPER_REPO") or "https://github.com/searxng/searxng"
KO = (os.environ.get("AI_ILLUMINATI_LANG") or "ko") != "en"
SRC = os.path.join(HOME, "src")
VENV = os.path.join(HOME, "venv")
READY = os.path.join(HOME, ".ready")
INSTALL = os.path.join(HOME, "install.json")
RUN = os.path.join(HOME, "run.json")
SERVE = os.path.join(HOME, "serve.json")
USED = os.path.join(HOME, "used")
SETTINGS = os.path.join(HOME, "settings.yml")
SECRET = os.path.join(HOME, "secret")
LOG = os.path.join(HOME, "searxng.log")
# A small set of general engines; the rest of SearXNG's defaults stay off (fewer requests, fewer CAPTCHAs). Not
# wikipedia/wikidata: they need general.contact_url (Wikimedia's User-Agent policy), which a Mac of one user has not.
ENGINES = ["duckduckgo", "brave", "google", "bing", "startpage", "mojeek"]


def say(ko, en):
    return ko if KO else en


def log(message):
    print("SearXNG: " + message, file=sys.stderr, flush=True)


def read_json(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(value, f, indent=1)
    os.replace(tmp, path)


def remove(path):
    try:
        os.remove(path)
    except OSError:
        pass


def alive(pid):
    if not pid:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def version_key(text):
    return tuple(int(p) if p.isdigit() else 0 for p in re.split(r"[.\-]", text))


class Refused(Exception):
    pass


class Stopped(BaseException):
    """Asked to end (SIGTERM, SIGINT, SIGHUP) or the app's process is gone."""


# MARK: Ending with the app -------------------------------------------------------------------------------------------

class Watch:
    """Signals and the app's process: `gone()` is true once either says this helper should end."""

    def __init__(self, parent):
        self.parent = parent
        self.was_child = bool(parent) and os.getppid() == parent
        self.why = None
        for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(s, self._signal)

    def _signal(self, signum, _):
        self.why = self.why or "signal"

    def gone(self):
        if self.why is None and self.parent:
            # The app died: its pid is gone, or this helper was handed to launchd (a pid can come back as another program).
            if not alive(self.parent) or (self.was_child and os.getppid() != self.parent):
                self.why = "parent"
        return self.why is not None


def kill_group(pgid, wait=5.0):
    try:
        os.killpg(pgid, signal.SIGTERM)
    except OSError:
        return
    deadline = time.time() + wait
    while time.time() < deadline:
        try:
            os.killpg(pgid, 0)
        except OSError:
            return
        time.sleep(0.1)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except OSError:
        pass


def step(cmd, watch, timeout, cwd=None, env=None):
    """Runs one install step in its own process group; ends it with this helper. Returns (code, output tail)."""
    with open(os.path.join(HOME, "install.log"), "a") as out:
        out.write("\n$ %s\n" % " ".join(cmd))
        out.flush()
        start = out.tell()
        child = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
        deadline = time.time() + timeout
        try:
            while child.poll() is None:
                if watch.gone():
                    raise Stopped()
                if time.time() > deadline:
                    kill_group(child.pid)
                    child.wait()
                    return 124, say("시간이 초과됐어요: ", "Timed out: ") + " ".join(cmd[:3])
                time.sleep(0.2)
        finally:
            if child.poll() is None:
                kill_group(child.pid)
                child.wait()
    try:
        with open(os.path.join(HOME, "install.log"), "rb") as f:
            f.seek(start)
            tail = f.read().decode(errors="replace")[-600:]
    except OSError:
        tail = ""
    return child.returncode, tail.strip()


# MARK: Settings ------------------------------------------------------------------------------------------------------

def secret():
    """A random secret of this Mac, kept so restarts do not change it (SearXNG refuses to start with its default)."""
    value = (open(SECRET).read().strip() if os.path.exists(SECRET) else "")
    if not re.fullmatch(r"[0-9a-f]{64}", value):
        value = secrets.token_hex(32)
        os.makedirs(HOME, exist_ok=True)
        with open(os.open(SECRET, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
            f.write(value)
    return value


def settings_text():
    engines = "".join("      - %s\n" % e for e in ENGINES)
    return ("# Written by AI Illuminati (searxng_helper.py) each time it starts SearXNG; changes here are replaced.\n"
            "use_default_settings:\n"
            "  engines:\n"
            "    keep_only:\n" + engines +
            "general:\n"
            "  instance_name: \"AI Illuminati\"\n"
            "  enable_metrics: false\n"
            "search:\n"
            "  safe_search: 0\n"
            "  autocomplete: \"\"\n"
            "  formats:\n"
            "    - html\n"
            "    - json\n"
            "server:\n"
            "  port: %d\n"
            "  bind_address: \"127.0.0.1\"\n"
            "  secret_key: \"%s\"\n"
            "  limiter: false\n"
            "  public_instance: false\n"
            "  image_proxy: false\n"
            "  method: \"GET\"\n"
            "valkey:\n"
            "  url: false\n") % (PORT, secret())


def write_settings():
    os.makedirs(HOME, exist_ok=True)
    tmp = SETTINGS + ".tmp"
    with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(settings_text())
    os.replace(tmp, SETTINGS)
    return SETTINGS


def cmd_settings(args):
    return {"settings": write_settings()}


# MARK: Install -------------------------------------------------------------------------------------------------------

def base_python():
    """A Python 3.10+ for the venv (SearXNG's own needs): Homebrew's, else any python3 on the usual paths."""
    given = os.environ.get("SEARXNG_HELPER_PYTHON")
    paths = [given] if given else ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    for path in paths:
        if not os.path.exists(path):
            continue
        try:
            out = subprocess.run([path, "-c", "import sys; print('%d.%d' % sys.version_info[:2])"], capture_output=True, text=True, timeout=20)
        except (OSError, subprocess.TimeoutExpired):
            continue
        if out.returncode == 0 and version_key(out.stdout.strip()) >= (3, 10):
            return path
    return None


def git():
    """git without the Command Line Tools' install dialog: /usr/bin/git only when the tools are there."""
    given = os.environ.get("SEARXNG_HELPER_GIT")
    if given:
        return given
    for path in ("/opt/homebrew/bin/git", "/usr/local/bin/git"):
        if os.path.exists(path):
            return path
    try:
        if subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True, timeout=10).returncode == 0:
            return "/usr/bin/git"
    except (OSError, subprocess.TimeoutExpired):
        pass
    return None


def installing():
    state = read_json(INSTALL) or {}
    return state if state.get("state") == "installing" and alive(state.get("pid")) and state.get("pid") != os.getpid() else None


def cmd_install(args):
    os.makedirs(HOME, exist_ok=True)
    if os.path.exists(READY):
        return {"installed": True}
    if installing():
        raise Refused(say("이미 설치하는 중이에요.", "Already installing."))
    watch = Watch(args.parent)
    since = time.time()

    def progress(name):
        write_json(INSTALL, {"state": "installing", "step": name, "pid": os.getpid(), "since": since})
    progress("start")
    remove(os.path.join(HOME, "install.log"))
    try:
        python, git_ = base_python(), git()
        if not python:
            raise Refused(say("Python 3.10 이상이 없어요. 터미널에서 `brew install python`으로 설치해 주세요.",
                              "No Python 3.10 or newer. Install it in Terminal with `brew install python`."))
        if not git_:
            raise Refused(say("git이 없어요. 터미널에서 `xcode-select --install`로 설치해 주세요.",
                              "git is missing. Install it in Terminal with `xcode-select --install`."))
        # Built in place (a venv cannot move); only .ready makes it count, so a half-made one is never used.
        for path in (SRC, VENV):
            shutil.rmtree(path, ignore_errors=True)
        progress("clone")
        code, tail = step([git_, "clone", "--depth", "1", REPO, SRC], watch, 600)
        if code != 0:
            raise Refused(say("SearXNG를 받지 못했어요: ", "Could not download SearXNG: ") + tail)
        progress("venv")
        code, tail = step([python, "-m", "venv", VENV], watch, 300)
        if code != 0:
            raise Refused(say("venv를 만들지 못했어요: ", "Could not make the venv: ") + tail)
        pip = [os.path.join(VENV, "bin", "python"), "-m", "pip", "install", "-q", "--disable-pip-version-check"]
        progress("pip")
        # SearXNG's own steps (docs.searxng.org, "Install SearXNG & dependencies").
        code, tail = step(pip + ["-U", "pip", "setuptools", "wheel", "pyyaml", "msgspec", "typing-extensions", "pybind11"], watch, 1200)
        if code == 0:
            code, tail = step(pip + ["--use-pep517", "--no-build-isolation", "-e", "."], watch, 1800, cwd=SRC)
        if code != 0:
            raise Refused(say("설치하지 못했어요: ", "Could not install: ") + tail)
        progress("test")
        write_settings()
        env = dict(os.environ, SEARXNG_SETTINGS_PATH=SETTINGS)
        code, tail = step([os.path.join(VENV, "bin", "python"), "-c", "import searx.webapp"], watch, 300, cwd=SRC, env=env)
        if code != 0:
            raise Refused(say("설치한 SearXNG가 자가 시험을 통과하지 못했어요: ", "The installed SearXNG failed its self test: ") + tail)
        rev = subprocess.run([git_, "-C", SRC, "rev-parse", "--short", "HEAD"], capture_output=True, text=True, timeout=20).stdout.strip()
        write_json(READY, {"commit": rev, "python": python, "made": int(time.time()), "seconds": int(time.time() - since)})
        write_json(INSTALL, {"state": "done", "pid": os.getpid(), "since": time.time(), "seconds": int(time.time() - since)})
        return {"installed": True, "commit": rev, "seconds": int(time.time() - since)}
    except Refused as e:
        write_json(INSTALL, {"state": "failed", "error": str(e), "pid": os.getpid(), "since": time.time()})
        raise
    except Stopped:
        # Not a failure: the next search starts again at once.
        write_json(INSTALL, {"state": "stopped", "pid": os.getpid(), "since": time.time()})
        raise


# MARK: Serve ---------------------------------------------------------------------------------------------------------

def answering(timeout=2):
    try:
        with urllib.request.urlopen("http://127.0.0.1:%d/healthz" % PORT, timeout=timeout) as r:
            return r.status == 200
    except (OSError, ValueError):
        return False


def serving():
    info = read_json(RUN) or {}
    return info if alive(info.get("pid")) and info.get("pid") != os.getpid() else None


def tail(path, size=600):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - size))
            return f.read().decode(errors="replace").strip()
    except OSError:
        return ""


def cmd_serve(args):
    watch = Watch(args.parent)
    if not os.path.exists(READY):
        raise Refused(say("SearXNG가 아직 설치되지 않았어요.", "SearXNG is not installed yet."))
    if serving():
        raise Refused(say("SearXNG가 이미 돌고 있어요.", "SearXNG is already running."))
    python = os.path.join(VENV, "bin", "python")
    try:
        works = subprocess.run([python, "-c", "pass"], capture_output=True, timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        works = False
    if not works:
        # Homebrew's Python was updated and took the venv's with it: the next search installs again.
        remove(READY)
        raise Refused(say("SearXNG의 venv가 깨졌어요 (Python이 업데이트됨). 다음 검색 때 다시 설치해요.",
                          "SearXNG's venv broke (Python was updated). It is installed again at the next search."))
    write_settings()
    env = dict(os.environ, SEARXNG_SETTINGS_PATH=SETTINGS, SEARXNG_PORT=str(PORT), SEARXNG_BIND_ADDRESS="127.0.0.1")
    for key in ("SEARXNG_SECRET", "SEARXNG_LIMITER", "SEARXNG_PUBLIC_INSTANCE"):
        env.pop(key, None)
    remove(SERVE)
    if not os.path.exists(USED):
        open(USED, "a").close()
    with open(LOG, "ab") as out:
        child = subprocess.Popen([python, "-m", "searx.webapp"], cwd=SRC, env=env, stdin=subprocess.DEVNULL, stdout=out,
                                 stderr=subprocess.STDOUT, start_new_session=True)
    write_json(RUN, {"pid": os.getpid(), "pgid": child.pid, "port": PORT, "since": time.time()})
    ended, code = "exit", 0
    try:
        while True:
            if watch.gone():
                ended = watch.why
                break
            if child.poll() is not None:
                code = child.returncode or 1
                write_json(SERVE, {"error": say("SearXNG가 멈췄어요: ", "SearXNG stopped: ") + tail(LOG)[-400:], "since": time.time()})
                break
            try:
                idle = time.time() - os.path.getmtime(USED)
            except OSError:
                idle = 0
            if args.idle and idle > args.idle:
                ended = "idle"
                break
            time.sleep(0.5)
    finally:
        kill_group(child.pid)
        child.poll()
        if (read_json(RUN) or {}).get("pid") == os.getpid():
            remove(RUN)
    return {"ended": ended, "code": code}


# MARK: Stop and status -----------------------------------------------------------------------------------------------

def ours(pgid):
    """The group still runs this home's SearXNG (a group id can come back as another program's)."""
    try:
        out = subprocess.run(["/bin/ps", "-axo", "pgid=,command="], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    venvs = (os.path.realpath(VENV), os.path.abspath(VENV))
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0] == str(pgid) and "searx.webapp" in parts[1] and any(v in parts[1] for v in venvs):
            return True
    return False


def cmd_stop(args):
    stopped = []
    for path in (RUN, INSTALL):
        info = read_json(path) or {}
        pid = info.get("pid")
        if pid and pid != os.getpid() and alive(pid) and (path == RUN or info.get("state") == "installing"):
            try:
                os.kill(pid, signal.SIGTERM)
            except OSError:
                continue
            # Done when it has cleaned up (serve removes run.json last, install marks itself stopped) or is gone; an
            # unreaped one still looks alive.
            def working():
                now = read_json(path) or {}
                return alive(pid) and now.get("pid") == pid and (path == RUN or now.get("state") == "installing")
            deadline = time.time() + 10
            while time.time() < deadline and working():
                time.sleep(0.1)
            if working():
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
            stopped.append(os.path.basename(path).split(".")[0])
        if path == RUN and info.get("pgid"):
            if ours(info["pgid"]):
                kill_group(info["pgid"])   # what a killed serve left behind
            remove(RUN)
    return {"stopped": stopped}


def cmd_status(args):
    state = read_json(INSTALL) or {}
    return {"home": HOME, "installed": os.path.exists(READY), "installing": bool(installing()),
            "install": state, "running": bool(serving()), "answering": answering(), "port": PORT}


def main():
    parser = argparse.ArgumentParser(description="SearXNG on this Mac (AI Illuminati)")
    parser.add_argument("--json", action="store_true", help="print the result as JSON")
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("install"); p.add_argument("--parent", type=int, default=0); p.set_defaults(go=cmd_install)
    p = sub.add_parser("serve"); p.add_argument("--parent", type=int, default=0); p.add_argument("--idle", type=float, default=0)
    p.set_defaults(go=cmd_serve)
    p = sub.add_parser("stop"); p.set_defaults(go=cmd_stop)
    p = sub.add_parser("status"); p.set_defaults(go=cmd_status)
    p = sub.add_parser("settings"); p.set_defaults(go=cmd_settings)
    for name in ("install", "serve", "stop", "status", "settings"):
        sub.choices[name].add_argument("--json", action="store_true", dest="json_late", help=argparse.SUPPRESS)
    args = parser.parse_args()
    as_json = args.json or getattr(args, "json_late", False)
    try:
        result = args.go(args)
    except Refused as e:
        if args.command == "serve":
            write_json(SERVE, {"error": str(e), "since": time.time()})
        if as_json:
            print(json.dumps({"error": str(e)}, ensure_ascii=False), flush=True)
        log(str(e))
        return 2
    except Stopped:
        return 1
    print(json.dumps(result, ensure_ascii=False) if as_json else json.dumps(result, ensure_ascii=False, indent=1), flush=True)
    return result.get("code", 0) if isinstance(result, dict) else 0


if __name__ == "__main__":
    sys.exit(main())
