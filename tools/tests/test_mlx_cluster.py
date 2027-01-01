"""mlx_cluster.py (app/resources) with two pretend Macs in temporary homes: ssh, ping, ifconfig, networksetup, the venv's
python, mlx.launch and hf are fakes, so nothing real runs (no MLX, no network, no real home, no real ranks)."""
import importlib.util, json, os, pathlib, signal, socket, subprocess, sys, tempfile, textwrap, threading, time, unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

HELPER = pathlib.Path(__file__).parents[2] / "app/resources/mlx_cluster.py"
PY = sys.executable

# Both helpers run in subprocesses (the ssh peer reads Python from stdin). Give each temporary home a
# known amount of free space so a fake download exercises the same 15 GiB reserve on any developer Mac.
FAKE_DISK = '''import os, shutil
root = os.environ.get("ROOT")
disk_usage = shutil.disk_usage
def usage(path):
    actual = disk_usage(path)
    if not root or isinstance(path, int):
        return actual
    side = os.path.relpath(os.path.realpath(os.fsdecode(path)), os.path.realpath(root)).split(os.sep, 1)[0]
    if side not in ("here", "peer"):
        return actual
    free = (15 if os.path.exists(os.path.join(root, side, "disk-low")) else 32) << 30
    return actual._replace(total=actual.used + free, free=free)
shutil.disk_usage = usage
'''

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
# The bridge of both pretend Macs is 127.0.0.1 (their listens differ by port).
FAKE_IFCONFIG = '''#!/bin/sh
if [ "$1" = "-a" ]; then [ -e "$ROOT/cable" ] && echo "	inet 10.77.0.1 netmask 0xffffff00 broadcast 10.77.0.255"; exit 0; fi
[ "$1" = "bridge0" ] && [ -e "$ROOT/cable" ] && [ ! -e "$ROOT/bridge-off" ] && echo "	inet 127.0.0.1 netmask 0xff000000"
[ -e "$ROOT/cable" ] && echo "	status: active" || echo "	status: inactive"
'''
# The venv's python: stays a shell process whose command line looks like a real server's, so release finds it.
FAKE_PYTHON = '''#!/bin/bash
# mlx_stream.py's manifest runs with the venv's python: here with the pretend mlx and mlx_lm (FAKE_LM).
case "$1" in *mlx_stream.py) PYTHONPATH="$ROOT/fakelm" exec "$FAKE_PY" "$@";; esac
echo "${MLX_RANK:-0} ${PYTHONPATH:-}" >> "$ROOT/pythonpath.log"
# A rank whose weights come over the cable: a real python with the ranks' sitecustomize (the hooks) and the pretend
# mlx_lm, loading as sharded_load does; this shell stays, so its command line still looks like a server's.
if [ -n "$ILLUMINATI_STREAM" ]; then
  PYTHONPATH="${PYTHONPATH:+$PYTHONPATH:}$ROOT/fakelm" "$FAKE_PY" "$ROOT/fake_rank.py" "$@" &
  child=$!
  trap 'kill $child 2>/dev/null; exit 0' TERM INT HUP
  wait $child; exit $?
fi
# The picture engine's converter: progress lines and the manifest last (or a failure when asked).
if [ "$2" = "mlx_image.convert" ]; then exec "$FAKE_PY" "$ROOT/fake_convert.py" "$@"; fi
# rank1-dies: the other Mac's rank ends as mlx_lm's does when macOS ends its GPU work.
if [ "${MLX_RANK:-0}" = "1" ] && [ -e "$ROOT/rank1-dies" ]; then
  sleep 2; echo "RuntimeError: [METAL] Command buffer execution failed: Caused GPU Timeout Error (00000002:kIOGPUCommandBufferCallbackErrorTimeout)." >&2; exit 1
fi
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
FAKE_CONVERT = '''import json, os, sys
args = sys.argv[3:]
if args[0] == "--add-encoder":   # adds the picture encoder to a converted folder, from the downloaded vae/ only
    src, out = args[1], args[2]
    if os.path.exists(os.path.join(os.environ["ROOT"], "add-encoder-fails")): sys.exit(1)
    assert os.path.exists(os.path.join(src, "vae", "config.json")), src
    m = json.load(open(os.path.join(out, "manifest.json")))
    m["parts"] = dict(m.get("parts") or {}, vae_encoder="vae/encoder.safetensors")
    json.dump(m, open(os.path.join(out, "manifest.json"), "w")); sys.exit(0)
src, out = args[0], args[1]
assert os.path.exists(os.path.join(src, "model_index.json")), src
if out.endswith("--qwen"):   # converted in groups: .parts.json keeps what is done, the manifest comes with the last group
    os.makedirs(out, exist_ok=True)
    state_path = os.path.join(out, ".parts.json")
    state = json.load(open(state_path)) if os.path.exists(state_path) else {"done": {}}
    if os.path.isdir(os.path.join(src, "transformer")): state["done"].update(dit={}, vae={})
    if os.path.isdir(os.path.join(src, "text_encoder")):
        if os.path.exists(os.path.join(os.environ["ROOT"], "convert-fails")): sys.exit(1)
        state["done"]["text"] = {}
    json.dump(state, open(state_path, "w"))
    print(json.dumps({"convert": 1, "of": 1, "part": "group"}), flush=True)
    if len(state["done"]) == 3:
        json.dump({"format": 1, "family": "qwen-image-2.1", "bytes": 3000, "quant": {"bits": 4}, "parts": {},
                   "memory": {"resident": 2000, "transient": 1000}, "source": {"repo": "fakeimg/qwen"}}, open(os.path.join(out, "manifest.json"), "w"))
    else:
        print(json.dumps({"partial": sorted(state["done"]), "missing": ["text"]}), flush=True)
    sys.exit(0)
os.makedirs(os.path.join(out, "dit"), exist_ok=True)
if os.path.exists(os.path.join(os.environ["ROOT"], "convert-fails")):   # cut after the first part: no manifest
    print(json.dumps({"convert": 1, "of": 3, "part": "time"}), flush=True); sys.exit(1)
for i in range(3):
    print(json.dumps({"convert": i + 1, "of": 3, "part": "p%d" % i}), flush=True)
open(os.path.join(out, "dit", "block-00.safetensors"), "wb").write(b"x" * 2000)
json.dump({"format": 1, "family": "z-image", "bytes": 2000, "quant": {"bits": 4}, "defaults": {"steps": 8}, "parts": {"vae_encoder": "vae/encoder.safetensors"},
           "source": {"repo": args[args.index("--repo") + 1], "revision": args[args.index("--revision") + 1]}},
          open(os.path.join(out, "manifest.json"), "w"))
'''
# A pretend mlx and mlx_lm, enough for mlx_stream.py: safetensors files as bytes, a model of N layers whose parameters
# are the embedding, the layers' weights, the norm and the head, split by layers as mlx_lm's pipeline() splits.
FAKE_LM = {
    "mlx/__init__.py": "",
    "mlx/core.py": '''
import json, struct
NAMES = {"BF16": "bfloat16", "F32": "float32", "U32": "uint32", "F16": "float16", "U8": "uint8"}
class Dtype:
    def __init__(self, name): self.name = name
    def __str__(self): return "mlx.core." + self.name
class array:
    def __init__(self, data, dtype, shape): self.data, self.dtype, self.shape = bytes(data), Dtype(dtype), tuple(shape)
loads = []
def load(file, format=None, **k):
    raw = file.read() if hasattr(file, "read") else open(file, "rb").read()
    loads.append(str(file))
    n = struct.unpack("<Q", raw[:8])[0]   # an empty file fails here, as the real mx.load does
    head = json.loads(raw[8:8 + n]); out = {}
    for name, info in head.items():
        if name != "__metadata__":
            a, b = info["data_offsets"]
            out[name] = array(raw[8 + n + a:8 + n + b], NAMES.get(info["dtype"], info["dtype"].lower()), info["shape"])
    return out
def eval(*a): pass
''',
    "mlx/nn.py": '''
