#!/usr/bin/env python3
"""MLX models for AI Illuminati, on this Mac or on two Macs joined by a Thunderbolt cable.

The app runs this helper; it adds no server of its own. One Mac: the official `mlx_lm server`. Two Macs: each Mac runs
`mlx_lm server` with its own MLX_RANK and the same ring hostfile (what the official `mlx.launch` does), and only the Mac
that chats (rank 0) opens HTTP on 127.0.0.1.

Two ways to reach the other Mac:
- Paired (the default): both apps keep `listen` running. It finds the other Mac over the cable (a UDP hello on the
  Thunderbolt Bridge only), and the first [Connect] on both Macs makes a shared key (Diffie-Hellman over the cable, a
  4-digit code both screens show). Every later command is a signed request on a TCP port bound to the bridge, and only
  the commands in ALLOWED run. A rank 1 ends itself when rank 0's beat stops for BEAT_LIMIT seconds (cable out, the
  other app gone), so nothing has to reach it to clean up.
- ssh (advanced, `config --peer`): commands go over ssh (the Tailscale name); this file is sent over ssh
  (`python3 - <command>`), so the other Mac needs no copy, and cleaning up still reaches it without the cable.

Commands (JSON on stdout with --json; progress as one JSON object per line):
  status [--deep]          this Mac, the link to the other Mac and, with --deep, the other Mac
  config [--peer H] [--my-ip IP] [--peer-ip IP] [--clear]   the ssh way
  listen [--parent PID]    kept running by the app while it is paired or pairing (ends with the app)
  pair --start [--wait S] | pair --cancel | unpair
  update [--local-only]    newest mlx + mlx-lm from PyPI into a new venv beside the old ones, self test, then switch
  models                   models in the Hugging Face cache of this Mac, and picture models (IMAGES)
  pull REPO [--revision SHA] [--pair]   official `hf download`; --pair: on both Macs. A picture model (model_index.json
                           of a supported family) is converted for mlx_image right after and its original removed
  rm REPO [--pair]
  serve --model REPO [--port 8080] [--pair [--pipeline]] [--local-ranks N] [--push]   --push: picked by hand (check_memory)
  serve --engine image --model REPO [--port 8090]   the picture server of mlx_image (this Mac only for now)
  serve --engine eye --model REPO [--port 8091]     Eye of Providence's screen model (mlx_eye, in its eye venv)
  eye-setup                the eye venv: mlx-vlm EYE_VLM beside the mlx-lm venvs, self test
  stop [--wait S] | cleanup   ends what serve started on both Macs (also orphans of a crash)
  facts | prep | rank | release | usage   asked by the other Mac (usage: memory used, the model's part, pressure)

Paired and split by layers, a model on one Mac only still runs on both: its weights for the other Mac's rank go over
the cable when the run starts, straight into that rank's memory (mlx_stream.py, WeightSender). Either way round: the
Mac that chats sends rank 1's part, or the other Mac sends rank 0's part.
  peer-usage               the other Mac's usage, for the app's menu during a two-Mac run

Only the Python standard library, and Python 3.9 (macOS's own python3) must run it.
"""
import argparse
import fcntl
import hashlib
import hmac
import json
import os
import re
import select
import shlex
import shutil
import signal
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

HOME = os.path.expanduser(os.environ.get("MLX_CLUSTER_HOME") or "~/.ai-illuminati/mlx")
REMOTE_HOME = ".ai-illuminati/mlx"   # under $HOME on the other Mac; the same place here in real use
HUB = os.path.expanduser(os.environ.get("HF_HUB_CACHE") or os.path.join(os.environ.get("HF_HOME") or "~/.cache/huggingface", "hub"))
SSH = os.environ.get("MLX_CLUSTER_SSH") or "/usr/bin/ssh"
PING = os.environ.get("MLX_CLUSTER_PING") or "/sbin/ping"
IFCONFIG = os.environ.get("MLX_CLUSTER_IFCONFIG") or "/sbin/ifconfig"
NETWORKSETUP = os.environ.get("MLX_CLUSTER_NETWORKSETUP") or "/usr/sbin/networksetup"
PYPI = os.environ.get("MLX_CLUSTER_PYPI") or "https://pypi.org/pypi"
HF_API = os.environ.get("MLX_CLUSTER_HF_API") or "https://huggingface.co/api"
HF_FILES = os.environ.get("MLX_CLUSTER_HF_FILES") or HF_API.rsplit("/api", 1)[0]   # file downloads (model_index.json)
# Picture models: converted folders inside the model folder, so moving it to another disk, the missing-disk check and
# the free-space rule all cover them too. The engine (mlx_image/) sits beside this file in the app.
IMAGES = os.path.expanduser(os.environ.get("MLX_CLUSTER_IMAGES") or os.path.join(HUB, "mlx-images"))
ENGINE = os.environ.get("MLX_CLUSTER_ENGINE") or os.path.dirname(os.path.abspath(globals().get("__file__") or "."))
IMAGE_FAMILIES = {"ZImagePipeline": "z-image", "QwenImage21Pipeline": "qwen-image-2.1"}   # = mlx_image/convert.py FAMILIES (a test checks)
# A model whose original is too large to keep whole beside its conversion comes in groups: each one is downloaded,
# converted and removed before the next (mlx_image/qwen21.py PARTS; .parts.json in the folder keeps finished groups).
IMAGE_GROUPS = {"QwenImage21Pipeline": [("dit,vae", ("transformer/*", "vae/*")), ("text", ("text_encoder/*",))]}
IMAGE_SMALL = ("model_index.json", "scheduler/*", "processor/*", "*/config.json")   # every group reads these
IMAGE_FORMAT = 1                                 # the same as mlx_image/weights.py FORMAT
IMAGE_FILES = ("*.json", "*.safetensors", "*.txt", "tokenizer/*")   # what conversion reads; no sample pictures
IMAGE_GB = float(os.environ.get("MLX_CLUSTER_IMAGE_GB") or 2.5)      # work memory over the weights (1024x1024: 2.1 GB measured)
# Eye of Providence (mlx_eye/) runs on mlx-vlm, which pins a newer transformers and pulls much more than mlx-lm: its own
# venv, so the mlx-lm venvs (and the version both Macs share) never change for it. The version tools/eye_bench.py ran.
EYE_VLM = os.environ.get("MLX_CLUSTER_EYE_VLM") or "0.8.5"
EYE_GB = float(os.environ.get("MLX_CLUSTER_EYE_GB") or 2.0)          # KV, DeltaNet state and the vision tower (3.5 GB peak with 2B, measured)
KO = (os.environ.get("AI_ILLUMINATI_LANG") or "ko") != "en"
RESERVE_GB = float(os.environ.get("MLX_CLUSTER_RESERVE_GB") or 1.5)   # left for macOS and other apps (tests set 0)
KV_GB = float(os.environ.get("MLX_CLUSTER_KV_GB") or 1.0)             # KV cache and activations for an ordinary context
BEAT_LIMIT = float(os.environ.get("MLX_CLUSTER_BEAT_S") or 10)    # rank 1 ends itself after this long without a beat
CHECK_S = float(os.environ.get("MLX_CLUSTER_CHECK_S") or 3)       # serve checks the other Mac this often (tests: shorter)
HELLO_PORT = int(os.environ.get("MLX_CLUSTER_HELLO_PORT") or 52741)
RING_PORT = int(os.environ.get("MLX_CLUSTER_RING_PORT") or 32323)   # mlx.launch's first ring port
PROTO = 1       # the paired protocol; a Mac with another number is told to update its app
APP = "ai-illuminati-mlx"
# How far short of the spare a model may still start while memory pressure is normal: push_gb() while swap holds still
# (the spare and about OTHERS_GB of other apps, which macOS compresses), edge_gb() when swap grew meanwhile. Under
# pressure: none. Both follow RESERVE_GB, so a smaller spare never lets a model reach further into other apps.
OTHERS_GB = 1.0
def push_gb(): return RESERVE_GB + OTHERS_GB
def edge_gb(): return min(OTHERS_GB, RESERVE_GB)
# A model picked by hand (serve --push) starts as Ollama starts one: whenever it fits physically, i.e. within the GPU
# limit and the memory not wired, less FLOOR_GB for macOS (the other Mac, which runs its own work, keeps one more);
# other apps go into compression and swap. Only critical memory pressure refuses it, also while it loads.
FLOOR_GB = float(os.environ.get("MLX_CLUSTER_FLOOR_GB") or 2.0)
PUSH_CACHE = ["--prompt-cache-size", "2", "--prompt-cache-bytes", "%dM" % int(KV_GB * 1024)]   # pushed: KV kept for 2 chats, KV_GB
# A rank or server from this helper's venvs, here only: another home's (a test's, the other Mac's) is not ours.
# Either spelling of the home (/tmp is /private/tmp), as the command line has the one it was started with.
# Ranks of a run over two Macs (or several here) prefill in pieces of this many tokens, not mlx_lm's 2048: the slower
# Mac's part of one piece stays well under macOS's ~5 s GPU limit (the hook below is the fix; this keeps a margin).
PAIR_PREFILL = ["--prefill-step-size", "256"]
SERVER = re.compile("(?:%s|%s)" % (re.escape(os.path.realpath(HOME)), re.escape(os.path.abspath(HOME)))
                    + r"/(?:eye-)?venv-[^ ]*/bin/python[0-9.]* -m (?:mlx_lm server|mlx_image\.server|mlx_eye\.server)")


def say(ko, en):
    return ko if KO else en


def log(message):
    print("MLX: " + message, file=sys.stderr, flush=True)


def emit(**fields):
    print(json.dumps(fields, ensure_ascii=False), flush=True)


class Refused(Exception):
    pass


def run(cmd, timeout=10, **kw):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, **kw)
    except (OSError, subprocess.TimeoutExpired) as e:
        return subprocess.CompletedProcess(cmd, 124, "", str(e))


def read_json(path, default=None):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, value, private=False):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = "%s.%d.tmp" % (path, threading.get_ident())   # listen writes from several threads
    with open(tmp, "w") as f:
        if private:
            os.chmod(tmp, 0o600)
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


# MARK: Settings ------------------------------------------------------------------------------------------------------

CONFIG = os.path.join(HOME, "cluster.json")
RUN = os.path.join(HOME, "run.json")      # what serve runs now, on the Mac that serves
BUSY = os.path.join(HOME, "busy.json")    # this Mac is the other Mac's rank 1
NODE = os.path.join(HOME, "node.json")    # this Mac's id for pairing
PAIR = os.path.join(HOME, "pair.json")    # the other Mac: id, name, shared key, code (0600)
PAIRING = os.path.join(HOME, "pairing.json")   # [Connect] is pressed: until when
LINK = os.path.join(HOME, "link.json")    # what listen sees now: addresses, the other Mac's last hello, a short log
BEAT = os.path.join(HOME, "beat.json")    # the last beat from the Mac this one is rank 1 for
ENDED = os.path.join(HOME, "rank-ended.json")   # why this Mac's rank 1 ended on its own (rank 0's beat reads it)
HOOK = os.path.join(HOME, "site")         # sitecustomize.py of the ranks (PYTHONPATH), written by wait_hook()
STREAM = os.path.join(HOME, "stream")     # <run>/: the metadata and status of a rank whose weights come over the cable
STREAM_CACHE = os.path.join(HOME, "stream-cache")   # manifests worked out before (the Mac with the model)
STREAM_SOURCE = os.path.join(ENGINE, "mlx_stream.py")   # copied beside the hook as illuminati_stream.py
STREAM_V = 1                              # = mlx_stream.VERSION; facts says it, so an older app is never sent weights
WATCH_S = float(os.environ.get("MLX_CLUSTER_WATCH_S") or 15)        # the other Mac's memory is read this often in a run
CRITICAL_S = float(os.environ.get("MLX_CLUSTER_CRITICAL_S") or 30)  # its critical pressure for this long ends the run
F_NOCACHE = 48                            # <sys/fcntl.h>: sending a model does not push this Mac's file cache out

# A rank's GPU must never wait for the other rank: macOS ends a Metal command buffer that runs over about 5 s
# (kIOGPUCommandBufferCallbackErrorTimeout), and with mlx's lazy send/recv the GPU work queued after a receive waits
# for the other Mac inside the buffer (a 27B prefill piece on the Mac mini takes longer, 2026-12-07). Evaluating each
# transfer at once moves the wait to the CPU; the GPU starts when the data is there. The same fix as exo (PR 2510)
# and oMLX (PR 4553); tried on a real `mlx_lm server --pipeline` with either rank 8-20 s late: no timeout, no slowdown.
HOOK_SOURCE = """# Written by AI Illuminati's mlx_cluster.py for the ranks of a run over two Macs; rewritten at each start.
try:
    import mlx.core as _mx

    def _waited(f):
        def call(*a, **k):
            y = f(*a, **k)
            _mx.eval(y)   # wait here, on the CPU, not in the GPU's command buffer
            return y
        call.__wrapped__ = f
        return call
    for _name in ("send", "recv", "recv_like", "all_gather"):
        _f = getattr(_mx.distributed, _name, None)
        if _f is not None and not hasattr(_f, "__wrapped__"):
            setattr(_mx.distributed, _name, _waited(_f))
except Exception:
    pass

import os as _os
if _os.environ.get("ILLUMINATI_STREAM"):
    # This rank's weights come over the cable (mlx_stream.py, beside this file as illuminati_stream.py). A rank that
    # cannot hook mlx_lm must not go on: it would find no weights, or leave the other rank waiting.
    try:
        import illuminati_stream
        illuminati_stream.install()
    except BaseException as _e:
        import sys as _sys
        _sys.stderr.write("StreamError: could not install the weight hooks: %r\\n" % (_e,))
        _sys.stderr.flush()
        _os._exit(3)
"""


