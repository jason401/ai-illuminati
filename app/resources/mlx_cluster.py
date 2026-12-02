#!/usr/bin/env python3
"""MLX models for AI Illuminati, on this Mac or on two Macs joined by a Thunderbolt cable.

The app runs this helper; it adds no server of its own. One Mac: the official `mlx_lm server`. Two Macs: the official
`mlx.launch` (ring backend over the cable) runs `mlx_lm server` on both, and only this Mac (rank 0) opens HTTP on
127.0.0.1. Control goes over ssh (the Tailscale name), so cleaning up still reaches the other Mac when the cable is
gone. The other Mac needs no copy of this file: commands for it send this file over ssh (`python3 - <command>`).

Commands (JSON on stdout with --json; progress as one JSON object per line):
  status [--deep]          this Mac, the link to the other Mac (cable, ping, ssh) and, with --deep, the other Mac
  config [--peer H] [--my-ip IP] [--peer-ip IP] [--clear]
  update [--local-only]    newest mlx + mlx-lm from PyPI into a new venv beside the old ones, self test, then switch
  models                   models in the Hugging Face cache of this Mac
  pull REPO [--revision SHA] [--pair]   official `hf download`; --pair: on both Macs
  rm REPO [--pair]
  serve --model REPO [--port 8080] [--pair [--pipeline]] [--local-ranks N]
  stop | cleanup           ends what serve started on both Macs (also orphans of a crash)
  facts | prep | release   used over ssh on the other Mac

Only the Python standard library, and Python 3.9 (macOS's own python3) must run it.
"""
import argparse
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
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
KO = (os.environ.get("AI_ILLUMINATI_LANG") or "ko") != "en"
RESERVE_GB = float(os.environ.get("MLX_CLUSTER_RESERVE_GB") or 1.5)   # left for macOS and other apps (tests set 0)
KV_GB = float(os.environ.get("MLX_CLUSTER_KV_GB") or 1.0)             # KV cache and activations for an ordinary context
# A rank or server from this helper's venvs, here only: another home's (a test's, the other Mac's) is not ours.
SERVER = re.compile(re.escape(os.path.realpath(HOME)) + r"/venv-[^ ]*/bin/python[0-9.]* -m mlx_lm server")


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


# MARK: Settings ------------------------------------------------------------------------------------------------------

CONFIG = os.path.join(HOME, "cluster.json")
RUN = os.path.join(HOME, "run.json")      # what serve runs now, on the Mac that serves
BUSY = os.path.join(HOME, "busy.json")    # this Mac is the other Mac's rank 1


def config():
    return read_json(CONFIG, {}) or {}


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


def memory():
    total = int(run(["/usr/sbin/sysctl", "-n", "hw.memsize"]).stdout.strip() or 0)
    wired = int(run(["/usr/sbin/sysctl", "-n", "iogpu.wired_limit_mb"]).stdout.strip() or 0)
    text = run(["/usr/bin/vm_stat"]).stdout
    page = int((re.search(r"page size of (\d+)", text) or [0, 16384])[1])

    def pages(label):
        m = re.search(label + r":\s+(\d+)", text)
        return int(m.group(1)) if m else 0
    free = (pages("Pages free") + pages("Pages inactive") + pages("Pages speculative") + pages("Pages purgeable")) * page
    swap = re.search(r"used = ([\d.]+)M", run(["/usr/sbin/sysctl", "-n", "vm.swapusage"]).stdout)
    gb = 1 << 30
    # macOS lets Metal keep about 2/3 of memory on Macs up to 36 GB and 3/4 above (estimate); iogpu.wired_limit_mb
    # overrides it when someone set it.
    limit = wired * (1 << 20) if wired > 0 else total * (0.67 if total <= 36 * gb else 0.75)
    return {"total_gb": round(total / gb, 1), "available_gb": round(free / gb, 1), "gpu_limit_gb": round(limit / gb, 1),
            "gpu_limit_set": wired > 0, "swap_used_gb": round(float(swap.group(1)) / 1024, 1) if swap else 0}


