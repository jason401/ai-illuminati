"""Weights over the Thunderbolt cable for a two-Mac MLX run (AI Illuminati).

A rank whose Mac does not have the model gets its part of the weights from the other Mac when the run starts,
straight into memory: nothing of the weights is written to its disk. mlx_lm stays as it is; three hooks in the rank's
own process (the ranks' sitecustomize installs them when ILLUMINATI_STREAM is set, mlx_cluster.py HOOK_SOURCE) do it:
  A  mlx_lm.utils.snapshot_download of the run's repo: a small folder with the model's metadata (config, tokenizer,
     the original index), received first, and one empty placeholder weight file
  B  mx.load of that placeholder: this rank's tensors, received over the cable with their original names and bytes,
     so sanitize and quantize see what they would read from disk
  C  around mlx_lm.utils.sharded_load: once both ranks have loaded, every parameter this rank keeps must have come in
     (mlx_lm loads with strict=False: a missing tensor would answer wrong without an error); then the status is "ready"
The placeholder is empty on purpose: an mlx_lm that no longer goes through these hooks fails on it at once.

`manifest` (run by the Mac that has the model, with its venv's python) says which tensors one rank needs (mlx_lm's own
pipeline() split), where they are in the safetensors files and how they go in chunks. The sender is in mlx_cluster.py.

The wire: one JSON line per request ({"run", "token", "want": "manifest" | "file" | "chunk" | "done", ...}), answered
with {"ok": true, "size": N} and N bytes, or {"ok": false, "error": ...}. A chunk is a small safetensors file.
Python 3.9 syntax (the helper's tests run it with macOS's python3); mlx and mlx_lm only inside the functions that need them.
"""
import fnmatch
import io
import json
import os
import re
import socket
import struct
import sys
import threading
import time

VERSION = 1
# = sharded_load's allow_patterns for everything but the weights, and its layer pattern (mlx_lm 0.32.2, utils.py).
META = ["*.json", "*.py", "tokenizer.model", "*.tiktoken", "tiktoken.model", "*.txt", "*.jsonl", "*.jinja"]
LAYER = re.compile(r"(?:^|\.)layers\.(\d+)\.")
CHUNK = 64 << 20          # a chunk's bytes: what one line holds in memory twice for a moment (received + loaded)
LINES = 4                 # connections at once; LINES * CHUNK bytes in memory as received bytes at most (Budget)
TIMEOUT = 60              # seconds without a byte before the cable counts as gone
PLACEHOLDER = "model-illuminati-stream.safetensors"   # matches load_model's glob("model*.safetensors")
IP_BOUND_IF = 25          # <netinet/in.h>, as mlx_cluster.py
DTYPES = {"BF16": "bfloat16", "F16": "float16", "F32": "float32", "F64": "float64", "U8": "uint8", "I8": "int8",
          "U16": "uint16", "I16": "int16", "U32": "uint32", "I32": "int32", "U64": "uint64", "I64": "int64", "BOOL": "bool"}


class StreamError(Exception):
    pass


# MARK: Manifest (the Mac that has the model) ---------------------------------------------------------------------------

class _Group:
    """Stands in for an mx.distributed group in pipeline(): it asks only rank() and size()."""
    def __init__(self, rank, size):
        self._rank, self._size = rank, size

    def rank(self):
        return self._rank

    def size(self):
        return self._size