def wait_hook():
    """The folder for PYTHONPATH that makes a rank wait for the other on the CPU (HOOK_SOURCE), with the weight hooks
    of mlx_stream.py beside it (used only when ILLUMINATI_STREAM is set)."""
    stream = None
    try:
        with open(STREAM_SOURCE) as f:
            stream = f.read()
    except OSError:
        pass
    for name, text in (("sitecustomize.py", HOOK_SOURCE), ("illuminati_stream.py", stream)):
        path = os.path.join(HOOK, name)
        try:
            with open(path) as f:
                if text is None or f.read() == text:
                    continue
        except OSError:
            if text is None:
                continue
        os.makedirs(HOOK, exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(text)
        os.replace(tmp, path)
    return HOOK


def hooked(env, folder=None):
    """env with the wait hook first on PYTHONPATH."""
    folder = folder or wait_hook()
    return dict(env, PYTHONPATH=os.pathsep.join([folder] + ([env["PYTHONPATH"]] if env.get("PYTHONPATH") else [])))


def config():
    return read_json(CONFIG, {}) or {}


def paired():
    info = read_json(PAIR)
    return info if isinstance(info, dict) and info.get("peer_id") and info.get("key") else None


def peer_target():
    """How to reach the other Mac: its ssh name when one is set (the advanced way), else "pair:<id>", or None."""
    peer = config().get("peer")
    if peer:
        return peer
    info = paired()
    return "pair:" + info["peer_id"] if info else None


def no_peer():
    return say("상대 Mac과 짝이 없어요. 두 Mac에서 [연결]을 눌러 주세요.", "No other Mac is paired. Press Connect on both Macs.")


def cmd_config(args):
    value = {} if args.clear else config()
    for key in ("peer", "my_ip", "peer_ip"):
        given = getattr(args, key)
        if given is not None:
            given = given.strip()
            if given:
                value[key] = given
            else:
                value.pop(key, None)
    for key in ("my_ip", "peer_ip"):
        if value.get(key) and not re.fullmatch(r"\d{1,3}(\.\d{1,3}){3}", value[key]):
            raise Refused(say("IP 주소 형식이 아니에요: ", "Not an IP address: ") + value[key])
    if value.get("peer") and not re.fullmatch(r"[A-Za-z0-9._@-]+", value["peer"]):
        raise Refused(say("ssh 이름에 쓸 수 없는 글자가 있어요: ", "The ssh name has characters it cannot have: ") + value["peer"])
    write_json(CONFIG, value)
    return value


# MARK: This Mac ------------------------------------------------------------------------------------------------------

def venvs():
    """Ready venvs, newest first: [{name, path, mlx, mlx_lm}]."""
    found = []
    try:
        names = os.listdir(HOME)
    except OSError:
        names = []
    for name in names:
        info = read_json(os.path.join(HOME, name, ".ready")) if name.startswith("venv-") else None
        if info and info.get("mlx") and info.get("mlx_lm"):
            found.append({"name": name, "path": os.path.join(HOME, name), "mlx": info["mlx"], "mlx_lm": info["mlx_lm"]})
    found.sort(key=lambda v: (version_key(v["mlx"]), version_key(v["mlx_lm"])), reverse=True)
    return found


def eye_venvs():
    """Ready eye venvs, newest first: [{name, path, mlx_vlm}]."""
    found = []
    try:
        names = os.listdir(HOME)
    except OSError:
        names = []
    for name in names:
        info = read_json(os.path.join(HOME, name, ".ready")) if name.startswith("eye-venv-") else None
        if info and info.get("mlx_vlm"):
            found.append({"name": name, "path": os.path.join(HOME, name), "mlx_vlm": info["mlx_vlm"]})
    found.sort(key=lambda v: version_key(v["mlx_vlm"]), reverse=True)
    return found


def memory():
    total = int(run(["/usr/sbin/sysctl", "-n", "hw.memsize"]).stdout.strip() or 0)
    wired = int(run(["/usr/sbin/sysctl", "-n", "iogpu.wired_limit_mb"]).stdout.strip() or 0)
    text = run(["/usr/bin/vm_stat"]).stdout
    page = int((re.search(r"page size of (\d+)", text) or [0, 16384])[1])

    def pages(label):
        m = re.search(label + r":\s+(\d+)", text)
        return int(m.group(1)) if m else 0
    free = (pages("Pages free") + pages("Pages inactive") + pages("Pages speculative") + pages("Pages purgeable")) * page
    # The rest of the file cache counts too: macOS drops it when a model loads. Free is then all that Activity Monitor
    # does not count as used (app memory, wired, compressed), as usage() reads it. Counting only the pages above kept a
    # 6 GB model out with 11 GB not in use, and another model answered instead (2026-12-05).
    if pages("Anonymous pages") > 0:
        used = (pages("Anonymous pages") - pages("Pages purgeable") + pages("Pages wired down") + pages("Pages occupied by compressor")) * page
        free = max(free, total - used)
    swap = re.search(r"used = ([\d.]+)M", run(["/usr/sbin/sysctl", "-n", "vm.swapusage"]).stdout)
    gb = 1 << 30
    # iogpu.wired_limit_mb when someone set it, else what Metal recommends, else about 2/3 of memory on Macs up to 36 GB
    # and 3/4 above (estimate).
    limit = wired * (1 << 20) if wired > 0 else metal_limit() or total * (0.67 if total <= 36 * gb else 0.75)
    return {"total_gb": round(total / gb, 1), "available_gb": round(free / gb, 1), "gpu_limit_gb": round(limit / gb, 1),
            "gpu_limit_set": wired > 0, "swap_used_gb": round(float(swap.group(1)) / 1024, 2) if swap else 0,
            "wired_gb": round(pages("Pages wired down") * page / gb, 1), "pressure": pressure()}


def pressure():
    """kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical."""
    level = run(["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"]).stdout.strip()
    return int(level) if level.isdigit() else 1


_metal = {}
def metal_limit():
    """Metal's recommendedMaxWorkingSetSize in bytes (what mlx_lm wires up to; it follows iogpu.wired_limit_mb), or 0
    when unreadable. The estimate it replaces (two thirds) was 1.7 GB under it on an 18 GB Mac (13.3 GB read)."""
    if "bytes" not in _metal:
        try:
            import ctypes
            device = ctypes.CDLL("/System/Library/Frameworks/Metal.framework/Metal")
            objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
            device.MTLCreateSystemDefaultDevice.restype = ctypes.c_void_p
            objc.sel_registerName.restype = ctypes.c_void_p
            objc.sel_registerName.argtypes = [ctypes.c_char_p]
            send = ctypes.CFUNCTYPE(ctypes.c_uint64, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
            mtl = device.MTLCreateSystemDefaultDevice()
            _metal["bytes"] = int(send(mtl, objc.sel_registerName(b"recommendedMaxWorkingSetSize"))) if mtl else 0
        except (OSError, AttributeError, ValueError):
            _metal["bytes"] = 0
    return _metal["bytes"]


def footprint(pid):
    """A process's physical footprint (Activity Monitor's Memory column, GPU memory included), 0 when unreadable."""
    try:
        import ctypes
        lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        info = ctypes.create_string_buffer(512)
        if lib.proc_pid_rusage(int(pid), 2, info) != 0:   # RUSAGE_INFO_V2; ri_phys_footprint after the uuid and 7 counters
            return 0
        return int.from_bytes(info.raw[72:80], "little")
    except (OSError, AttributeError, ValueError):
        return 0


def usage():
    """This Mac's memory as the app's menu shows it: used as Activity Monitor counts it (app memory + wired +
    compressed, no file cache), the part this helper's MLX ranks hold, swap and memory pressure (1 normal, 2 warn, 4 critical)."""
    gb = 1 << 30
    total = int(run(["/usr/sbin/sysctl", "-n", "hw.memsize"]).stdout.strip() or 0)
    text = run(["/usr/bin/vm_stat"]).stdout
    page = int((re.search(r"page size of (\d+)", text) or [0, 16384])[1])

    def pages(label):
        m = re.search(label + r":\s+(\d+)", text)
        return int(m.group(1)) if m else 0
    used = (pages("Anonymous pages") - pages("Pages purgeable") + pages("Pages wired down") + pages("Pages occupied by compressor")) * page
    level = run(["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"]).stdout.strip()
    swap = re.search(r"used = ([\d.]+)M", run(["/usr/sbin/sysctl", "-n", "vm.swapusage"]).stdout)
    model = sum(footprint(pid) for pid in server_pids())
    return {"total_gb": round(total / gb, 2), "used_gb": round(min(max(used, 0), total) / gb, 2), "model_gb": round(model / gb, 3),
            "swap_used_gb": round(float(swap.group(1)) / 1024, 2) if swap else 0, "pressure": int(level) if level.isdigit() else 1}


def cmd_usage(args):
    return usage()


def cmd_peer_usage(args):
    """The other Mac's `usage`, for the app's menu while two Macs run a model."""
    peer = peer_target()
    if not peer:
        raise Refused(no_peer())
    ok, value, err = remote(peer, ["usage", "--json"], timeout=15)
    if not ok or not isinstance(value, dict) or "used_gb" not in value:
        raise Refused(say("상대 Mac의 메모리를 읽지 못했어요: ", "Could not read the other Mac's memory: ") + (err or ""))
    return value


def disk_free_gb(path):
    while path and not os.path.exists(path):
        path = os.path.dirname(path)
    try:
        return round(shutil.disk_usage(path or "/").free / (1 << 30), 1)
    except OSError:
        return None


def hub_missing():
    """The model folder (or a folder above it) is a link whose target is gone: the external disk the models were moved
    to is not connected. Nothing may download into or serve from it then: a download would fill the internal disk."""
    path = HUB
    while path and path != os.path.dirname(path):
        if os.path.islink(path) and not os.path.exists(path):
            return True
        path = os.path.dirname(path)
    return False


def check_hub():
    if hub_missing():
        raise Refused(say("모델 폴더가 있는 외장 디스크가 연결돼 있지 않아요 (%s)." % os.path.realpath(HUB),
                          "The external disk with the model folder is not connected (%s)." % os.path.realpath(HUB)))


def model_dir(repo):
    return os.path.join(HUB, "models--" + repo.replace("/", "--"))


def repo_bytes(path):
    """A cached repo's size: its own files plus the blobs its snapshots link to (huggingface_hub 2 keeps weights in a
    store shared by all repos, hub/blobs), each counted once; a download under way counts too."""
    total, seen = 0, set()
    for root, _, files in os.walk(path):
        for f in files:
            p = os.path.join(root, f)
            real = os.path.realpath(p)
            if real in seen:
                continue
            seen.add(real)
            try:
                total += os.path.getsize(real)
            except OSError:
                pass
    return total


def pull_mark(repo):
    """What `pull` knows of a repo: {"state": "pulling"} while a download runs or after one was stopped, {"state": "done",
    "files": [...]} after one finished."""
    return os.path.join(HOME, "pulls", repo.replace("/", "--") + ".json")


def weights_complete(snapshot):
    """Without a record of the download (a model from elsewhere): every weight file the model names is there. A file
    shows in a snapshot only once it is whole; one never started leaves no trace, so `.incomplete` alone is not enough."""
    index = read_json(os.path.join(snapshot, "model.safetensors.index.json"))
    if index and isinstance(index.get("weight_map"), dict):
        return all(os.path.exists(os.path.join(snapshot, f)) for f in set(index["weight_map"].values()))
    names = [f for f in os.listdir(snapshot) if f.endswith(".safetensors")]
    for f in names:
        m = re.search(r"-(\d+)-of-(\d+)\.safetensors$", f)
        if m and not all(os.path.exists(os.path.join(snapshot, re.sub(r"-\d+-of-", "-%0*d-of-" % (len(m.group(1)), i), f)))
                         for i in range(1, int(m.group(2)) + 1)):
            return False
    return bool(names)


def complete(repo, base, snapshots):
    mark = read_json(pull_mark(repo)) or {}
    if mark.get("state") == "pulling":
        return False
    if any(f.endswith(".incomplete") for _, _, files in os.walk(base) for f in files):
        return False
    if mark.get("state") == "done" and mark.get("files"):
        return any(all(os.path.exists(os.path.join(s, f)) for f in mark["files"]) for s in snapshots)
    return any(os.path.exists(os.path.join(s, "config.json")) and weights_complete(s) for s in snapshots)


def models():
    """Models in the Hugging Face cache that have a config: [{repo, gb, complete}]."""
    found = []
    try:
        names = sorted(os.listdir(HUB))
    except OSError:
        return found
    for name in names:
        base = os.path.join(HUB, name)
        if not name.startswith("models--") or not os.path.isdir(os.path.join(base, "snapshots")):
            continue
        snapshots = [os.path.join(base, "snapshots", s) for s in os.listdir(os.path.join(base, "snapshots"))]
        if not any(os.path.exists(os.path.join(s, "config.json")) for s in snapshots):
            continue
        repo = name[len("models--"):].replace("--", "/", 1)
        found.append({"repo": repo, "gb": round(repo_bytes(base) / 1e9, 2), "complete": complete(repo, base, snapshots)})
    return found


def image_folder(repo):
    return os.path.join(IMAGES, repo.replace("/", "--"))


def image_models():
    """Converted picture models: [{repo, gb, complete, family, bits, defaults, encoder, supported}] (encoder: can start
    from a picture). A folder without a manifest
    is a conversion under way or cut short (complete false); one this helper's engine cannot run says supported false."""
    found = []
    try:
        names = sorted(os.listdir(IMAGES))
    except OSError:
        return found
    for name in names:
        folder = os.path.join(IMAGES, name)
        if name.startswith(".") or not os.path.isdir(folder):
            continue
        m = read_json(os.path.join(folder, "manifest.json")) or {}
        repo = (m.get("source") or {}).get("repo") or name.replace("--", "/", 1)
        supported = m.get("family") in IMAGE_FAMILIES.values() and m.get("format", 0) <= IMAGE_FORMAT
        mem = m.get("memory") or {}
        found.append({"repo": repo, "gb": round((m.get("bytes") or repo_bytes(folder)) / 1e9, 2),
                      # in memory while drawing: what stays loaded, and what loads only while the prompt is read
                      "resident_gb": round(mem["resident"] / 1e9, 2) if mem.get("resident") else None,
                      "transient_gb": round(mem.get("transient", 0) / 1e9, 2),
                      "complete": bool(m), "family": m.get("family"),
                      "bits": (m.get("quant") or {}).get("bits"), "defaults": m.get("defaults") or {},
                      "encoder": bool((m.get("parts") or {}).get("vae_encoder")),
                      "supported": bool(m) and supported})
    return found


def image_model(repo):
    return next((m for m in image_models() if m["repo"] == repo), None)


def busy():
    """Who uses this Mac as rank 1, or None. A busy file without a running rank is left from a crash."""
    info = read_json(BUSY)
    if not info:
        return None
    if not server_pids() and time.time() - info.get("since", 0) > 600:
        release_here()
        return None
    return info


def server_pids():
    out = run(["/usr/bin/pgrep", "-lf", "mlx_lm|mlx_image|mlx_eye"]).stdout   # pgrep: ps may be off limits in a sandbox
    pids = []
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and SERVER.search(parts[1]) and int(parts[0]) != os.getpid():
            pids.append(int(parts[0]))
    return pids


def boot_time():
    m = re.search(r"sec = (\d+)", run(["/usr/sbin/sysctl", "-n", "kern.boottime"]).stdout)
    return int(m.group(1)) if m else None


def same_boot(info):
    """False when the Mac restarted since `info` was written: its process numbers now belong to other programs."""
    boot = info.get("boot")
    return boot is None or boot == boot_time()


def command_lines(*criteria):
    out = run(["/usr/bin/pgrep", "-lf"] + list(criteria)).stdout
    return dict((int(p[0]), p[1]) for p in (l.strip().split(None, 1) for l in out.splitlines()) if len(p) == 2 and p[0].isdigit())


def serve_alive(info):
    """The run's serve is still this helper's serve (not a process that got its number after a crash or restart)."""
    pid = info.get("pid")
    if not alive(pid) or not same_boot(info):
        return False
    line = command_lines("mlx_cluster").get(pid, "")
    return " serve " in line + " "


def group_ours(info):
    """The run's process group still holds what serve started (the venv's mlx.launch or server)."""
    if not info.get("pgid") or not info.get("venv") or not same_boot(info):
        return False
    return any(info["venv"] in line for line in command_lines("-g", str(info["pgid"]), ".").values())


def running():
    info = read_json(RUN)
    if info and serve_alive(info):
        return info
    return None


def facts():
    lent = busy()
    beat = read_json(BEAT) or {}
    if lent and beat.get("run") == lent.get("run") and beat.get("at"):
        lent = dict(lent, beat_s=round(time.time() - beat["at"], 1))   # the lending Mac's card: its last beat
    return {"venvs": [{k: v[k] for k in ("name", "mlx", "mlx_lm")} for v in venvs()], "memory": memory(),
            "disk_free_gb": disk_free_gb(HUB), "models": models(), "busy": lent, "running": running(),
            "python": base_python(), "hub_ok": not hub_missing(), "proto": PROTO,
            "eye": [{k: v[k] for k in ("name", "mlx_vlm")} for v in eye_venvs()], "eye_wanted": EYE_VLM,
            "stream": STREAM_V if os.path.exists(STREAM_SOURCE) else 0}


def cmd_facts(args):
    return facts()


# MARK: The link to the other Mac -----------------------------------------------------------------------------------

def thunderbolt_ports():
    """Thunderbolt ports and whether a cable is in (status: active)."""
    text = run([NETWORKSETUP, "-listallhardwareports"]).stdout
    ports = re.findall(r"Hardware Port: Thunderbolt (?!Bridge)[^\n]*\nDevice: (\S+)", text)
    found = []
    for device in ports:
        status = re.search(r"status: (\w+)", run([IFCONFIG, device]).stdout)
        found.append({"device": device, "active": bool(status and status.group(1) == "active")})
    return found


def ip_here(ip):
    return bool(ip) and re.search(r"inet " + re.escape(ip) + r"\b", run([IFCONFIG, "-a"]).stdout) is not None


def ping(ip, device=None):
    """Round trip in ms, or None. With `device` the ping leaves by that interface: a 169.254 address is on every
    interface, and the route macOS picks for it is usually Wi-Fi's."""
    out = run([PING, "-c", "1", "-t", "1"] + (["-b", device] if device and not ip.startswith("127.") else []) + [ip], timeout=3)
    m = re.search(r"time[=<]([\d.]+) ?ms", out.stdout)
    return float(m.group(1)) if out.returncode == 0 and m else None


def ssh_args(host, timeout=5):
    return [SSH, "-o", "BatchMode=yes", "-o", "ConnectTimeout=%d" % timeout, "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2", host]


def remote_command(args):
    # The other Mac's python3 reads this file from stdin. Homebrew's first: macOS's own may be a stub without the
    # developer tools.
    quoted = " ".join(shlex.quote(a) for a in args)
    lang = "AI_ILLUMINATI_LANG=" + ("ko" if KO else "en")
    return ("for p in /opt/homebrew/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do "
            "if [ -x \"$p\" ]; then exec env %s \"$p\" - %s; fi; done; echo 'no python3' >&2; exit 127") % (lang, quoted)


def remote(host, args, timeout=20, stream=None):
    """Runs a command of this file on the other Mac: over the paired channel ("pair:<id>") or ssh. Returns (ok, parsed
    JSON or None, error text)."""
    if host.startswith("pair:"):
        return channel(["run", args], timeout, stream)
    with open(os.path.abspath(__file__), "rb") as f:
        source = f.read()
    cmd = ssh_args(host) + [remote_command(args)]
    if stream is None:
        try:
            out = subprocess.run(cmd, input=source, capture_output=True, timeout=timeout)
        except (OSError, subprocess.TimeoutExpired) as e:
            return False, None, str(e)
        text = out.stdout.decode(errors="replace").strip()
        try:
            value = json.loads(text.splitlines()[-1]) if text else None
        except ValueError:
            value = None
        return out.returncode == 0, value, out.stderr.decode(errors="replace").strip()[-600:]
    # stderr goes to a file: a pipe nobody reads until the end would stop the other side once ~64 KB of it is
    # written. The ssh ends with this helper (a cancelled download stops on the other Mac too, see pull_here).
    with tempfile.TemporaryFile() as errors:
        process = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors)
        timer = threading.Timer(timeout, process.kill)
        timer.daemon = True
        timer.start()
        last = None
        try:
            try:
                process.stdin.write(source)
                process.stdin.close()
            except OSError:   # ssh ended before it read this file (the other Mac is away): its exit code says so
                pass
            for line in process.stdout:
                try:
                    last = json.loads(line)
                    stream(last)
                except ValueError:
                    pass
            code = process.wait()
        finally:
            timer.cancel()
            if process.poll() is None:
                process.kill()
                process.wait()
        errors.seek(0)
        return code == 0, last, errors.read().decode(errors="replace").strip()[-600:]


# MARK: Paired over the cable ------------------------------------------------------------------------------------------
# Both apps keep `listen` running. Hellos go to the bridge's broadcast address once a second; requests are one JSON line
# on TCP, signed with the shared key (HMAC-SHA256 over the request with a time and a nonce), and answered with the
# command's JSON lines and {"_exit": code, "_err": text}. Sockets are bound to the bridge (IP_BOUND_IF), so nothing
# leaves or arrives by Wi-Fi or Tailscale.

ALLOWED = ("facts", "prep", "rank", "release", "usage", "update", "pull", "rm")
IP_BOUND_IF = 25   # <netinet/in.h>
# RFC 3526 group 14 (2048-bit MODP, generator 2).
DH_P = int("FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B"
           "302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6"
           "49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D"
           "670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
           "3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFFFFFFFFFF", 16)


def node_id():
    info = read_json(NODE) or {}
    if not info.get("id"):
        info = {"id": os.urandom(8).hex()}
        write_json(NODE, info)
    return info["id"]


def computer_name():
    name = os.environ.get("MLX_CLUSTER_NAME") or run(["/usr/sbin/scutil", "--get", "ComputerName"]).stdout.strip()
    return name or os.uname()[1]


def canonical(body):
    return json.dumps({k: v for k, v in body.items() if k != "mac"}, sort_keys=True, separators=(",", ":")).encode()


def sign(body, key):
    return dict(body, mac=hmac.new(bytes.fromhex(key), canonical(body), hashlib.sha256).hexdigest())


def signed_by(body, key):
    mac = body.get("mac")
    return isinstance(mac, str) and hmac.compare_digest(mac, hmac.new(bytes.fromhex(key), canonical(body), hashlib.sha256).hexdigest())


def pairing_until():
    until = (read_json(PAIRING) or {}).get("until") or 0
    return until if until > time.time() else None


def bridge_device():
    m = re.search(r"Hardware Port: Thunderbolt Bridge\nDevice: (\S+)", run([NETWORKSETUP, "-listallhardwareports"]).stdout)
    return m.group(1) if m else None


def bridge_address(device):
    """(ip, broadcast, device) of the Thunderbolt Bridge, or None while it has no IPv4 address."""
    if not device:
        return None
    m = re.search(r"inet (\d+\.\d+\.\d+\.\d+) netmask (0x[0-9a-f]+)(?: broadcast (\d+\.\d+\.\d+\.\d+))?", run([IFCONFIG, device]).stdout)
    if not m:
        return None
    ip, mask = m.group(1), int(m.group(2), 16)
    if m.group(3):
        return ip, m.group(3), device
    value = sum(int(p) << (24 - 8 * i) for i, p in enumerate(ip.split(".")))
    value |= ~mask & 0xFFFFFFFF
    return ip, ".".join(str(value >> s & 255) for s in (24, 16, 8, 0)), device


def bind_to(sock, device, ip):
    if device and not ip.startswith("127."):
        sock.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, socket.if_nametoindex(device))