def disk_free_gb(path):
    while path and not os.path.exists(path):
        path = os.path.dirname(path)
    try:
        return round(shutil.disk_usage(path or "/").free / (1 << 30), 1)
    except OSError:
        return None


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
        partial = any(f.endswith(".incomplete") for _, _, files in os.walk(base) for f in files)
        found.append({"repo": name[len("models--"):].replace("--", "/", 1), "gb": round(repo_bytes(base) / 1e9, 2), "complete": not partial})
    return found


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
    out = run(["/usr/bin/pgrep", "-lf", "mlx_lm"]).stdout   # pgrep: ps may be off limits in a sandbox
    pids = []
    for line in out.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and SERVER.search(parts[1]) and int(parts[0]) != os.getpid():
            pids.append(int(parts[0]))
    return pids


def running():
    info = read_json(RUN)
    if info and alive(info.get("pid")):
        return info
    return None


def facts():
    return {"venvs": [{k: v[k] for k in ("name", "mlx", "mlx_lm")} for v in venvs()], "memory": memory(),
            "disk_free_gb": disk_free_gb(HUB), "models": models(), "busy": busy(), "running": running(),
            "python": base_python()}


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


def ping(ip):
    """Round trip in ms, or None."""
    out = run([PING, "-c", "1", "-t", "1", ip], timeout=3)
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
    """Runs a command of this file on the other Mac. Returns (ok, parsed JSON or None, error text)."""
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
    process = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    process.stdin.write(source)
    process.stdin.close()
    last = None
    for line in process.stdout:
        try:
            last = json.loads(line)
            stream(last)
        except ValueError:
            pass
    err = process.stderr.read().decode(errors="replace").strip()[-600:]
    return process.wait() == 0, last, err


def link(deep=False):
    """Stages: 0 no cable, 1 cable in, 2 the other Mac answers over the cable, 3 ssh works, 4 ready (the same MLX on
    both), 5 two Macs running. Each check is reported on its own too."""
    cfg = config()
    ports = thunderbolt_ports()
    state = {"ports": ports, "cable": any(p["active"] for p in ports), "peer": cfg.get("peer"),
             "my_ip": cfg.get("my_ip"), "peer_ip": cfg.get("peer_ip"), "ip_set": ip_here(cfg.get("my_ip")),
             "rtt_ms": None, "ssh": None, "remote": None, "common": None, "stage": 0, "why": None}
    if state["cable"]:
        state["stage"] = 1
    if deep or state["cable"]:
        if cfg.get("peer_ip"):
            state["rtt_ms"] = ping(cfg["peer_ip"])
    if deep and cfg.get("peer"):
        ok, value, err = remote(cfg["peer"], ["facts", "--json"], timeout=15)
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
            if state["common"]:
                state["stage"] = 4
    now = running()
    if now and now.get("pair"):
        state["stage"] = 5
    state["why"] = why_not(state, cfg, deep)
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
    if not state["common"]:
        return say("두 Mac에 같은 MLX 버전이 없어요. [MLX 업데이트]를 눌러 주세요.", "The two Macs have no MLX version in common. Press Update MLX.")
    return None


def cmd_status(args):
    here = facts()
    return {"here": here, "config": config(), "link": link(deep=args.deep)}


# MARK: Install and update ------------------------------------------------------------------------------------------