def split(path, rank, size):
    """(start, end, layers, expected_missing) for `rank` of `size`, from mlx_lm itself: the model built lazily from the
    files here and split by its own pipeline(). expected_missing: parameters that rank keeps which the checkpoint
    does not have either (the receiving rank's strict check leaves them out)."""
    from pathlib import Path
    import mlx.core as mx
    import mlx.nn as nn
    from mlx.utils import tree_flatten
    from mlx_lm.utils import load_model
    seen = {}
    original = nn.Module.load_weights

    def record(self, file_or_weights, *a, **k):
        if isinstance(file_or_weights, list):
            seen["keys"] = set(name for name, _ in file_or_weights)
        return original(self, file_or_weights, *a, **k)
    nn.Module.load_weights = record
    try:
        model, _ = load_model(Path(path), lazy=True, strict=False)
    finally:
        nn.Module.load_weights = original
    if not (hasattr(model, "model") and hasattr(model.model, "pipeline")):
        raise StreamError("this model cannot be split by layers")
    layers = len(model.model.layers)
    model.model.pipeline(_Group(rank, size))
    kept = set(name for name, value in tree_flatten(model.parameters()) if isinstance(value, mx.array))
    return model.model.start_idx, model.model.end_idx, layers, sorted(kept - seen.get("keys", set()))


def header(path):
    """(where the data starts, the JSON header) of a safetensors file."""
    with open(path, "rb") as f:
        size = struct.unpack("<Q", f.read(8))[0]
        if size > 100 << 20:
            raise StreamError("bad safetensors header: " + path)
        return 8 + size, json.loads(f.read(size))


def plan(snapshot, start, end, chunk=CHUNK):
    """The tensors of layers [start, end) and every tensor outside the layers (each rank keeps the embeddings, the
    final norm and the head), in chunks; the metadata files; an index when the model has none (sharded_load reads one)."""
    index = None
    try:
        with open(os.path.join(snapshot, "model.safetensors.index.json")) as f:
            index = json.load(f).get("weight_map")
    except (OSError, ValueError):
        pass
    files = sorted(set(index.values())) if isinstance(index, dict) else sorted(
        f for f in os.listdir(snapshot) if f.startswith("model") and f.endswith(".safetensors"))
    if not files:
        raise StreamError("no safetensors files in " + snapshot)
    tensors, every = [], {}
    for name in files:
        base, head = header(os.path.join(snapshot, name))
        for key, info in head.items():
            if key == "__metadata__":
                continue
            every[key] = name
            m = LAYER.search(key)
            if m and not start <= int(m.group(1)) < end:
                continue
            first, last = info["data_offsets"]
            tensors.append({"name": key, "file": name, "offset": base + first, "nbytes": last - first,
                            "dtype": info["dtype"], "shape": info["shape"]})
    chunks, current = [], None
    for t in tensors:
        if current is None or (current["bytes"] and current["bytes"] + t["nbytes"] > chunk):
            current = {"bytes": 0, "tensors": []}
            chunks.append(current)
        current["tensors"].append(t)
        current["bytes"] += t["nbytes"]
    meta = []
    for root, dirs, names in os.walk(snapshot):
        dirs.sort()
        for name in sorted(names):
            rel = os.path.relpath(os.path.join(root, name), snapshot)
            if any(fnmatch.fnmatch(rel, p) for p in META):
                meta.append({"name": rel, "size": os.path.getsize(os.path.join(root, name))})
    return {"chunks": chunks, "total": sum(c["bytes"] for c in chunks), "meta": meta,
            "index": None if isinstance(index, dict) else {"metadata": {}, "weight_map": every}}


def manifest(snapshot, rank, size, chunk=CHUNK):
    start, end, layers, missing = split(snapshot, rank, size)
    found = plan(snapshot, start, end, chunk)
    versions = {}
    try:
        from importlib.metadata import version
        versions = {"mlx": version("mlx"), "mlx_lm": version("mlx-lm")}
    except Exception:
        pass
    return dict(found, v=VERSION, rank=rank, size=size, start=start, end=end, layers=layers, expected_missing=missing, **versions)


def chunk_header(chunk):
    """The safetensors header of a chunk: its tensors back to back in the manifest's order."""
    head, at = {}, 0
    for t in chunk["tensors"]:
        head[t["name"]] = {"dtype": t["dtype"], "shape": t["shape"], "data_offsets": [at, at + t["nbytes"]]}
        at += t["nbytes"]
    raw = json.dumps(head, separators=(",", ":")).encode()
    raw += b" " * (-len(raw) % 8)
    return struct.pack("<Q", len(raw)) + raw