def link_state():
    """What listen wrote, while it runs (it writes every second)."""
    state = read_json(LINK)
    if not state or not alive(state.get("pid")) or time.time() - (state.get("at") or 0) > 5:
        return None
    return state


def channel(request, timeout=20, stream=None):
    """One signed request to the other Mac's listen: ["run", args] runs a command there, ["beat", run], ["unpair"].
    Returns (ok, last JSON line or None, error text) like the ssh way."""
    info = paired()
    if not info:
        return False, None, no_peer()
    state = link_state() or {}
    if state.get("peer_id") != info["peer_id"] or not state.get("peer_port") or time.time() - (state.get("seen") or 0) > 15:
        return False, None, say("상대 Mac의 AI Illuminati가 응답하지 않아요 (케이블, 앱이 켜져 있는지 확인해 주세요).",
                                "The other Mac's AI Illuminati does not answer (check the cable and that the app is open).")
    body = {"op": request[0], "v": PROTO, "id": node_id(), "ts": time.time(), "nonce": os.urandom(12).hex()}
    if request[0] == "run":
        body["args"] = list(request[1])
    elif request[0] == "beat":
        body["run"] = request[1]
    data = (json.dumps(sign(body, info["key"])) + "\n").encode()
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    timer = threading.Timer(timeout, lambda: sock.shutdown(socket.SHUT_RDWR))
    timer.daemon = True
    last, code, err = None, None, ""
    try:
        bind_to(sock, state.get("device"), state["peer_ip"])
        sock.settimeout(min(timeout, 5))
        sock.connect((state["peer_ip"], state["peer_port"]))
        sock.settimeout(None)
        timer.start()
        sock.sendall(data)
        for line in sock.makefile("rb"):
            try:
                value = json.loads(line)
            except ValueError:
                continue
            if isinstance(value, dict) and "_exit" in value:
                code, err = value["_exit"], value.get("_err") or ""
                break
            last = value
            if stream:
                stream(value)
    except OSError as e:
        err = str(e)
    finally:
        timer.cancel()
        sock.close()
    if code is None:
        return False, last, err or say("상대 Mac이 답을 끝내지 않았어요.", "The other Mac did not finish its answer.")
    return code == 0, last, err


def allowed(args):
    if not isinstance(args, list) or not args or not all(isinstance(a, str) and len(a) < 8192 for a in args) or len(args) > 40:
        return False
    if args[0] not in ALLOWED or "--pair" in args:
        return False
    return args[0] != "update" or "--local-only" in args


class Listener:
    """listen's state; the TCP server's threads share it."""

    def __init__(self):
        self.id, self.name = node_id(), computer_name()
        self.lock = threading.Lock()
        old = read_json(LINK) or {}
        self.state = {"pid": os.getpid(), "v": PROTO, "id": self.id, "name": self.name, "device": None, "my_ip": None, "port": None,
                      "peer_id": None, "peer_name": None, "peer_ip": None, "peer_port": None, "seen": None,
                      "found": None, "bad_sig": None, "old_proto": None, "send_error": None, "log": (old.get("log") or [])[-12:]}
        self.address = None
        self.udp = None
        self.server = None
        self.nonces = {}
        self.joining = False

    def note(self, text):
        with self.lock:
            self.state["log"] = (self.state["log"] + [time.strftime("%H:%M ") + text])[-12:]

    def save(self):
        with self.lock:
            self.state["at"] = time.time()
            write_json(LINK, self.state)

    def close(self):
        if self.udp:
            self.udp.close()
            self.udp = None
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None

    def bind(self, address):
        self.close()
        self.address = address
        with self.lock:
            self.state.update(my_ip=address and address[0], device=address and address[2], port=None)
        if not address:
            return
        ip, _, device = address
        udp = None
        try:
            udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            udp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            udp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
            udp.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            bind_to(udp, device, ip)
            udp.bind((ip if ip.startswith("127.") else "", HELLO_PORT))
            udp.setblocking(False)
            server = Server((ip, 0), Handler, bind_and_activate=False)
            server.listener = self
            bind_to(server.socket, device, ip)
            server.server_bind()
            server.server_activate()
        except OSError as e:
            if udp:
                udp.close()
            self.address = None   # the main loop tries again on its next check (permission given, address settled)
            if self.state.get("send_error") != str(e):   # once per cause, not every retry
                self.note(say("케이블 쪽 포트를 열지 못했어요: ", "Could not open the cable's port: ") + str(e))
            with self.lock:
                self.state["send_error"] = str(e)
            return
        self.udp, self.server = udp, server
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.5}, daemon=True).start()
        with self.lock:
            self.state["port"] = server.server_address[1]
        self.note(say("케이블 주소 ", "Cable address ") + ip)

    def destinations(self):
        given = os.environ.get("MLX_CLUSTER_HELLO_TO")   # tests: two pretend Macs on 127.0.0.1
        if given:
            return [(h, int(p)) for h, p in (d.rsplit(":", 1) for d in given.split(","))]
        return [(self.address[1], HELLO_PORT)]

    def hello(self):
        info = paired()
        body = {"app": APP, "v": PROTO, "id": self.id, "name": self.name, "port": self.state["port"],
                "pairing": bool(pairing_until()), "ts": time.time()}
        data = json.dumps(sign(body, info["key"]) if info else body).encode()
        error = None
        for dest in self.destinations():
            try:
                self.udp.sendto(data, dest)
            except OSError as e:
                error = str(e)
        with self.lock:
            if error and not self.state["send_error"]:
                self.state["log"] = (self.state["log"] + [time.strftime("%H:%M ") + error])[-12:]
            self.state["send_error"] = error

    def receive(self):
        while True:
            try:
                data, addr = self.udp.recvfrom(4096)
            except (BlockingIOError, OSError):
                return
            try:
                msg = json.loads(data)
            except ValueError:
                continue
            if isinstance(msg, dict) and msg.get("app") == APP and msg.get("id") != self.id:
                self.on_hello(msg, addr[0])

    def on_hello(self, msg, ip):
        now = time.time()
        if msg.get("v") != PROTO:
            with self.lock:
                self.state["old_proto"] = now
            return
        info = paired()
        try:
            port = int(msg.get("port") or 0)
        except (TypeError, ValueError):
            return
        with self.lock:
            self.state["found"] = {"id": msg.get("id"), "name": str(msg.get("name") or "")[:80], "ip": ip, "port": port,
                                   "pairing": bool(msg.get("pairing")), "at": now}
            if info and msg.get("id") == info["peer_id"]:
                if signed_by(msg, info["key"]):
                    if self.state["seen"] is None or now - self.state["seen"] > 15:
                        self.state["log"] = (self.state["log"] + [time.strftime("%H:%M ") + say("상대 Mac 찾음", "Other Mac found")])[-12:]
                    self.state.update(peer_id=info["peer_id"], peer_name=info.get("peer_name"), peer_ip=ip, peer_port=port,
                                      seen=now, bad_sig=None)
                elif not msg.get("pairing"):
                    self.state["bad_sig"] = now
        # Both pressed Connect: the Mac with the lower id starts the key exchange.
        if msg.get("pairing") and pairing_until() and str(self.id) < str(msg.get("id")) and not self.joining and port:
            self.joining = True
            threading.Thread(target=self.join, args=(ip, port, msg.get("id")), daemon=True).start()

    def join(self, ip, port, their_id):
        try:
            secret = int.from_bytes(os.urandom(32), "big")
            request = {"op": "pair", "v": PROTO, "id": self.id, "name": self.name, "pub": "%x" % pow(2, secret, DH_P)}
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
                bind_to(sock, self.address and self.address[2], ip)
                sock.settimeout(5)
                sock.connect((ip, port))
                sock.sendall((json.dumps(request) + "\n").encode())
                answer = json.loads(sock.makefile("rb").readline() or b"{}")
            theirs = int(str(answer.get("pub") or "0"), 16)
            if answer.get("id") != their_id or not 1 < theirs < DH_P - 1:
                raise ValueError("bad answer")
            self.paired_with(their_id, answer.get("name"), ip, port, pow(theirs, secret, DH_P))
        except (OSError, ValueError) as e:
            self.note(say("짝 맺기 실패 (다시 시도해요): ", "Pairing failed (trying again): ") + str(e))
        finally:
            self.joining = False

    def answer_pair(self, request, ip):
        theirs = int(str(request.get("pub") or "0"), 16)
        if not pairing_until() or request.get("v") != PROTO or not 1 < theirs < DH_P - 1 or not request.get("id"):
            return {"_exit": 13, "_err": "not pairing"}
        secret = int.from_bytes(os.urandom(32), "big")
        found = self.state.get("found") or {}
        self.paired_with(request["id"], request.get("name"), ip, found.get("port") if found.get("id") == request["id"] else None,
                         pow(theirs, secret, DH_P))
        return {"id": self.id, "name": self.name, "pub": "%x" % pow(2, secret, DH_P)}

    def paired_with(self, their_id, name, ip, port, shared):
        ids = "|".join(sorted([str(self.id), str(their_id)]))
        key = hashlib.sha256(b"ai-illuminati-pair|" + shared.to_bytes(256, "big") + b"|" + ids.encode()).hexdigest()
        code = "%04d" % (int(hashlib.sha256(bytes.fromhex(key) + b"code").hexdigest(), 16) % 10000)
        name = str(name or "")[:80] or say("상대 Mac", "Other Mac")
        write_json(PAIR, {"peer_id": their_id, "peer_name": name, "key": key, "code": code, "since": time.time()}, private=True)
        remove(PAIRING)
        with self.lock:
            self.state.update(peer_id=their_id, peer_name=name, peer_ip=ip, peer_port=port, seen=time.time(), bad_sig=None)
        self.note(say("짝 맺음: %s · 코드 %s" % (name, code), "Paired: %s · code %s" % (name, code)))

    def fresh(self, nonce):
        now = time.time()
        with self.lock:
            self.nonces = {n: t for n, t in self.nonces.items() if now - t < 180}
            if not isinstance(nonce, str) or not nonce or nonce in self.nonces:
                return False
            self.nonces[nonce] = now
            return True


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


class Handler(socketserver.StreamRequestHandler):
    def reply(self, value):
        self.wfile.write((json.dumps(value, ensure_ascii=False) + "\n").encode())
        self.wfile.flush()

    def handle(self):
        listener = self.server.listener
        try:
            request = json.loads(self.rfile.readline(65536) or b"{}")
        except ValueError:
            return
        if not isinstance(request, dict):
            return
        try:
            if request.get("op") == "pair":
                return self.reply(listener.answer_pair(request, self.client_address[0]))
            info = paired()
            why = None
            if not info or request.get("id") != info["peer_id"] or not signed_by(request, info["key"]):
                why = "signature"
            elif not isinstance(request.get("ts"), (int, float)) or abs(time.time() - request["ts"]) > 60:
                why = "old request"
            elif not listener.fresh(request.get("nonce")):
                why = "replayed request"
            if why:
                listener.note(say("거절한 요청: ", "Refused a request: ") + why)
                return self.reply({"_exit": 13, "_err": "refused: " + why})
            with listener.lock:
                listener.state["seen"] = time.time()
            op = request.get("op")
            if op == "beat":
                run = str(request.get("run") or "")
                write_json(BEAT, {"run": run, "at": time.time()})
                ended = read_json(ENDED) or {}
                if ended.get("run") == run and (read_json(BUSY) or {}).get("run") != run:
                    self.reply({"ended": ended.get("why") or "", "line": ended.get("line")})   # rank 0 ends its run now
                elif run and (read_json(BUSY) or {}).get("run") == run:
                    status = read_json(os.path.join(stream_dir(run), "status.json"))
                    if isinstance(status, dict):
                        self.reply({"stream": status})   # weights coming over the cable: how far (serve shows it, waits for ready)
                return self.reply({"_exit": 0})
            if op == "unpair":
                remove(PAIR)
                listener.note(say("상대 Mac이 짝을 풀었어요", "The other Mac unpaired"))
                return self.reply({"_exit": 0})
            args = request.get("args")
            if op != "run" or not allowed(args):
                listener.note(say("거절한 명령: ", "Refused a command: ") + str(args)[:60])
                return self.reply({"_exit": 13, "_err": "refused: command not allowed"})
            self.run(args + ([] if "--json" in args else ["--json"]))
        except OSError:
            pass

    def run(self, args):
        """Runs this file's command here and passes its JSON lines on. A closed connection (the other Mac cancelled)
        ends the command, the way a cancelled ssh does."""
        with tempfile.TemporaryFile() as errors:
            process = subprocess.Popen([sys.executable, os.path.abspath(__file__)] + args, stdin=subprocess.DEVNULL,
                                       stdout=subprocess.PIPE, stderr=errors, start_new_session=True)
            try:
                for line in process.stdout:
                    self.wfile.write(line)
                    self.wfile.flush()
            except OSError:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except OSError:
                    pass
                process.wait()
                return
            code = process.wait()
            errors.seek(0)
            said = [l[5:] for l in errors.read().decode(errors="replace").splitlines() if l.startswith("MLX: ")]
            self.reply({"_exit": code, "_err": (said[-1] if said else "")[-600:]})


def cmd_listen(args):
    """Kept running by the app while this Mac is paired or [Connect] is pressed; ends with the app (its parent), when
    neither holds any more, or when another listen already runs."""
    os.makedirs(HOME, exist_ok=True)
    lock = open(os.path.join(HOME, "listen.lock"), "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return {"listening": False, "already": True}
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, lambda *_: sys.exit(0))
    prune_streams(keep=live_runs())
    listener = Listener()
    device = bridge_device()
    started, checked, said = time.time(), 0.0, 0.0
    try:
        while True:
            now = time.time()
            if args.parent and os.getppid() != args.parent:
                break
            if not paired() and not pairing_until() and now - started > 5:
                break
            if now - checked >= 3:
                checked = now
                address = bridge_address(device or bridge_device())
                if address != listener.address:
                    listener.bind(address)
            if listener.udp and now - said >= 1:
                said = now
                listener.hello()
                listener.save()
            if listener.udp:
                if select.select([listener.udp], [], [], 0.3)[0]:
                    listener.receive()
            else:
                listener.save()
                time.sleep(0.5)
    finally:
        listener.close()
        with listener.lock:
            listener.state["pid"] = None
        listener.save()
    return {"listening": False}


def cmd_pair(args):
    if args.cancel:
        remove(PAIRING)
        return {"pairing": False}
    os.makedirs(HOME, exist_ok=True)
    write_json(PAIRING, {"until": time.time() + args.wait})
    return {"pairing": True, "until": time.time() + args.wait}