class Module:
    def load_weights(self, file_or_weights, strict=True):
        self.weights = dict(file_or_weights); return self
''',
    "mlx/utils.py": '''
def tree_flatten(tree, prefix=""):
    if isinstance(tree, dict): return [p for k, v in tree.items() for p in tree_flatten(v, prefix + k + ".")]
    if isinstance(tree, list): return [p for i, v in enumerate(tree) for p in tree_flatten(v, prefix + str(i) + ".")]
    return [(prefix[:-1], tree)]
''',
    "mlx_lm/__init__.py": "",
    "mlx_lm/utils.py": '''
import glob, json, os, re
from pathlib import Path
import mlx.core as mx
import mlx.nn as nn
def snapshot_download(repo, revision=None, allow_patterns=None):
    raise OSError("offline and %s is not on this Mac" % repo)
def _download(repo, allow_patterns=None):
    path = Path(repo)
    return path if path.exists() else Path(snapshot_download(repo, allow_patterns=allow_patterns))
class Inner:
    def __init__(self, n): self.layers, self.start_idx, self.end_idx = list(range(n)), 0, n
    def pipeline(self, group):
        r, size = group.rank(), group.size()
        base, extra = divmod(len(self.layers), size)
        split = [base + (1 if i < extra else 0) for i in range(size)]
        self.start_idx = sum(split[r + 1:]); self.end_idx = self.start_idx + split[r]
        self.layers = self.layers[:self.end_idx]; self.layers[:self.start_idx] = [None] * self.start_idx
class Model(nn.Module):
    def __init__(self, config): self.model = Inner(config["num_hidden_layers"])
    def parameters(self):
        w = lambda: mx.array(b"", "float32", [1])
        return {"model": {"embed_tokens": {"weight": w()}, "norm": {"weight": w()},
                          "layers": [None if l is None else {"mlp": {"weight": w()}} for l in self.model.layers]}, "lm_head": {"weight": w()}}
def load_model(path, lazy=False, strict=True, **k):
    config = json.load(open(os.path.join(str(path), "config.json")))
    weights = {}
    for wf in glob.glob(str(Path(path) / "model*.safetensors")): weights.update(mx.load(wf))
    model = Model(config); model.load_weights(list(weights.items()), strict=strict)
    return model, config
def sharded_load(repo, pipeline_group=None, tensor_group=None, return_config=False, **k):
    path = _download(repo, allow_patterns=["*.json"])
    model, config = load_model(path, lazy=True, strict=False)
    n = len(model.model.layers)
    model.model.pipeline(pipeline_group)
    index = json.load(open(path / "model.safetensors.index.json"))["weight_map"]
    found = set(int(m.group(1)) for m in (re.search(r"(?:^|\\.)layers\\.(\\d+)\\.", key) for key in index) if m)
    if set(range(n)) - found: raise ValueError("The checkpoint has no weights for some layers")
    _download(repo, allow_patterns=set(index.values()))
    model, _ = load_model(path, lazy=True, strict=False)
    model.model.pipeline(pipeline_group)
    return (model, None, config) if return_config else (model, None)
''',
}
# A rank that loads as mlx_lm server does (its HTTP port answers before the model is loaded), with the hooks installed
# by the sitecustomize on PYTHONPATH when ILLUMINATI_STREAM is set.
FAKE_RANK = '''import json, os, sys, threading, time
args = sys.argv[1:]
repo, port, rank = args[args.index("--model") + 1], int(args[args.index("--port") + 1]), int(os.environ.get("MLX_RANK", "0"))
if rank == 0:
    from http.server import BaseHTTPRequestHandler, HTTPServer
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_GET(self):
            body = json.dumps({"data": [{"id": repo}]}).encode()
            self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    threading.Thread(target=HTTPServer(("127.0.0.1", port), H).serve_forever, daemon=True).start()
class Group:
    def rank(self): return rank
    def size(self): return 2
