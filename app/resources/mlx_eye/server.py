"""Eye of Providence's model server on 127.0.0.1, started by `mlx_cluster.py serve --engine eye`.

    python -m mlx_eye.server --model REPO_OR_FOLDER [--port 8091] [--parent PID] [--context 24000] [--token-file PATH]

Every POST needs the header X-Eye-Token with the token this server wrote to --token-file (0600) when it started: a web
page can reach 127.0.0.1 too, and a custom header is what a browser will not send for it, so no page can put pictures
into the model's memory or ask it anything.

GET  /v1/models       {"data": [{"id", "kind": "eye", "context", "engine"}]} (also what the app waits for)
GET  /health          {"ok", "busy", "tokens", "started", "has_clean", "peak_memory_mb"}
POST /eye/keyframe    {"image": base64 PNG, "screen": [w, h], "note"?, "budget"?, "priority"?}
POST /eye/delta       {"crops": [{"image", "rect"}], "thumbnail"?, "note"?, "budget"?, "allow_multi"?, "priority"?}
POST /eye/decide      {"goal"?, "note"?, "max_tokens"?, "from_checkpoint"?, "restore_after"?}
POST /eye/score       {"question", "candidates": [...], "from_checkpoint"?} → {"scores": [log-probability per candidate,
                      in order], "prefill_ms", "total_ms", "reused", "tokens"} (AIRuntime's ScreenScoring wire, F6/F7)
POST /eye/checkpoint  {"name"?: "clean"} → {"ok": true, "name", "tokens"}
POST /eye/restore     {"name"?: "clean"} → {"ok": true, "name", "tokens"}
POST /eye/reset       {} → {"ok": true}

Requests run on one worker thread through a priority queue: decide and score (0) > checkpoint/restore/reset (1) >
pre_action/speech_start delta (2) > normal keyframe/delta (3) > background updates (4, coalesced).
"""
import argparse
import base64
import heapq
import hmac
import json
import os
import secrets
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import engine

MAX_BODY = 32 << 20             # a 3024x1964 PNG is about 1 MB; changes are smaller
MAX_CROPS = 16
MAX_CANDIDATES = 64             # F8 asks about at most 51 elements (A..y)
POST_ROUTES = ("/eye/keyframe", "/eye/delta", "/eye/decide", "/eye/score", "/eye/reset", "/eye/checkpoint", "/eye/restore")


def png(value):
    raw = base64.b64decode(str(value), validate=True)
    if not raw.startswith(b"\x89PNG"):
        raise ValueError("image must be a PNG")
    return raw


def rect(value):
    if not isinstance(value, list) or len(value) != 4:
        raise ValueError("rect must be [x, y, w, h]")
    x, y, w, h = (float(v) for v in value)
    if w <= 0 or h <= 0:
        raise ValueError("rect must have a size")
    return [x, y, w, h]


def _priority(route, req_priority):
    if route in ("/eye/decide", "/eye/score"):
        return 0
    if route in ("/eye/checkpoint", "/eye/restore", "/eye/reset"):
        return 1
    p = str(req_priority or "normal")
    if p in ("pre_action", "speech_start", "app_change"):
        return 2
    if p == "background":
        return 4
    return 3