def cmd_unpair(args):
    if paired():
        channel(["unpair"], timeout=3)   # the other Mac forgets the key too, when it is there
    remove(PAIR)
    remove(PAIRING)
    return {"paired": False}


def link(deep=False):
    """Stages: 0 no cable, 1 cable in, 2 the other Mac found and answers over the cable, 3 the other Mac answers
    commands, 4 ready (the same MLX on both), 5 two Macs running. Each check is reported on its own too."""
    cfg = config()
    ports = thunderbolt_ports()
    state = {"ports": ports, "cable": any(p["active"] for p in ports), "mode": "ssh" if cfg.get("peer") else "pair",
             "peer": cfg.get("peer"), "my_ip": cfg.get("my_ip"), "peer_ip": cfg.get("peer_ip"), "ip_set": ip_here(cfg.get("my_ip")),
             "rtt_ms": None, "ssh": None, "remote": None, "common": None, "stage": 0, "why": None}
    if state["cable"]:
        state["stage"] = 1
    target = cfg.get("peer")
    if state["mode"] == "pair":
        info, seen = paired(), link_state()
        device = (seen or {}).get("device") or bridge_device()
        address = bridge_address(device)
        state.update(my_ip=address and address[0], ip_set=address is not None, peer=info and info.get("peer_name"),
                     paired=info is not None, pairing=max(0, round(pairing_until() - time.time())) if pairing_until() else None,
                     code=info and info.get("code"), paired_since=info and info.get("since"), listening=seen is not None,
                     log=(seen or read_json(LINK) or {}).get("log", [])[-3:])
        found = (seen or {}).get("found") or {}
        fresh = lambda at: at is not None and time.time() - at < 5
        if info and seen and seen.get("peer_id") == info["peer_id"] and fresh(seen.get("seen")):
            state["peer_ip"] = seen.get("peer_ip")
            state["seen_s"] = round(time.time() - seen["seen"], 1)
            target = "pair:" + info["peer_id"]
        elif fresh(found.get("at")):
            state["peer_ip"], state["found"] = found.get("ip"), found.get("name")
        else:
            state["peer_ip"] = None
        state["bad_sig"] = bool(seen and fresh(seen.get("bad_sig")))
        state["old_proto"] = bool(seen and fresh(seen.get("old_proto")))
        state["send_error"] = (seen or {}).get("send_error")
        if state["cable"] and state["peer_ip"]:
            state["rtt_ms"] = ping(state["peer_ip"], device)
    elif deep or state["cable"]:
        if cfg.get("peer_ip"):
            state["rtt_ms"] = ping(cfg["peer_ip"])
    if deep and target:
        ok, value, err = remote(target, ["facts", "--json"], timeout=15)
        state["ssh"] = ok and value is not None
        state["remote"] = value if ok else None
        if not ok:
            state["ssh_error"] = err
    here = venvs()
    if state["remote"]:
        theirs = {(v["mlx"], v["mlx_lm"]) for v in state["remote"].get("venvs", [])}
        common = [v for v in here if (v["mlx"], v["mlx_lm"]) in theirs]
        state["common"] = common[0]["name"] if common else None
    if state["stage"] == 1 and state["rtt_ms"] is not None:
        state["stage"] = 2
        if state["ssh"]:
            state["stage"] = 3
            # The venvs stay on the internal disk: without either model folder the two Macs are not ready.
            if state["common"] and state["remote"].get("hub_ok", True) and not hub_missing():
                state["stage"] = 4
    now = running()
    if now and now.get("pair"):
        state["stage"] = 5
    state["why"] = why_not(state, cfg, deep) if state["mode"] == "ssh" else why_not_paired(state, deep)
    return state


def why_not(state, cfg, deep):
    if state["stage"] >= 4:
        return None
    if not cfg.get("peer") or not cfg.get("peer_ip") or not cfg.get("my_ip"):
        return say("두 대 설정(상대 Mac 이름, IP)이 비어 있어요.", "The two-Mac settings (other Mac's name, IPs) are empty.")
    if not state["cable"]:
        return say("Thunderbolt 케이블이 연결돼 있지 않아요.", "No Thunderbolt cable is connected.")
    if not state["ip_set"]:
        return say("이 Mac의 Thunderbolt Bridge에 %s가 없어요." % cfg["my_ip"], "This Mac's Thunderbolt Bridge does not have %s." % cfg["my_ip"])
    if state["rtt_ms"] is None:
        return say("케이블로 상대 Mac(%s)이 응답하지 않아요." % cfg["peer_ip"], "The other Mac (%s) does not answer over the cable." % cfg["peer_ip"])
    if not deep:
        return None
    if not state["ssh"]:
        return say("ssh로 %s에 접속하지 못했어요 (원격 로그인·SSH 키)." % cfg["peer"], "Could not reach %s over ssh (Remote Login, SSH key)." % cfg["peer"])
    if hub_missing() or not state["remote"].get("hub_ok", True):
        return hub_why()
    if not state["common"]:
        return say("두 Mac에 같은 MLX 버전이 없어요. [MLX 업데이트]를 눌러 주세요.", "The two Macs have no MLX version in common. Press Update MLX.")
    return None


def hub_why():
    if hub_missing():
        return say("이 Mac의 모델 폴더가 있는 외장 디스크가 연결돼 있지 않아요.", "This Mac's external disk with the model folder is not connected.")
    return say("상대 Mac의 모델 폴더가 있는 외장 디스크가 연결돼 있지 않아요.", "The other Mac's external disk with the model folder is not connected.")


def why_not_paired(state, deep):
    """The first thing in the way, in the order a person can fix it."""
    if state["stage"] >= 4:
        return None
    if not state["cable"]:
        return say("Thunderbolt 케이블을 꽂아 주세요.", "Plug in the Thunderbolt cable.")
    if not state["ip_set"]:
        return say("Thunderbolt Bridge가 꺼져 있어요. 시스템 설정 → 네트워크에서 켜 주세요.",
                   "Thunderbolt Bridge is off. Turn it on in System Settings → Network.")
    if state.get("old_proto"):
        return say("상대 Mac의 앱이 다른 버전이에요. 두 Mac의 AI Illuminati를 같은 버전으로 업데이트해 주세요.",
                   "The other Mac's app is a different version. Update AI Illuminati on both Macs to the same version.")
    if state.get("send_error") and not state["peer_ip"]:
        return say("케이블로 신호를 보내지 못했어요. 시스템 설정 → 개인정보 보호 및 보안 → 로컬 네트워크에서 AI Illuminati를 켜 주세요.",
                   "Could not send over the cable. Turn on AI Illuminati in System Settings → Privacy & Security → Local Network.")
    if state.get("bad_sig"):
        return say("짝이 바뀌었어요. 두 Mac에서 [연결]을 다시 눌러 주세요.", "The pairing changed. Press Connect again on both Macs.")
    if not state.get("paired"):
        if state.get("pairing"):
            return say("상대 Mac에서도 앱을 열고 [연결]을 눌러 주세요.", "Open the app on the other Mac too and press Connect.")
        return say("두 Mac에서 [연결]을 눌러 주세요.", "Press Connect on both Macs.")
    if not state["peer_ip"]:
        return say("상대 Mac의 AI Illuminati가 꺼져 있어요.", "AI Illuminati on the other Mac is not open.")
    if state["rtt_ms"] is None:
        return say("케이블로 상대 Mac(%s)이 응답하지 않아요." % state["peer_ip"], "The other Mac (%s) does not answer over the cable." % state["peer_ip"])
    if not deep:
        return None
    if not state["ssh"]:
        return say("상대 Mac의 앱이 응답하지 않아요: ", "The other Mac's app does not answer: ") + (state.get("ssh_error") or "")[-200:]
    if hub_missing() or not state["remote"].get("hub_ok", True):
        return hub_why()
    if not state["common"]:
        return say("두 Mac의 MLX 버전이 달라요. [MLX 업데이트]로 맞춰요.", "The two Macs have different MLX versions. Update MLX makes them match.")
    return None


def cmd_status(args):
    here = facts()
    return {"here": here, "config": config(), "link": link(deep=args.deep)}


# MARK: Install and update ------------------------------------------------------------------------------------------

def base_python():
    """A Python 3.10+ to make venvs with: Homebrew's, else any python3 on the usual paths. Kept with the pythons' dates,
    as the models window asks every few seconds."""
    paths = [p for p in ("/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3") if os.path.exists(p)]
    seen = [[p, os.path.getmtime(os.path.realpath(p))] for p in paths]
    kept = read_json(os.path.join(HOME, "python.json")) or {}
    if kept.get("seen") == seen:
        return kept.get("python")
    found = None
    for path in paths:
        out = run([path, "-c", "import sys; print('%d.%d' % sys.version_info[:2])"], timeout=20)
        if out.returncode == 0 and version_key(out.stdout.strip()) >= (3, 10):
            found = path
            break
    if os.path.isdir(HOME):
        try:
            write_json(os.path.join(HOME, "python.json"), {"seen": seen, "python": found})
        except OSError:
            pass
    return found


def latest(package):
    with urllib.request.urlopen("%s/%s/json" % (PYPI, package), timeout=20) as r:
        return json.load(r)["info"]["version"]


def update_here(progress):
    mlx, lm = latest("mlx"), latest("mlx-lm")
    name = "venv-%s-%s" % (mlx, lm)
    os.makedirs(HOME, exist_ok=True)
    # Both Macs may ask at once (each updates itself and the other right after pairing): one build at a time, and
    # the second finds the first one's `.ready` instead of wiping its folder.
    with open(os.path.join(HOME, "update.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return build_venv(name, mlx, lm, progress)


def build_venv(name, mlx, lm, progress):
    path = os.path.join(HOME, name)
    if read_json(os.path.join(path, ".ready")):
        progress(step="ready", name=name, mlx=mlx, mlx_lm=lm, changed=False)
        return name
    python = base_python()
    if not python:
        raise Refused(say("Python 3.10 이상이 없어요. 터미널에서 `brew install python`으로 설치해 주세요.",
                          "No Python 3.10 or newer. Install it in Terminal with `brew install python`."))
    # Built in its final place (a venv cannot move: its scripts name their python by path); only `.ready` makes it
    # count, so a half-made one is never used and the old venvs keep working meanwhile.
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(HOME, exist_ok=True)
    progress(step="venv", name=name, mlx=mlx, mlx_lm=lm)
    out = run([python, "-m", "venv", path], timeout=300)
    if out.returncode != 0:
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("venv를 만들지 못했어요: ", "Could not make the venv: ") + out.stderr[-400:])
    progress(step="pip", name=name)
    out = run([os.path.join(path, "bin", "python"), "-m", "pip", "install", "-q", "--disable-pip-version-check", "mlx==" + mlx, "mlx-lm==" + lm], timeout=1800)
    if out.returncode != 0:
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("설치하지 못했어요: ", "Could not install: ") + (out.stderr or out.stdout)[-400:])
    progress(step="test", name=name)
    # The picture engine runs in the same venv: its modules must import there too (tokenizers comes with mlx-lm).
    test = ("import mlx.core as mx, mlx_lm, tokenizers, importlib.metadata as m; a = mx.array([1, 2]) + 1; mx.eval(a); "
            "assert a.tolist() == [2, 3]; print(m.version('mlx'), m.version('mlx-lm'))")
    if os.path.isdir(os.path.join(ENGINE, "mlx_image")):
        test = "import mlx_image.zimage, mlx_image.engine; " + test
    out = run([os.path.join(path, "bin", "python"), "-c", test], timeout=300,
              env=dict(os.environ, PYTHONPATH=ENGINE, PYTHONDONTWRITEBYTECODE="1"))
    if out.returncode == 0:
        # What serve runs: the server's own options (--pipeline for two Macs) must still be there.
        help_ = run([os.path.join(path, "bin", "python"), "-m", "mlx_lm", "server", "--help"], timeout=300)
        if help_.returncode != 0 or "--pipeline" not in help_.stdout:
            out = help_ if help_.returncode != 0 else subprocess.CompletedProcess(help_.args, 1, "", "mlx_lm server has no --pipeline")
    if (out.returncode != 0 or out.stdout.split() != [mlx, lm] or not os.path.exists(os.path.join(path, "bin", "hf"))
            or not os.path.exists(os.path.join(path, "bin", "mlx.launch"))):
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("새 버전이 자가 시험을 통과하지 못해 옛 버전을 그대로 써요: ", "The new version failed its self test; the old one stays: ") + (out.stderr or out.stdout)[-400:])
    write_json(os.path.join(path, ".ready"), {"mlx": mlx, "mlx_lm": lm, "python": python, "made": int(time.time())})
    progress(step="ready", name=name, mlx=mlx, mlx_lm=lm, changed=True)
    return name


def build_eye_venv(progress):
    """eye-venv-EYE_VLM: mlx-vlm and what it pins, tested by importing mlx_eye the way the server does."""
    name = "eye-venv-" + EYE_VLM
    path = os.path.join(HOME, name)
    if read_json(os.path.join(path, ".ready")):
        progress(step="ready", name=name, mlx_vlm=EYE_VLM, changed=False)
        return name
    python = base_python()
    if not python:
        raise Refused(say("Python 3.10 이상이 없어요. 터미널에서 `brew install python`으로 설치해 주세요.",
                          "No Python 3.10 or newer. Install it in Terminal with `brew install python`."))
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(HOME, exist_ok=True)
    progress(step="venv", name=name, mlx_vlm=EYE_VLM)
    out = run([python, "-m", "venv", path], timeout=300)
    if out.returncode != 0:
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("venv를 만들지 못했어요: ", "Could not make the venv: ") + out.stderr[-400:])
    progress(step="pip", name=name)
    out = run([os.path.join(path, "bin", "python"), "-m", "pip", "install", "-q", "--disable-pip-version-check", "mlx-vlm==" + EYE_VLM], timeout=3600)
    if out.returncode != 0:
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("설치하지 못했어요: ", "Could not install: ") + (out.stderr or out.stdout)[-400:])
    progress(step="test", name=name)
    test = ("import mlx_eye.engine, mlx_eye.server, mlx_vlm, mlx.core as mx, importlib.metadata as m; a = mx.array([1, 2]) + 1; "
            "mx.eval(a); assert a.tolist() == [2, 3]; print(m.version('mlx-vlm'))")
    out = run([os.path.join(path, "bin", "python"), "-c", test], timeout=300, env=dict(os.environ, PYTHONPATH=ENGINE, PYTHONDONTWRITEBYTECODE="1"))
    if out.returncode != 0 or out.stdout.split() != [EYE_VLM]:
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("Eye 엔진이 자가 시험을 통과하지 못했어요: ", "The Eye engine failed its self test: ") + (out.stderr or out.stdout)[-400:])
    write_json(os.path.join(path, ".ready"), {"mlx_vlm": EYE_VLM, "python": python, "made": int(time.time())})
    progress(step="ready", name=name, mlx_vlm=EYE_VLM, changed=True)
    # The older eye venvs go, but the one a run uses.
    now = running()
    for v in eye_venvs():
        if v["name"] != name and v["path"] != (now or {}).get("venv"):
            shutil.rmtree(v["path"], ignore_errors=True)
    return name


