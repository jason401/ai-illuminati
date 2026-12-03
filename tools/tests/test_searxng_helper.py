"""searxng_helper.py (app/resources) in temporary homes: git, the base python, the venv's python and SearXNG itself are
fakes, so nothing real is installed or started (no network, no real home, never port 8888)."""
import importlib.util, json, os, pathlib, re, signal, socket, stat, subprocess, sys, tempfile, time, unittest
import urllib.request

HELPER = pathlib.Path(__file__).parents[2] / "app/resources/searxng_helper.py"
PY = sys.executable

# git clone --depth 1 REPO DEST: a source folder; "git-fail" fails, "git-slow" hangs (a stop or the app's end comes).
FAKE_GIT = '''#!/bin/sh
echo "git $*" >> "$ROOT/steps.log"
[ -e "$ROOT/git-fail" ] && { echo "fatal: unable to access the repository" >&2; exit 128; }
if [ -e "$ROOT/git-slow" ]; then echo $$ > "$ROOT/git.pid"; exec sleep 60; fi
case "$1" in clone) for last; do :; done; mkdir -p "$last/searx"; exit 0;; -C) echo abc1234; exit 0;; esac
'''
# The base python: says 3.12, and its venv's python is the fake below.
FAKE_BASE = '''#!/bin/sh
case "$*" in
  "-c import sys"*) echo 3.12; exit 0;;
  "-m venv "*) echo "venv $3" >> "$ROOT/steps.log"; mkdir -p "$3/bin"; cp "$ROOT/venv_python" "$3/bin/python"; exit 0;;
esac
exit 1
'''
# The venv's python: pip and the self test succeed; `-m searx.webapp` is a small server with /healthz.
FAKE_VENV = '''#!/bin/sh
case "$*" in
  "-m pip "*) a="$*"; echo "pip ${a#-m pip install -q --disable-pip-version-check }" >> "$ROOT/steps.log"; exit 0;;
  "-c import searx.webapp") echo "test $SEARXNG_SETTINGS_PATH" >> "$ROOT/steps.log"; exit 0;;
  "-c pass") exit 0;;
  "-m searx.webapp") exec "$FAKE_PY" "$ROOT/fake_searxng.py" "$0" -m searx.webapp;;   # ps shows what a real one shows
esac
exit 1
'''
FAKE_SEARXNG = '''import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
root = os.environ["ROOT"]
with open(os.path.join(root, "searxng.json"), "w") as f:
    json.dump({"pid": os.getpid(), "pgid": os.getpgid(0), "cwd": os.getcwd(), "env": {k: v for k, v in os.environ.items() if k.startswith("SEARXNG_")}}, f)
if os.path.exists(os.path.join(root, "crash")):
    print("Traceback: engine failed to load", file=sys.stderr); sys.exit(3)
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        body = b"OK"
        self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
HTTPServer((os.environ["SEARXNG_BIND_ADDRESS"], int(os.environ["SEARXNG_PORT"])), H).serve_forever()
'''


try:
    PS_RUNS = subprocess.run(["/bin/ps", "-p", str(os.getpid())], capture_output=True, timeout=10).returncode == 0
except OSError:
    PS_RUNS = False


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    return 18888 if port == 8888 else port


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def wait(until, seconds=8.0):
    end = time.time() + seconds
    while time.time() < end:
        if until():
            return True
        time.sleep(0.05)
    return False


