"""mlx_cluster.py (app/resources) with two pretend Macs in temporary homes: ssh, ping, ifconfig, networksetup, the venv's
python, mlx.launch and hf are fakes, so nothing real runs (no MLX, no network, no real home, no real ranks)."""
import importlib.util, json, os, pathlib, signal, socket, subprocess, sys, tempfile, textwrap, threading, time, unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

HELPER = pathlib.Path(__file__).parents[2] / "app/resources/mlx_cluster.py"
PY = sys.executable

FAKE_SSH = r'''#!/bin/sh
# ssh [-o X]... [-tt] host command: runs the command "on the other Mac" (its own HOME), or fails when it is down.
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -t|-tt|-T) shift;; *) break;; esac; done
host="$1"; shift
echo "$host $*" >> "$ROOT/ssh.log"
[ -e "$ROOT/ssh-down" ] && { echo "ssh: connect to host $host: Operation timed out" >&2; exit 255; }
# prep-slow: the other Mac is ready but the answer takes long (a stop arrives meanwhile).
case "$*" in *" prep "*) if [ -e "$ROOT/prep-slow" ]; then
  env -u MLX_CLUSTER_HOME -u HF_HUB_CACHE HOME="$ROOT/peer" /bin/sh -c "$*"; sleep 20; exit 0; fi;; esac
# ssh-detached: like a real ssh, ending this process does not end the command on the other Mac.
if [ -e "$ROOT/ssh-detached" ]; then env -u MLX_CLUSTER_HOME -u HF_HUB_CACHE HOME="$ROOT/peer" /bin/sh -c "$*"; exit $?; fi
exec env -u MLX_CLUSTER_HOME -u HF_HUB_CACHE HOME="$ROOT/peer" /bin/sh -c "$*"
'''
FAKE_PING = '''#!/bin/sh
[ -e "$ROOT/ping-down" ] && exit 2
echo "64 bytes from $5: icmp_seq=0 ttl=64 time=0.42 ms"
'''
FAKE_NETWORKSETUP = '''#!/bin/sh
printf 'Hardware Port: Thunderbolt Bridge\\nDevice: bridge0\\n\\nHardware Port: Thunderbolt 1\\nDevice: en9\\n'
'''
FAKE_IFCONFIG = '''#!/bin/sh
if [ "$1" = "-a" ]; then [ -e "$ROOT/cable" ] && echo "	inet 10.77.0.1 netmask 0xffffff00 broadcast 10.77.0.255"; exit 0; fi
[ -e "$ROOT/cable" ] && echo "	status: active" || echo "	status: inactive"
'''
# The venv's python: stays a shell process whose command line looks like a real server's, so release finds it.
FAKE_PYTHON = '''#!/bin/bash
port=8080; while [ $# -gt 0 ]; do [ "$1" = "--port" ] && port="$2"; shift; done
if [ "${MLX_RANK:-0}" = "0" ]; then
  "$FAKE_PY" "$ROOT/fake_server.py" "$port" &
else
  sleep 600 &
fi
child=$!
trap 'kill $child 2>/dev/null; exit 0' TERM INT HUP
wait $child
'''
FAKE_SERVER = '''import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        body = json.dumps({"data": [{"id": "fake/model"}]}).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
'''
# mlx.launch: each host of the hostfile runs the command, here or through ssh, with MLX_RANK; ends with the first.
FAKE_LAUNCH = '''import json, os, shlex, signal, subprocess, sys
args = sys.argv[1:]
hostfile = json.load(open(args[args.index("--hostfile") + 1]))
command = args[args.index("--") + 1:]
children = []
for rank, host in enumerate(hostfile["hosts"]):
    if host["ssh"] == "127.0.0.1":
        children.append(subprocess.Popen(command, env=dict(os.environ, MLX_RANK=str(rank))))
    else:
        script = "export MLX_RANK=%d; %s" % (rank, " ".join(shlex.quote(c) for c in command))
        children.append(subprocess.Popen([os.environ["MLX_CLUSTER_SSH"], "-tt", host["ssh"], script], stdin=subprocess.DEVNULL))
def end(*_):
    for c in children: c.terminate()
    sys.exit(0)
signal.signal(signal.SIGTERM, end)
while all(c.poll() is None for c in children):
    signal.pause() if False else __import__("time").sleep(0.2)
end()
'''
FAKE_HF = '''import os, sys
args = sys.argv[1:]
hub = args[args.index("--cache-dir") + 1] if "--cache-dir" in args else os.environ["HF_HUB_CACHE"]
if args[:2] == ["cache", "rm"]:
    import shutil; shutil.rmtree(os.path.join(hub, "models--" + args[2][len("model/"):].replace("/", "--")), ignore_errors=True); sys.exit(0)
repo = args[1]
root = os.environ["ROOT"]
if os.path.exists(os.path.join(root, "hf-fails")): sys.stderr.write("404 not found"); sys.exit(1)
base = os.path.join(hub, "models--" + repo.replace("/", "--"))
os.makedirs(os.path.join(base, "blobs"), exist_ok=True); os.makedirs(os.path.join(base, "snapshots", "abc"), exist_ok=True)
if os.path.exists(os.path.join(root, "hf-noisy")): sys.stderr.write("warning: slow link\\n" * 20000)   # ~400 KB, more than a pipe holds
if os.path.exists(os.path.join(root, "hf-partial")):   # stopped between two files: the config is there, the weights not
    open(os.path.join(base, "snapshots", "abc", "config.json"), "w").write("{}"); sys.exit(1)
if os.path.exists(os.path.join(root, "hf-slow")) and "/peer/" in hub:
    open(os.path.join(base, "snapshots", "abc", "config.json"), "w").write("{}"); __import__("time").sleep(60)
open(os.path.join(base, "blobs", "w"), "wb").write(b"x" * 1000)
os.symlink("../../blobs/w", os.path.join(base, "snapshots", "abc", "model.safetensors"))
open(os.path.join(base, "snapshots", "abc", "config.json"), "w").write("{}")
'''