def cmd_eye_setup(args):
    os.makedirs(HOME, exist_ok=True)
    with open(os.path.join(HOME, "update.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            return {"here": build_eye_venv(lambda **f: emit(side="here", **f))}
        except Refused as e:
            emit(side="here", step="failed", error=str(e))
            return {"here_error": str(e)}


def prune(keep=2, also=()):
    """Keeps the newest `keep` venvs, the one running and `also` (the newest the other Mac has)."""
    now = running()
    used = os.path.basename(now.get("venv", "")) if now else None
    for v in venvs()[keep:]:
        if v["name"] != used and v["name"] not in also:
            shutil.rmtree(v["path"], ignore_errors=True)


def cmd_update(args):
    result = {"here": None, "peer": None, "peer_error": None}

    def progress(**fields):
        emit(side="here", **fields)
    try:
        result["here"] = update_here(progress)
    except Refused as e:
        result["here_error"] = str(e)
        emit(side="here", step="failed", error=str(e))
    except OSError as e:   # PyPI not reachable
        result["here_error"] = say("PyPI에 접속하지 못했어요: ", "Could not reach PyPI: ") + str(e)
        emit(side="here", step="failed", error=result["here_error"])
    peer = peer_target()
    if peer and not args.local_only:
        ok, value, err = remote(peer, ["update", "--local-only", "--json"], timeout=2400,
                                stream=lambda line: line.get("side") == "here" and emit(**dict(line, side="peer")))
        if ok and value:
            result["peer"] = value.get("here")
            result["peer_error"] = value.get("here_error")
        else:
            result["peer_error"] = say("상대 Mac에 닿지 않아요. 다음에 닿을 때 다시 눌러 주세요. ", "The other Mac cannot be reached. Press it again when it can. ") + (err or "")[-200:]
    # Old venvs go only when it is known what the other Mac has: the one both share must stay for two-Mac mode.
    if args.local_only or not peer:
        prune()
    elif result["peer"]:
        prune(also=(result["peer"],))
    return result


# MARK: Models ------------------------------------------------------------------------------------------------------

def hf_files(repo, revision):
    """{file name: size} of a repo on Hugging Face, or None."""
    url = "%s/models/%s%s?blobs=true" % (HF_API, repo, "/revision/" + revision if revision else "")
    try:
        with urllib.request.urlopen(url, timeout=20) as r:
            info = json.load(r)
    except (OSError, ValueError):
        return None
    return {s["rfilename"]: s.get("size") or 0 for s in info.get("siblings", []) if s.get("rfilename")}


def image_class(repo, revision, files):
    """The pipeline class of a diffusers repo (model_index.json), or None for an ordinary (LLM) repo. Read before any
    download, so an unsupported picture model is refused at once instead of after 30 GB."""
    if "model_index.json" not in files or "config.json" in files:
        return None
    url = "%s/%s/resolve/%s/model_index.json" % (HF_FILES, repo, revision or "main")
    try:
        with urllib.request.urlopen(url, timeout=20) as r:
            return json.load(r).get("_class_name") or "?"
    except (OSError, ValueError):
        raise Refused(say("%s의 모델 정보를 읽지 못했어요." % repo, "Could not read the model info of %s." % repo))


def pull_here(repo, revision, progress):
    check_hub()
    v = venvs()
    if not v:
        raise Refused(say("MLX가 아직 없어요. [MLX 설치]를 먼저 눌러 주세요.", "MLX is not installed yet. Press Install MLX first."))
    files = hf_files(repo, revision)
    if files is None:
        raise Refused(say("Hugging Face에서 %s를 찾지 못했어요." % repo, "Could not find %s on Hugging Face." % repo))
    cls = image_class(repo, revision, files)
    if cls is not None:
        return pull_image(repo, revision, files, cls, v[0], progress)
    total = sum(files.values())
    free = disk_free_gb(HUB)
    have = repo_bytes(model_dir(repo))
    if free is not None and free - (total - have) / (1 << 30) < 15:
        raise Refused(say("디스크가 모자라요: 받은 뒤 15GB 넘게 남아야 해요 (지금 %.0fGB 남음, 모델 %.1fGB)." % (free, total / 1e9),
                          "Not enough disk: more than 15 GB must stay free (%.0f GB free now, model %.1f GB)." % (free, total / 1e9)))
    download(repo, revision, files, total, v[0], progress)


def download(repo, revision, files, total, venv, progress, include=(), mark=None):
    """The official `hf download` with progress lines; the pull mark says "pulling" until it finished. `mark`: more
    fields for the pull mark (a picture pull's "ours" must outlive a download cut on the way)."""
    cmd = [os.path.join(venv["path"], "bin", "hf"), "download", repo]
    if revision:
        cmd += ["--revision", revision]
    for pattern in include:
        cmd += ["--include", pattern]   # one pattern each: hf reads `--include a b` as a pattern and a file name, then skips the pattern
    env = dict(os.environ, HF_HUB_CACHE=HUB, HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_PROGRESS_BARS="1")
    # Until it finishes the model counts as not complete (also when this helper is killed on the way).
    write_json(pull_mark(repo), dict(mark or {}, state="pulling", revision=revision, since=time.time(), pid=os.getpid(), boot=boot_time()))

    def stop(*_):
        sys.exit(1)
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, stop)
    with tempfile.TemporaryFile() as errors:   # a file, not a pipe: hf's warnings cannot fill it and stop it
        child = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=errors, env=env, start_new_session=True)
        try:
            while child.poll() is None:
                # Over ssh a cancel shows as a broken pipe here: hf (its own session) ends with it below.
                progress(step="download", bytes=repo_bytes(model_dir(repo)), total=total)
                try:
                    child.wait(timeout=1)   # a finished download goes on at once
                except subprocess.TimeoutExpired:
                    pass
        finally:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                except OSError:
                    pass
        errors.seek(0)
        err = errors.read().decode(errors="replace")
    if child.returncode != 0:
        raise Refused(say("받지 못했어요: ", "Download failed: ") + err.strip()[-400:])
    if revision and re.fullmatch(r"[0-9a-f]{40}", revision):
        # serve loads the repo by name offline, which reads refs/main; a download of one commit leaves no ref.
        refs = os.path.join(model_dir(repo), "refs")
        os.makedirs(refs, exist_ok=True)
        with open(os.path.join(refs, "main"), "w") as f:
            f.write(revision)
    write_json(pull_mark(repo), dict(mark or {}, state="done", revision=revision, files=sorted(files), since=time.time()))
    progress(step="done", bytes=total, total=total)


def pull_image(repo, revision, files, cls, venv, progress):
    """A picture model: download what conversion reads, convert it into IMAGES (4-bit; manifest.json last), then remove
    the original (about 5x larger). One job with one progress line and one cancel; cut anywhere, the model counts as
    not complete and the next pull starts the conversion over."""
    if cls not in IMAGE_FAMILIES:
        raise Refused(say("이 그림 모델 구조(%s)는 아직 지원하지 않아요. 앱 업데이트로 추가돼요." % cls,
                          "This picture model's architecture (%s) is not supported yet; an app update adds it." % cls))
    if not os.path.isdir(os.path.join(ENGINE, "mlx_image")):
        raise Refused(say("그림 엔진이 없어요 (ssh 연결은 그림 모델을 받을 수 없어요. 짝 맺기로 연결해 주세요).",
                          "The picture engine is missing (the ssh way cannot pull picture models; pair the Macs instead)."))
    folder = image_folder(repo)
    had = os.path.isdir(model_dir(repo))     # an original that was here before stays (another revision, another program)
    mark = read_json(pull_mark(repo)) or {}
    if os.path.exists(os.path.join(folder, "manifest.json")):
        # Converted already; a pull cut between the manifest and removing the original finishes that cleanup.
        if mark.get("state") == "pulling" and mark.get("converted") and mark.get("ours"):
            hub_rm(repo, venv)
        if not ((read_json(os.path.join(folder, "manifest.json")) or {}).get("parts") or {}).get("vae_encoder"):
            # An earlier try of this cut on the way left its vae/ download, still ours (the mark says so).
            here = os.path.isdir(model_dir(repo)) and not mark.get("ours")
            return pull_encoder(repo, folder, files, venv, progress, here)
        remove(pull_mark(repo))
        progress(step="done", bytes=0, total=0)
        return
    ours = not had or bool(mark.get("ours"))
    if cls in IMAGE_GROUPS:
        return pull_groups(repo, revision, files, cls, venv, progress, folder, ours)
    import fnmatch
    wanted = dict((f, n) for f, n in files.items() if any(fnmatch.fnmatch(f, p) for p in IMAGE_FILES))
    total = sum(wanted.values())
    free = disk_free_gb(HUB)
    need = total - repo_bytes(model_dir(repo)) + total / 4   # the original plus the converted copy, for a moment
    if free is not None and free - need / (1 << 30) < 15:
        raise Refused(say("디스크가 모자라요: 받는 동안 원본과 변환본이 잠깐 같이 있어서 %.0fGB가 필요하고, 그 뒤 15GB 넘게 남아야 해요 (지금 %.0fGB 남음)." % (need / 1e9, free),
                          "Not enough disk: the original and the converted copy are there together for a while (%.0f GB), and more than 15 GB must stay free (%.0f GB free now)." % (need / 1e9, free)))
    download(repo, revision, wanted, total, venv, progress, include=IMAGE_FILES, mark={"ours": ours})
    write_json(pull_mark(repo), {"state": "pulling", "revision": revision, "since": time.time(), "pid": os.getpid(), "boot": boot_time(),
                                 "ours": ours, "converted": True})   # converted: the download is done, conversion runs
    convert_image(repo, revision, folder, venv, progress)
    if ours:
        hub_rm(repo, venv)      # also removes the pull mark: the converted folder is the model from here on
    remove(pull_mark(repo))
    progress(step="done", bytes=total, total=total)


def pull_groups(repo, revision, files, cls, venv, progress, folder, ours):
    """A model converted in groups (IMAGE_GROUPS): for each group not yet in the folder's .parts.json, download it with
    the small files, convert it, remove the original. The disk holds one group's original at a time."""
    import fnmatch
    state = read_json(os.path.join(folder, ".parts.json")) or {}
    if revision and state.get("revision") not in (None, revision):
        state = {}          # another revision's groups: the conversion starts that folder over
    done = set((state.get("done") or {}).keys())
    todo = [(parts, pats) for parts, pats in IMAGE_GROUPS[cls] if not set(parts.split(",")) <= done]
    pick = lambda pats: dict((f, n) for f, n in files.items() if any(fnmatch.fnmatch(f, p) for p in pats + IMAGE_SMALL))
    sizes = [sum(pick(pats).values()) for _, pats in todo]
    whole = sum(n for f, n in files.items() if f.endswith(".safetensors"))
    free = disk_free_gb(HUB)
    peak = max(sizes or [0]) * 1.3        # one group's original and its converted copy, for a moment
    if free is not None and (free - peak / (1 << 30) < 3 or free - whole / 4 / (1 << 30) < 15):
        raise Refused(say("디스크가 모자라요: 부품을 하나씩 받아도 잠깐 %.0fGB가 필요하고, 끝난 뒤 15GB 넘게 남아야 해요 (지금 %.0fGB 남음)." % (peak / 1e9, free),
                          "Not enough disk: even one part at a time needs %.0f GB for a while, and more than 15 GB must stay free after (%.0f GB free now)." % (peak / 1e9, free)))
    for (parts, pats), size in zip(todo, sizes):
        wanted = pick(pats)
        download(repo, revision, wanted, size, venv, progress, include=pats + IMAGE_SMALL, mark={"ours": ours})
        write_json(pull_mark(repo), {"state": "pulling", "revision": revision, "since": time.time(), "pid": os.getpid(),
                                     "boot": boot_time(), "ours": ours, "converted": True})
        convert_image(repo, revision, folder, venv, progress, final=(parts, pats) == todo[-1])
        if ours:
            hub_rm(repo, venv)
    remove(pull_mark(repo))
    progress(step="done", bytes=sum(sizes), total=sum(sizes))


def convert_image(repo, revision, folder, venv, progress, final=True):
    """Runs mlx_image.convert on the downloaded snapshot; `final` false: a group that leaves the model unfinished."""
    ref = revision
    if not ref and os.path.exists(os.path.join(model_dir(repo), "refs", "main")):
        with open(os.path.join(model_dir(repo), "refs", "main")) as f:
            ref = f.read().strip()
    snapshot = os.path.join(model_dir(repo), "snapshots", ref or "")
    if not ref or not os.path.isdir(snapshot):
        raise Refused(say("받은 파일을 찾지 못했어요.", "The downloaded files are missing."))
    os.makedirs(IMAGES, exist_ok=True)
    cmd = [os.path.join(venv["path"], "bin", "python"), "-m", "mlx_image.convert", snapshot, folder, "--repo", repo,
           "--revision", ref]
    env = dict(os.environ, PYTHONPATH=ENGINE, PYTHONDONTWRITEBYTECODE="1")
    last = ""
    with tempfile.TemporaryFile() as errors:
        child = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=errors, env=env, text=True, start_new_session=True)
        try:
            for line in child.stdout:
                try:
                    said = json.loads(line)
                except ValueError:
                    continue
                if "convert" in said:
                    progress(step="convert", done=said["convert"], of=said["of"])
                last = said.get("error") or last
            child.wait()
        finally:
            if child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                except OSError:
                    pass
        errors.seek(0)
        err = errors.read().decode(errors="replace").strip().splitlines()
    if child.returncode != 0 or (final and not os.path.exists(os.path.join(folder, "manifest.json"))):
        raise Refused(say("변환하지 못했어요: ", "Conversion failed: ") + (last or (err[-1] if err else ""))[-300:])


def pull_encoder(repo, folder, files, venv, progress, had):
    """A model converted before img2img: only its vae/ folder (about 170 MB) is downloaded, at the revision it was
    converted from, and its encoder added; the original is removed again unless it was here before."""
    m = read_json(os.path.join(folder, "manifest.json")) or {}
    revision = (m.get("source") or {}).get("revision")
    wanted = dict((f, n) for f, n in files.items() if f.startswith("vae/"))
    total = sum(wanted.values())
    download(repo, revision, wanted, total, venv, progress, include=("vae/*",), mark={"ours": not had})
    snapshot = os.path.join(model_dir(repo), "snapshots", revision or "")
    if not revision or not os.path.isdir(os.path.join(snapshot, "vae")):
        raise Refused(say("받은 파일을 찾지 못했어요.", "The downloaded files are missing."))
    cmd = [os.path.join(venv["path"], "bin", "python"), "-m", "mlx_image.convert", "--add-encoder", snapshot, folder]
    out = run(cmd, timeout=1800, env=dict(os.environ, PYTHONPATH=ENGINE, PYTHONDONTWRITEBYTECODE="1"))
    last = next((json.loads(l).get("error") for l in reversed(out.stdout.splitlines()) if l.startswith("{")), None)
    if out.returncode != 0 or not ((read_json(os.path.join(folder, "manifest.json")) or {}).get("parts") or {}).get("vae_encoder"):
        raise Refused(say("사진 부품을 더하지 못했어요: ", "Could not add the picture encoder: ") + (last or out.stderr or "")[-300:])
    if not had:
        hub_rm(repo, venv)
    remove(pull_mark(repo))
    progress(step="done", bytes=total, total=total)


def cmd_pull(args):
    result = {"here": None, "peer": None}
    try:
        pull_here(args.repo, args.revision, lambda **f: emit(side="here", **f))
        result["here"] = "ok"
    except Refused as e:
        result["here_error"] = str(e)
        emit(side="here", step="failed", error=str(e))
        return result
    if args.pair:
        peer = peer_target()
        if not peer:
            result["peer_error"] = no_peer()
            return result
        extra = ["--revision", args.revision] if args.revision else []
        ok, value, err = remote(peer, ["pull", args.repo, "--json"] + extra, timeout=86400,
                                stream=lambda line: line.get("side") == "here" and emit(**dict(line, side="peer")))
        if ok and value and value.get("here") == "ok":
            result["peer"] = "ok"
        else:
            result["peer_error"] = (value or {}).get("here_error") or say("상대 Mac에서 받지 못했어요. ", "Could not download on the other Mac. ") + (err or "")[-200:]
    return result


def rm_here(repo):
    now = running()
    if now and now.get("model") == repo:
        raise Refused(say("지금 쓰는 모델이라 지울 수 없어요. 먼저 꺼 주세요.", "This model is running; stop it first."))
    lent = busy()
    if lent and lent.get("model") == repo:
        raise Refused(say("다른 Mac(%s)이 두 대 모드로 쓰는 모델이라 지울 수 없어요. 거기서 먼저 꺼 주세요." % (lent.get("by") or "?"),
                          "The other Mac (%s) uses this model in two-Mac mode; stop it there first." % (lent.get("by") or "?")))
    images = os.path.isdir(image_folder(repo))
    if images:   # the converted picture model; its original, if a pull was cut short, goes below
        shutil.rmtree(image_folder(repo), ignore_errors=True)
    if not os.path.isdir(model_dir(repo)):
        remove(pull_mark(repo))
        return images
    hub_rm(repo, (venvs() or [None])[0])
    return True


def hub_rm(repo, venv):
    if venv:   # the official way: it also frees the shared blobs no other repo uses
        out = run([os.path.join(venv["path"], "bin", "hf"), "cache", "rm", "model/" + repo, "-y", "--cache-dir", HUB], timeout=120)
        if out.returncode != 0:
            raise Refused(say("지우지 못했어요: ", "Could not delete: ") + (out.stderr or out.stdout)[-300:])
    shutil.rmtree(model_dir(repo), ignore_errors=True)
    remove(pull_mark(repo))


def venv_users(name):
    """Commands of this helper's servers started from the venv `name` (pgrep, as server_pids)."""
    out = run(["/usr/bin/pgrep", "-lf", "mlx_lm|mlx_image|mlx_eye"]).stdout
    paths = {os.path.join(os.path.realpath(HOME), name) + "/", os.path.join(os.path.abspath(HOME), name) + "/"}
    return [l for l in out.splitlines() if SERVER.search(l) and any(p in l for p in paths)]


def cmd_venv_remove(args):
    """Deletes an engine folder the models window lists (venv-*, eye-venv-*). The newest ready one of its kind is the
    one the engine runs, and one a running server started from, stay."""
    name = args.name
    if not re.fullmatch(r"(?:eye-)?venv-[A-Za-z0-9._+-]+", name) or ".." in name:
        return {"here_error": say("엔진 폴더 이름이 아니에요.", "Not an engine folder name.")}
    path = os.path.join(HOME, name)
    if not os.path.isdir(path):
        return {"here": "gone"}
    newest = (eye_venvs() if name.startswith("eye-") else venvs())[:1]
    if [v["name"] for v in newest] == [name]:
        return {"here_error": say("지금 쓰는 엔진이라 지울 수 없어요.", "This is the engine in use; it cannot be deleted.")}
    if venv_users(name):
        return {"here_error": say("켜진 모델이 이 엔진으로 돌고 있어요. 먼저 꺼 주세요.", "A running model uses this engine; stop it first.")}
    shutil.rmtree(path, ignore_errors=True)
    return {"here": "ok"} if not os.path.exists(path) else {"here_error": say("다 지우지 못했어요.", "Could not delete all of it.")}


