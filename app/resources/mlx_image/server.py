"""The picture server on 127.0.0.1, started by `mlx_cluster.py serve --engine image`.

    python -m mlx_image.server --model FOLDER [--port 8090] [--parent PID]

GET  /v1/models                  {"data": [{"id", "kind": "image", "family", "defaults", "img2img", "can"}]} (also what `ensure`
                                 waits for); defaults.multiple: what width and height must be multiples of (16 if absent)
POST /v1/images/generations      {"prompt", "size": "1024x768" or "ratio": "4:3", "seed", "steps", "shift", "stream"}
     img2img: also "image": base64 of the starting picture as raw RGB bytes, exactly the size's width x height x 3
     (the app crops and scales it), and "strength" (above 0 up to 1, default: the model's defaults.strength or 0.8)
     edit: "image" with "edit": true instead of a strength, for a model whose "can" has "edit": the prompt says what to
     change in the picture (Qwen-Image 2.1 reads both); the new picture has the request's size
     stream: text/event-stream, {"step": 3, "of": 8} ... then {"done": true, "b64_png", "seconds", "peak_gb", ...}
     ("alpha": true when the PNG is RGBA: the model drew transparent pixels)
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
MAX_IMAGE_BODY = 24 << 20       # a 2048x2048 starting picture is 16.8 MB in base64
STRENGTH = 0.8                  # the app's default (PictureSettings.defaultStrength): Z-Image Turbo keeps the look up to 0.7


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
        return {"id": m["name"], "object": "model", "kind": "image", "family": m["family"], "defaults": m.get("defaults", {}),
                "img2img": bool(m["parts"].get("vae_encoder")), "can": m.get("can") or ["draw", "img2img"]}

    def draw(self, prompt, width, height, seed, steps, progress, cancelled, shift=None, image=None, strength=None, edit=False):
        if self.family.text is None and not hasattr(self.family, "load_text"):     # a family that reloads it itself
            self.family = type(self.family)(self.folder, self.manifest)
            self.stages = self.engine.stages_for(self.family)
        self.mx.reset_peak_memory()
        if image is not None:
            import numpy as np
            image = np.frombuffer(image, dtype=np.uint8).reshape(height, width, 3)
        refs = [image] if edit else None
        img, info = self.engine.generate(self.family, self.stages, prompt, width, height, seed=seed, steps=steps,
                                         shift=self.manifest["config"]["scheduler"]["shift"] if shift is None else shift,
                                         progress=progress, cancelled=cancelled, image=None if edit else image,
                                         strength=strength, keep_text=getattr(self.family, "keep_text", True), refs=refs)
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
            if n <= 0 or n > MAX_IMAGE_BODY:
                raise ValueError("body must be JSON under 24 MB")
            req = json.loads(self.rfile.read(n))
            prompt = str(req.get("prompt") or "").strip()
            if not prompt:
                raise ValueError("prompt is empty")
            defaults = self.server.engine.info().get("defaults", {})
            base = defaults.get("size") or "768x768"
            multiple = int(defaults.get("multiple") or 16)          # Qwen-Image 2.1: 32 (a vision slot is 2x2 tokens)
            if not req.get("size") and req.get("ratio"):        # the picture's shape from the request, its size from the model
                edge = schedule.parse_size(base, multiple=multiple)[0]
                width, height = schedule.size_for(str(req["ratio"]), edge, multiple)
            else:
                width, height = schedule.parse_size(req.get("size") or base, multiple=multiple)
            steps = int(req.get("steps") or defaults.get("steps") or 8)
            if not 1 <= steps <= 50:
                raise ValueError("steps must be between 1 and 50")
            seed = int(req["seed"]) if req.get("seed") is not None else int.from_bytes(os.urandom(4), "big")
            if not 0 <= seed < 2 ** 32:
                raise ValueError("seed must be between 0 and 4294967295")
            shift = float(req["shift"]) if req.get("shift") is not None else None     # None: the model's own
            if shift is not None and not 0.5 <= shift <= 10:
                raise ValueError("shift must be between 0.5 and 10")
            image, strength, edit = None, None, bool(req.get("edit"))
            if edit and "edit" not in (self.server.engine.info().get("can") or []):
                raise ValueError("this model cannot edit a picture by words")
            if edit and (req.get("image") is None or req.get("strength") is not None):
                raise ValueError("an edit needs an image and no strength")
            if req.get("image") is not None:
                if not self.server.engine.info().get("img2img"):
                    raise ValueError("this model has no picture encoder yet: press Get in the models window again")
                raw = base64.b64decode(str(req["image"]), validate=True)
                if len(raw) != width * height * 3:
                    raise ValueError("image must be %dx%d RGB bytes (%d), not %d bytes" % (width, height, width * height * 3, len(raw)))
                image = raw
            if image is not None and not edit:
                strength = float(req["strength"]) if req.get("strength") is not None else float(defaults.get("strength") or STRENGTH)
                start = schedule.start_step(steps, strength)          # refuses a strength that leaves no step
            elif req.get("strength") is not None:
                raise ValueError("strength needs an image")
            elif n > MAX_BODY:
                raise ValueError("body must be JSON under 64 KB")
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
                                                    lambda i, of: event({"step": i, "of": of}), cancelled, shift=shift,
                                                    **({"image": image, "strength": strength} if image is not None else {}),
                                                    **({"edit": True} if edit else {}))
            except Exception as e:      # Cancelled included: the next request must still work
                cancel = type(e).__name__ == "Cancelled"
                self.log_message("%s", "cancelled" if cancel else "failed: %r" % e)
                if cancel:
                    return
                msg = {"error": {"message": "%s: %s" % (type(e).__name__, e)}}
                return event(msg) if stream else self.reply(500, msg)
            finally:
                self.server.busy = False
        channels = len(rgb) // (width * height)
        data = base64.b64encode(png.encode(rgb, width, height, channels=channels)).decode()
        result = dict(info, seconds=round(time.time() - t0, 2), seed=seed, size="%dx%d" % (width, height), steps=steps)
        if shift is not None:
            result["shift"] = shift
        if edit:
            result["edit"] = True
        elif image is not None:
            result.update(strength=strength, start=start)
        if channels == 4:
            result["alpha"] = True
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