def base_python():
    """A Python 3.10+ to make venvs with: Homebrew's, else any python3 on the usual paths."""
    for path in ("/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if os.path.exists(path):
            out = run([path, "-c", "import sys; print('%d.%d' % sys.version_info[:2])"], timeout=20)
            if out.returncode == 0 and version_key(out.stdout.strip()) >= (3, 10):
                return path
    return None


def latest(package):
    with urllib.request.urlopen("%s/%s/json" % (PYPI, package), timeout=20) as r:
        return json.load(r)["info"]["version"]


def update_here(progress):
    mlx, lm = latest("mlx"), latest("mlx-lm")
    name = "venv-%s-%s" % (mlx, lm)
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
    test = ("import mlx.core as mx, mlx_lm, importlib.metadata as m; a = mx.array([1, 2]) + 1; mx.eval(a); "
            "assert a.tolist() == [2, 3]; print(m.version('mlx'), m.version('mlx-lm'))")
    out = run([os.path.join(path, "bin", "python"), "-c", test], timeout=300)
    if out.returncode != 0 or out.stdout.split() != [mlx, lm] or not os.path.exists(os.path.join(path, "bin", "hf")):
        shutil.rmtree(path, ignore_errors=True)
        raise Refused(say("새 버전이 자가 시험을 통과하지 못해 옛 버전을 그대로 써요: ", "The new version failed its self test; the old one stays: ") + (out.stderr or out.stdout)[-400:])
    write_json(os.path.join(path, ".ready"), {"mlx": mlx, "mlx_lm": lm, "python": python, "made": int(time.time())})
    prune()
    progress(step="ready", name=name, mlx=mlx, mlx_lm=lm, changed=True)
    return name


def prune(keep=2):
    """Keeps the newest `keep` venvs (the older one until the other Mac has the new one too) and the one running."""
    now = running()
    used = os.path.basename(now.get("venv", "")) if now else None
    for v in venvs()[keep:]:
        if v["name"] != used:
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
    peer = config().get("peer")
    if peer and not args.local_only:
        ok, value, err = remote(peer, ["update", "--local-only", "--json"], timeout=2400,
                                stream=lambda line: line.get("side") == "here" and emit(**dict(line, side="peer")))
        if ok and value:
            result["peer"] = value.get("here")
            result["peer_error"] = value.get("here_error")
        else:
            result["peer_error"] = say("상대 Mac에 닿지 않아요. 다음에 닿을 때 다시 눌러 주세요. ", "The other Mac cannot be reached. Press it again when it can. ") + (err or "")[-200:]
    return result


# MARK: Models ------------------------------------------------------------------------------------------------------

def hf_size(repo, revision):
    url = "%s/models/%s%s?blobs=true" % (HF_API, repo, "/revision/" + revision if revision else "")
    try:
        with urllib.request.urlopen(url, timeout=20) as r:
            info = json.load(r)
    except OSError:
        return None
    return sum(s.get("size") or 0 for s in info.get("siblings", []))


def pull_here(repo, revision, progress):
    v = venvs()
    if not v:
        raise Refused(say("MLX가 아직 없어요. [MLX 설치]를 먼저 눌러 주세요.", "MLX is not installed yet. Press Install MLX first."))
    total = hf_size(repo, revision)
    if total is None:
        raise Refused(say("Hugging Face에서 %s를 찾지 못했어요." % repo, "Could not find %s on Hugging Face." % repo))
    free = disk_free_gb(HUB)
    have = repo_bytes(model_dir(repo))
    if free is not None and free - (total - have) / (1 << 30) < 15:
        raise Refused(say("디스크가 모자라요: 받은 뒤 15GB 넘게 남아야 해요 (지금 %.0fGB 남음, 모델 %.1fGB)." % (free, total / 1e9),
                          "Not enough disk: more than 15 GB must stay free (%.0f GB free now, model %.1f GB)." % (free, total / 1e9)))
    cmd = [os.path.join(v[0]["path"], "bin", "hf"), "download", repo]
    if revision:
        cmd += ["--revision", revision]
    env = dict(os.environ, HF_HUB_CACHE=HUB, HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_PROGRESS_BARS="1")
    child = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env, start_new_session=True)

    def stop(*_):
        try:
            os.killpg(child.pid, signal.SIGTERM)
        except OSError:
            pass
        sys.exit(1)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    while child.poll() is None:
        progress(step="download", bytes=repo_bytes(model_dir(repo)), total=total)
        time.sleep(1)
    err = child.stderr.read().decode(errors="replace")
    if child.returncode != 0:
        raise Refused(say("받지 못했어요: ", "Download failed: ") + err.strip()[-400:])
    if revision and re.fullmatch(r"[0-9a-f]{40}", revision):
        # serve loads the repo by name offline, which reads refs/main; a download of one commit leaves no ref.
        refs = os.path.join(model_dir(repo), "refs")
        os.makedirs(refs, exist_ok=True)
        with open(os.path.join(refs, "main"), "w") as f:
            f.write(revision)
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
        peer = config().get("peer")
        if not peer:
            result["peer_error"] = say("상대 Mac 이름이 비어 있어요.", "The other Mac's name is empty.")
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
    path = model_dir(repo)
    if not os.path.isdir(path):
        return False
    v = venvs()
    if v:   # the official way: it also frees the shared blobs no other repo uses
        out = run([os.path.join(v[0]["path"], "bin", "hf"), "cache", "rm", "model/" + repo, "-y", "--cache-dir", HUB], timeout=120)
        if out.returncode != 0:
            raise Refused(say("지우지 못했어요: ", "Could not delete: ") + (out.stderr or out.stdout)[-300:])
    shutil.rmtree(path, ignore_errors=True)
    return True