def cmd_rm(args):
    result = {}
    try:
        result["here"] = rm_here(args.repo)
    except Refused as e:
        result["here_error"] = str(e)
        return result   # the other Mac's copy stays too: nothing is deleted on one side only because this one refused
    if args.pair and peer_target():
        ok, value, err = remote(peer_target(), ["rm", args.repo, "--json"])
        result["peer"] = (value or {}).get("here") if ok else None
        if not ok or (value or {}).get("here_error"):
            result["peer_error"] = (value or {}).get("here_error") or say("상대 Mac에서 지우지 못했어요. ", "Could not delete on the other Mac. ") + (err or "")[-200:]
    return result


def cmd_models(args):
    return {"models": models(), "images": image_models(), "disk_free_gb": disk_free_gb(HUB)}


# MARK: Weights over the cable ----------------------------------------------------------------------------------------
# Paired and split by layers, the Mac that has the model sends the other rank its part when the run starts: the manifest
# (mlx_stream.py, worked out with the venv's mlx_lm and kept), then the metadata files and the tensors in chunks, each a
# small safetensors file sent from the model files with sendfile. The receiving rank loads them into memory as they
# come (mlx_stream.py's hooks); only its metadata touches its disk, under STREAM/<run>, removed when the run ends.

def stream_token(run_id):
    """What the receiving rank shows for this run: both Macs work it out from the pairing key, so it never travels."""
    info = paired()
    return hmac.new(bytes.fromhex(info["key"]), ("stream|" + run_id).encode(), hashlib.sha256).hexdigest() if info else None


def stream_dir(run_id):
    return os.path.join(STREAM, re.sub(r"[^0-9A-Za-z-]", "", run_id) or "run")


def prune_streams(keep=()):
    """Removes the stream folders of runs that are over (all but `keep`)."""
    try:
        names = os.listdir(STREAM)
    except OSError:
        return
    for name in names:
        if name not in keep:
            shutil.rmtree(os.path.join(STREAM, name), ignore_errors=True)


def live_runs():
    """The stream folder names of the runs this Mac takes part in now: its own (run.json) and the one it lends itself
    to (busy.json)."""
    return [os.path.basename(stream_dir(r)) for r in ((read_json(RUN) or {}).get("id"), (read_json(BUSY) or {}).get("run")) if r]


def snapshot_dir(repo):
    """The snapshot folder serve loads the repo from offline (refs/main), else the one complete snapshot; or None."""
    base = model_dir(repo)
    try:
        with open(os.path.join(base, "refs", "main")) as f:
            ref = f.read().strip()
        if ref and os.path.exists(os.path.join(base, "snapshots", ref, "config.json")):
            return os.path.join(base, "snapshots", ref)
    except OSError:
        pass
    try:
        names = sorted(os.listdir(os.path.join(base, "snapshots")))
    except OSError:
        return None
    for name in names:
        path = os.path.join(base, "snapshots", name)
        if os.path.exists(os.path.join(path, "config.json")) and weights_complete(path):
            return path
    return None


def stream_manifest(venv, repo, rank, size=2):
    """(snapshot, manifest) of `rank`'s part of `repo` on this Mac. Worked out once per model files, venv and rank (a few
    seconds: the model is built lazily to split it as mlx_lm does) and kept in STREAM_CACHE."""
    snapshot = snapshot_dir(repo)
    if not snapshot:
        raise Refused(say("모델 %s의 파일을 찾지 못했어요." % repo, "The files of %s are missing." % repo))
    if not os.path.exists(STREAM_SOURCE):
        raise Refused(say("앱에 케이블 전송 파일이 없어요. 앱을 다시 설치해 주세요.", "The app has no cable transfer file. Reinstall the app."))
    files = []
    for name in sorted(os.listdir(snapshot)):
        if name.endswith(".safetensors") or name.endswith(".json"):
            try:
                st = os.stat(os.path.join(snapshot, name))
                files.append([name, st.st_size, int(st.st_mtime)])
            except OSError:
                pass
    key = hashlib.sha256(json.dumps([STREAM_V, repo, snapshot, rank, size, venv["name"], files]).encode()).hexdigest()[:16]
    prefix = "%s.%d." % (repo.replace("/", "--"), rank)
    path = os.path.join(STREAM_CACHE, prefix + key + ".json")
    kept = read_json(path)
    if isinstance(kept, dict) and kept.get("v") == STREAM_V and kept.get("chunks") is not None:
        return snapshot, kept
    env = dict(os.environ, HF_HUB_CACHE=HUB, HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1", PYTHONDONTWRITEBYTECODE="1")
    out = run([os.path.join(venv["path"], "bin", "python"), STREAM_SOURCE, "manifest", snapshot, "--rank", str(rank), "--size", str(size)],
              timeout=600, env=env)
    value = None
    for line in reversed(out.stdout.splitlines()):
        try:
            value = json.loads(line)
            break
        except ValueError:
            continue
    if out.returncode != 0 or not isinstance(value, dict) or value.get("error") or value.get("v") != STREAM_V:
        why = (value or {}).get("error") if isinstance(value, dict) else None
        raise Refused(say("케이블로 보낼 몫을 계산하지 못했어요: ", "Could not work out the part to send over the cable: ")
                      + (why or out.stderr.strip()[-300:] or "?"))
    try:
        for name in os.listdir(STREAM_CACHE):
            if name.startswith(prefix):
                remove(os.path.join(STREAM_CACHE, name))   # an older one of these files, venv or split
    except OSError:
        pass
    write_json(path, value)
    return snapshot, value


def stream_module():
    """mlx_stream.py as a module (its chunk_header; it imports mlx only inside the functions that need it)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("illuminati_mlx_stream", STREAM_SOURCE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class WeightSender:
    """Serves one rank's part of the weights to the other Mac's rank: the manifest, the metadata files and the chunks,
    on a port bound to the bridge, to the other Mac's address with this run's token only. A chunk's tensors go from the
    model files to the socket by sendfile, with no copy in Python. Ends when the rank has everything (it says done),
    or when serve or the rank's watcher closes it."""

    def __init__(self, manifest, snapshot, token, run_id, sock=None, bind=None, peer_ip=None):
        self.manifest, self.snapshot, self.token, self.run, self.peer_ip = manifest, snapshot, token, run_id, peer_ip
        self.meta = dict((m["name"], m["size"]) for m in manifest.get("meta", []))
        self.wire = json.dumps(manifest).encode()
        self.header = stream_module().chunk_header
        self.sent, self.done = 0, False
        self.closed = threading.Event()
        if sock is None:
            ip, device = bind
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            bind_to(sock, device, ip)
            sock.bind((ip, 0))
            sock.listen(8)
        self.sock = sock
        self.port = sock.getsockname()[1]

    def start(self):
        threading.Thread(target=self.accept, daemon=True).start()
        return self

    def close(self):
        if not self.closed.is_set():
            self.closed.set()
            try:
                self.sock.close()
            except OSError:
                pass

    def accept(self):
        self.sock.settimeout(0.5)
        while not self.closed.is_set():
            try:
                conn, addr = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            if self.peer_ip and not self.peer_ip.startswith("127.") and addr[0] != self.peer_ip:
                conn.close()
                continue
            threading.Thread(target=self.serve, args=(conn,), daemon=True).start()

    def answer(self, conn, size, head=b"", ranges=(), files=None):
        conn.sendall((json.dumps({"ok": True, "size": size}) + "\n").encode() + head)
        for path, offset, count in ranges:
            f = files.get(path) if files is not None else None
            if f is None:
                f = open(path, "rb")
                try:
                    fcntl.fcntl(f.fileno(), F_NOCACHE, 1)
                except OSError:
                    pass
                if files is not None:
                    files[path] = f
            try:
                if conn.sendfile(f, offset, count) != count:
                    raise OSError("short send of " + path)
            finally:
                if files is None:
                    f.close()
            self.sent += count

    def serve(self, conn):
        conn.settimeout(120)
        reader, files = conn.makefile("rb"), {}
        try:
            while not self.closed.is_set():
                line = reader.readline(65536)
                if not line:
                    return
                try:
                    req = json.loads(line)
                except ValueError:
                    return
                if (not isinstance(req, dict) or req.get("run") != self.run or not isinstance(req.get("token"), str)
                        or not hmac.compare_digest(req["token"], self.token or "")):
                    conn.sendall(b'{"ok": false, "error": "refused"}\n')
                    return
                want, chunks = req.get("want"), self.manifest.get("chunks", [])
                if want == "manifest":
                    conn.sendall((json.dumps({"ok": True, "size": len(self.wire)}) + "\n").encode() + self.wire)
                elif want == "file" and req.get("name") in self.meta:
                    path = os.path.join(self.snapshot, req["name"])
                    self.answer(conn, os.path.getsize(path), ranges=[(path, 0, os.path.getsize(path))])
                elif want == "chunk" and isinstance(req.get("i"), int) and 0 <= req["i"] < len(chunks):
                    chunk = chunks[req["i"]]
                    head = self.header(chunk)
                    self.answer(conn, len(head) + chunk["bytes"], head,
                                [(os.path.join(self.snapshot, t["file"]), t["offset"], t["nbytes"]) for t in chunk["tensors"]], files)
                elif want == "done":
                    conn.sendall(b'{"ok": true, "size": 0}\n')
                    self.done = True
                    self.close()
                    return
                else:
                    conn.sendall(b'{"ok": false, "error": "bad request"}\n')
                    return
        except (OSError, ValueError):
            pass
        finally:
            for f in files.values():
                f.close()
            try:
                reader.close()
                conn.close()
            except OSError:
                pass


class PeerWatch:
    """The other Mac's memory pressure every WATCH_S seconds while two Macs run a model, loading or kept: critical for
    CRITICAL_S seconds ends the run, so the lent Mac does not stall for the rest of the keep time. A read that fails
    changes nothing (the beats watch the link)."""

    def __init__(self, read, every=None):
        self.read, self.every, self.since = read, WATCH_S if every is None else every, None
        self.stopped = threading.Event()

    def check(self, now=None):
        ok, value, _ = self.read()
        if ok and isinstance(value, dict) and "pressure" in value:
            critical = value.get("pressure") == 4
            self.since = (self.since or now or time.time()) if critical else None

    def critical_for(self, now=None):
        return 0 if self.since is None else (now or time.time()) - self.since

    def start(self):
        def loop():
            while not self.stopped.wait(self.every):
                self.check()
        threading.Thread(target=loop, daemon=True).start()
        return self


# MARK: Serving -----------------------------------------------------------------------------------------------------

def physical_gb(mem, floor):
    """What a pushed model may take: all but wired memory and `floor` for macOS. A Mac whose helper does not report
    wired memory (an older one) gives nothing more than the spare rule."""
    return mem["total_gb"] - mem["wired_gb"] - floor if "wired_gb" in mem and "total_gb" in mem else 0


def check_memory(mem, need_gb, who, read=None, wait=4.0, push=False, floor=FLOOR_GB):
    """The model's share must fit the GPU limit and what is free now, with RESERVE_GB to spare. `read` reads memory
    again: memory a model just unloaded or a server just stopped frees over a second or two, so a shortfall is read
    again for `wait` seconds before it counts. While memory pressure is normal a model still starts short by push_gb()
    (swap steady) or edge_gb() (swap grew meanwhile): it pushes other apps a little into compression instead of leaving
    the model out. `push` (a model picked by hand): it starts whenever it fits physically (physical_gb) and pressure is
    not critical, however far other apps go into compression. The GPU limit never bends. A refusal names why it did
    not push (the app shows that line)."""
    if push and mem.get("pressure", 1) == 4:
        raise Refused(say("%s: 메모리가 모자라요. 메모리 압박이 위험 단계라 켜지 않았어요." % who,
                          "%s: not enough memory. Memory pressure is critical, so it did not start." % who))
    if need_gb > mem["gpu_limit_gb"] - 0.5:
        raise Refused(say("%s: 모델 몫 %.1fGB가 GPU 한도(약 %.1fGB)를 넘어요." % (who, need_gb, mem["gpu_limit_gb"]),
                          "%s: the model's share %.1f GB is over the GPU limit (about %.1f GB)." % (who, need_gb, mem["gpu_limit_gb"])))
    first = mem
    deadline = time.time() + (wait if read else 0)
    while need_gb + RESERVE_GB > mem["available_gb"] and not (push and need_gb <= physical_gb(mem, floor)) and time.time() < deadline:
        time.sleep(0.5)
        mem = read()
    short = need_gb + RESERVE_GB - mem["available_gb"]
    if short <= 0:
        return mem
    if push:
        room = physical_gb(mem, floor)
        critical = mem.get("pressure", 1) == 4
        if need_gb <= room and not critical:
            log("%s: pushing other apps out by about %.1f GB (picked by hand; %.1f GB fits physically)" % (who, short, room))
            return mem
        why = (say(" 메모리 압박이 위험 단계라 켜지 않았어요.", " Memory pressure is critical, so it did not start.") if critical
               else say(" 다른 앱을 다 밀어내도 %.1fGB까지만 들어가요 (전체 %.1f − 고정 %.1f − macOS 몫 %.1f)." % (room, mem["total_gb"], mem.get("wired_gb", 0), floor),
                        " Even with other apps pushed out only %.1f GB fits (total %.1f − wired %.1f − %.1f for macOS)." % (room, mem["total_gb"], mem.get("wired_gb", 0), floor))
               if "wired_gb" in mem else "")
        raise Refused(say("%s: 메모리가 모자라요 (필요 %.1fGB, 지금 쓸 수 있는 것 %.1fGB).%s" % (who, need_gb, mem["available_gb"], why),
                          "%s: not enough memory (needs %.1f GB, %.1f GB available).%s" % (who, need_gb, mem["available_gb"], why)))
    grew = mem.get("swap_used_gb", 0) - first.get("swap_used_gb", 0) > 0.1
    pressed = mem.get("pressure", 1) != 1
    if not pressed and short <= (edge_gb() if grew else push_gb()):
        log("%s: %.1f GB short of the %.1f GB spare; starting (pressure normal), macOS makes room" % (who, short, RESERVE_GB))
        return mem
    why = (say(" 메모리 압박 경고 중이라 더 밀어내지 않았어요.", " Memory pressure is raised, so nothing more was pushed out.") if pressed
           else say(" 기다리는 동안 swap이 늘어서 %.1fGB까지만 밀어내요." % edge_gb(), " Swap grew meanwhile, so at most %.1f GB is pushed out." % edge_gb()) if grew
           else say(" 다른 앱은 %.1fGB까지만 밀어내요." % push_gb(), " Other apps are pushed out by at most %.1f GB." % push_gb()))
    raise Refused(say("%s: 메모리가 모자라요 (필요 %.1fGB + 여유 %.1fGB, 지금 쓸 수 있는 것 %.1fGB).%s 다른 앱을 닫고 다시 해 주세요." % (who, need_gb, RESERVE_GB, mem["available_gb"], why),
                      "%s: not enough memory (needs %.1f GB + %.1f GB spare, %.1f GB available).%s Close other apps and try again." % (who, need_gb, RESERVE_GB, mem["available_gb"], why)))


def unload_ollama(wait=5.0):
    """Lets Ollama drop every model it holds (it keeps running), and waits up to `wait` seconds until its list is
    empty, so the memory check reads what is free after it. Nothing when Ollama is off."""
    def loaded():
        try:
            with urllib.request.urlopen("http://127.0.0.1:11434/api/ps", timeout=2) as r:
                return [m.get("name") for m in json.load(r).get("models", [])]
        except (OSError, ValueError):
            return None
    names = loaded()
    if not names:
        return
    for name in names:
        body = json.dumps({"model": name, "keep_alive": 0}).encode()
        try:
            urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:11434/api/generate", data=body,
                                                          headers={"Content-Type": "application/json"}), timeout=10).read()
        except OSError:
            pass
    deadline = time.time() + wait
    while loaded() and time.time() < deadline:
        time.sleep(0.3)


