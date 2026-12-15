"""The picture server on 127.0.0.1, started by `mlx_cluster.py serve --engine image`.

    python -m mlx_image.server --model FOLDER [--port 8090] [--parent PID]

GET  /v1/models                  {"data": [{"id", "kind": "image", "family", "defaults"}]} (also what `ensure` waits for)
POST /v1/images/generations      {"prompt", "size": "1024x768" or "ratio": "4:3", "seed", "steps", "shift", "stream"}
     stream: text/event-stream, {"step": 3, "of": 8} ... then {"done": true, "b64_png", "seconds", "peak_gb", ...}
     else:   {"data": [{"b64_json"}], "seconds", "seed", ...} (the OpenAI shape)
One picture at a time; a second request waits for the first. A client that goes away stops its picture between steps.
"""
import argparse
import base64
import json
import os
import select
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import png, schedule, weights

MAX_BODY = 64 * 1024


class Engine:
    """Loads the model once; `draw` runs one request. Tests replace it with a fake that has the same two methods."""

    def __init__(self, folder):
        import mlx.core as mx
        from . import engine, family
        self.mx, self.engine = mx, engine
        self.manifest = weights.read_manifest(folder)
        self.folder = folder
        self.family = family(self.manifest)(folder, self.manifest)
        self.stages = engine.stages_for(self.family)

    def info(self):
        m = self.manifest
        return {"id": m["name"], "object": "model", "kind": "image", "family": m["family"], "defaults": m.get("defaults", {})}

    def draw(self, prompt, width, height, seed, steps, progress, cancelled, shift=None):
        if self.family.text is None:
            self.family = type(self.family)(self.folder, self.manifest)
            self.stages = self.engine.stages_for(self.family)
        self.mx.reset_peak_memory()
        img, info = self.engine.generate(self.family, self.stages, prompt, width, height, seed=seed, steps=steps,
                                         shift=self.manifest["config"]["scheduler"]["shift"] if shift is None else shift,
                                         progress=progress, cancelled=cancelled)
        self.mx.clear_cache()
        return bytes(memoryview(img)), info


def gone(sock):
    """The client closed its side (it pressed stop, or the app quit)."""
    try:
        r, _, _ = select.select([sock], [], [], 0)
        return bool(r) and sock.recv(1, socket.MSG_PEEK) == b""
    except OSError:
        return True


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "mlx-image"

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
        if self.path.rstrip("/") in ("/v1/models", "/models"):
            return self.reply(200, {"object": "list", "data": [self.server.engine.info()]})
        if self.path == "/health":
            return self.reply(200, {"ok": True, "busy": self.server.busy})
        self.reply(404, {"error": {"message": "not found"}})

    def do_POST(self):
        if self.path.rstrip("/") not in ("/v1/images/generations", "/images/generations"):
            return self.reply(404, {"error": {"message": "not found"}})
        try:
            n = int(self.headers.get("Content-Length") or 0)
            if n <= 0 or n > MAX_BODY:
                raise ValueError("body must be JSON under 64 KB")
            req = json.loads(self.rfile.read(n))
            prompt = str(req.get("prompt") or "").strip()
            if not prompt:
                raise ValueError("prompt is empty")
            defaults = self.server.engine.info().get("defaults", {})
            base = defaults.get("size") or "768x768"
            if not req.get("size") and req.get("ratio"):        # the picture's shape from the request, its size from the model
                edge = schedule.parse_size(base)[0]
                width, height = schedule.size_for(str(req["ratio"]), edge)
            else:
                width, height = schedule.parse_size(req.get("size") or base)
            steps = int(req.get("steps") or defaults.get("steps") or 8)
            if not 1 <= steps <= 50:
                raise ValueError("steps must be between 1 and 50")
            seed = int(req["seed"]) if req.get("seed") is not None else int.from_bytes(os.urandom(4), "big")
            if not 0 <= seed < 2 ** 32:
                raise ValueError("seed must be between 0 and 4294967295")
            shift = float(req["shift"]) if req.get("shift") is not None else None     # None: the model's own
            if shift is not None and not 0.5 <= shift <= 10:
                raise ValueError("shift must be between 0.5 and 10")
        except (ValueError, TypeError, KeyError) as e:
            return self.reply(400, {"error": {"message": str(e)}})
        stream = bool(req.get("stream"))
        sock = self.connection
        if stream:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True

        state = {"gone": False}

        def event(obj):
            if not stream or state["gone"]:
                return
            try:
                self.wfile.write(b"data: " + json.dumps(obj).encode() + b"\n\n")
                self.wfile.flush()
            except OSError:
                state["gone"] = True

        def cancelled():
            state["gone"] = state["gone"] or gone(sock)
            return state["gone"]

        event({"queued": True})
        with self.server.lock:
            if cancelled():
                return
            self.server.busy = True
            t0 = time.time()
            try:
                rgb, info = self.server.engine.draw(prompt, width, height, seed, steps,
                                                    lambda i, of: event({"step": i, "of": of}), cancelled, shift=shift)
            except Exception as e:      # Cancelled included: the next request must still work
                cancel = type(e).__name__ == "Cancelled"
                self.log_message("%s", "cancelled" if cancel else "failed: %r" % e)
                if cancel:
                    return
                msg = {"error": {"message": "%s: %s" % (type(e).__name__, e)}}
                return event(msg) if stream else self.reply(500, msg)
            finally:
                self.server.busy = False
        data = base64.b64encode(png.encode(rgb, width, height)).decode()
        result = dict(info, seconds=round(time.time() - t0, 2), seed=seed, size="%dx%d" % (width, height), steps=steps)
        if shift is not None:
            result["shift"] = shift
        if stream:
            event(dict(result, done=True, b64_png=data))
        else:
            self.reply(200, dict(result, created=int(time.time()), data=[{"b64_json": data}]))


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, engine):
        super().__init__(("127.0.0.1", port), Handler)
        self.engine, self.lock, self.busy = engine, threading.Lock(), False


def watch_parent(pid, server):
    """Ends with whoever started it (serve), so no server is left holding GPU memory."""
    while True:
        time.sleep(2)
        try:
            os.kill(pid, 0)
        except OSError:
            os._exit(0)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--port", type=int, default=8090)
    ap.add_argument("--parent", type=int)
    a = ap.parse_args(argv)
    try:
        engine = Engine(a.model)
    except weights.Unsupported as e:
        sys.stderr.write("%s\n" % e)
        return 2
    server = Server(a.port, engine)
    if a.parent:
        threading.Thread(target=watch_parent, args=(a.parent, server), daemon=True).start()
    sys.stderr.write("ready on 127.0.0.1:%d\n" % a.port)
    server.serve_forever()


if __name__ == "__main__":
    sys.exit(main())