class Api(BaseHTTPRequestHandler):
    """PyPI and the Hugging Face API."""
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path.startswith("/pypi/"):
            body = {"info": {"version": {"mlx": "9.0.0", "mlx-lm": "9.0.1"}[self.path.split("/")[2]]}}
        elif self.path.startswith("/api/models/fake/"):
            body = {"siblings": [{"rfilename": "model.safetensors", "size": 1000}, {"rfilename": "config.json", "size": 2}]}
        else:
            self.send_response(404); self.end_headers(); return
        data = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0)); return s.getsockname()[1]


class ClusterTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.api = HTTPServer(("127.0.0.1", 0), Api)
        threading.Thread(target=cls.api.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.api.shutdown()

    def setUp(self):
        # Short and under /tmp: a fake server's path stays readable in ps.
        self.tmp = tempfile.TemporaryDirectory(dir="/tmp", prefix="mlxc-")
        self.root = pathlib.Path(self.tmp.name)
        bin_ = self.root / "bin"; bin_.mkdir()
        for name, text in {"ssh": FAKE_SSH, "ping": FAKE_PING, "networksetup": FAKE_NETWORKSETUP, "ifconfig": FAKE_IFCONFIG}.items():
            (bin_ / name).write_text(text); (bin_ / name).chmod(0o755)
        (self.root / "fake_server.py").write_text(FAKE_SERVER)
        for side in ("here", "peer"):
            self.venv(side, "venv-9.0.0-9.0.1", ("9.0.0", "9.0.1"))
        port = self.api.server_address[1]
        self.env = dict(os.environ, ROOT=str(self.root), HOME=str(self.root / "here"), HF_HUB_CACHE=str(self.root / "here/.cache/huggingface/hub"),
                        MLX_CLUSTER_SSH=str(bin_ / "ssh"), MLX_CLUSTER_PING=str(bin_ / "ping"), MLX_CLUSTER_IFCONFIG=str(bin_ / "ifconfig"),
                        MLX_CLUSTER_NETWORKSETUP=str(bin_ / "networksetup"), MLX_CLUSTER_PYPI="http://127.0.0.1:%d/pypi" % port,
                        MLX_CLUSTER_HF_API="http://127.0.0.1:%d/api" % port, FAKE_PY=PY, AI_ILLUMINATI_LANG="en",
                        MLX_CLUSTER_RESERVE_GB="0")   # the memory check must not depend on what this Mac has free
        self.env.pop("MLX_CLUSTER_HOME", None)
        self.serves = []

    def tearDown(self):
        for p in self.serves:
            if p.poll() is None:
                p.kill()
        for side in ("here", "peer"):   # nothing of a test is left running
            subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / side / ".ai-illuminati")], capture_output=True)
        subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / "fake_server.py")], capture_output=True)
        self.tmp.cleanup()

    def venv(self, side, name, versions):
        v = self.root / side / ".ai-illuminati/mlx" / name / "bin"
        v.mkdir(parents=True)
        (v.parent / ".ready").write_text(json.dumps({"mlx": versions[0], "mlx_lm": versions[1]}))
        (v / "python").write_text(FAKE_PYTHON); (v / "python").chmod(0o755)
        for name, text in {"mlx.launch": FAKE_LAUNCH, "hf": FAKE_HF}.items():
            (v / name).write_text("#!%s\n%s" % (PY, text)); (v / name).chmod(0o755)

    def mlx(self, *args, timeout=60):
        out = subprocess.run([PY, str(HELPER), *args, "--json"], env=self.env, capture_output=True, text=True, timeout=timeout)
        lines = [json.loads(l) for l in out.stdout.splitlines() if l.startswith("{")]
        return out.returncode, lines, out.stderr

    def mark(self, name, on=True):
        path = self.root / name
        path.touch() if on else path.unlink(missing_ok=True)

    def connect(self):
        self.mark("cable")
        code, _, err = self.mlx("config", "--peer", "mbp", "--my-ip", "10.77.0.1", "--peer-ip", "10.77.0.2")
        self.assertEqual(code, 0, err)

    def peer_file(self, name):
        return self.root / "peer/.ai-illuminati/mlx" / name

    def serve(self, *args):
        port = free_port()
        p = subprocess.Popen([PY, str(HELPER), "serve", "--port", str(port), *args], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.serves.append(p)
        for _ in range(100):
            try:
                urllib.request.urlopen("http://127.0.0.1:%d/v1/models" % port, timeout=1).read()
                return p, port
            except OSError:
                if p.poll() is not None:
                    self.fail("serve ended: " + p.stderr.read())
                time.sleep(0.1)
        self.fail("serve did not answer")

    def answers(self, port):
        try:
            urllib.request.urlopen("http://127.0.0.1:%d/v1/models" % port, timeout=1).read()
            return True
        except OSError:
            return False

    def ranks(self, side):
        out = subprocess.run(["/usr/bin/pgrep", "-lf", "mlx_lm"], capture_output=True, text=True).stdout
        return [l for l in out.splitlines() if str(self.root / side / ".ai-illuminati/mlx") in l and "-m mlx_lm server" in l and "mlx.launch" not in l]

    def pull(self, repo="fake/model", *extra):
        code, lines, err = self.mlx("pull", repo, *extra)
        self.assertEqual(code, 0, err)
        return lines[-1]

    # MARK: link and settings

    def test_link_stages(self):
        _, lines, _ = self.mlx("status")
        self.assertEqual(lines[-1]["link"]["stage"], 0)
        self.assertIn("settings", lines[-1]["link"]["why"])
        self.connect()
        _, lines, _ = self.mlx("status")   # without --deep: no ssh, cheap enough to poll
        link = lines[-1]["link"]
        self.assertEqual((link["stage"], link["cable"], link["ip_set"], link["rtt_ms"], link["ssh"]), (2, True, True, 0.42, None))
        _, lines, _ = self.mlx("status", "--deep")
        link = lines[-1]["link"]
        self.assertEqual((link["stage"], link["common"], link["why"]), (4, "venv-9.0.0-9.0.1", None))
        self.assertEqual(link["remote"]["venvs"][0]["mlx"], "9.0.0")
        self.mark("ssh-down")
        _, lines, _ = self.mlx("status", "--deep")
        self.assertEqual(lines[-1]["link"]["stage"], 2)
        self.assertIn("ssh", lines[-1]["link"]["why"])
        self.mark("ssh-down", False); self.mark("ping-down")
        _, lines, _ = self.mlx("status", "--deep")
        self.assertEqual(lines[-1]["link"]["stage"], 1)
        self.mark("ping-down", False); self.mark("cable", False)
        _, lines, _ = self.mlx("status", "--deep")
        self.assertEqual(lines[-1]["link"]["stage"], 0)
        self.assertIn("cable", lines[-1]["link"]["why"])

    def test_versions_must_match(self):
        self.connect()
        import shutil
        shutil.rmtree(self.peer_file("venv-9.0.0-9.0.1"))
        self.venv("peer", "venv-8.0.0-8.0.0", ("8.0.0", "8.0.0"))
        _, lines, _ = self.mlx("status", "--deep")
        self.assertEqual((lines[-1]["link"]["stage"], lines[-1]["link"]["common"]), (3, None))
        self.assertIn("Update MLX", lines[-1]["link"]["why"])
        # The newest venv both Macs have is the one two-Mac mode uses.
        self.venv("here", "venv-8.0.0-8.0.0", ("8.0.0", "8.0.0"))
        _, lines, _ = self.mlx("status", "--deep")
        self.assertEqual((lines[-1]["link"]["stage"], lines[-1]["link"]["common"]), (4, "venv-8.0.0-8.0.0"))

    def test_config_checks_values(self):
        code, lines, _ = self.mlx("config", "--my-ip", "10.77.0")
        self.assertEqual(code, 2)
        self.assertIn("Not an IP", lines[-1]["error"])
        code, lines, _ = self.mlx("config", "--peer", "mbp; rm -rf ~")
        self.assertEqual(code, 2)
        code, lines, _ = self.mlx("config", "--peer", "me@mbp", "--peer-ip", "10.77.0.2")
        self.assertEqual((code, lines[-1]["peer"]), (0, "me@mbp"))
        code, lines, _ = self.mlx("config", "--peer", "")
        self.assertNotIn("peer", lines[-1])

    # MARK: update

    def test_update_when_current_and_other_mac_away(self):
        self.connect()
        self.mark("ssh-down")
        code, lines, err = self.mlx("update")
        self.assertEqual(code, 0, err)
        result = lines[-1]
        self.assertEqual(result["here"], "venv-9.0.0-9.0.1")
        self.assertIn("cannot be reached", result["peer_error"])   # this Mac updated, the other one later
        self.mark("ssh-down", False)
        code, lines, _ = self.mlx("update")
        self.assertEqual((lines[-1]["peer"], lines[-1]["peer_error"]), ("venv-9.0.0-9.0.1", None))
        self.assertTrue(any(l.get("side") == "peer" and l.get("step") == "ready" for l in lines))

    def test_prune_keeps_two_newest(self):
        for version in ("7.0.0", "8.0.0"):
            self.venv("here", "venv-%s-1" % version, (version, "1"))
        spec = importlib.util.spec_from_file_location("mlx_cluster_prune", HELPER)
        os.environ["MLX_CLUSTER_HOME"] = str(self.root / "here/.ai-illuminati/mlx")
        try:
            module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
            module.prune()
            self.assertEqual([v["name"] for v in module.venvs()], ["venv-9.0.0-9.0.1", "venv-8.0.0-1"])
        finally:
            del os.environ["MLX_CLUSTER_HOME"]

    # MARK: models

    def test_pull_list_and_delete_on_both_macs(self):
        self.connect()
        result = self.pull("fake/model", "--pair")
        self.assertEqual((result["here"], result["peer"]), ("ok", "ok"))
        _, lines, _ = self.mlx("models")
        self.assertEqual(lines[-1]["models"], [{"repo": "fake/model", "gb": 0.0, "complete": True}])
        self.assertTrue((self.root / "peer/.cache/huggingface/hub/models--fake--model/snapshots/abc/config.json").exists())
        code, lines, _ = self.mlx("rm", "fake/model", "--pair")
        self.assertEqual((lines[-1]["here"], lines[-1]["peer"]), (True, True))
        self.assertFalse((self.root / "peer/.cache/huggingface/hub/models--fake--model").exists())
        self.assertEqual(self.mlx("models")[1][-1]["models"], [])

    def test_pull_failures(self):
        code, lines, _ = self.mlx("pull", "nobody/missing")
        self.assertIn("Could not find", lines[-1]["here_error"])
        self.mark("hf-fails")
        code, lines, _ = self.mlx("pull", "fake/model")
        self.assertIn("404", lines[-1]["here_error"])
        import shutil
        shutil.rmtree(self.root / "here/.ai-illuminati/mlx/venv-9.0.0-9.0.1")
        code, lines, _ = self.mlx("pull", "fake/model")
        self.assertIn("Install MLX", lines[-1]["here_error"])

    # MARK: serving

    def test_serve_one_mac_and_stop(self):
        code, lines, _ = self.mlx("serve", "--model", "fake/model")
        self.assertEqual(code, 2)
        self.assertIn("not on this Mac", lines[-1]["error"])
        self.pull()
        p, port = self.serve("--model", "fake/model")
        self.assertEqual(len(self.ranks("here")), 1)
        _, lines, _ = self.mlx("status")
        self.assertEqual(lines[-1]["here"]["running"]["model"], "fake/model")
        code, lines, _ = self.mlx("serve", "--model", "fake/model")   # one at a time
        self.assertIn("already running", lines[-1]["error"])
        code, lines, _ = self.mlx("rm", "fake/model")
        self.assertIn("stop it first", lines[-1]["here_error"])
        self.assertEqual(self.mlx("stop")[1][-1], {"stopped": True})
        self.assertEqual(p.wait(timeout=20), 0)
        self.assertFalse(self.answers(port))
        self.assertEqual(self.ranks("here"), [])
        self.assertFalse((self.root / "here/.ai-illuminati/mlx/run.json").exists())

    def test_two_macs_serve_and_stop(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair", "--pipeline")
        self.assertEqual(len(self.ranks("here")), 1)
        for _ in range(50):
            if self.ranks("peer"): break
            time.sleep(0.1)
        self.assertEqual(len(self.ranks("peer")), 1)
        self.assertIn("--pipeline", self.ranks("peer")[0])
        busy = json.loads(self.peer_file("busy.json").read_text())
        self.assertEqual(busy["model"], "fake/model")
        hostfile = json.loads((self.root / "here/.ai-illuminati/mlx/hostfile.json").read_text())
        self.assertEqual(hostfile["hosts"], [{"ssh": "127.0.0.1", "ips": ["10.77.0.1"]}, {"ssh": "mbp", "ips": ["10.77.0.2"]}])
        _, lines, _ = self.mlx("status")
        self.assertEqual(lines[-1]["link"]["stage"], 5)
        # The menu's line for the other Mac: its memory and the rank's part of it, over ssh.
        code, lines, err = self.mlx("peer-usage")
        self.assertEqual(code, 0, err)
        usage = lines[-1]
        self.assertGreater(usage["model_gb"], 0)
        self.assertGreaterEqual(usage["used_gb"], usage["model_gb"])
        self.assertGreater(usage["total_gb"], 0)
        self.assertIn(usage["pressure"], (1, 2, 4))
        # The other Mac will not serve on its own meanwhile.
        peer_env = dict(self.env, HOME=str(self.root / "peer"), HF_HUB_CACHE=str(self.root / "peer/.cache/huggingface/hub"))
        out = subprocess.run([PY, str(HELPER), "serve", "--model", "fake/model", "--json"], env=peer_env, capture_output=True, text=True)
        self.assertIn("using this Mac", out.stdout)
        self.mlx("stop")
        p.wait(timeout=30)
        self.assertEqual((self.ranks("here"), self.ranks("peer")), ([], []))
        self.assertFalse(self.peer_file("busy.json").exists())
        self.assertFalse(self.answers(port))

    def test_two_macs_need_the_model_on_both(self):
        self.connect()
        self.pull()
        code, lines, _ = self.mlx("serve", "--model", "fake/model", "--pair")
        self.assertEqual(code, 2)
        self.assertIn("must be on both", lines[-1]["error"])
        self.assertFalse(self.peer_file("busy.json").exists())

    def test_two_macs_refused_without_link(self):
        self.connect()
        self.pull("fake/model", "--pair")
        self.mark("ping-down")
        code, lines, _ = self.mlx("serve", "--model", "fake/model", "--pair")
        self.assertIn("does not answer over the cable", lines[-1]["error"])
        self.assertEqual(self.ranks("peer"), [])

    def test_cable_pulled_cleans_both_macs(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        self.mark("ping-down")   # cable out: Tailscale ssh still reaches the other Mac
        self.assertEqual(p.wait(timeout=30), 3)
        self.assertIn("stopped answering over Thunderbolt", p.stderr.read())
        self.assertEqual((self.ranks("here"), self.ranks("peer")), ([], []))
        self.assertFalse(self.peer_file("busy.json").exists())

    def test_rank_dies_ends_the_run(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        for _ in range(50):
            if self.ranks("peer"): break
            time.sleep(0.1)
        subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / "peer/.ai-illuminati")])
        self.assertNotEqual(p.wait(timeout=30), 0)
        self.assertEqual(self.ranks("here"), [])
        self.assertFalse(self.peer_file("busy.json").exists())

    def test_crashed_serve_cleaned_at_start_and_later(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        for _ in range(50):
            if self.ranks("peer"): break
            time.sleep(0.1)
        p.kill(); p.wait()                 # the helper is gone without cleaning (the app was force quit)
        self.mark("ssh-down")              # and the other Mac is away for now
        self.assertEqual(self.mlx("cleanup")[1][-1], {"cleaned": True})
        self.assertEqual(self.ranks("here"), [])
        self.assertTrue((self.root / "here/.ai-illuminati/mlx/pending.json").exists())
        self.mark("ssh-down", False)
        self.mlx("cleanup")                # the next time it is tried again
        self.assertFalse((self.root / "here/.ai-illuminati/mlx/pending.json").exists())
        self.assertEqual(self.ranks("peer"), [])
        self.assertFalse(self.peer_file("busy.json").exists())

    def peer_env(self):
        return dict(self.env, HOME=str(self.root / "peer"), HF_HUB_CACHE=str(self.root / "peer/.cache/huggingface/hub"))

    def wait_for(self, check, seconds=15):
        for _ in range(int(seconds * 10)):
            if check():
                return True
            time.sleep(0.1)
        return False

    def test_stop_while_starting_cleans_the_other_mac(self):
        # A cancel while the other Mac is already kept awake and marked busy, before the server runs.
        self.connect()
        self.pull("fake/model", "--pair")
        self.mark("prep-slow")
        p = subprocess.Popen([PY, str(HELPER), "serve", "--port", str(free_port()), "--model", "fake/model", "--pair"],
                             env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.serves.append(p)
        self.assertTrue(self.wait_for(lambda: self.peer_file("busy.json").exists()))
        awake = json.loads(self.peer_file("busy.json").read_text())["caffeinate"]
        run = json.loads((self.root / "here/.ai-illuminati/mlx/run.json").read_text())
        self.assertEqual((run["peer"], run["pgid"]), ("mbp", None))   # written before the other Mac was touched
        started = time.time()
        self.assertEqual(self.mlx("stop")[1][-1], {"stopped": True})
        p.wait(timeout=20)
        self.assertLess(time.time() - started, 15)
        self.assertFalse(self.peer_file("busy.json").exists())
        self.assertFalse(self.wait_for(lambda: subprocess.run(["/bin/kill", "-0", str(awake)], capture_output=True).returncode == 0, 0.5))
        self.assertFalse((self.root / "here/.ai-illuminati/mlx/run.json").exists())
        self.assertEqual((self.ranks("here"), self.ranks("peer")), ([], []))

    def test_killed_while_starting_cleaned_at_next_start(self):
        self.connect()
        self.pull("fake/model", "--pair")
        self.mark("prep-slow")
        p = subprocess.Popen([PY, str(HELPER), "serve", "--port", str(free_port()), "--model", "fake/model", "--pair"],
                             env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.serves.append(p)
        self.assertTrue(self.wait_for(lambda: self.peer_file("busy.json").exists()))
        p.kill(); p.wait()   # force quit: no handler runs, the record stays
        self.assertEqual(self.mlx("cleanup")[1][-1], {"cleaned": True})
        self.assertFalse(self.peer_file("busy.json").exists())

    def test_stale_record_after_restart_kills_nothing(self):
        # After a restart run.json's numbers belong to other programs: they stay, only the record goes.
        other = subprocess.Popen(["/bin/sleep", "60"], start_new_session=True)
        try:
            home = self.root / "here/.ai-illuminati/mlx"
            for boot in (1, None):   # another boot; the same boot but not what serve started
                record = {"id": "x", "pid": other.pid, "pgid": other.pid, "model": "fake/model", "pair": False,
                          "venv": str(home / "venv-9.0.0-9.0.1"), "peer": None, "since": 0}
                if boot:
                    record["boot"] = boot
                (home / "run.json").write_text(json.dumps(record))
                self.assertIsNone(self.mlx("status")[1][-1]["here"]["running"])
                self.assertEqual(self.mlx("cleanup")[1][-1], {"cleaned": True})
                self.assertIsNone(other.poll())
                self.assertFalse((home / "run.json").exists())
            (home / "run.json").write_text(json.dumps(dict(record, boot=1)))
            self.assertEqual(self.mlx("stop")[1][-1], {"stopped": True})
            self.assertIsNone(other.poll())
        finally:
            other.kill()

    def test_quit_waits_a_few_seconds_only(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        os.kill(p.pid, signal.SIGSTOP)   # serve stuck (the other Mac far away): quitting must not wait for it
        try:
            started = time.time()
            self.assertEqual(self.mlx("stop", "--wait", "1")[1][-1], {"stopped": False})
            self.assertLess(time.time() - started, 5)
            self.assertIsNone(p.poll())   # not killed: it finishes on its own
        finally:
            os.kill(p.pid, signal.SIGCONT)
        p.wait(timeout=30)
        self.assertFalse(self.peer_file("busy.json").exists())
        self.assertEqual((self.ranks("here"), self.ranks("peer")), ([], []))
        p, port = self.serve("--model", "fake/model", "--pair")
        self.assertEqual(self.mlx("stop", "--wait", "10")[1][-1], {"stopped": True})   # the usual case: done in time
        self.assertFalse(self.peer_file("busy.json").exists())

    def test_rm_refused_here_leaves_the_other_mac(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model")   # one Mac, the same model
        code, lines, _ = self.mlx("rm", "fake/model", "--pair")
        self.assertIn("stop it first", lines[-1]["here_error"])
        self.assertNotIn("peer", lines[-1])
        self.assertTrue((self.root / "peer/.cache/huggingface/hub/models--fake--model").exists())

    def test_rm_refused_on_the_mac_lent_to_the_other(self):
        self.connect()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        out = subprocess.run([PY, str(HELPER), "rm", "fake/model", "--json"], env=self.peer_env(), capture_output=True, text=True)
        self.assertIn("two-Mac mode", out.stdout)
        self.assertTrue((self.root / "peer/.cache/huggingface/hub/models--fake--model").exists())
        self.mlx("stop")

    def test_download_completeness(self):
        self.mark("hf-partial")
        code, lines, _ = self.mlx("pull", "fake/model")
        self.assertIn("here_error", lines[-1])
        self.assertEqual(self.mlx("models")[1][-1]["models"], [{"repo": "fake/model", "gb": 0.0, "complete": False}])
        self.mark("hf-partial", False)
        self.pull()
        self.assertTrue(self.mlx("models")[1][-1]["models"][0]["complete"])
        # A model from elsewhere (no record of its download): every shard the model names must be there.
        snap = self.root / "here/.cache/huggingface/hub/models--other--sharded/snapshots/abc"
        snap.mkdir(parents=True)
        (snap / "config.json").write_text("{}")
        (snap / "model-00001-of-00002.safetensors").write_text("x")
        complete = lambda: {m["repo"]: m["complete"] for m in self.mlx("models")[1][-1]["models"]}["other/sharded"]
        self.assertFalse(complete())
        (snap / "model-00002-of-00002.safetensors").write_text("x")
        self.assertTrue(complete())
        (snap / "model.safetensors.index.json").write_text(json.dumps({"weight_map": {"a": "model-00001-of-00002.safetensors", "b": "extra.safetensors"}}))
        self.assertFalse(complete())

    def test_noisy_download_does_not_stall(self):
        self.mark("hf-noisy")
        code, lines, err = self.mlx("pull", "fake/model", timeout=30)
        self.assertEqual(lines[-1]["here"], "ok", err)

    def test_cancelled_download_stops_on_the_other_mac(self):
        self.connect()
        self.mark("hf-slow"); self.mark("ssh-detached")
        p = subprocess.Popen([PY, str(HELPER), "pull", "fake/model", "--pair", "--json"], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        hf_on_peer = lambda: subprocess.run(["/usr/bin/pgrep", "-f", str(self.root / "peer/.ai-illuminati/mlx") + ".*/bin/hf"], capture_output=True).returncode == 0
        self.assertTrue(self.wait_for(hf_on_peer, 20))
        p.terminate(); p.wait(timeout=10)   # the app's cancel
        self.assertTrue(self.wait_for(lambda: not hf_on_peer(), 10))
        mark = json.loads(self.peer_file("pulls/fake--model.json").read_text())
        self.assertEqual(mark["state"], "pulling")   # so the other Mac does not count it as there

    def test_local_ranks_share_this_mac(self):
        self.pull()
        p, port = self.serve("--model", "fake/model", "--local-ranks", "2", "--pipeline")
        for _ in range(50):
            if len(self.ranks("here")) == 2: break
            time.sleep(0.1)
        self.assertEqual(len(self.ranks("here")), 2)
        self.assertNotIn("mbp", (self.root / "ssh.log").read_text() if (self.root / "ssh.log").exists() else "")
        self.mlx("stop")
        p.wait(timeout=20)
        self.assertEqual(self.ranks("here"), [])

    def test_peer_usage_needs_the_other_mac(self):
        code, lines, _ = self.mlx("peer-usage")
        self.assertEqual(code, 2)
        self.assertIn("other Mac's name", lines[-1]["error"])
        code, lines, err = self.mlx("usage")
        self.assertEqual((code, lines[-1]["model_gb"]), (0, 0), err)

    def test_memory_rule(self):
        spec = importlib.util.spec_from_file_location("mlx_cluster_memory", HELPER)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        module.RESERVE_GB = 1.5
        mem = {"gpu_limit_gb": 10.7, "available_gb": 7.0, "pressure": 1, "swap_used_gb": 2.0}
        module.check_memory(mem, 5.0, "Here")
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 10.5, "Here")    # over the GPU limit
        module.check_memory(mem, 6.0, "Here")         # 0.5 GB into the spare: pressure normal, swap steady
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 6.6, "Here")     # 1.1 GB into the 1.5 GB spare: more than the edge
        with self.assertRaises(module.Refused):
            module.check_memory(dict(mem, pressure=2), 6.0, "Here")   # the edge only while pressure is normal
        # Read again while short: memory freed meanwhile counts; swap that grew meanwhile takes the edge away.
        later = iter([dict(mem, available_gb=7.2), dict(mem, available_gb=9.0)])
        self.assertEqual(module.check_memory(mem, 7.0, "Here", read=lambda: next(later), wait=5)["available_gb"], 9.0)
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 6.0, "Here", read=lambda: dict(mem, swap_used_gb=2.5), wait=1)
        here = module.memory()
        self.assertGreater(here["total_gb"], 0)
        self.assertIn(here["pressure"], (1, 2, 4))


if __name__ == "__main__":
    unittest.main()