def cmd_prep(args):
    """On the other Mac before it becomes rank 1: free, Ollama empty, memory enough, kept awake. --stream-gb: its part
    comes over the cable (that many GB, the sending Mac's manifest), so the model need not be here."""
    streaming = args.stream_gb is not None
    if not streaming:
        check_hub()
    now = running()
    if now:
        raise Refused(say("상대 Mac이 자기 MLX 모델(%s)을 쓰는 중이에요." % now.get("model"), "The other Mac is running its own MLX model (%s)." % now.get("model")))
    if not any(v["name"] == args.venv for v in venvs()):
        raise Refused(say("상대 Mac에 %s가 없어요." % args.venv, "The other Mac does not have %s." % args.venv))
    if streaming:
        mem = memory()
        if not 0 < args.stream_gb < mem["total_gb"]:
            raise Refused(say("상대 Mac: 보낼 몫 %.1fGB가 이 Mac 메모리(%.0fGB)로는 안 돼요." % (args.stream_gb, mem["total_gb"]),
                              "Other Mac: the part to send (%.1f GB) cannot fit its memory (%.0f GB)." % (args.stream_gb, mem["total_gb"])))
        need = args.stream_gb + KV_GB
    else:
        have = [m for m in models() if m["repo"] == args.model and m["complete"]]
        if not have:
            raise Refused(say("상대 Mac에 모델 %s가 없어요. 두 대 모델은 양쪽에 설치해야 해요." % args.model,
                              "The other Mac does not have %s. Two-Mac models must be on both Macs." % args.model))
        need = have[0]["gb"] * 1e9 / (1 << 30) / args.ranks + KV_GB
    wait_hook()
    unload_ollama()
    check_memory(memory(), need, say("상대 Mac", "Other Mac"), read=memory, push=args.push, floor=FLOOR_GB + 1)
    release_here()
    awake = subprocess.Popen(["/usr/bin/caffeinate", "-i", "-t", "43200"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
    write_json(BUSY, {"by": args.by, "run": args.run, "model": args.model, "since": time.time(), "caffeinate": awake.pid})
    return {"ok": True}


def release_here(force=False):
    """Ends rank processes started by the other Mac and lets this Mac sleep again."""
    info = read_json(BUSY)
    if info is None and not force:
        return 0
    if info and info.get("caffeinate"):
        try:
            os.kill(info["caffeinate"], signal.SIGTERM)
        except OSError:
            pass
    pids = server_pids()
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.time() + 5
    while time.time() < deadline and any(alive(p) for p in pids):
        time.sleep(0.2)
    for pid in pids:
        if alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
    remove(BUSY)
    prune_streams(keep=live_runs())   # what a rank received for its run (its own run's, if this Mac serves, stays)
    return len(pids)


def cmd_release(args):
    return {"ended": release_here(force=args.force)}


def cmd_rank(args):
    """Paired, on the other Mac after prep: starts its rank 1 under a watcher of its own (rank-watch) and returns. The
    watcher outlives listen and this command, and ends the rank once rank 0's beats stop."""
    info = read_json(BUSY)
    if not info or info.get("run") != args.run:
        raise Refused(say("상대 Mac이 준비되지 않았어요 (prep 먼저).", "The other Mac is not prepared (prep first)."))
    if not any(v["name"] == args.venv for v in venvs()):
        raise Refused(say("상대 Mac에 %s가 없어요." % args.venv, "The other Mac does not have %s." % args.venv))
    try:
        ring, server = json.loads(args.ring), json.loads(args.server)
    except ValueError:
        raise Refused("bad ring or server")
    if (not isinstance(ring, list) or len(ring) < 2 or not all(isinstance(n, list) and n and all(isinstance(a, str) and re.fullmatch(r"[\d.]+:\d+", a) for a in n) for n in ring)
            or not isinstance(server, list) or server[:3] != ["-m", "mlx_lm", "server"] or not all(isinstance(a, str) for a in server)):
        raise Refused("bad ring or server")
    extra, fds, answer, listener = [], (), {}, None
    if args.stream_port or args.send:
        state, venv = link_state() or {}, [v for v in venvs() if v["name"] == args.venv][0]
        if not paired() or not state.get("peer_ip"):
            raise Refused(say("케이블로 전송하려면 두 Mac이 짝을 맺고 연결돼 있어야 해요.", "Sending over the cable needs the two Macs paired and connected."))
        if args.stream_port:
            # This rank's part comes from the other Mac: from the address the cable says it has, never one in the request.
            folder = stream_dir(args.run)
            os.makedirs(folder, exist_ok=True)
            write_json(os.path.join(folder, "stream.json"), {"ip": state["peer_ip"], "port": args.stream_port, "token": stream_token(args.run),
                                                             "run": args.run, "repo": info.get("model"), "dir": folder,
                                                             "device": state.get("device")}, private=True)
            extra.append("--stream")
        if args.send:
            # The model is here only: the other Mac's rank 0 gets its part from this Mac. The watcher sends it, on a port
            # opened here so its number goes back with this answer.
            _, m = stream_manifest(venv, info.get("model"), 0)
            listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            bind_to(listener, state.get("device"), state.get("my_ip") or "127.0.0.1")
            listener.bind((state.get("my_ip") or "127.0.0.1", 0))
            listener.listen(8)
            fds = (listener.fileno(),)
            extra += ["--send-fd", str(listener.fileno())]
            answer = {"stream_port": listener.getsockname()[1], "stream_gb": round(m["total"] / (1 << 30), 3)}
    write_json(os.path.join(HOME, "rank-hostfile.json"), ring)
    write_json(BEAT, {"run": args.run, "at": time.time()})   # the wait for the first beat starts now
    try:
        with open(os.path.join(HOME, "rank.log"), "ab") as out:
            watch = subprocess.Popen([sys.executable, os.path.abspath(__file__), "rank-watch", "--venv", args.venv, "--run", args.run,
                                      "--server", args.server] + extra, stdin=subprocess.DEVNULL, stdout=out, stderr=out,
                                     start_new_session=True, pass_fds=fds)
    finally:
        if listener:
            listener.close()   # the watcher has its own copy
    write_json(BUSY, dict(info, watch=watch.pid))
    return dict(answer, ok=True, watch=watch.pid)


def cmd_rank_watch(args):
    venv = [v for v in venvs() if v["name"] == args.venv][0]
    rank_log = os.path.join(HOME, "rank.log")
    since = os.path.getsize(rank_log) if os.path.exists(rank_log) else 0   # this run's lines only (the log is appended)
    env = hooked(dict(os.environ, MLX_RANK="1", MLX_HOSTFILE=os.path.join(HOME, "rank-hostfile.json"), HF_HUB_CACHE=HUB,
                      HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1"))
    env.pop("ILLUMINATI_STREAM", None)
    if args.stream:
        env["ILLUMINATI_STREAM"] = json.dumps(read_json(os.path.join(stream_dir(args.run), "stream.json")) or {})
    sender, child, why = None, None, None
    try:
        try:
            if args.send_fd is not None:
                state = link_state() or {}
                snapshot, m = stream_manifest(venv, (read_json(BUSY) or {}).get("model"), 0)
                sender = WeightSender(m, snapshot, stream_token(args.run), args.run, sock=socket.socket(fileno=args.send_fd),
                                      peer_ip=state.get("peer_ip")).start()
            child = subprocess.Popen([os.path.join(venv["path"], "bin", "python")] + json.loads(args.server), stdin=subprocess.PIPE, env=env)
        except (Refused, OSError, ValueError) as e:
            why = say("rank를 켜지 못했어요: ", "could not start the rank: ") + str(e)
            log(why)
        while why is None:
            time.sleep(0.5)
            beat, mine = read_json(BEAT) or {}, read_json(BUSY) or {}
            if child.poll() is not None:
                why = say("rank가 멈췄어요", "the rank stopped")
            elif mine.get("run") != args.run:
                why = say("정리됐어요", "released")
            elif beat.get("run") != args.run or time.time() - (beat.get("at") or 0) > BEAT_LIMIT:
                why = say("상대 Mac의 신호가 %d초 끊겼어요" % BEAT_LIMIT, "no beat from the other Mac for %d s" % BEAT_LIMIT)
    finally:
        if sender:
            sender.close()
        log(say("rank 1을 끝내요: ", "Ending rank 1: ") + (why or ""))
        if child is None or child.poll() is not None:   # it ended (or never ran): rank 0's next beat hears why, and ends the run
            write_json(ENDED, {"run": args.run, "why": why, "line": last_error(rank_log, since) or (why if child is None else None)})
        if (read_json(BUSY) or {}).get("run") == args.run:
            release_here()
        elif child is not None and child.poll() is None:
            child.terminate()
    return {"ended": why}


def last_error(path, since=0):
    """The last line of a rank's log after offset `since` that says what went wrong (a Metal or Python error), or None."""
    try:
        with open(path, "rb") as f:
            f.seek(max(since, os.path.getsize(path) - 16384))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return None
    found = [l.strip() for l in lines if re.search(r"Error|died|Traceback", l) and not l.startswith(("Traceback", "  "))]
    return found[-1][:300] if found else None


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
        time.sleep(0.2)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except OSError:
        pass


def cleanup(info):
    """Ends a run on both Macs: the launcher's process group here (SIGTERM, 5 s, SIGKILL; only while it is still what
    serve started), then the other Mac's rank (over ssh: Tailscale, so it works without the cable, and also after a
    restart of this Mac; paired: over the cable when it is there, else the rank ends itself), then the record."""
    if group_ours(info):
        kill_group(info["pgid"])
    peer = info.get("peer")
    if peer:
        ok, _, err = remote(peer, ["release", "--json"], timeout=30)
        if not ok and peer.startswith("pair:"):
            # Not reached (cable out, the other app closed): its rank ends itself once the beats stop.
            log(say("상대 Mac에 닿지 않아요. 신호가 끊기면 상대 Mac이 스스로 정리해요: ", "The other Mac cannot be reached; it cleans up by itself once the beats stop: ") + err[-200:])
        elif not ok:
            log(say("상대 Mac을 정리하지 못했어요 (다음에 켤 때 다시 정리해요): ", "Could not clean up the other Mac (it is tried again next time): ") + err[-200:])
            pending = read_json(os.path.join(HOME, "pending.json"), []) or []
            if peer not in pending:
                write_json(os.path.join(HOME, "pending.json"), pending + [peer])
    if info.get("id"):
        shutil.rmtree(stream_dir(info["id"]), ignore_errors=True)
    remove(RUN)


def retry_pending():
    path = os.path.join(HOME, "pending.json")
    left = []
    for peer in read_json(path, []) or []:
        ok, _, _ = remote(peer, ["release", "--json"], timeout=20)
        if not ok:
            left.append(peer)
    if left:
        write_json(path, left)
    else:
        remove(path)


class Stopped(BaseException):
    """serve was asked to end (SIGTERM, SIGINT, SIGHUP) while it was still starting."""


def prep_peer(host, argv, push):
    """prep on the other Mac; a pushed start asks it to push too. A paired Mac with an older helper (no --push) runs
    its own memory rule instead."""
    ok, value, err = remote(host, argv + (["--push"] if push else []), timeout=60)
    if not ok and push and "unrecognized arguments" in ((value or {}).get("error") or "") + (err or ""):
        ok, value, err = remote(host, argv, timeout=60)
    return ok, value, err


def loading_guard(port, started, peer=None, ready=None):
    """While a pushed model loads (until its port answers): critical memory pressure on this Mac, or on the other Mac
    of a two-Mac run (`peer`: its usage, asked every CHECK_S seconds), stops the start, so neither Mac stalls and
    another model answers at once. The refusal reads as a memory one (Illuminati.startFailure). None while all is
    well, else the refusal line. `ready`: a run whose weights come over the cable is loaded only when that says so;
    mlx_lm's port answers before its model is loaded."""
    if started["up"]:
        return None
    try:
        socket.create_connection(("127.0.0.1", port), timeout=0.3).close()
        if ready is None or ready():
            started["up"] = True
            return None
    except OSError:
        pass
    if pressure() == 4:
        return say("이 Mac: 메모리가 모자라요. 켜는 동안 메모리 압박이 위험 단계가 되어 멈췄어요.",
                   "This Mac: not enough memory. Memory pressure turned critical while the model loaded, so it stopped.")
    if peer and time.time() - started.get("peer_at", 0) >= CHECK_S:
        started["peer_at"] = time.time()
        ok, value, _ = peer()
        if ok and isinstance(value, dict) and value.get("pressure") == 4:
            return say("상대 Mac: 메모리가 모자라요. 켜는 동안 메모리 압박이 위험 단계가 되어 두 Mac 모두 멈췄어요.",
                       "Other Mac: not enough memory. Its memory pressure turned critical while the model loaded, so both Macs stopped.")
    return None


def stream_progress(progress, status, direction, sender=None):
    """A status of the rank receiving weights (mlx_stream.Status): one progress line for the app at most each second
    and at each change ({"stage": "stream", "state": waiting|meta|weights|loading|ready|error, GB so far and in all,
    GB/s}). Ready: both ranks have loaded, so the sender closes."""
    if not isinstance(status, dict) or not status.get("state"):
        return
    state, now = status["state"], time.time()
    if state != progress["state"] or now - progress["said"] >= 1:
        emit(stage="stream", direction=direction, state=state, got_gb=round((status.get("got") or 0) / 1e9, 2),
             total_gb=round((status.get("total") or 0) / 1e9, 2), gbps=status.get("gbps") or 0)
        progress["said"] = now
    if state != progress["state"]:
        if state == "ready":
            log(say("케이블 전송 끝: %.1fGB, %.0f초 (%.2f GB/s)" % ((status.get("got") or 0) / 1e9, status.get("seconds") or 0, status.get("gbps") or 0),
                    "Cable transfer done: %.1f GB in %.0f s (%.2f GB/s)" % ((status.get("got") or 0) / 1e9, status.get("seconds") or 0, status.get("gbps") or 0)))
            if sender:
                sender.close()
        elif state == "error":
            log(say("케이블 전송 실패: ", "Cable transfer failed: ") + str(status.get("error") or ""))
    progress["state"] = state


def cmd_serve(args):
    # First of all: a stop at any moment from here on ends what is started so far, on both Macs.
    stopping = {"why": None, "raise": True}

    def stop(signum, _):
        if stopping["why"] is None:
            stopping["why"] = "signal"
            if stopping["raise"]:
                raise Stopped()
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, stop)
    os.makedirs(HOME, exist_ok=True)
    if running():
        raise Refused(say("MLX 모델이 이미 돌고 있어요. 먼저 꺼 주세요.", "An MLX model is already running. Stop it first."))
    if busy():
        raise Refused(say("다른 Mac이 이 Mac을 두 대 모드로 쓰는 중이에요. 거기서 끄면 쓸 수 있어요.",
                          "The other Mac is using this Mac in two-Mac mode. Stop it there first."))
    old = read_json(RUN)
    if old:
        cleanup(old)
    retry_pending()
    pair = args.pair or args.local_ranks > 1
    ranks = 2 if args.pair else max(1, args.local_ranks)
    image, eye = args.engine == "image", args.engine == "eye"
    if image and pair:
        raise Refused(say("그림 모델은 아직 이 Mac 한 대로만 켤 수 있어요.", "Picture models run on this Mac alone for now."))
    if eye and pair:
        raise Refused(say("Eye of Providence는 이 Mac 한 대로만 켤 수 있어요.", "Eye of Providence runs on this Mac alone."))
    cfg = config()
    check_hub()   # before models(): a missing disk would read as "not on this Mac"
    have = [m for m in (image_models() if image else models()) if m["repo"] == args.model and m["complete"]]
    not_here = say("모델 %s가 이 Mac에 없어요. 모델 목록에서 먼저 설치해 주세요." % args.model,
                   "%s is not on this Mac. Install it from the model list first." % args.model)
    # Paired and split by layers, a model on the other Mac only may still run: decided once that Mac answers.
    if not have and not (args.pair and args.pipeline and not image and not cfg.get("peer")):
        raise Refused(not_here)
    if image and have and not have[0]["supported"]:
        raise Refused(say("이 그림 모델은 새 앱이 받은 형식이에요. 앱을 업데이트해 주세요.",
                          "This picture model was converted by a newer app. Update the app."))
    here = eye_venvs() if eye else venvs()
    if not here:
        raise Refused(say("Eye 엔진이 아직 없어요. Eye of Providence 설정에서 [엔진 설치]를 눌러 주세요.",
                          "The Eye engine is not installed yet. Press Install Engine in the Eye of Providence settings.") if eye
                      else say("MLX가 아직 없어요. [MLX 설치]를 눌러 주세요.", "MLX is not installed yet. Press Install MLX."))
    venv = here[0]
    via_ssh = bool(cfg.get("peer"))
    target = peer_target()
    if args.pair and via_ssh:
        for key in ("peer", "my_ip", "peer_ip"):
            if not cfg.get(key):
                raise Refused(say("두 대 설정이 비어 있어요 (상대 Mac 이름, IP).", "The two-Mac settings are empty (other Mac's name, IPs)."))
        if os.path.realpath(HOME) != os.path.realpath(os.path.expanduser("~/" + REMOTE_HOME)):
            raise Refused("MLX_CLUSTER_HOME must be ~/%s for two Macs" % REMOTE_HOME)
    elif args.pair and not target:
        raise Refused(no_peer())
    run_id = "%d-%d" % (int(time.time()), os.getpid())
    # Written before anything slow: the app's stop finds this serve (and signals it) from the first second, and after
    # a kill the next start's cleanup finds the run. `peer` is set just before the other Mac is touched.
    info = {"id": run_id, "pid": os.getpid(), "boot": boot_time(), "pgid": None, "model": args.model, "port": args.port,
            "pair": bool(args.pair), "ranks": ranks, "venv": venv["path"], "peer": None, "since": time.time(),
            "engine": args.engine}
    write_json(RUN, info)
    child = None
    code = 0
    stream, sender, watch = None, None, None   # stream: "out" this Mac sends rank 1's part, "in" rank 0's part comes in
    progress = {"state": None, "said": 0.0}
    try:
        if args.pair:
            state = link(deep=True)
            if state["stage"] < 4:
                raise Refused(state["why"] or say("두 대 모드를 켤 수 없어요.", "Two-Mac mode cannot start."))
            venv = [v for v in here if v["name"] == state["common"]][0]
            info["venv"] = venv["path"]
            ips = (cfg["my_ip"], cfg["peer_ip"]) if via_ssh else (state["my_ip"], state["peer_ip"])
            remote_facts = state.get("remote") or {}
            theirs = [m for m in remote_facts.get("models") or [] if m.get("repo") == args.model and m.get("complete")]
            can_stream = (not via_ssh and args.pipeline and not image and remote_facts.get("stream") == STREAM_V
                          and os.path.exists(STREAM_SOURCE))
            if not have:
                if not theirs:
                    raise Refused(not_here)
                if not can_stream:
                    raise Refused(say("모델 %s가 상대 Mac에만 있어요. 두 Mac의 앱을 업데이트하면 케이블로 보내서 켜요. 아니면 이 Mac에도 받아 주세요." % args.model,
                                      "%s is on the other Mac only. With the app updated on both Macs it goes over the cable; or get it on this Mac too." % args.model))
                stream = "in"
                have = theirs   # its size is what this Mac's rank holds a part of
            elif not theirs and can_stream:
                stream = "out"
            info["stream"] = stream
            write_json(RUN, info)
        unload_ollama()
        share = have[0]["gb"] * 1e9 / (1 << 30) / (ranks if args.pair else 1)   # ranks on this Mac alone share its memory
        work = IMAGE_GB if image else EYE_GB if eye else KV_GB
        if image and have[0].get("resident_gb"):
            # A text encoder loaded only to read the prompt (Qwen-Image 2.1) is gone before the picture's work memory is needed.
            share = have[0]["resident_gb"] * 1e9 / (1 << 30)
            work = max(work, have[0]["transient_gb"] * 1e9 / (1 << 30))
        check_memory(memory(), share + work, say("이 Mac", "This Mac"), read=memory, push=args.push)
        server = ["-m", "mlx_lm", "server", "--model", args.model, "--host", "127.0.0.1", "--port", str(args.port)]
        if pair and args.pipeline:
            server.append("--pipeline")
        if pair and "--prefill-step-size" not in (args.extra or []):
            server += PAIR_PREFILL
        if args.push:
            server += PUSH_CACHE
        server += args.extra or []
        env = dict(os.environ, HF_HUB_CACHE=HUB, HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
        if image:   # binds 127.0.0.1 itself and ends with this serve (--parent)
            server = ["-m", "mlx_image.server", "--model", image_folder(args.model), "--port", str(args.port),
                      "--parent", str(os.getpid())]
            env.update(PYTHONPATH=ENGINE, PYTHONDONTWRITEBYTECODE="1")
        if eye:     # the same way: 127.0.0.1 and --parent
            server = ["-m", "mlx_eye.server", "--model", args.model, "--port", str(args.port), "--parent", str(os.getpid()),
                      "--token-file", os.path.join(HOME, "eye.token")]   # the app sends it back (mlx_eye/server.py)
            env.update(PYTHONPATH=ENGINE, PYTHONDONTWRITEBYTECODE="1")
        if pair:
            env = hooked(env)
        if not pair:
            cmd = [os.path.join(venv["path"], "bin", "python")] + server
        elif args.pair and not via_ssh:
            # Paired: each Mac starts its own rank with the ring file mlx.launch would write (one "ip:port" per rank).
            ring = [["%s:%d" % (ips[0], RING_PORT)], ["%s:%d" % (ips[1], RING_PORT + 1)]]
            hostfile = os.path.join(HOME, "hostfile.json")
            write_json(hostfile, ring)
            info["peer"] = target
            write_json(RUN, info)
            prep, rank_extra = ["prep", "--json", "--venv", venv["name"], "--model", args.model, "--ranks", str(ranks), "--run", run_id,
                                "--by", computer_name()], []
            if stream == "out":
                # The other Mac does not have the model: its rank 1 gets its part from here, over the cable, as it loads.
                snapshot, manifest = stream_manifest(venv, args.model, 1)
                sender = WeightSender(manifest, snapshot, stream_token(run_id), run_id, bind=(ips[0], (link_state() or {}).get("device")),
                                      peer_ip=ips[1]).start()
                prep += ["--stream-gb", "%g" % (manifest["total"] / (1 << 30))]
                rank_extra = ["--stream-port", str(sender.port)]
                log(say("상대 Mac에 모델이 없어서 켤 때 케이블로 %.1fGB를 보내요." % (manifest["total"] / 1e9),
                        "The other Mac does not have the model: %.1f GB go over the cable as it starts." % (manifest["total"] / 1e9)))
            elif stream == "in":
                rank_extra = ["--send"]
            ok, value, err = prep_peer(target, prep, args.push)
            if not ok:
                raise Refused((value or {}).get("error") or err or say("상대 Mac을 준비하지 못했어요.", "Could not prepare the other Mac."))
            ok, value, err = remote(target, ["rank", "--json", "--venv", venv["name"], "--run", run_id, "--ring", json.dumps(ring),
                                             "--server", json.dumps(server)] + rank_extra, timeout=600 if stream == "in" else 30)
            if not ok:
                raise Refused((value or {}).get("error") or err or say("상대 Mac의 rank를 켜지 못했어요.", "Could not start the other Mac's rank."))
            env.update(MLX_RANK="0", MLX_HOSTFILE=hostfile)
            env.pop("ILLUMINATI_STREAM", None)
            if stream == "in":
                # The model is on the other Mac only: this rank 0 gets its part from there (its watcher sends it).
                if not isinstance(value, dict) or not value.get("stream_port"):
                    raise Refused(say("상대 Mac이 모델을 보낼 준비를 하지 못했어요.", "The other Mac could not get ready to send the model."))
                folder = stream_dir(run_id)
                os.makedirs(folder, exist_ok=True)
                env["ILLUMINATI_STREAM"] = json.dumps({"ip": ips[1], "port": value["stream_port"], "token": stream_token(run_id), "run": run_id,
                                                       "repo": args.model, "dir": folder, "device": (link_state() or {}).get("device")})
                log(say("이 Mac에 모델이 없어서 켤 때 상대 Mac에서 케이블로 %.1fGB를 받아요." % (value.get("stream_gb") or 0),
                        "This Mac does not have the model: %.1f GB come over the cable from the other Mac as it starts." % (value.get("stream_gb") or 0)))
            cmd = [os.path.join(venv["path"], "bin", "python")] + server
        else:
            # mlx.launch runs the host named 127.0.0.1 here without ssh, the others over ssh (its RemoteProcess).
            if args.pair:
                hosts = [{"ssh": "127.0.0.1", "ips": [cfg["my_ip"]]}, {"ssh": cfg["peer"], "ips": [cfg["peer_ip"]]}]
                python = '"$HOME"/%s/%s/bin/python' % (REMOTE_HOME, venv["name"])   # the same path on both Macs
                hook = '"$HOME"/%s/site' % REMOTE_HOME   # prep wrote it there
            else:   # several ranks on this Mac: tries the distributed code without a second Mac
                hosts = [{"ssh": "127.0.0.1", "ips": ["127.0.0.1"]} for _ in range(ranks)]
                python = shlex.quote(os.path.join(venv["path"], "bin", "python"))
                hook = shlex.quote(wait_hook())
            hostfile = os.path.join(HOME, "hostfile.json")
            write_json(hostfile, {"backend": "ring", "hosts": hosts})
            if args.pair:
                info["peer"] = cfg["peer"]
                write_json(RUN, info)
                ok, value, err = prep_peer(cfg["peer"], ["prep", "--json", "--venv", venv["name"], "--model", args.model,
                                                         "--ranks", str(ranks), "--run", run_id, "--by", os.uname()[1]], args.push)
                if not ok:
                    raise Refused((value or {}).get("error") or err or say("상대 Mac을 준비하지 못했어요.", "Could not prepare the other Mac."))
            script = "PYTHONPATH=%s exec %s %s" % (hook, python, " ".join(shlex.quote(a) for a in server))
            cmd = [os.path.join(venv["path"], "bin", "mlx.launch"), "--hostfile", hostfile, "--backend", "ring",
                   "--env", "HF_HUB_OFFLINE=1", "--env", "HF_HUB_DISABLE_TELEMETRY=1", "--", "/bin/bash", "-c", script]
        log(say("켜는 중: ", "Starting: ") + " ".join(shlex.quote(c) for c in cmd))
        # A stop from here on is only noted (the loop below sees it): never between Popen and keeping its group.
        stopping["raise"] = False
        if stopping["why"]:
            raise Stopped()
        if stream:   # said before rank 0's port can answer: the app waits for "ready", not for the port
            stream_progress(progress, {"state": "waiting", "got": 0, "total": 0}, stream)
        # stdin is a pipe nobody writes to: mlx.launch spins on a closed stdin (/dev/null is always readable).
        child = subprocess.Popen(cmd, stdin=subprocess.PIPE, env=env, start_new_session=True)
        info["pgid"] = child.pid
        write_json(RUN, info)
        misses, last_ping = 0, 0.0
        # A pushed start is watched while it loads; so is one whose weights come over the cable, until they are in.
        started = {"up": not args.push and not stream}
        ready = (lambda: progress["state"] == "ready") if stream else None
        if args.pair:
            watch = PeerWatch(lambda: remote(cfg["peer"] if via_ssh else target, ["usage", "--json"], timeout=5)).start()
        while True:
            if stopping["why"]:
                break
            if stream == "in":
                stream_progress(progress, read_json(os.path.join(stream_dir(run_id), "status.json")), stream, sender)
            refused = loading_guard(args.port, started, (lambda: remote(cfg["peer"] if via_ssh else target, ["usage", "--json"], timeout=3))
                                    if args.pair else None, ready)
            if refused:
                log(refused)
                code = 4
                break
            if watch and watch.critical_for() >= CRITICAL_S:
                log(say("상대 Mac: 메모리가 모자라요. 메모리 압박이 %d초 넘게 위험 단계라 두 Mac 모두 내렸어요." % CRITICAL_S,
                        "Other Mac: not enough memory. Its memory pressure stayed critical over %d s, so both Macs stopped." % CRITICAL_S))
                code = 4
                break
            if child.poll() is not None:
                code = child.returncode or 1   # mlx.launch says 0 even when a rank died
                log(say("서버가 멈췄어요. 위 기록에 이유가 있어요.", "The server stopped; the lines above say why."))
                break
            if args.pair and time.time() - last_ping >= CHECK_S:
                last_ping = time.time()
                if via_ssh:
                    answers, said = ping(cfg["peer_ip"]) is not None, None
                else:
                    answers, said, _ = channel(["beat", run_id], timeout=2.5)
                if stream == "out" and isinstance(said, dict) and isinstance(said.get("stream"), dict):
                    stream_progress(progress, said["stream"], stream, sender)
                if isinstance(said, dict) and "ended" in said:
                    # Its rank stopped (a GPU timeout, a crash): this rank would wait for it until the answer's time is up.
                    log(say("상대 Mac의 rank가 멈췄어요", "The other Mac's rank stopped") + (": " + said["line"] if said.get("line") else "")
                        + say(". 두 Mac 모두 정리해요.", ". Cleaning up both Macs."))
                    code = 5
                    break
                misses = 0 if answers else misses + 1
                if misses >= 3:
                    log(say("Thunderbolt로 상대 Mac이 응답하지 않아요 (케이블이 빠졌거나 잠자기). 두 Mac 모두 정리해요.",
                            "The other Mac stopped answering over Thunderbolt (cable out or asleep). Cleaning up both Macs."))
                    code = 3
                    break
            time.sleep(0.5)
    except Stopped:
        pass
    finally:
        stopping["raise"] = False   # a second signal (the app's wrapper after quitting) does not cut the cleanup short
        if watch:
            watch.stopped.set()
        if sender:
            sender.close()
        cleanup(info)
        if child is not None and child.poll() is None:
            child.kill()
    log(say("두 Mac 모두 정리했어요." if args.pair else "정리했어요.", "Both Macs are cleaned up." if args.pair else "Cleaned up."))
    return {"ended": stopping["why"] or "exit", "code": code}


def cmd_stop(args):
    """Asks serve to end (it cleans both Macs), waits, and cleans itself when serve is gone or stuck. With --wait N
    (quitting the app): waits N seconds at most and never kills; serve finishes on its own, or the next start's cleanup
    does what is left."""
    info = read_json(RUN)
    if not info:
        if args.wait is None:
            retry_pending()
        return {"stopped": False}
    live = serve_alive(info)
    if live:
        pid = info["pid"]
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
        # Done when serve has cleaned up (it removes run.json last) or is gone; an unreaped serve still looks alive.
        deadline = time.time() + (45 if args.wait is None else args.wait)
        while time.time() < deadline and alive(pid) and read_json(RUN, {}).get("id") == info.get("id"):
            time.sleep(0.2)
        if args.wait is not None:
            return {"stopped": read_json(RUN, {}).get("id") != info.get("id")}
        time.sleep(0.3)
        if read_json(RUN, {}).get("id") == info.get("id") and serve_alive(info):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
    elif args.wait is not None:
        return {"stopped": False}   # nothing to signal: the next start cleans up
    if read_json(RUN, {}).get("id") == info.get("id"):
        cleanup(info)
    return {"stopped": True}


def cmd_cleanup(args):
    """At app start: a run whose serve is gone (the app was killed, the Mac restarted) is ended on both Macs; a stale
    busy file goes."""
    info = read_json(RUN)
    done = False
    if info and not serve_alive(info):
        cleanup(info)
        done = True
    retry_pending()
    busy()
    return {"cleaned": done}


def main():
    parser = argparse.ArgumentParser(description="MLX on one or two Macs (AI Illuminati)")
    parser.add_argument("--json", action="store_true", help="print the result as JSON")
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("status"); p.add_argument("--deep", action="store_true"); p.set_defaults(go=cmd_status)
    p = sub.add_parser("facts"); p.set_defaults(go=cmd_facts)
    p = sub.add_parser("config")
    p.add_argument("--peer"); p.add_argument("--my-ip", dest="my_ip"); p.add_argument("--peer-ip", dest="peer_ip")
    p.add_argument("--clear", action="store_true"); p.set_defaults(go=cmd_config)
    p = sub.add_parser("update"); p.add_argument("--local-only", action="store_true"); p.set_defaults(go=cmd_update)
    p = sub.add_parser("models"); p.set_defaults(go=cmd_models)
    p = sub.add_parser("pull"); p.add_argument("repo"); p.add_argument("--revision"); p.add_argument("--pair", action="store_true"); p.set_defaults(go=cmd_pull)
    p = sub.add_parser("rm"); p.add_argument("repo"); p.add_argument("--pair", action="store_true"); p.set_defaults(go=cmd_rm)
    p = sub.add_parser("venv-remove"); p.add_argument("name"); p.set_defaults(go=cmd_venv_remove)
    p = sub.add_parser("serve")
    p.add_argument("--model", required=True); p.add_argument("--port", type=int, default=8080)
    p.add_argument("--pair", action="store_true"); p.add_argument("--pipeline", action="store_true")
    p.add_argument("--push", action="store_true", help="picked by hand: start whenever it fits physically (check_memory)")
    p.add_argument("--local-ranks", type=int, default=1); p.add_argument("--engine", choices=("lm", "image", "eye"), default="lm")
    p.add_argument("extra", nargs=argparse.REMAINDER)
    p.set_defaults(go=cmd_serve)
    p = sub.add_parser("eye-setup"); p.set_defaults(go=cmd_eye_setup)
    p = sub.add_parser("stop"); p.add_argument("--wait", type=float); p.set_defaults(go=cmd_stop)
    p = sub.add_parser("cleanup"); p.set_defaults(go=cmd_cleanup)
    p = sub.add_parser("prep")
    p.add_argument("--venv", required=True); p.add_argument("--model", required=True); p.add_argument("--ranks", type=int, default=2)
    p.add_argument("--run", default=""); p.add_argument("--by", default=""); p.add_argument("--push", action="store_true")
    p.add_argument("--stream-gb", dest="stream_gb", type=float)
    p.set_defaults(go=cmd_prep)
    p = sub.add_parser("release"); p.add_argument("--force", action="store_true"); p.set_defaults(go=cmd_release)
    p = sub.add_parser("rank")
    p.add_argument("--venv", required=True); p.add_argument("--run", required=True); p.add_argument("--ring", required=True)
    p.add_argument("--server", required=True); p.add_argument("--stream-port", dest="stream_port", type=int)
    p.add_argument("--send", action="store_true"); p.set_defaults(go=cmd_rank)
    p = sub.add_parser("rank-watch")
    p.add_argument("--venv", required=True); p.add_argument("--run", required=True); p.add_argument("--server", required=True)
    p.add_argument("--stream", action="store_true"); p.add_argument("--send-fd", dest="send_fd", type=int)
    p.set_defaults(go=cmd_rank_watch)
    p = sub.add_parser("listen"); p.add_argument("--parent", type=int); p.set_defaults(go=cmd_listen)
    p = sub.add_parser("pair")
    p.add_argument("--start", action="store_true"); p.add_argument("--cancel", action="store_true")
    p.add_argument("--wait", type=float, default=120); p.set_defaults(go=cmd_pair)
    p = sub.add_parser("unpair"); p.set_defaults(go=cmd_unpair)
    p = sub.add_parser("usage"); p.set_defaults(go=cmd_usage)
    p = sub.add_parser("peer-usage"); p.set_defaults(go=cmd_peer_usage)
    for name in sub.choices:
        sub.choices[name].add_argument("--json", action="store_true", dest="json_late", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if getattr(args, "extra", None) and args.extra[:1] == ["--"]:
        args.extra = args.extra[1:]
    as_json = args.json or getattr(args, "json_late", False)
    try:
        result = args.go(args)
    except Refused as e:
        if as_json:
            emit(error=str(e))
        log(str(e))
        return 2
    except Stopped:   # serve stopped before its run was written: nothing to clean
        return 1
    if as_json:
        emit(**result) if isinstance(result, dict) else emit(result=result)
    elif result is not None:
        print(json.dumps(result, ensure_ascii=False, indent=1))
    return result.get("code", 0) if args.command == "serve" else 0


if __name__ == "__main__":
    sys.exit(main())