# MARK: Receiving (the rank without the model) --------------------------------------------------------------------------

def config():
    """ILLUMINATI_STREAM: {ip, port, token, run, repo, dir, device}; None when this rank reads its own disk."""
    text = os.environ.get("ILLUMINATI_STREAM")
    if not text:
        return None
    value = json.loads(text)
    for key in ("ip", "port", "token", "run", "repo", "dir"):
        if not value.get(key):
            raise StreamError("ILLUMINATI_STREAM has no " + key)
    return value


class Line:
    """One connection to the sender, for requests one after the other."""
    def __init__(self, cfg):
        self.cfg = cfg
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        if cfg.get("device") and not cfg["ip"].startswith("127."):
            self.sock.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, socket.if_nametoindex(cfg["device"]))
        self.sock.settimeout(TIMEOUT)
        try:
            self.sock.connect((cfg["ip"], int(cfg["port"])))
        except OSError:
            self.sock.close()
            raise
        self.file = self.sock.makefile("rb")

    def ask(self, want, into=None, **fields):
        request = dict(fields, run=self.cfg["run"], token=self.cfg["token"], want=want)
        self.sock.sendall((json.dumps(request) + "\n").encode())
        line = self.file.readline(65536)
        try:
            answer = json.loads(line)
        except ValueError:
            raise StreamError("the other Mac ended the transfer" if not line else "a bad answer from the other Mac")
        if not answer.get("ok"):
            raise StreamError("the other Mac refused: %s" % answer.get("error"))
        size = int(answer.get("size") or 0)
        # Received straight into the buffer of the BytesIO that mx.load reads: one copy of the bytes, not two.
        buf = io.BytesIO(bytes(size))
        view, got = buf.getbuffer(), 0
        try:
            while got < size:
                n = self.file.readinto(view[got:])
                if not n:
                    raise StreamError("the transfer was cut at %d of %d bytes" % (got, size))
                got += n
                if into:
                    into(n)
        finally:
            view.release()
        return buf

    def close(self):
        try:
            self.file.close()
            self.sock.close()
        except OSError:
            pass


class Status:
    """status.json in the run's folder: what mlx_cluster.py reports (state, bytes so far, speed); at most twice a second."""
    def __init__(self, folder, total=0):
        self.path = os.path.join(folder, "status.json")
        self.total, self.got, self.began, self.said = total, 0, time.time(), 0.0
        self.lock = threading.Lock()

    def write(self, state, error=None, force=False):
        now = time.time()
        if not force and now - self.said < 0.5:
            return
        self.said = now
        seconds = max(now - self.began, 1e-3)
        value = {"state": state, "got": self.got, "total": self.total, "gbps": round(self.got / seconds / 1e9, 2),
                 "seconds": round(seconds, 1), "pid": os.getpid(), "at": now}
        if error:
            value["error"] = str(error)[:400]
        tmp = "%s.%d.tmp" % (self.path, threading.get_ident())
        with open(tmp, "w") as f:
            json.dump(value, f)
        os.replace(tmp, self.path)

    def add(self, n):
        with self.lock:
            self.got += n
            self.write("weights")


def safe_name(name):
    return isinstance(name, str) and name and not name.startswith("/") and ".." not in name.split("/")


def fetch_meta(cfg, status=None):
    """The manifest and the metadata files into cfg["dir"], with the placeholder; returns the manifest."""
    folder = cfg["dir"]
    os.makedirs(folder, exist_ok=True)
    line = Line(cfg)
    try:
        m = json.loads(line.ask("manifest").getvalue())
        if m.get("v") != VERSION:
            raise StreamError("the other Mac's app sends another version (%s)" % m.get("v"))
        for item in m.get("meta", []):
            if not safe_name(item.get("name")) or item["name"].endswith(".safetensors"):
                raise StreamError("a bad file name from the other Mac: %r" % item.get("name"))
            data = line.ask("file", name=item["name"])
            path = os.path.join(folder, item["name"])
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as f:
                f.write(data.getvalue())
    finally:
        line.close()
    if m.get("index"):
        with open(os.path.join(folder, "model.safetensors.index.json"), "w") as f:
            json.dump(m["index"], f)
    open(os.path.join(folder, PLACEHOLDER), "wb").close()
    if status:
        status.total = sum(len(chunk_header(c)) + c["bytes"] for c in m.get("chunks", []))   # what comes, headers too
        status.write("meta", force=True)
    return m