def cmd_rm(args):
    result = {}
    try:
        result["here"] = rm_here(args.repo)
    except Refused as e:
        result["here_error"] = str(e)
    if args.pair and config().get("peer"):
        ok, value, err = remote(config()["peer"], ["rm", args.repo, "--json"])
        result["peer"] = (value or {}).get("here") if ok else None
        if not ok or (value or {}).get("here_error"):
            result["peer_error"] = (value or {}).get("here_error") or say("상대 Mac에서 지우지 못했어요. ", "Could not delete on the other Mac. ") + (err or "")[-200:]
    return result


def cmd_models(args):
    return {"models": models(), "disk_free_gb": disk_free_gb(HUB)}


# MARK: Serving -----------------------------------------------------------------------------------------------------

def check_memory(mem, need_gb, who):
    if need_gb > mem["gpu_limit_gb"] - 0.5:
        raise Refused(say("%s: 모델 몫 %.1fGB가 GPU 한도(약 %.1fGB)를 넘어요." % (who, need_gb, mem["gpu_limit_gb"]),
                          "%s: the model's share %.1f GB is over the GPU limit (about %.1f GB)." % (who, need_gb, mem["gpu_limit_gb"])))
    if need_gb + RESERVE_GB > mem["available_gb"]:
        raise Refused(say("%s: 메모리가 모자라요 (필요 %.1fGB + 여유 %.1fGB, 지금 쓸 수 있는 것 %.1fGB). 다른 앱을 닫고 다시 해 주세요." % (who, need_gb, RESERVE_GB, mem["available_gb"]),
                          "%s: not enough memory (needs %.1f GB + %.1f GB spare, %.1f GB available). Close other apps and try again." % (who, need_gb, RESERVE_GB, mem["available_gb"])))


def unload_ollama():
    """Lets Ollama drop every model it holds (it keeps running). Nothing when Ollama is off."""
    try:
        with urllib.request.urlopen("http://127.0.0.1:11434/api/ps", timeout=2) as r:
            loaded = [m.get("name") for m in json.load(r).get("models", [])]
    except (OSError, ValueError):
        return
    for name in loaded:
        body = json.dumps({"model": name, "keep_alive": 0}).encode()
        try:
            urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:11434/api/generate", data=body,
                                                          headers={"Content-Type": "application/json"}), timeout=10).read()
        except OSError:
            pass


def cmd_prep(args):
    """On the other Mac before it becomes rank 1: free, Ollama empty, memory enough, kept awake."""
    now = running()
    if now:
        raise Refused(say("상대 Mac이 자기 MLX 모델(%s)을 쓰는 중이에요." % now.get("model"), "The other Mac is running its own MLX model (%s)." % now.get("model")))
    if not any(v["name"] == args.venv for v in venvs()):
        raise Refused(say("상대 Mac에 %s가 없어요." % args.venv, "The other Mac does not have %s." % args.venv))
    have = [m for m in models() if m["repo"] == args.model and m["complete"]]
    if not have:
        raise Refused(say("상대 Mac에 모델 %s가 없어요. 두 대 모델은 양쪽에 설치해야 해요." % args.model,
                          "The other Mac does not have %s. Two-Mac models must be on both Macs." % args.model))
    unload_ollama()
    check_memory(memory(), have[0]["gb"] * 1e9 / (1 << 30) / args.ranks + KV_GB, say("상대 Mac", "Other Mac"))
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
    return len(pids)


