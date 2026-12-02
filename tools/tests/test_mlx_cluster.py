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
if os.path.exists(os.path.join(os.environ["ROOT"], "hf-fails")): sys.stderr.write("404 not found"); sys.exit(1)
base = os.path.join(hub, "models--" + repo.replace("/", "--"))
os.makedirs(os.path.join(base, "blobs"), exist_ok=True); os.makedirs(os.path.join(base, "snapshots", "abc"), exist_ok=True)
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
                        MLX_CLUSTER_HF_API="http://127.0.0.1:%d/api" % port, FAKE_PY=PY, AI_ILLUMINATI_LANG="en")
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

    def test_memory_rule(self):
        spec = importlib.util.spec_from_file_location("mlx_cluster_memory", HELPER)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        mem = {"gpu_limit_gb": 10.7, "available_gb": 7.0}
        module.check_memory(mem, 5.0, "Here")
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 10.5, "Here")    # over the GPU limit
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 6.0, "Here")     # 6 + 1.5 spare > 7 available
        self.assertGreater(module.memory()["total_gb"], 0)


if __name__ == "__main__":
    unittest.main()