def expected_dtype(name):
    return DTYPES.get(name)


def check_chunk(arrays, chunk):
    """The chunk as loaded is the chunk the manifest names: the same tensors, shapes and types."""
    want = dict((t["name"], t) for t in chunk["tensors"])
    if set(arrays) != set(want):
        raise StreamError("a chunk came with other tensors (%d of %d)" % (len(set(arrays) & set(want)), len(want)))
    for name, value in arrays.items():
        if list(value.shape) != list(want[name]["shape"]):
            raise StreamError("%s came with shape %s, not %s" % (name, list(value.shape), want[name]["shape"]))
        dtype = expected_dtype(want[name]["dtype"])
        if dtype and not str(value.dtype).endswith(dtype):
            raise StreamError("%s came as %s, not %s" % (name, value.dtype, dtype))


class Budget:
    """Bytes received but not yet in MLX, at most `total` at a time; a chunk larger than all of it (an embedding of
    hundreds of MB) waits until nothing else is held, and is then the only one."""
    def __init__(self, total):
        self.total, self.used = total, 0
        self.cond = threading.Condition()

    def take(self, n, stop=lambda: False):
        n = min(n, self.total)
        with self.cond:
            while self.used + n > self.total:
                if stop():
                    return None
                self.cond.wait(1)
            self.used += n
        return n

    def give(self, n):
        with self.cond:
            self.used -= n
            self.cond.notify_all()


def receive(cfg, m, status, lines=LINES, budget=None):
    """Every chunk of the manifest, on `lines` connections at once, each loaded into MLX as it arrives: {name: array}.
    The bytes held before MLX has its own copy stay within `budget` (LINES * CHUNK unless given). Any error ends the
    transfer."""
    import mlx.core as mx
    import queue
    chunks = m["chunks"]
    order = list(range(len(chunks)))
    held = Budget(budget or lines * CHUNK)
    arrived = queue.Queue()
    errors, lock = [], threading.Lock()

    def run():
        line = None
        try:
            line = Line(cfg)
            while not errors:
                with lock:
                    if not order:
                        return
                    i = order.pop(0)
                taken = held.take(len(chunk_header(chunks[i])) + chunks[i]["bytes"], stop=lambda: bool(errors))
                if taken is None:
                    return
                arrived.put((i, taken, line.ask("chunk", into=status.add, i=i)))
        except Exception as e:
            errors.append(str(e) or e.__class__.__name__)
            arrived.put(None)
        finally:
            if line:
                line.close()
    workers = [threading.Thread(target=run, daemon=True) for _ in range(min(lines, len(chunks)) or 1)]
    for w in workers:
        w.start()
    weights = {}
    for _ in chunks:
        try:
            item = arrived.get(timeout=TIMEOUT * 2)
        except queue.Empty:
            raise StreamError("nothing came over the cable for %d s" % (TIMEOUT * 2))
        if item is None or errors:
            raise StreamError(errors[0] if errors else "the transfer stopped")
        i, taken, buf = item
        arrays = mx.load(buf, format="safetensors")
        mx.eval(list(arrays.values()))
        buf.close()
        del buf, item
        held.give(taken)
        check_chunk(arrays, chunks[i])
        weights.update(arrays)
    try:
        line = Line(cfg)
        line.ask("done")   # the sender closes: nothing more is asked
        line.close()
    except (OSError, StreamError):
        pass
    return weights