class _Job:
    def __init__(self, priority, seq, background, fn):
        self.priority = priority
        self.seq = seq
        self.background = background
        self.fn = fn
        self.cancelled = False
        self.done = threading.Event()
        self.result = None
        self.error = None

    def __lt__(self, other):
        return (self.priority, self.seq) < (other.priority, other.seq)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "mlx-eye"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (time.strftime("%H:%M:%S"), fmt % args))

    def reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        s = self.server
        if self.path.rstrip("/") in ("/v1/models", "/models"):
            return self.reply(200, {"object": "list", "data": [{"id": s.model, "object": "model", "kind": "eye", "context": s.session.max_context,
                                                                "engine": getattr(s.session.backend, "ENGINE", "unknown")}]})
        if self.path == "/health":
            peak = getattr(s.session.backend, "peak_memory_mb", None)
            return self.reply(200, {"ok": True, "busy": s.busy, "tokens": s.session.length, "started": s.session.started,
                                    "has_clean": s.session.has_checkpoint("clean"), "peak_memory_mb": peak() if peak else None})
        self.reply(404, {"error": {"message": "not found"}})

    def do_POST(self):
        route = self.path.rstrip("/")
        if route not in POST_ROUTES:
            return self.reply(404, {"error": {"message": "not found"}})
        if self.server.token and not hmac.compare_digest(self.headers.get("X-Eye-Token") or "", self.server.token):
            return self.reply(403, {"error": {"message": "wrong or missing X-Eye-Token"}})
        try:
            n = int(self.headers.get("Content-Length") or 0)
            if n < 0 or n > MAX_BODY:
                raise ValueError("body must be JSON under 32 MB")
            req = json.loads(self.rfile.read(n) or b"{}")
            if not isinstance(req, dict):
                raise ValueError("body must be a JSON object")
            note = str(req.get("note") or "")[:4000]
            req_priority = req.get("priority")
            prio = _priority(route, req_priority)
            if route == "/eye/keyframe":
                screen = req.get("screen")
                if not isinstance(screen, list) or len(screen) != 2 or min(float(v) for v in screen) <= 0:
                    raise ValueError("screen must be [width, height] in points")
                budget = int(req.get("budget") or 1280)
                if not 256 <= budget <= 2048:
                    raise ValueError("budget must be between 256 and 2048")
                image = png(req.get("image"))
                instructions = str(req.get("instructions") or "")[:1500]
                save_cp = str(req["save_checkpoint"])[:64] if req.get("save_checkpoint") else None
                job = lambda s: s.keyframe(image, [float(v) for v in screen], note=note, budget=budget,
                                           instructions=instructions, save_checkpoint=save_cp)
            elif route == "/eye/delta":
                crops = req.get("crops") or []
                if not isinstance(crops, list) or len(crops) > MAX_CROPS:
                    raise ValueError("crops must be a list of at most %d" % MAX_CROPS)
                parsed = [(png(c.get("image")), rect(c.get("rect"))) for c in crops]
                thumb = png(req["thumbnail"]) if req.get("thumbnail") else None
                budget = int(req.get("budget") or 640)
                if not 128 <= budget <= 1280:
                    raise ValueError("budget must be between 128 and 1280")
                allow_multi = bool(req.get("allow_multi"))
                save_cp = str(req["save_checkpoint"])[:64] if req.get("save_checkpoint") else None
                job = lambda s: s.delta(parsed, note=note, budget=budget, thumbnail=thumb,
                                        allow_multi=allow_multi, save_checkpoint=save_cp)
            elif route == "/eye/decide":
                goal = str(req.get("goal") or "")[:2000]
                max_tokens = int(req.get("max_tokens") or engine.MAX_ACTION_TOKENS)
                if not 16 <= max_tokens <= 256:
                    raise ValueError("max_tokens must be between 16 and 256")
                from_cp = str(req["from_checkpoint"]) if req.get("from_checkpoint") else None
                restore_after = bool(req.get("restore_after"))
                job = lambda s: s.decide(goal or None, note=note, max_tokens=max_tokens,
                                         from_checkpoint=from_cp, restore_after=restore_after)
            elif route == "/eye/score":
                question = req.get("question")
                candidates = req.get("candidates")
                if not isinstance(question, str) or not question.strip() or len(question) > 8000:
                    raise ValueError("question must be text under 8000 characters")
                if (not isinstance(candidates, list) or not 1 <= len(candidates) <= MAX_CANDIDATES
                        or not all(isinstance(c, str) and c and len(c) <= 200 for c in candidates)):
                    raise ValueError("candidates must be 1 to %d texts of at most 200 characters" % MAX_CANDIDATES)
                from_cp = str(req["from_checkpoint"])[:64] if req.get("from_checkpoint") else None
                job = lambda s: s.score(question, candidates, from_checkpoint=from_cp)
            elif route == "/eye/checkpoint":
                name = str(req.get("name") or "clean")[:64]
                job = lambda s: s.checkpoint(name)
            elif route == "/eye/restore":
                name = str(req.get("name") or "clean")[:64]
                job = lambda s: s.restore(name)
            else:
                job = lambda s: (s.reset(), {"ok": True})[1]
        except (ValueError, TypeError, AttributeError) as e:
            return self.reply(400, {"error": {"message": str(e)}})
        result, err = self.server.submit(prio, req_priority == "background", job)
        if err is not None:
            if isinstance(err, ValueError):
                return self.reply(409, {"error": {"message": str(err)}})
            self.log_message("failed: %r", err)
            return self.reply(500, {"error": {"message": "%s: %s" % (type(err).__name__, err)}})
        self.reply(200, result)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, session, model, token=None):
        super().__init__(("127.0.0.1", port), Handler)
        self.session, self.model, self.busy, self.token = session, model, False, token
        self._cond = threading.Condition()
        self._heap = []
        self._seq = 0
        self._stop = False
        self._worker = threading.Thread(target=self._run, daemon=True)
        self._worker.start()

    def submit(self, priority, background, fn):
        with self._cond:
            if background:
                # Coalesce queued background updates: only the latest pending background job runs.
                for old in self._heap:
                    if old.background and not old.cancelled:
                        old.cancelled = True
                        old.result = {"skipped": True, "tokens": self.session.length, "vision_ms": 0, "prefill_ms": 0}
                        old.done.set()
            self._seq += 1
            job = _Job(priority, self._seq, background, fn)
            heapq.heappush(self._heap, job)
            self._cond.notify()
        job.done.wait()
        return job.result, job.error

    def _run(self):
        while True:
            with self._cond:
                while not self._heap and not self._stop:
                    self._cond.wait()
                if self._stop:
                    return
                job = heapq.heappop(self._heap)
                if job.cancelled:
                    continue
                self.busy = True
            try:
                job.result = job.fn(self.session)
            except Exception as e:
                job.error = e
            finally:
                with self._cond:
                    self.busy = False
                job.done.set()

    def shutdown(self):
        with self._cond:
            self._stop = True
            self._cond.notify_all()
        super().shutdown()


def watch_parent(pid):
    """Ends with whoever started it (serve), so no server is left holding GPU memory."""
    while True:
        time.sleep(2)
        try:
            os.kill(pid, 0)
        except OSError:
            os._exit(0)


def write_token(path):
    """A new token in a file only this user reads, written before the port opens (the app reads it once it answers)."""
    token = secrets.token_hex(24)
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(token)
    os.replace(tmp, path)
    return token


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--port", type=int, default=8091)
    ap.add_argument("--parent", type=int)
    ap.add_argument("--context", type=int, default=24000)
    ap.add_argument("--token-file")
    a = ap.parse_args(argv)
    session = engine.Session(engine.MLXBackend(a.model), max_context=a.context, local=True)
    server = Server(a.port, session, a.model, write_token(a.token_file) if a.token_file else None)
    if a.parent:
        threading.Thread(target=watch_parent, args=(a.parent,), daemon=True).start()
    sys.stderr.write("ready on 127.0.0.1:%d\n" % a.port)
    server.serve_forever()


if __name__ == "__main__":
    sys.exit(main())