def cmd_release(args):
    return {"ended": release_here(force=args.force)}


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
    """Ends a run on both Macs: the launcher's process group here (SIGTERM, 5 s, SIGKILL), then the other Mac's rank
    over ssh (Tailscale, so it works without the cable), then whatever is left here."""
    if info.get("pgid"):
        kill_group(info["pgid"])
    peer = info.get("peer")
    if peer:
        ok, _, err = remote(peer, ["release", "--json"], timeout=30)
        if not ok:
            log(say("상대 Mac을 정리하지 못했어요 (다음에 켤 때 다시 정리해요): ", "Could not clean up the other Mac (it is tried again next time): ") + err[-200:])
            pending = read_json(os.path.join(HOME, "pending.json"), []) or []
            if peer not in pending:
                write_json(os.path.join(HOME, "pending.json"), pending + [peer])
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


def cmd_serve(args):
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
    cfg = config()
    have = [m for m in models() if m["repo"] == args.model and m["complete"]]
    if not have:
        raise Refused(say("모델 %s가 이 Mac에 없어요. 모델 목록에서 먼저 설치해 주세요." % args.model,
                          "%s is not on this Mac. Install it from the model list first." % args.model))
    here = venvs()
    if not here:
        raise Refused(say("MLX가 아직 없어요. [MLX 설치]를 눌러 주세요.", "MLX is not installed yet. Press Install MLX."))
    venv = here[0]
    if args.pair:
        for key in ("peer", "my_ip", "peer_ip"):
            if not cfg.get(key):
                raise Refused(say("두 대 설정이 비어 있어요 (상대 Mac 이름, IP).", "The two-Mac settings are empty (other Mac's name, IPs)."))
        state = link(deep=True)
        if state["stage"] < 4:
            raise Refused(state["why"] or say("두 대 모드를 켤 수 없어요.", "Two-Mac mode cannot start."))
        venv = [v for v in here if v["name"] == state["common"]][0]
    unload_ollama()
    share = have[0]["gb"] * 1e9 / (1 << 30) / (ranks if args.pair else 1)   # ranks on this Mac alone share its memory
    check_memory(memory(), share + KV_GB, say("이 Mac", "This Mac"))
    run_id = "%d-%d" % (int(time.time()), os.getpid())
    server = ["-m", "mlx_lm", "server", "--model", args.model, "--host", "127.0.0.1", "--port", str(args.port)]
    if pair and args.pipeline:
        server.append("--pipeline")
    server += args.extra or []
    env = dict(os.environ, HF_HUB_CACHE=HUB, HF_HUB_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
    if not pair:
        cmd = [os.path.join(venv["path"], "bin", "python")] + server
    else:
        if args.pair:
            hosts = [{"ssh": "127.0.0.1", "ips": [cfg["my_ip"]]}, {"ssh": cfg["peer"], "ips": [cfg["peer_ip"]]}]
            python = '"$HOME"/%s/%s/bin/python' % (REMOTE_HOME, venv["name"])   # the same path on both Macs
            if os.path.realpath(HOME) != os.path.realpath(os.path.expanduser("~/" + REMOTE_HOME)):
                raise Refused("MLX_CLUSTER_HOME must be ~/%s for two Macs" % REMOTE_HOME)
        else:   # several ranks on this Mac: tries the distributed code without a second Mac
            hosts = [{"ssh": "127.0.0.1", "ips": ["127.0.0.1"]} for _ in range(ranks)]
            python = shlex.quote(os.path.join(venv["path"], "bin", "python"))
        hostfile = os.path.join(HOME, "hostfile.json")
        write_json(hostfile, {"backend": "ring", "hosts": hosts})
        if args.pair:
            ok, value, err = remote(cfg["peer"], ["prep", "--json", "--venv", venv["name"], "--model", args.model,
                                                  "--ranks", str(ranks), "--run", run_id, "--by", os.uname()[1]], timeout=60)
            if not ok:
                raise Refused((value or {}).get("error") or err or say("상대 Mac을 준비하지 못했어요.", "Could not prepare the other Mac."))
        script = "exec %s %s" % (python, " ".join(shlex.quote(a) for a in server))
        cmd = [os.path.join(venv["path"], "bin", "mlx.launch"), "--hostfile", hostfile, "--backend", "ring",
               "--env", "HF_HUB_OFFLINE=1", "--env", "HF_HUB_DISABLE_TELEMETRY=1", "--", "/bin/bash", "-c", script]
    log(say("켜는 중: ", "Starting: ") + " ".join(shlex.quote(c) for c in cmd))
    # stdin is a pipe nobody writes to: mlx.launch spins on a closed stdin (/dev/null is always readable).
    child = subprocess.Popen(cmd, stdin=subprocess.PIPE, env=env, start_new_session=True)
    info = {"id": run_id, "pid": os.getpid(), "pgid": child.pid, "model": args.model, "port": args.port, "pair": bool(args.pair),
            "ranks": ranks, "venv": venv["path"], "peer": cfg.get("peer") if args.pair else None, "since": time.time()}
    write_json(RUN, info)
    stopping = {"why": None}

    def stop(signum, _):
        stopping["why"] = "signal"
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, stop)
    misses, last_ping = 0, 0.0
    code = 0
    while True:
        if stopping["why"]:
            break
        if child.poll() is not None:
            code = child.returncode or 1   # mlx.launch says 0 even when a rank died
            log(say("서버가 멈췄어요. 위 기록에 이유가 있어요.", "The server stopped; the lines above say why."))
            break
        if args.pair and time.time() - last_ping >= 3:
            last_ping = time.time()
            misses = 0 if ping(cfg["peer_ip"]) is not None else misses + 1
            if misses >= 3:
                log(say("Thunderbolt로 상대 Mac이 응답하지 않아요 (케이블이 빠졌거나 잠자기). 두 Mac 모두 정리해요.",
                        "The other Mac stopped answering over Thunderbolt (cable out or asleep). Cleaning up both Macs."))
                code = 3
                break
        time.sleep(0.5)
    cleanup(info)
    if child.poll() is None:
        child.kill()
    log(say("두 Mac 모두 정리했어요." if args.pair else "정리했어요.", "Both Macs are cleaned up." if args.pair else "Cleaned up."))
    return {"ended": stopping["why"] or "exit", "code": code}


