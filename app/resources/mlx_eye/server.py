"""Eye of Providence's model server on 127.0.0.1, started by `mlx_cluster.py serve --engine eye`.

    python -m mlx_eye.server --model REPO_OR_FOLDER [--port 8091] [--parent PID] [--context 24000] [--token-file PATH]

Every POST needs the header X-Eye-Token with the token this server wrote to --token-file (0600) when it started: a web
page can reach 127.0.0.1 too, and a custom header is what a browser will not send for it, so no page can put pictures
into the model's memory or ask it anything.

GET  /v1/models      {"data": [{"id", "kind": "eye", "context"}]} (also what the app waits for)
GET  /health         {"ok", "busy", "tokens", "started"}
POST /eye/keyframe   {"image": base64 PNG of the whole screen, "screen": [w, h] in points, "note"?, "budget"?}
                     → {"pictures": [1], "tokens", "unit_pt", "vision_ms", "prefill_ms"}; the old memory goes
POST /eye/delta      {"crops": [{"image": base64 PNG, "rect": [x, y, w, h] in points}], "thumbnail"?, "note"?} (one crop)
                     → {"pictures": [n, …], "tokens", "vision_ms", "prefill_ms"}
POST /eye/decide     {"goal"?, "note"?} → {"action": {"do", "x"?, "y"?, "dir"?, "text"?}, "point"?: [x, y] in points, "destination"?: [x2, y2],
                     "text", "valid", "tokens", "prefill_ms", "decode_ms", "total_ms", "need_keyframe"}
POST /eye/reset      {} → {"ok": true}
One request at a time (the model's memory is one conversation); a second waits for the first.
"""
import argparse
import base64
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
            return self.reply(200, {"object": "list", "data": [{"id": s.model, "object": "model", "kind": "eye", "context": s.session.max_context}]})
        if self.path == "/health":
            return self.reply(200, {"ok": True, "busy": s.busy, "tokens": s.session.length, "started": s.session.started})
        self.reply(404, {"error": {"message": "not found"}})

    def do_POST(self):
        route = self.path.rstrip("/")
        if route not in ("/eye/keyframe", "/eye/delta", "/eye/decide", "/eye/reset"):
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
            note = str(req.get("note") or "")[:2000]
            if route == "/eye/keyframe":
                screen = req.get("screen")
                if not isinstance(screen, list) or len(screen) != 2 or min(float(v) for v in screen) <= 0:
                    raise ValueError("screen must be [width, height] in points")
                budget = int(req.get("budget") or 1280)
                if not 256 <= budget <= 2048:
                    raise ValueError("budget must be between 256 and 2048")
                image = png(req.get("image"))
                job = lambda s: s.keyframe(image, [float(v) for v in screen], note=note, budget=budget)
            elif route == "/eye/delta":
                crops = req.get("crops") or []
                if not isinstance(crops, list) or len(crops) > MAX_CROPS:
                    raise ValueError("crops must be a list of at most %d" % MAX_CROPS)
                parsed = [(png(c.get("image")), rect(c.get("rect"))) for c in crops]
                thumb = png(req["thumbnail"]) if req.get("thumbnail") else None
                job = lambda s: s.delta(parsed, note=note, thumbnail=thumb)
            elif route == "/eye/decide":
                goal = str(req.get("goal") or "")[:2000]
                job = lambda s: s.decide(goal or None, note=note)
            else:
                job = lambda s: (s.reset(), {"ok": True})[1]
        except (ValueError, TypeError, AttributeError) as e:
            return self.reply(400, {"error": {"message": str(e)}})
        with self.server.lock:
            self.server.busy = True
            try:
                result = job(self.server.session)
            except ValueError as e:         # a decision or change before any keyframe
                return self.reply(409, {"error": {"message": str(e)}})
            except Exception as e:          # the next request must still work
                self.log_message("failed: %r", e)
                return self.reply(500, {"error": {"message": "%s: %s" % (type(e).__name__, e)}})
            finally:
                self.server.busy = False
        self.reply(200, result)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, session, model, token=None):
        super().__init__(("127.0.0.1", port), Handler)
        self.session, self.model, self.lock, self.busy, self.token = session, model, threading.Lock(), False, token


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