class SearXNGHelper(unittest.TestCase):
    def setUp(self):
        self.root = pathlib.Path(tempfile.mkdtemp(prefix="searxng-test-"))
        self.home = self.root / "home" / ".ai-illuminati" / "searxng"
        self.port = free_port()
        for name, text in (("git", FAKE_GIT), ("python3", FAKE_BASE), ("venv_python", FAKE_VENV), ("fake_searxng.py", FAKE_SEARXNG)):
            path = self.root / name
            path.write_text(text)
            path.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("SEARXNG_")}
        self.env.update(ROOT=str(self.root), FAKE_PY=PY, AI_ILLUMINATI_LANG="en", AI_ILLUMINATI_TEST_HOME=str(self.root / "home"),
                        SEARXNG_HELPER_GIT=str(self.root / "git"), SEARXNG_HELPER_PYTHON=str(self.root / "python3"),
                        SEARXNG_HELPER_PORT=str(self.port), SEARXNG_HELPER_REPO="https://example.invalid/searxng")
        self.children = []

    def tearDown(self):
        subprocess.run([PY, str(HELPER), "stop"], env=self.env, capture_output=True, timeout=30)
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.wait()
            for pipe in (child.stdout, child.stderr):
                if pipe:
                    pipe.close()
        info = self.read("searxng.json")
        if info and alive(info["pid"]):
            os.kill(info["pid"], signal.SIGKILL)

    def helper(self, *args, timeout=60):
        out = subprocess.run([PY, str(HELPER)] + list(args) + ["--json"], env=self.env, capture_output=True, text=True, timeout=timeout)
        lines = [l for l in out.stdout.splitlines() if l.startswith("{")]
        return out.returncode, (json.loads(lines[-1]) if lines else None), out.stderr

    def start(self, *args):
        child = subprocess.Popen([PY, str(HELPER)] + list(args) + ["--json"], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.children.append(child)
        return child

    def parent(self):
        """Stands in for the app's process: killing (and reaping) it is the app dying."""
        child = subprocess.Popen(["/bin/sleep", "600"])
        self.children.append(child)
        return child

    def read(self, name, base=None):
        try:
            return json.loads(((base or self.root) / name).read_text())
        except (OSError, ValueError):
            return None

    def steps(self):
        try:
            return (self.root / "steps.log").read_text().splitlines()
        except OSError:
            return []

    def answering(self):
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d/healthz" % self.port, timeout=1) as r:
                return r.status == 200
        except OSError:
            return False

    def install(self):
        code, result, err = self.helper("install")
        self.assertEqual(code, 0, err)
        return result

    # MARK: Home and settings

    def test_home_is_the_apps_or_the_tests(self):
        spec = importlib.util.spec_from_file_location("searxng_helper_home", HELPER)
        saved = {k: os.environ.get(k) for k in ("SEARXNG_HELPER_HOME", "AI_ILLUMINATI_TEST_HOME")}
        try:
            os.environ.pop("SEARXNG_HELPER_HOME", None)
            os.environ["AI_ILLUMINATI_TEST_HOME"] = str(self.root / "t")
            module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
            self.assertEqual(module.HOME, str(self.root / "t/.ai-illuminati/searxng"), "a test's home, never the real one")
            os.environ["SEARXNG_HELPER_HOME"] = str(self.root / "app")
            module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
            self.assertEqual(module.HOME, str(self.root / "app"), "the app names its home (AccountStore.home)")
        finally:
            for k, v in saved.items():
                os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)
        code, result, _ = self.helper("status")
        self.assertEqual((code, result["home"], result["installed"], result["running"]), (0, str(self.home), False, False))

    def test_settings_local_only_json_and_a_random_secret(self):
        code, result, err = self.helper("settings")
        self.assertEqual(code, 0, err)
        path = pathlib.Path(result["settings"])
        text = path.read_text()
        self.assertEqual(path.parent, self.home)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600, "the secret is not for other users")
        self.assertIn('bind_address: "127.0.0.1"', text)
        self.assertIn("port: %d" % self.port, text)
        self.assertRegex(text, r"formats:\n    - html\n    - json\n")
        self.assertIn("limiter: false", text)
        self.assertIn("public_instance: false", text)
        self.assertIn("url: false", text)
        secret = re.search(r'secret_key: "([0-9a-f]+)"', text).group(1)
        self.assertEqual(len(secret), 64)
        self.assertNotIn("ultrasecretkey", text)
        engines = re.findall(r"^      - (\w+)$", text, re.M)
        self.assertTrue(3 <= len(engines) <= 8 and "duckduckgo" in engines, engines)
        self.helper("settings")
        self.assertIn(secret, path.read_text(), "the secret stays across restarts")
        other = dict(self.env, AI_ILLUMINATI_TEST_HOME=str(self.root / "other"))
        subprocess.run([PY, str(HELPER), "settings"], env=other, capture_output=True, timeout=30)
        self.assertNotIn(secret, (self.root / "other/.ai-illuminati/searxng/settings.yml").read_text(), "each Mac gets its own secret")

    # MARK: Install

    def test_install_from_the_official_repository_into_its_venv(self):
        result = self.install()
        self.assertEqual((result["installed"], result["commit"]), (True, "abc1234"))
        venv = str(self.home / "venv")
        self.assertEqual(self.steps(), [
            "git clone --depth 1 https://example.invalid/searxng %s" % (self.home / "src"),
            "venv " + venv,
            "pip -U pip setuptools wheel pyyaml msgspec typing-extensions pybind11",
            "pip --use-pep517 --no-build-isolation -e .",
            "test " + str(self.home / "settings.yml"),
            "git -C %s rev-parse --short HEAD" % (self.home / "src"),
        ])
        self.assertTrue((self.home / ".ready").exists())
        self.assertEqual(self.read("install.json", self.home)["state"], "done")
        self.assertEqual(self.helper("install")[1], {"installed": True}, "installed once")
        self.assertEqual(len(self.steps()), 6)

    def test_a_failed_install_says_why_and_is_not_ready(self):
        (self.root / "git-fail").touch()
        code, result, _ = self.helper("install")
        self.assertEqual(code, 2)
        self.assertIn("unable to access", result["error"])
        state = self.read("install.json", self.home)
        self.assertEqual(state["state"], "failed")
        self.assertIn("Could not download SearXNG", state["error"])
        self.assertFalse((self.home / ".ready").exists())

    def test_install_ends_with_the_app_and_with_stop(self):
        (self.root / "git-slow").touch()
        app = self.parent()
        install = self.start("install", "--parent", str(app.pid))
        self.assertTrue(wait(lambda: (self.root / "git.pid").exists()))
        git = int((self.root / "git.pid").read_text())
        self.assertTrue(alive(git))
        self.assertEqual(self.read("install.json", self.home)["state"], "installing")
        app.kill(); app.wait()
        self.assertTrue(wait(lambda: install.poll() is not None), "the install ends when the app's process is gone")
        self.assertTrue(wait(lambda: not alive(git)), "and so does its git (its process group)")
        self.assertEqual(self.read("install.json", self.home)["state"], "stopped", "a stop is not a failure: the next search tries again")
        self.assertFalse((self.home / ".ready").exists())

        (self.root / "git.pid").unlink()
        install = self.start("install")
        self.assertTrue(wait(lambda: (self.root / "git.pid").exists()))
        git = int((self.root / "git.pid").read_text())
        code, result, _ = self.helper("stop")
        self.assertEqual((code, result["stopped"]), (0, ["install"]))
        self.assertTrue(wait(lambda: install.poll() is not None and not alive(git)), "stop ends an install of this home")

    # MARK: Serve

    def test_serve_runs_searxng_on_127_0_0_1_until_stopped(self):
        self.install()
        serve = self.start("serve", "--idle", "900")
        self.assertTrue(wait(self.answering), "SearXNG answers on the port")
        info = self.read("searxng.json")
        self.assertEqual(info["env"]["SEARXNG_SETTINGS_PATH"], str(self.home / "settings.yml"))
        self.assertEqual((info["env"]["SEARXNG_BIND_ADDRESS"], info["env"]["SEARXNG_PORT"]), ("127.0.0.1", str(self.port)))
        self.assertEqual(info["cwd"], os.path.realpath(self.home / "src"))
        run = self.read("run.json", self.home)
        self.assertEqual((run["pid"], run["pgid"]), (serve.pid, info["pgid"]), "SearXNG runs in its own process group")
        self.assertNotEqual(info["pgid"], os.getpgid(0))
        code, result, _ = self.helper("status")
        self.assertEqual((result["installed"], result["running"], result["answering"]), (True, True, True))
        self.assertEqual(self.helper("serve")[0], 2, "a second serve is refused")
        code, result, _ = self.helper("stop")
        self.assertEqual(result["stopped"], ["run"])
        self.assertTrue(wait(lambda: serve.poll() is not None and not alive(info["pid"])), "stop ends serve and SearXNG")
        self.assertFalse((self.home / "run.json").exists())
        self.assertFalse(self.answering())

    @unittest.skipUnless(PS_RUNS, "/bin/ps cannot run here (a sandbox)")
    def test_stop_ends_what_a_killed_serve_left(self):
        self.install()
        serve = self.start("serve", "--idle", "900")
        self.assertTrue(wait(self.answering))
        searxng = self.read("searxng.json")["pid"]
        serve.kill(); serve.wait()
        self.assertTrue(alive(searxng))
        code, result, _ = self.helper("stop")
        self.assertTrue(code == 0 and wait(lambda: not alive(searxng)), "its own group still running SearXNG is ended")
        self.assertFalse((self.home / "run.json").exists())

    def test_serve_ends_with_the_app(self):
        self.install()
        app = self.parent()
        serve = self.start("serve", "--parent", str(app.pid), "--idle", "900")
        self.assertTrue(wait(self.answering))
        searxng = self.read("searxng.json")["pid"]
        app.kill(); app.wait()
        self.assertTrue(wait(lambda: serve.poll() is not None and not alive(searxng)), "the app died: SearXNG ends too")
        self.assertFalse((self.home / "run.json").exists())
        self.assertEqual(json.loads(serve.stdout.read().splitlines()[-1])["ended"], "parent")

    def test_serve_stops_when_idle(self):
        self.install()
        serve = self.start("serve", "--idle", "2")
        self.assertTrue(wait(self.answering))
        searxng = self.read("searxng.json")["pid"]
        old = time.time() - 60
        os.utime(self.home / "used", (old, old))
        self.assertTrue(wait(lambda: serve.poll() is not None and not alive(searxng)), "no search for --idle seconds: it stops")
        self.assertEqual(json.loads(serve.stdout.read().splitlines()[-1])["ended"], "idle")

    def test_serve_says_why_searxng_stopped(self):
        self.install()
        (self.root / "crash").touch()
        serve = self.start("serve", "--idle", "900")
        self.assertTrue(wait(lambda: serve.poll() is not None))
        self.assertIn("engine failed to load", self.read("serve.json", self.home)["error"])
        self.assertFalse((self.home / "run.json").exists())

    def test_a_broken_venv_is_installed_again(self):
        self.install()
        (self.home / "venv/bin/python").unlink()   # Homebrew's Python was updated under it
        code, result, _ = self.helper("serve")
        self.assertEqual(code, 2)
        self.assertIn("installed again", result["error"])
        self.assertFalse((self.home / ".ready").exists(), "the next search installs again")
        self.assertIn("venv", self.read("serve.json", self.home)["error"])

    def test_serve_needs_an_install(self):
        code, result, _ = self.helper("serve")
        self.assertEqual(code, 2)
        self.assertIn("not installed", result["error"])


if __name__ == "__main__":
    unittest.main(verbosity=1)