def cmd_stop(args):
    """Asks serve to end (it cleans both Macs), waits, and cleans itself when serve is gone or stuck."""
    info = read_json(RUN)
    if not info:
        retry_pending()
        return {"stopped": False}
    pid = info.get("pid")
    if alive(pid):
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
        # Done when serve has cleaned up (it removes run.json last) or is gone; an unreaped serve still looks alive.
        deadline = time.time() + 45
        while time.time() < deadline and alive(pid) and os.path.exists(RUN):
            time.sleep(0.2)
        time.sleep(0.3)
        if alive(pid) and os.path.exists(RUN):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
    if read_json(RUN):
        cleanup(info)
    return {"stopped": True}


def cmd_cleanup(args):
    """At app start: a run whose serve is gone (the app was killed) is ended on both Macs; a stale busy file goes."""
    info = read_json(RUN)
    done = False
    if info and not alive(info.get("pid")):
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
    p = sub.add_parser("serve")
    p.add_argument("--model", required=True); p.add_argument("--port", type=int, default=8080)
    p.add_argument("--pair", action="store_true"); p.add_argument("--pipeline", action="store_true")
    p.add_argument("--local-ranks", type=int, default=1); p.add_argument("extra", nargs=argparse.REMAINDER)
    p.set_defaults(go=cmd_serve)
    p = sub.add_parser("stop"); p.set_defaults(go=cmd_stop)
    p = sub.add_parser("cleanup"); p.set_defaults(go=cmd_cleanup)
    p = sub.add_parser("prep")
    p.add_argument("--venv", required=True); p.add_argument("--model", required=True); p.add_argument("--ranks", type=int, default=2)
    p.add_argument("--run", default=""); p.add_argument("--by", default=""); p.set_defaults(go=cmd_prep)
    p = sub.add_parser("release"); p.add_argument("--force", action="store_true"); p.set_defaults(go=cmd_release)
    for name in ("status", "facts", "config", "update", "models", "pull", "rm", "stop", "cleanup", "prep", "release", "serve"):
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
    if as_json:
        emit(**result) if isinstance(result, dict) else emit(result=result)
    elif result is not None:
        print(json.dumps(result, ensure_ascii=False, indent=1))
    return result.get("code", 0) if args.command == "serve" else 0


if __name__ == "__main__":
    sys.exit(main())