# MARK: The hooks (inside the rank's process) ---------------------------------------------------------------------------

_state = {}


def fail(why):
    """Ends the rank at once with a line mlx_cluster.py reads (last_error): a rank that goes on with part of its
    weights would answer wrong, or wait for ever on the other rank."""
    try:
        if _state.get("status"):
            _state["status"].write("error", error=why, force=True)
    except OSError:
        pass
    sys.stderr.write("StreamError: %s\n" % why)
    sys.stderr.flush()
    os._exit(3)


def install():
    """Hooks A, B and C for the run named by ILLUMINATI_STREAM; nothing without it."""
    cfg = config()
    if cfg is None:
        return False
    import mlx.core as mx
    import mlx.nn as nn
    import mlx_lm.utils as utils
    from mlx.utils import tree_flatten
    os.makedirs(cfg["dir"], exist_ok=True)
    status = Status(cfg["dir"])
    _state.update(cfg=cfg, status=status, manifest=None, weights=None, loaded=None, placeholder=os.path.join(cfg["dir"], PLACEHOLDER))
    status.write("waiting", force=True)
    original_snapshot = utils.snapshot_download
    original_load = mx.load
    original_sharded = utils.sharded_load
    original_weights = nn.Module.load_weights

    def snapshot_download(repo_id, *a, **k):   # hook A
        if repo_id != cfg["repo"]:
            return original_snapshot(repo_id, *a, **k)
        if _state["manifest"] is None:
            try:
                _state["manifest"] = fetch_meta(cfg, status)
            except Exception as e:
                fail("could not get the model's files from the other Mac: %s" % e)
        return cfg["dir"]

    def load(file, *a, **k):                   # hook B
        if str(file) != _state["placeholder"]:
            return original_load(file, *a, **k)
        if _state["weights"] is None:
            try:
                _state["weights"] = receive(cfg, _state["manifest"], status)
            except Exception as e:
                fail("could not get the weights from the other Mac: %s" % e)
            status.write("loading", force=True)
        return dict(_state["weights"])         # load_model updates a dict of its own; sanitize may change that one

    def load_weights(self, file_or_weights, *a, **k):
        if _state["weights"] is not None and isinstance(file_or_weights, list):
            _state["loaded"] = set(name for name, _ in file_or_weights)
        return original_weights(self, file_or_weights, *a, **k)

    def sharded_load(repo, *a, **k):           # hook C
        if repo != cfg["repo"]:
            return original_sharded(repo, *a, **k)
        result = original_sharded(repo, *a, **k)
        model = result[0]
        m = _state["manifest"] or {}
        if _state["weights"] is None:
            fail("the weights were never asked for (this mlx_lm loads in a way the app does not know)")
        kept = set(name for name, value in tree_flatten(model.parameters()) if isinstance(value, mx.array))
        missing = sorted(kept - (_state["loaded"] or set()) - set(m.get("expected_missing") or []))
        if missing:
            fail("%d weights did not come over the cable (%s)" % (len(missing), ", ".join(missing[:3])))
        _state["weights"] = {}                 # the model holds what it uses; what sanitize dropped is freed now
        status.write("ready", force=True)
        return result

    utils.snapshot_download = snapshot_download
    mx.load = load
    nn.Module.load_weights = load_weights
    utils.sharded_load = sharded_load
    return True


def main(argv):
    import argparse
    parser = argparse.ArgumentParser(description="the weights of one rank over the cable (AI Illuminati)")
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("manifest")
    p.add_argument("snapshot"); p.add_argument("--rank", type=int, required=True); p.add_argument("--size", type=int, default=2)
    p.add_argument("--chunk-mb", type=int, default=CHUNK >> 20)
    args = parser.parse_args(argv)
    try:
        value = manifest(args.snapshot, args.rank, args.size, args.chunk_mb << 20)
    except Exception as e:
        print(json.dumps({"error": "%s: %s" % (e.__class__.__name__, e)}))
        return 2
    print(json.dumps(value))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