import mlx_lm.utils
model, _ = mlx_lm.utils.sharded_load(repo, Group())
print("loaded %d weights" % len(model.weights), flush=True)
while True: time.sleep(1)
'''


def safetensors(tensors):
    """A safetensors file's bytes: {name: (dtype, shape, data)}."""
    import struct
    head, data = {}, b""
    for name, (dtype, shape, raw) in tensors.items():
        head[name] = {"dtype": dtype, "shape": shape, "data_offsets": [len(data), len(data) + len(raw)]}
        data += raw
    text = json.dumps(head).encode()
    text += b" " * (-len(text) % 8)
    return struct.pack("<Q", len(text)) + text + data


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
if repo.startswith("fakeimg/"):   # a diffusers repo: model_index.json, no config.json; only what --include names
    # Like hf 2.x: each --include takes one value, other words are file names, and file names make it skip --include.
    include = [args[i + 1] for i, a in enumerate(args) if a == "--include"]
    names = [a for i, a in enumerate(args[2:], 2) if not a.startswith("--") and args[i - 1] not in ("--include", "--revision", "--cache-dir")]
    open(os.path.join(root, "hf-includes.log"), "a").write(" ".join(include) + "\\n")
    groups = [d for d in ("transformer", "text_encoder") if d + "/*" in include]
    if groups:   # a model converted in groups (Qwen-Image 2.1): one group's folder and the small files
        snap = os.path.join(base, "snapshots", "abc")
        for d in groups + ["scheduler"]:
            os.makedirs(os.path.join(snap, d), exist_ok=True); open(os.path.join(snap, d, "w.safetensors"), "w").write("x")
        os.makedirs(os.path.join(base, "refs"), exist_ok=True); open(os.path.join(base, "refs", "main"), "w").write("abc")
        open(os.path.join(snap, "model_index.json"), "w").write("{}"); sys.exit(0)
    if include == ["vae/*"]:   # a model converted before img2img: its VAE folder only, at the revision it came from
        rev = args[args.index("--revision") + 1]
        os.makedirs(os.path.join(base, "snapshots", rev, "vae"), exist_ok=True)
        open(os.path.join(base, "snapshots", rev, "vae", "config.json"), "w").write("{}"); sys.exit(0)
    assert "*.json" in include and not names, args
    if os.path.exists(os.path.join(root, "hf-partial")): sys.exit(1)   # cut on the way: the folder is there, the files not
    os.makedirs(os.path.join(base, "refs"), exist_ok=True); open(os.path.join(base, "refs", "main"), "w").write("abc")
    open(os.path.join(base, "snapshots", "abc", "model_index.json"), "w").write("{}"); sys.exit(0)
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
        elif self.path.startswith("/api/models/fakeimg/"):
            body = {"siblings": [{"rfilename": "model_index.json", "size": 2}, {"rfilename": "transformer/a.safetensors", "size": 8000},
                                 {"rfilename": "assets/sample.png", "size": 10 ** 12}]}   # skipped: no room for it, and not needed
            if "/qwen" in self.path:
                body["siblings"].append({"rfilename": "text_encoder/model.safetensors", "size": 9000})
        elif self.path.startswith("/fakeimg/"):
            body = {"_class_name": "FluxPipeline" if "/other/" in self.path else "QwenImage21Pipeline" if "/qwen/" in self.path else "ZImagePipeline"}
        else:
            self.send_response(404); self.end_headers(); return
        data = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)


def stat_mode(path):
    return os.stat(path).st_mode & 0o777


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0)); return s.getsockname()[1]


def free_udp_port():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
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
        (bin_ / "sitecustomize.py").write_text(FAKE_DISK)
        for name, text in {"ssh": FAKE_SSH, "ping": FAKE_PING, "networksetup": FAKE_NETWORKSETUP, "ifconfig": FAKE_IFCONFIG}.items():
            (bin_ / name).write_text(text); (bin_ / name).chmod(0o755)
        (self.root / "fake_server.py").write_text(FAKE_SERVER)
        (self.root / "fake_rank.py").write_text(FAKE_RANK)
        for name, text in FAKE_LM.items():
            (self.root / "fakelm" / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / "fakelm" / name).write_text(textwrap.dedent(text))
        (self.root / "fake_convert.py").write_text(FAKE_CONVERT)
        for side in ("here", "peer"):
            self.venv(side, "venv-9.0.0-9.0.1", ("9.0.0", "9.0.1"))
        port = self.api.server_address[1]
        self.env = dict(os.environ, ROOT=str(self.root), PYTHONPATH=str(bin_),
                        HOME=str(self.root / "here"), HF_HUB_CACHE=str(self.root / "here/.cache/huggingface/hub"),
                        MLX_CLUSTER_SSH=str(bin_ / "ssh"), MLX_CLUSTER_PING=str(bin_ / "ping"), MLX_CLUSTER_IFCONFIG=str(bin_ / "ifconfig"),
                        MLX_CLUSTER_NETWORKSETUP=str(bin_ / "networksetup"), MLX_CLUSTER_PYPI="http://127.0.0.1:%d/pypi" % port,
                        MLX_CLUSTER_HF_API="http://127.0.0.1:%d/api" % port, FAKE_PY=PY, AI_ILLUMINATI_LANG="en",
                        MLX_CLUSTER_ENGINE=str(pathlib.Path(__file__).parents[2] / "app/resources"),
                        MLX_CLUSTER_RESERVE_GB="0", MLX_CLUSTER_NAME="here",   # the memory check must not depend on what this Mac has free
                        MLX_CLUSTER_CHECK_S="0.5", MLX_CLUSTER_BEAT_S="3")     # a lost cable or beat is seen in seconds, not 10-15
        self.env.pop("MLX_CLUSTER_HOME", None)
        self.serves = []

    def tearDown(self):
        for p in self.serves:
            if p.poll() is None:
                p.kill()
        for side in ("here", "peer"):   # nothing of a test is left running
            subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / side / ".ai-illuminati")], capture_output=True)
        subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / "fake_server.py")], capture_output=True)
        subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / "fake_rank.py")], capture_output=True)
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
        self.assertEqual((lines[-1]["link"]["stage"], lines[-1]["link"]["mode"]), (0, "pair"))
        self.assertIn("Plug in", lines[-1]["link"]["why"])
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

    def test_pull_keeps_disk_reserve(self):
        self.assertEqual(self.mlx("models")[1][-1]["disk_free_gb"], 32)
        self.mark("here/disk-low")  # Exactly 15 GiB free before even the tiny fake weights arrive.
        self.assertEqual(self.mlx("models")[1][-1]["disk_free_gb"], 15)
        for repo in ("fake/model", "fakeimg/z", "fakeimg/qwen"):
            with self.subTest(repo=repo):
                result = self.pull(repo)
                self.assertIn("Not enough disk", result["here_error"])
                self.assertFalse((self.root / "here/.cache/huggingface/hub" / ("models--" + repo.replace("/", "--"))).exists())

    def test_peer_pull_keeps_its_own_disk_reserve(self):
        self.connect()
        self.mark("peer/disk-low")
        result = self.pull("fake/model", "--pair")
        self.assertEqual(result["here"], "ok")
        self.assertIn("Not enough disk", result["peer_error"])
        self.assertFalse((self.root / "peer/.cache/huggingface/hub/models--fake--model").exists())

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

    def test_picture_model_in_groups(self):
        # Qwen-Image 2.1's original (32 GB) comes one group at a time: each is downloaded, converted and removed first.
        hub = self.root / "here/.cache/huggingface/hub"
        self.mark("convert-fails")                                              # the text group fails: the DiT group stays done
        code, lines, _ = self.mlx("pull", "fakeimg/qwen")
        self.assertIn("Conversion failed", lines[-1]["here_error"])
        self.assertTrue((hub / "mlx-images/fakeimg--qwen/.parts.json").exists())
        self.assertFalse((hub / "mlx-images/fakeimg--qwen/manifest.json").exists())
        self.mark("convert-fails", False)
        log = self.root / "hf-includes.log"
        log.write_text("")
        code, lines, err = self.mlx("pull", "fakeimg/qwen")
        self.assertEqual(lines[-1]["here"], "ok", err)
        self.assertEqual([l.split()[0] for l in log.read_text().splitlines()], ["text_encoder/*"])   # the DiT group is not fetched again
        self.assertFalse((hub / "models--fakeimg--qwen").exists())               # every original part removed
        image = [m for m in self.mlx("models")[1][-1]["images"] if m["repo"] == "fakeimg/qwen"][0]
        self.assertEqual((image["complete"], image["family"], image["resident_gb"], image["transient_gb"]), (True, "qwen-image-2.1", 0.0, 0.0))

    def test_picture_model_pull_list_serve_and_delete(self):
        hub = self.root / "here/.cache/huggingface/hub"
        code, lines, err = self.mlx("pull", "fakeimg/other")                   # refused before any download
        self.assertIn("FluxPipeline", lines[-1]["here_error"])
        self.assertFalse((hub / "models--fakeimg--other").exists())
        self.mark("hf-partial")                                                 # a download cut on the way leaves the folder
        code, lines, _ = self.mlx("pull", "fakeimg/z")
        self.assertIn("Download failed", lines[-1]["here_error"])
        self.assertTrue((hub / "models--fakeimg--z").exists())
        self.mark("hf-partial", False)
        self.mark("convert-fails")
        code, lines, _ = self.mlx("pull", "fakeimg/z")
        self.assertIn("Conversion failed", lines[-1]["here_error"])
        self.assertEqual([(m["repo"], m["complete"]) for m in self.mlx("models")[1][-1]["images"]], [("fakeimg/z", False)])
        self.mark("convert-fails", False)
        code, lines, err = self.mlx("pull", "fakeimg/z")
        self.assertEqual(lines[-1]["here"], "ok", err)
        steps = [l.get("step") for l in lines if l.get("side") == "here"]
        self.assertIn("convert", steps)
        self.assertEqual([l["done"] for l in lines if l.get("step") == "convert"], [1, 2, 3])
        self.assertFalse((hub / "models--fakeimg--z").exists())                  # the original is gone after conversion
        _, lines, _ = self.mlx("models")
        self.assertEqual(lines[-1]["models"], [])                                # not an LLM
        self.assertEqual(lines[-1]["images"], [{"repo": "fakeimg/z", "gb": 0.0, "resident_gb": None, "transient_gb": 0.0, "complete": True, "family": "z-image", "bits": 4,
                                                "defaults": {"steps": 8}, "encoder": True, "supported": True}])
        code, lines, _ = self.mlx("serve", "--engine", "image", "--model", "fakeimg/z", "--pair")
        self.assertIn("this Mac alone", lines[-1]["error"])
        p, port = self.serve("--engine", "image", "--model", "fakeimg/z")
        run = json.loads((self.root / "here/.ai-illuminati/mlx/run.json").read_text())
        self.assertEqual((run["engine"], run["model"]), ("image", "fakeimg/z"))
        self.assertEqual(len(self.mlx("usage")[1]), 1)
        line = [l for l in subprocess.run(["/usr/bin/pgrep", "-lf", "mlx_image"], capture_output=True, text=True).stdout.splitlines()
                if str(self.root) in l]
        self.assertTrue(line and "-m mlx_image.server --model %s" % (hub / "mlx-images/fakeimg--z") in line[0], line)
        self.assertIn(" %s" % (pathlib.Path(__file__).parents[2] / "app/resources"), (self.root / "pythonpath.log").read_text())
        code, lines, _ = self.mlx("rm", "fakeimg/z")
        self.assertIn("stop it first", lines[-1]["here_error"])
        self.assertEqual(self.mlx("stop")[1][-1], {"stopped": True})
        self.assertEqual(p.wait(timeout=20), 0)
        self.assertEqual(self.mlx("rm", "fakeimg/z")[1][-1]["here"], True)
        self.assertEqual(self.mlx("models")[1][-1]["images"], [])
        # An original that was in the cache before the pull (another revision, another program) is kept.
        (hub / "models--fakeimg--kept/snapshots/old").mkdir(parents=True)
        self.assertEqual(self.mlx("pull", "fakeimg/kept")[1][-1]["here"], "ok")
        self.assertTrue((hub / "models--fakeimg--kept").exists() and (hub / "mlx-images/fakeimg--kept/manifest.json").exists())
        self.assertEqual(self.mlx("pull", "fakeimg/kept")[1][-1]["here"], "ok")      # pulled again: done at once
        # Converted before img2img (no encoder): pulled again, only its vae/ comes down and the encoder is added.
        folder = hub / "mlx-images/fakeimg--old"
        folder.mkdir(parents=True)
        (folder / "manifest.json").write_text(json.dumps({"format": 1, "family": "z-image", "bytes": 1, "parts": {"vae": "vae/decoder.safetensors"},
                                                          "source": {"repo": "fakeimg/old", "revision": "r1"}}))
        self.assertFalse({m["repo"]: m["encoder"] for m in self.mlx("models")[1][-1]["images"]}["fakeimg/old"])
        code, lines, err = self.mlx("pull", "fakeimg/old")
        self.assertEqual(lines[-1]["here"], "ok", (lines, err))
        self.assertTrue({m["repo"]: m["encoder"] for m in self.mlx("models")[1][-1]["images"]}["fakeimg/old"])
        self.assertFalse((hub / "models--fakeimg--old").exists())                # the downloaded vae/ is removed again
        # Cut after the download: the retry still knows the vae/ folder is the app's own and removes it after.
        m = json.loads((folder / "manifest.json").read_text()); del m["parts"]["vae_encoder"]
        (folder / "manifest.json").write_text(json.dumps(m))
        self.mark("add-encoder-fails")
        self.assertIn("picture encoder", self.mlx("pull", "fakeimg/old")[1][-1]["here_error"])
        self.assertTrue((hub / "models--fakeimg--old").exists())
        self.mark("add-encoder-fails", False)
        self.assertEqual(self.mlx("pull", "fakeimg/old")[1][-1]["here"], "ok")
        self.assertFalse((hub / "models--fakeimg--old").exists())
        # A model converted by a newer app is listed but does not start.
        folder = hub / "mlx-images/new--model"
        folder.mkdir(parents=True)
        (folder / "manifest.json").write_text(json.dumps({"format": 2, "family": "z-image", "bytes": 1, "source": {"repo": "new/model"}}))
        self.assertFalse({m["repo"]: m["supported"] for m in self.mlx("models")[1][-1]["images"]}["new/model"])
        code, lines, _ = self.mlx("serve", "--engine", "image", "--model", "new/model")
        self.assertIn("newer app", lines[-1]["error"])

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
        p, port = self.serve("--model", "fake/model", "--pair", "--pipeline", "--push")
        self.assertEqual(len(self.ranks("here")), 1)
        for _ in range(50):
            if self.ranks("peer"): break
            time.sleep(0.1)
        self.assertEqual(len(self.ranks("peer")), 1)
        self.assertIn("--pipeline", self.ranks("peer")[0])
        self.assertIn("--prompt-cache-size 2", self.ranks("peer")[0])   # picked by hand: the KV cache is capped on both Macs
        self.assertIn("--prefill-step-size 256", self.ranks("peer")[0])   # pieces the slower Mac does in well under 5 s
        self.assert_hooked()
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

    def assert_hooked(self):
        """Both ranks start with the wait hook (on its own Mac) first on PYTHONPATH."""
        seen = {}
        for line in (self.root / "pythonpath.log").read_text().splitlines():
            rank, _, path = line.partition(" ")
            seen[rank] = path.split(os.pathsep)[0]
        self.assertEqual(sorted(seen), ["0", "1"])
        for rank, side in (("0", "here"), ("1", "peer")):
            self.assertEqual(os.path.realpath(seen[rank]), os.path.realpath(self.side_file(side, "site")))
            self.assertIn("recv_like", self.side_file(side, "site/sitecustomize.py").read_text())

    def test_wait_hook_evaluates_each_transfer(self):
        # A pretend mlx.core: the hook wraps its transfers so each result is evaluated (waited for) at once.
        fake = self.root / "fakemlx" / "mlx"; fake.mkdir(parents=True)
        (fake / "__init__.py").write_text("")
        (fake / "core.py").write_text(textwrap.dedent('''
            import types
            evaluated = []
            def eval(*a): evaluated.append(a[0])
            distributed = types.SimpleNamespace(send=lambda x, d: ("sent", x), recv_like=lambda x, s: ("got", x),
                                                all_gather=lambda x: ("all", x), all_sum=lambda x: ("sum", x))
        '''))
        spec = importlib.util.spec_from_file_location("mlx_cluster_hook", HELPER)
        module = importlib.util.module_from_spec(spec)
        os.environ["MLX_CLUSTER_HOME"] = str(self.root / "here/.ai-illuminati/mlx")
        try:
            spec.loader.exec_module(module)
        finally:
            os.environ.pop("MLX_CLUSTER_HOME")
        env = module.hooked({"PYTHONPATH": str(self.root / "fakemlx")})
        self.assertEqual(env["PYTHONPATH"].split(os.pathsep), [str(self.root / "here/.ai-illuminati/mlx/site"), str(self.root / "fakemlx")])
        code = ("import mlx.core as mx; d = mx.distributed; d.send(1, 1); d.recv_like(2, 0); d.all_gather(3); d.all_sum(4); "
                "print(mx.evaluated)")
        out = subprocess.run([PY, "-c", code], env=dict(os.environ, **env), capture_output=True, text=True)
        self.assertEqual(out.stdout.strip(), "[('sent', 1), ('got', 2), ('all', 3)]", out.stderr)   # all_sum (tensor parallel) is left lazy
        # The reason a rank ended is read from its own run's lines: rank.log keeps earlier runs.
        log = self.root / "rank.log"
        log.write_text("RuntimeError: an earlier run's GPU Timeout\n")
        since = log.stat().st_size
        with open(log, "a") as f:
            f.write("MLX: Ending rank 1: the rank stopped\n")
        self.assertEqual((module.last_error(str(log)), module.last_error(str(log), since)), ("RuntimeError: an earlier run's GPU Timeout", None))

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
        return dict(self.env, HOME=str(self.root / "peer"), HF_HUB_CACHE=str(self.root / "peer/.cache/huggingface/hub"), MLX_CLUSTER_NAME="peer")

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

    def test_venv_remove(self):
        # The models window's engines tab: an old venv goes, the newest of its kind (the one in use) and odd names stay.
        self.venv("here", "venv-8.0.0-8.0.1", ("8.0.0", "8.0.1"))
        home = self.root / "here/.ai-illuminati/mlx"
        self.assertIn("in use", self.mlx("venv-remove", "venv-9.0.0-9.0.1")[1][-1]["here_error"])
        self.assertIn("here_error", self.mlx("venv-remove", "../x")[1][-1])
        self.assertIn("here_error", self.mlx("venv-remove", "models")[1][-1])
        self.assertEqual(self.mlx("venv-remove", "venv-8.0.0-8.0.1")[1][-1], {"here": "ok"})
        self.assertFalse((home / "venv-8.0.0-8.0.1").exists())
        self.assertTrue((home / "venv-9.0.0-9.0.1").exists())
        self.assertEqual(self.mlx("venv-remove", "venv-8.0.0-8.0.1")[1][-1], {"here": "gone"})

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
        self.assertIn("pid", mark)   # the app checks this helper is gone before it lets the storage move
        self.assertTrue(self.wait_for(lambda: subprocess.run(["/bin/kill", "-0", str(mark["pid"])], capture_output=True).returncode != 0, 10))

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
        self.assertIn("No other Mac is paired", lines[-1]["error"])
        code, lines, err = self.mlx("usage")
        self.assertEqual((code, lines[-1]["model_gb"]), (0, 0), err)

    # MARK: paired over the cable (no ssh)

    def side_env(self, side):
        return self.env if side == "here" else self.peer_env()

    def side_file(self, side, name):
        return self.root / side / ".ai-illuminati/mlx" / name

    def on(self, side, *args, timeout=60):
        out = subprocess.run([PY, str(HELPER), *args, "--json"], env=self.side_env(side), capture_output=True, text=True, timeout=timeout)
        return out.returncode, [json.loads(l) for l in out.stdout.splitlines() if l.startswith("{")], out.stderr

    def listen(self, side):
        env = dict(self.side_env(side), MLX_CLUSTER_HELLO_PORT=str(self.hello[side]), MLX_CLUSTER_NAME=side,
                   MLX_CLUSTER_HELLO_TO="127.0.0.1:%d" % self.hello["peer" if side == "here" else "here"])
        p = subprocess.Popen([PY, str(HELPER), "listen"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.serves.append(p)
        return p

    def pair_up(self):
        self.mark("cable")
        self.hello = {"here": free_udp_port(), "peer": free_udp_port()}
        for side in ("here", "peer"):
            self.assertEqual(self.on(side, "pair", "--start")[0], 0)
        self.listeners = {side: self.listen(side) for side in ("here", "peer")}
        both = lambda: self.side_file("here", "pair.json").exists() and self.side_file("peer", "pair.json").exists()
        self.assertTrue(self.wait_for(both, 20), "the two Macs did not pair")
        # The pairing responder can publish "seen" before it learns the caller's command port.
        # Either Mac can be the responder, so wait for both directions before running commands.
        def ready():
            for side in ("here", "peer"):
                path = self.side_file(side, "link.json")
                if not path.exists() or not json.loads(path.read_text()).get("peer_port"):
                    return False
            link = self.on("here", "status")[1][-1]["link"]
            return link["stage"] >= 2 and link.get("seen_s") is not None
        self.assertTrue(self.wait_for(ready, 15), "waiting for both paired listeners' command ports")
        return [json.loads(self.side_file(side, "pair.json").read_text()) for side in ("here", "peer")]

    def test_pair_and_run_two_macs_over_the_cable(self):
        self.mark("cable")
        _, lines, _ = self.on("here", "status")
        self.assertIn("Press Connect on both", lines[-1]["link"]["why"])
        here, peer = self.pair_up()
        self.assertEqual((here["key"], here["code"], here["peer_name"], peer["peer_name"]), (peer["key"], peer["code"], "peer", "here"))
        self.assertRegex(here["code"], r"^\d{4}$")
        self.assertEqual(self.side_file("here", "pair.json").stat().st_mode & 0o777, 0o600)
        self.assertFalse(self.side_file("here", "pairing.json").exists())
        _, lines, _ = self.on("here", "status", "--deep")
        link = lines[-1]["link"]
        self.assertEqual((link["stage"], link["peer"], link["common"], link["why"], link["paired"], link["code"]),
                         (4, "peer", "venv-9.0.0-9.0.1", None, True, here["code"]))
        # Getting, serving and stopping reach the other Mac over the channel, never ssh.
        self.assertEqual(self.pull("fake/model", "--pair")["peer"], "ok")
        p, port = self.serve("--model", "fake/model", "--pair", "--pipeline")
        self.assertTrue(self.wait_for(lambda: self.ranks("peer")))
        self.assertIn("--pipeline", self.ranks("peer")[0])
        self.assertIn("--prefill-step-size 256", self.ranks("peer")[0])
        self.assert_hooked()
        self.assertEqual(json.loads(self.side_file("peer", "busy.json").read_text())["by"], "here")
        ring = json.loads(self.side_file("here", "hostfile.json").read_text())
        self.assertEqual(ring, [["127.0.0.1:32323"], ["127.0.0.1:32324"]])
        self.assertEqual(json.loads(self.side_file("peer", "rank-hostfile.json").read_text()), ring)
        self.assertEqual(self.on("here", "status")[1][-1]["link"]["stage"], 5)
        code, lines, err = self.on("here", "peer-usage")
        self.assertEqual(code, 0, err)
        self.assertGreater(lines[-1]["model_gb"], 0)
        self.mlx("stop")
        p.wait(timeout=30)
        self.assertTrue(self.wait_for(lambda: not self.ranks("peer"), 5))
        self.assertEqual(self.ranks("here"), [])
        self.assertFalse(self.side_file("peer", "busy.json").exists())
        self.assertFalse((self.root / "ssh.log").exists())
        # Unpairing tells the other Mac, and both listens end.
        self.assertEqual(self.on("here", "unpair")[0], 0)
        self.assertFalse(self.side_file("peer", "pair.json").exists())
        for listener in self.listeners.values():
            listener.wait(timeout=15)

    def test_channel_refuses_what_is_not_signed_allowed_and_fresh(self):
        here, _ = self.pair_up()
        state = json.loads(self.side_file("here", "link.json").read_text())
        spec = importlib.util.spec_from_file_location("mlx_cluster_channel", HELPER)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        me = json.loads(self.side_file("here", "node.json").read_text())["id"]

        def ask(body, key=here["key"], signed=True):
            body = dict({"op": "run", "v": 1, "id": me, "ts": time.time(), "nonce": os.urandom(8).hex()}, **body)
            with socket.create_connection((state["peer_ip"], state["peer_port"]), timeout=10) as s:
                s.sendall((json.dumps(module.sign(body, key) if signed else body) + "\n").encode())
                return [json.loads(l) for l in s.makefile("rb")]
        self.assertEqual(ask({"args": ["facts"]})[-1]["_exit"], 0)
        self.assertIn("signature", ask({"args": ["facts"]}, signed=False)[-1]["_err"])
        self.assertIn("signature", ask({"args": ["facts"]}, key="00" * 32)[-1]["_err"])
        self.assertIn("old", ask({"args": ["facts"], "ts": time.time() - 600})[-1]["_err"])
        again = {"args": ["facts"], "nonce": "same-nonce"}
        self.assertEqual(ask(again)[-1]["_exit"], 0)
        self.assertIn("replayed", ask(again)[-1]["_err"])
        for args in (["serve", "--model", "fake/model"], ["config", "--peer", "x"], ["update"], ["pull", "fake/model", "--pair"], ["listen"], []):
            self.assertIn("not allowed", ask({"args": args})[-1]["_err"], args)
        self.assertIn("not pairing", ask({"op": "pair", "pub": "2"}, signed=False)[-1]["_err"])   # no key exchange after [Connect] ended

    def test_rank_ends_itself_when_the_beats_stop(self):
        self.pair_up()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        self.assertTrue(self.wait_for(lambda: self.ranks("peer")))
        p.kill(); p.wait()   # rank 0's helper gone without a word (the app force quit)
        subprocess.run(["/usr/bin/pkill", "-KILL", "-f", str(self.root / "here" / ".ai-illuminati")], capture_output=True)
        self.assertTrue(self.wait_for(lambda: not self.ranks("peer") and not self.side_file("peer", "busy.json").exists(), 15))

    def test_other_rank_dies_ends_the_run_with_its_reason(self):
        # Waiting on the CPU, rank 0 would wait for a dead rank 1 until the answer's time ran out: the beat hears it ended.
        self.pair_up()
        self.pull("fake/model", "--pair")
        self.mark("rank1-dies")
        p, port = self.serve("--model", "fake/model", "--pair", "--pipeline")
        self.assertEqual(p.wait(timeout=20), 5)
        err = p.stderr.read()
        self.assertIn("The other Mac's rank stopped: RuntimeError: [METAL]", err)
        self.assertIn("kIOGPUCommandBufferCallbackErrorTimeout", err)
        self.assertEqual(self.ranks("here"), [])
        self.assertFalse(self.side_file("peer", "busy.json").exists())

    def test_other_app_gone_cleans_both_macs(self):
        self.pair_up()
        self.pull("fake/model", "--pair")
        p, port = self.serve("--model", "fake/model", "--pair")
        self.assertTrue(self.wait_for(lambda: self.ranks("peer")))
        self.listeners["peer"].kill()   # the other Mac's app is gone (or the cable): beats fail
        self.assertEqual(p.wait(timeout=30), 3)
        self.assertEqual(self.ranks("here"), [])
        self.assertTrue(self.wait_for(lambda: not self.ranks("peer"), 15))
        self.assertFalse(self.side_file("here", "pending.json").exists())   # nothing left to retry: the rank cleaned itself
        self.assertTrue(self.wait_for(lambda: "not open" in (self.on("here", "status")[1][-1]["link"]["why"] or ""), 15))

    def test_why_not_order_when_paired(self):
        self.mark("cable"); self.mark("bridge-off")
        self.on("here", "pair", "--start")
        self.assertIn("Thunderbolt Bridge is off", self.on("here", "status")[1][-1]["link"]["why"])
        self.mark("bridge-off", False)
        self.assertIn("other Mac too", self.on("here", "status")[1][-1]["link"]["why"])
        self.on("here", "pair", "--cancel")
        self.assertIn("Press Connect on both", self.on("here", "status")[1][-1]["link"]["why"])

    def test_missing_model_disk_refuses(self):
        hub = self.root / "here/.cache/huggingface/hub"
        hub.parent.mkdir(parents=True)
        hub.symlink_to(self.root / "gone-disk/hf-hub")
        code, lines, _ = self.mlx("pull", "fake/model")
        self.assertIn("external disk", lines[-1]["here_error"])
        self.assertFalse((self.root / "gone-disk").exists())   # nothing made in its place
        self.assertFalse(self.mlx("facts")[1][-1]["hub_ok"])
        code, lines, _ = self.mlx("serve", "--model", "fake/model")
        self.assertEqual(code, 2)

    def test_memory_rule(self):
        spec = importlib.util.spec_from_file_location("mlx_cluster_memory", HELPER)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        module.RESERVE_GB = 1.5
        module.KO = False                             # the refusal's reason is checked in English
        mem = {"gpu_limit_gb": 10.7, "available_gb": 7.0, "pressure": 1, "swap_used_gb": 2.0}
        module.check_memory(mem, 5.0, "Here")
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 10.5, "Here")    # over the GPU limit
        module.check_memory(mem, 6.0, "Here")         # 0.5 GB into the spare: pressure normal, swap steady
        module.check_memory(mem, 8.0, "Here")         # the whole spare and 1 GB of other apps: macOS compresses them
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 8.1, "Here")     # more than that
        with self.assertRaises(module.Refused) as refused:
            module.check_memory(dict(mem, pressure=2), 6.0, "Here")   # pushing only while pressure is normal
        self.assertIn("pressure", str(refused.exception))             # the refusal says why it did not push
        module.RESERVE_GB = 0
        module.check_memory(mem, 8.0, "Here")         # no spare: still 1 GB of other apps at most
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 8.1, "Here")
        module.RESERVE_GB = 1.5
        # Read again while short: memory freed meanwhile counts; swap that grew meanwhile leaves only the edge.
        later = iter([dict(mem, available_gb=7.2), dict(mem, available_gb=10.0)])
        self.assertEqual(module.check_memory(mem, 8.5, "Here", read=lambda: next(later), wait=5)["available_gb"], 10.0)
        module.check_memory(mem, 6.0, "Here", read=lambda: dict(mem, swap_used_gb=2.5), wait=1)
        with self.assertRaises(module.Refused) as refused:
            module.check_memory(mem, 6.6, "Here", read=lambda: dict(mem, swap_used_gb=2.5), wait=1)
        self.assertIn("Swap grew", str(refused.exception))
        # Picked by hand (--push): starts whenever it fits physically (all but wired memory and the floor), whatever the
        # spare and the pressure but critical; the GPU limit still holds. A Mac without wired memory read: the spare rule.
        mem = dict(mem, total_gb=18.0, wired_gb=2.6, available_gb=4.4)
        module.check_memory(mem, 9.3, "Here", push=True)                       # 6.4 GB into other apps: 13.4 GB fits
        module.check_memory(dict(mem, pressure=2), 9.3, "Here", push=True)     # also under warn
        with self.assertRaises(module.Refused) as refused:
            module.check_memory(dict(mem, pressure=4), 9.3, "Here", push=True)
        self.assertIn("critical", str(refused.exception))
        self.assertIn("not enough memory", str(refused.exception))             # the app reads it as a memory refusal
        with self.assertRaises(module.Refused):
            module.check_memory(dict(mem, pressure=4, available_gb=15.0), 9.3, "Here", push=True)   # critical: not even when it fits
        module.check_memory(dict(mem, pressure=4, available_gb=15.0), 9.3, "Here")   # the app's own pick keeps its old rule
        with self.assertRaises(module.Refused):
            module.check_memory(dict(mem, gpu_limit_gb=9.0), 9.3, "Here", push=True)   # over the GPU limit
        with self.assertRaises(module.Refused) as refused:
            module.check_memory(dict(mem, wired_gb=10.0, gpu_limit_gb=13.3), 9.3, "Here", push=True)
        self.assertIn("wired", str(refused.exception))                         # 18 - 10 - 2 = 6 GB at most
        with self.assertRaises(module.Refused):
            module.check_memory(dict(mem, gpu_limit_gb=13.3), 9.3, "Other", push=True, floor=7.0)   # the other Mac's bigger floor
        old = {k: v for k, v in mem.items() if k != "wired_gb"}
        with self.assertRaises(module.Refused):
            module.check_memory(old, 9.3, "Here", push=True)
        with self.assertRaises(module.Refused):
            module.check_memory(mem, 9.3, "Here")                              # not picked by hand: the spare rule
        here = module.memory()
        self.assertGreater(here["total_gb"], 0)
        self.assertLessEqual(here["available_gb"], here["total_gb"])
        self.assertIn(here["pressure"], (1, 2, 4))
        self.assertGreater(here["gpu_limit_gb"], 0)
        self.assertLess(here["wired_gb"], here["total_gb"])

    # MARK: weights over the cable (mlx_stream.py)

    def big_model(self, side, repo="fake/big", layers=4):
        """A model in `side`'s cache: two shards, layers split across them, an index, a tokenizer and a config. Each
        tensor's bytes say its name, so what arrives can be checked. Returns {name: bytes}."""
        snap = self.root / side / ".cache/huggingface/hub" / ("models--" + repo.replace("/", "--")) / "snapshots/abc"
        snap.mkdir(parents=True)
        (snap.parents[1] / "refs").mkdir(); (snap.parents[1] / "refs/main").write_text("abc")
        names = ["model.embed_tokens.weight"] + ["model.layers.%d.mlp.weight" % i for i in range(layers)] + ["model.norm.weight", "lm_head.weight"]
        data = dict((n, (n.encode() * 3)[:40] + b"\0" * (len(n) % 8)) for n in names)
        half = 1 + layers // 2
        shards = {"model-00001-of-00002.safetensors": names[:half], "model-00002-of-00002.safetensors": names[half:]}
        for f, keys in shards.items():
            (snap / f).write_bytes(safetensors(dict((k, ("U8", [len(data[k])], data[k])) for k in keys)))
        (snap / "model.safetensors.index.json").write_text(json.dumps({"weight_map": dict((k, f) for f, keys in shards.items() for k in keys)}))
        (snap / "config.json").write_text(json.dumps({"num_hidden_layers": layers}))
        (snap / "tokenizer.json").write_text("{}")
        (snap / "notes.md").write_text("not sent")
        return data

    def stream_module(self):
        """mlx_stream.py with the pretend mlx on the path (this test process has no real MLX)."""
        if str(self.root / "fakelm") not in sys.path:
            sys.path.insert(0, str(self.root / "fakelm"))
        for name in [n for n in sys.modules if n == "mlx" or n.startswith(("mlx.", "mlx_lm"))]:
            del sys.modules[name]
        spec = importlib.util.spec_from_file_location("mlx_stream_test", HELPER.parent / "mlx_stream.py")
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        self.addCleanup(lambda: sys.path.remove(str(self.root / "fakelm")))
        return module

    def helper_module(self, side="here"):
        spec = importlib.util.spec_from_file_location("mlx_cluster_stream_" + side, HELPER)
        module = importlib.util.module_from_spec(spec)
        os.environ["MLX_CLUSTER_HOME"] = str(self.side_file(side, ""))
        try:
            spec.loader.exec_module(module)
        finally:
            os.environ.pop("MLX_CLUSTER_HOME")
        module.KO = False
        return module

    def test_manifest_and_transfer(self):
        data = self.big_model("here")
        stream = self.stream_module()
        snap = str(self.root / "here/.cache/huggingface/hub/models--fake--big/snapshots/abc")
        for rank, want in ((1, ["model.embed_tokens.weight", "model.layers.0.mlp.weight", "model.layers.1.mlp.weight", "model.norm.weight", "lm_head.weight"]),
                           (0, ["model.embed_tokens.weight", "model.layers.2.mlp.weight", "model.layers.3.mlp.weight", "model.norm.weight", "lm_head.weight"])):
            m = stream.manifest(snap, rank, 2, chunk=100)   # mlx_lm's split: rank 1 the first layers, rank 0 the last
            tensors = [t for c in m["chunks"] for t in c["tensors"]]
            self.assertEqual(sorted(t["name"] for t in tensors), sorted(want))
            self.assertEqual((m["start"], m["end"], m["layers"], m["expected_missing"]), ((0, 2, 4, []) if rank else (2, 4, 4, [])))
            for t in tensors:   # the byte range of each tensor in its shard is exactly its data
                with open(os.path.join(snap, t["file"]), "rb") as f:
                    f.seek(t["offset"]); self.assertEqual(f.read(t["nbytes"]), data[t["name"]], t["name"])
            self.assertTrue(all(c["bytes"] <= 100 or len(c["tensors"]) == 1 for c in m["chunks"]))
            self.assertGreater(len(m["chunks"]), 1)
        self.assertEqual(sorted(x["name"] for x in m["meta"]), ["config.json", "model.safetensors.index.json", "tokenizer.json"])
        # Sent and received on this Mac: the bytes as they are in the files, the metadata into the run's folder.
        helper = self.helper_module()
        m = stream.manifest(snap, 1, 2, chunk=100)
        sender = helper.WeightSender(m, snap, "secret", "run-1", bind=("127.0.0.1", None)).start()
        cfg = {"ip": "127.0.0.1", "port": sender.port, "token": "secret", "run": "run-1", "repo": "fake/big", "dir": str(self.root / "got")}
        status = stream.Status(cfg["dir"])
        got = stream.fetch_meta(cfg, status)
        self.assertEqual(got["total"], m["total"])
        self.assertEqual(sorted(os.listdir(cfg["dir"])), sorted(["config.json", "model.safetensors.index.json", "tokenizer.json", stream.PLACEHOLDER, "status.json"]))
        self.assertEqual(os.path.getsize(os.path.join(cfg["dir"], stream.PLACEHOLDER)), 0)
        weights = stream.receive(cfg, got, status, lines=3, budget=60)   # chunks over 60 bytes go one at a time
        self.assertEqual(dict((k, v.data) for k, v in weights.items()), dict((k, data[k]) for k in weights))
        self.assertEqual(len(weights), 5)
        self.assertEqual((status.got, status.total), (sum(len(stream.chunk_header(c)) + c["bytes"] for c in m["chunks"]),) * 2)
        self.assertTrue(sender.done and sender.closed.is_set())   # the receiver said done: nothing more is served
        # Another token, or a sender gone in the middle of a chunk: an error, never part of the weights.
        sender = helper.WeightSender(m, snap, "secret", "run-1", bind=("127.0.0.1", None)).start()
        with self.assertRaisesRegex(stream.StreamError, "refused"):
            stream.fetch_meta(dict(cfg, token="other", port=sender.port))
        sender.close()
        cut = socket.socket(); cut.bind(("127.0.0.1", 0)); cut.listen(1)
        def answer_short():
            conn, _ = cut.accept(); conn.makefile("rb").readline()
            conn.sendall(b'{"ok": true, "size": 1000}\n' + b"x" * 10); conn.close()
        threading.Thread(target=answer_short, daemon=True).start()
        with self.assertRaisesRegex(stream.StreamError, "cut at 10 of 1000"):
            stream.Line(dict(cfg, port=cut.getsockname()[1])).ask("chunk", i=0)
        cut.close()
        # The byte budget: a chunk larger than all of it waits until nothing else is held, then goes alone.
        budget = stream.Budget(100)
        self.assertEqual((budget.take(60), budget.take(40)), (60, 40))
        self.assertIsNone(budget.take(500, stop=lambda: True))   # full: it would wait (stopped here)
        budget.give(60); budget.give(40)
        self.assertEqual(budget.take(500), 100)

    def run_rank(self, cfg, extra_env=None):
        """A rank process with the ranks' sitecustomize and the pretend mlx_lm: (exit code, output)."""
        helper = self.helper_module()
        site = helper.wait_hook()
        self.assertTrue(os.path.exists(os.path.join(site, "illuminati_stream.py")))
        env = dict(os.environ, PYTHONPATH=os.pathsep.join([site, str(self.root / "fakelm")]), MLX_RANK="1", **(extra_env or {}))
        env.pop("ILLUMINATI_STREAM", None)
        if cfg is not None:
            env["ILLUMINATI_STREAM"] = json.dumps(cfg)
        code = ("import mlx_lm.utils as u, mlx.core as mx\n"
                "class G:\n    def rank(self): return 1\n    def size(self): return 2\n"
                "model, _ = u.sharded_load('fake/big', G())\nprint(sorted(model.weights), mx.loads)\n")
        out = subprocess.run([PY, "-c", code], env=env, capture_output=True, text=True, timeout=60)
        return out.returncode, out.stdout + out.stderr

    def test_hooks_load_over_the_cable_and_check_every_weight(self):
        data = self.big_model("here")
        stream = self.stream_module()
        helper = self.helper_module()
        snap = str(self.root / "here/.cache/huggingface/hub/models--fake--big/snapshots/abc")
        m = stream.manifest(snap, 1, 2, chunk=100)
        folder = self.root / "peer/.ai-illuminati/mlx/stream/run-1"
        cfg = lambda port: {"ip": "127.0.0.1", "port": port, "token": "t", "run": "run-1", "repo": "fake/big", "dir": str(folder)}
        sender = helper.WeightSender(m, snap, "t", "run-1", bind=("127.0.0.1", None)).start()
        code, out = self.run_rank(cfg(sender.port))
        self.assertEqual(code, 0, out)
        self.assertIn(str(sorted(t["name"] for c in m["chunks"] for t in c["tensors"])), out)   # every weight of rank 1, loaded
        self.assertEqual(json.loads((folder / "status.json").read_text())["state"], "ready")
        self.assertFalse([f for f in os.listdir(folder) if f.endswith(".safetensors") and os.path.getsize(folder / f)])   # no weights on disk
        # A manifest that leaves a weight out (as a wrong split would): the rank stops with an error instead of loading part.
        short = json.loads(json.dumps(m))
        short["chunks"][0]["tensors"].pop(0)
        short["chunks"][0]["bytes"] = sum(t["nbytes"] for t in short["chunks"][0]["tensors"])
        sender = helper.WeightSender(short, snap, "t", "run-1", bind=("127.0.0.1", None)).start()
        code, out = self.run_rank(cfg(sender.port))
        self.assertEqual(code, 3, out)
        self.assertIn("StreamError: 1 weights did not come over the cable (model.embed_tokens.weight)", out)
        self.assertEqual(json.loads((folder / "status.json").read_text())["state"], "error")
        sender.close()
        # Nobody sends (the other Mac gone): an error at once. Without ILLUMINATI_STREAM nothing is hooked: offline, not here.
        code, out = self.run_rank(cfg(free_port()))
        self.assertEqual(code, 3, out)
        self.assertIn("could not get the model's files from the other Mac", out)
        code, out = self.run_rank(None)
        self.assertNotEqual(code, 0)
        self.assertIn("offline and fake/big is not on this Mac", out)
        self.assertNotIn("StreamError", out)

    def test_two_macs_send_the_weights_to_the_mac_without_the_model(self):
        self.pair_up()
        self.big_model("here")
        # Older apps get no weights: facts says whether this app can take them.
        self.assertEqual(self.on("peer", "facts")[1][-1]["stream"], 1)
        p, port = self.serve("--model", "fake/big", "--pair", "--pipeline")
        folder = self.side_file("peer", "stream")
        ready = lambda: any((d / "status.json").exists() and json.loads((d / "status.json").read_text()).get("state") == "ready"
                            for d in folder.iterdir()) if folder.exists() else False
        self.assertTrue(self.wait_for(ready, 30), (self.side_file("peer", "rank.log").read_text() if self.side_file("peer", "rank.log").exists() else ""))
        run = json.loads(self.side_file("here", "run.json").read_text())
        self.assertEqual(run["stream"], "out")
        busy = json.loads(self.side_file("peer", "busy.json").read_text())
        self.assertEqual(busy["model"], "fake/big")
        self.assertFalse(self.root.joinpath("peer/.cache/huggingface/hub/models--fake--big").exists())   # nothing in its model folder
        received = folder / run["id"]
        self.assertFalse([f for f in os.listdir(received) if f.endswith(".safetensors") and os.path.getsize(received / f)])
        self.assertEqual(stat_mode(received / "stream.json"), 0o600)
        time.sleep(2)   # a few beats (every 0.5 s here): serve hears the ready
        self.mlx("stop")
        p.wait(timeout=30)
        out = p.stdout.read()
        lines = [json.loads(l) for l in out.splitlines() if l.startswith('{"stage"')]
        err = p.stderr.read()
        self.assertIn("ready", [l.get("state") for l in lines], out + err)
        self.assertIn("Cable transfer done", err)
        self.assertTrue(self.wait_for(lambda: not received.exists(), 10))   # what came in goes with the run
        self.assertTrue(self.side_file("here", "stream-cache").exists())    # the manifest stays for the next start

    def test_two_macs_receive_the_weights_from_the_mac_with_the_model(self):
        self.pair_up()
        self.big_model("peer")
        p, port = self.serve("--model", "fake/big", "--pair", "--pipeline")
        run = json.loads(self.side_file("here", "run.json").read_text())
        self.assertEqual(run["stream"], "in")
        status = self.side_file("here", "stream") / run["id"] / "status.json"
        self.assertTrue(self.wait_for(lambda: status.exists() and json.loads(status.read_text())["state"] == "ready", 30))
        self.assertFalse(self.root.joinpath("here/.cache/huggingface/hub/models--fake--big").exists())
        self.mlx("stop")
        p.wait(timeout=30)
        self.assertIn("This Mac does not have the model", p.stderr.read())
        self.assertFalse(status.parent.exists())
        self.assertTrue(self.wait_for(lambda: not self.ranks("peer"), 10))

    def test_model_on_neither_mac_or_split_by_tensors_is_refused(self):
        self.pair_up()
        code, lines, _ = self.mlx("serve", "--model", "fake/big", "--pair", "--pipeline")
        self.assertEqual(code, 2)
        self.assertIn("is not on this Mac", lines[-1]["error"])
        self.big_model("peer")
        code, lines, _ = self.mlx("serve", "--model", "fake/big", "--pair")   # by tensors: each Mac reads its own files
        self.assertEqual(code, 2)
        self.assertIn("is not on this Mac", lines[-1]["error"])
        self.assertFalse(self.side_file("peer", "busy.json").exists())

    def test_prep_for_weights_over_the_cable(self):
        code, lines, err = self.on("peer", "prep", "--venv", "venv-9.0.0-9.0.1", "--model", "fake/big", "--run", "r1", "--stream-gb", "0.001")
        self.assertEqual(code, 0, err)   # not on this Mac, and ready: its part comes over the cable
        self.assertEqual(json.loads(self.side_file("peer", "busy.json").read_text())["model"], "fake/big")
        self.on("peer", "release")
        code, lines, _ = self.on("peer", "prep", "--venv", "venv-9.0.0-9.0.1", "--model", "fake/big", "--run", "r2", "--stream-gb", "100000")
        self.assertEqual(code, 2)
        self.assertIn("cannot fit its memory", lines[-1]["error"])
        code, lines, _ = self.on("peer", "prep", "--venv", "venv-9.0.0-9.0.1", "--model", "fake/big", "--run", "r3")
        self.assertIn("must be on both", lines[-1]["error"])   # without --stream-gb the model must be there, as before

    def test_peer_watch_ends_a_run_under_critical_pressure(self):
        helper = self.helper_module()
        answers = [(True, {"pressure": 1}, ""), (True, {"pressure": 4}, ""), (False, None, "cable"), (True, {"pressure": 4}, ""), (True, {"pressure": 2}, "")]
        watch = helper.PeerWatch(lambda: answers.pop(0), every=999)
        watch.check(now=100); self.assertEqual(watch.critical_for(now=100), 0)
        watch.check(now=110); self.assertEqual(watch.critical_for(now=125), 15)
        watch.check(now=125); self.assertEqual(watch.critical_for(now=140), 30)   # a failed read changes nothing
        watch.check(now=140); self.assertEqual(watch.critical_for(now=150), 40)   # still critical: counted from the first
        watch.check(now=150); self.assertEqual(watch.critical_for(now=160), 0)    # warn only: the count starts over
        # A run whose weights come over the cable is loaded only when the rank says ready, not when the port answers.
        # Room for both connections: nothing accepts them, and with a backlog of 1 macOS 27 times the second out.
        server = socket.socket(); server.bind(("127.0.0.1", 0)); server.listen(8)
        try:
            ready, started = [False], {"up": False}
            helper.pressure = lambda: 1
            self.assertIsNone(helper.loading_guard(server.getsockname()[1], started, None, lambda: ready[0]))
            self.assertFalse(started["up"])
            ready[0] = True
            self.assertIsNone(helper.loading_guard(server.getsockname()[1], started, None, lambda: ready[0]))
            self.assertTrue(started["up"])
        finally:
            server.close()

    def test_loading_guard(self):
        spec = importlib.util.spec_from_file_location("mlx_cluster_guard", HELPER)
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        module.KO = False
        level = [1]
        module.pressure = lambda: level[0]
        sock = socket.socket(); sock.bind(("127.0.0.1", 0)); port = sock.getsockname()[1]; sock.close()   # nothing listens
        started = {"up": False}
        self.assertIsNone(module.loading_guard(port, started))
        level[0] = 4
        self.assertIn("not enough memory", module.loading_guard(port, started))   # critical while loading: stops, a memory refusal
        server = socket.socket(); server.bind(("127.0.0.1", 0)); server.listen(1)
        try:
            self.assertIsNone(module.loading_guard(server.getsockname()[1], started))   # loaded: no longer watched
            self.assertTrue(started["up"])
            self.assertIsNone(module.loading_guard(port, started))
        finally:
            server.close()
        # Two Macs: the other Mac's critical pressure while loading stops both; asked at most every CHECK_S seconds.
        level[0] = 1
        asked = []
        def peer():
            asked.append(1)
            return True, {"pressure": 4 if len(asked) > 1 else 1}, ""
        started = {"up": False}
        self.assertIsNone(module.loading_guard(port, started, peer))
        self.assertIsNone(module.loading_guard(port, started, peer))           # not asked again so soon
        self.assertEqual(len(asked), 1)
        started["peer_at"] = 0
        self.assertIn("Other Mac: not enough memory", module.loading_guard(port, started, peer))


if __name__ == "__main__":
    unittest.main()
