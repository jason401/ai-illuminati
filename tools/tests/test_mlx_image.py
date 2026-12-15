"""The picture engine's parts that need no MLX (app/resources/mlx_image): schedule, sizes, PNG, the manifest rules and
the HTTP server with a fake engine. The model code itself is checked by tools/mlx_image_check.sh (it needs mlx)."""
import base64, json, os, pathlib, socket, sys, tempfile, threading, time, unittest, urllib.request, zlib

ROOT = pathlib.Path(__file__).parents[2]
sys.path.insert(0, str(ROOT / "app/resources"))
from mlx_image import convert, png, schedule, server, weights


class Fake:
    """The server's engine without a model: a gradient picture, a step every `pause` seconds."""

    def __init__(self, pause=0.0, img2img=True):
        self.pause, self.calls, self.img2img, self.starts = pause, [], img2img, []

    def info(self):
        return {"id": "fake", "object": "model", "kind": "image", "family": "z-image", "defaults": {"steps": 4, "size": "256x256"},
                "img2img": self.img2img}

    def draw(self, prompt, width, height, seed, steps, progress, cancelled, shift=None, image=None, strength=None):
        self.calls.append((prompt, width, height, seed, steps))
        self.shifts = getattr(self, "shifts", []) + [shift]
        self.starts.append((image, strength))
        for i in range(steps):
            time.sleep(self.pause)
            if cancelled():
                raise type("Cancelled", (Exception,), {})()
            progress(i + 1, steps)
        rgb = bytes((x * 255 // max(1, width - 1)) for _ in range(height) for x in range(width) for _ in range(3))
        return rgb, {"text_s": 0.1, "steps_s": 0.2, "decode_s": 0.1, "peak_gb": 1.0}


class Alpha(Fake):
    """Qwen-Image 2.1's shape: sizes in multiples of 32, a picture with transparent pixels comes back RGBA."""

    def info(self):
        return dict(Fake.info(self), family="qwen-image-2.1", defaults={"steps": 8, "size": "512x512", "multiple": 32},
                    can=["draw", "img2img", "alpha"])

    def draw(self, prompt, width, height, seed, steps, progress, cancelled, shift=None, image=None, strength=None):
        rgb, info = Fake.draw(self, prompt, width, height, seed, steps, progress, cancelled, shift, image, strength)
        return bytes(b for i in range(0, len(rgb), 3) for b in rgb[i:i + 3] + b"\x80"), info


class EngineParts(unittest.TestCase):
    def test_sigmas(self):
        s = schedule.sigmas(8, 3.0)
        self.assertEqual(len(s), 9)                 # steps = forwards: 8 sigmas and the final 0
        self.assertEqual((s[0], s[-1]), (1.0, 0.0))
        self.assertAlmostEqual(s[4], 0.75)          # 3 * 0.5 / (1 + 2 * 0.5)
        self.assertTrue(all(a > b for a, b in zip(s, s[1:])))
        with self.assertRaises(ValueError):
            schedule.sigmas(0)

    def test_sizes(self):
        self.assertEqual(schedule.size_for("1:1", 768), (768, 768))
        w, h = schedule.size_for("4:3", 1024)
        self.assertTrue(w % 16 == 0 and h % 16 == 0 and w > h and abs(w * h - 1024 * 1024) < 1024 * 1024 * 0.05)
        self.assertEqual(schedule.parse_size("1024x768"), (1024, 768))
        for bad in ("1000x768", "64x64", "4096x4096", "big"):
            with self.assertRaises(ValueError):
                schedule.parse_size(bad)

    def test_start_step(self):
        # diffusers get_timesteps: 8 steps run the last 1, 2, 3, 4, 4, 5, 6, 7, 8, 8 for strength 0.1 … 1.0.
        self.assertEqual([8 - schedule.start_step(8, s / 10) for s in range(1, 11)], [1, 2, 3, 4, 4, 5, 6, 7, 8, 8])
        self.assertEqual(16 - schedule.start_step(16, 0.3), 5)
        keep = [round(1 - schedule.sigmas(8)[schedule.start_step(8, s)], 3) for s in (0.2, 0.3, 0.5, 0.6, 0.7, 0.8)]
        self.assertEqual(keep, [0.5, 0.357, 0.25, 0.167, 0.1, 0.045])     # the same numbers PictureSettings.img2img shows
        for bad in (0, -0.1, 1.5):
            with self.assertRaises(ValueError):
                schedule.start_step(8, bad)

    def test_png(self):
        rgb = bytes(range(48))      # 4x4
        data = png.encode(rgb, 4, 4)
        self.assertEqual(png.decode_size(data), (4, 4))
        idat = data[data.index(b"IDAT") + 4:data.index(b"IEND") - 8]
        raw = zlib.decompress(idat)
        self.assertEqual(raw, b"".join(b"\x00" + rgb[y * 12:(y + 1) * 12] for y in range(4)))
        with self.assertRaises(ValueError):
            png.encode(rgb, 5, 4)
        rgba = bytes(range(64))     # 4x4 with alpha: color type 6
        data = png.encode(rgba, 4, 4, channels=4)
        self.assertEqual(data[25], 6)
        idat = data[data.index(b"IDAT") + 4:data.index(b"IEND") - 8]
        self.assertEqual(zlib.decompress(idat), b"".join(b"\x00" + rgba[y * 16:(y + 1) * 16] for y in range(4)))

    def test_manifest_rules(self):
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(weights.Unsupported):            # an unfinished conversion
                weights.read_manifest(d)
            os.makedirs(os.path.join(d, "dit"))
            pathlib.Path(d, "dit/block-00.safetensors").write_bytes(b"x" * 10)
            m = weights.write_manifest(d, {"family": "z-image", "parts": {}})
            self.assertEqual(m["files"]["dit/block-00.safetensors"]["bytes"], 10)
            self.assertFalse(os.path.exists(os.path.join(d, "manifest.json.tmp")))
            self.assertEqual(weights.read_manifest(d)["format"], weights.FORMAT)
            self.assertEqual(weights.verify(d), [])
            pathlib.Path(d, "dit/block-00.safetensors").write_bytes(b"y" * 10)     # same size, other bytes
            self.assertEqual(weights.verify(d), ["dit/block-00.safetensors"])
            pathlib.Path(d, "dit/block-00.safetensors").write_bytes(b"x" * 4)      # cut short
            with self.assertRaises(weights.Unsupported):
                weights.read_manifest(d)
            weights.write_manifest(d, {"family": "flux-9", "parts": {}})           # a family this app lacks
            with self.assertRaisesRegex(weights.Unsupported, "newer app"):
                weights.read_manifest(d)

    def test_helper_knows_the_same_families(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("mlx_cluster", ROOT / "app/resources/mlx_cluster.py")
        helper = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(helper)
        self.assertEqual(helper.IMAGE_FAMILIES, convert.FAMILIES)
        self.assertEqual(helper.IMAGE_FORMAT, weights.FORMAT)

    def test_unsupported_snapshot(self):
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d, "model_index.json").write_text(json.dumps({"_class_name": "FluxPipeline"}))
            with self.assertRaisesRegex(weights.Unsupported, "FluxPipeline"):
                convert.family_of(d)


class Server(unittest.TestCase):
    def start(self, engine):
        self.srv = server.Server(0, engine)
        self.port = self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.addCleanup(self.srv.shutdown)
        self.addCleanup(self.srv.server_close)

    def post(self, body, timeout=10):
        req = urllib.request.Request("http://127.0.0.1:%d/v1/images/generations" % self.port, json.dumps(body).encode(),
                                     {"Content-Type": "application/json"})
        return urllib.request.urlopen(req, timeout=timeout)

    def test_models_and_one_picture(self):
        fake = Fake()
        self.start(fake)
        models = json.load(urllib.request.urlopen("http://127.0.0.1:%d/v1/models" % self.port))
        self.assertEqual(models["data"][0]["kind"], "image")
        out = json.load(self.post({"prompt": "a cat", "size": "320x256", "seed": 5}))
        data = base64.b64decode(out["data"][0]["b64_json"])
        self.assertEqual(png.decode_size(data), (320, 256))
        self.assertEqual((out["seed"], out["steps"], out["size"]), (5, 4, "320x256"))      # steps from the defaults
        self.assertEqual(fake.calls[-1], ("a cat", 320, 256, 5, 4))
        out = json.load(self.post({"prompt": "wide", "ratio": "16:9"}))      # shape from the ratio, size from the defaults
        w, h = png.decode_size(base64.b64decode(out["data"][0]["b64_json"]))
        self.assertTrue(w > h and w % 16 == 0 and h % 16 == 0 and abs(w * h - 256 * 256) < 256 * 256 * 0.1, (w, h))
        self.assertEqual(fake.shifts[-1], None)                              # unset: the model's own shift
        out = json.load(self.post({"prompt": "a cat", "shift": 2}))
        self.assertEqual((fake.shifts[-1], out["shift"]), (2.0, 2.0))

    def test_img2img(self):
        fake = Fake()
        self.start(fake)
        rgb = bytes(range(256)) * (320 * 256 * 3 // 256)
        out = json.load(self.post({"prompt": "a cat", "size": "320x256", "image": base64.b64encode(rgb).decode(), "strength": 0.5, "steps": 8}))
        self.assertEqual(fake.starts[-1], (rgb, 0.5))
        self.assertEqual((out["strength"], out["start"], out["size"]), (0.5, 4, "320x256"))
        json.load(self.post({"prompt": "a cat", "size": "320x256", "image": base64.b64encode(rgb).decode()}))
        self.assertEqual(fake.starts[-1][1], server.STRENGTH)                # unset: the default strength
        json.load(self.post({"prompt": "a cat"}))
        self.assertEqual(fake.starts[-1], (None, None))
        for body in ({"prompt": "a", "strength": 0.5},                                          # strength without a picture
                     {"prompt": "a", "size": "320x256", "image": base64.b64encode(rgb[:-3]).decode()},   # not the size's bytes
                     {"prompt": "a", "size": "320x256", "image": "not base64!"},
                     {"prompt": "a", "size": "320x256", "image": base64.b64encode(rgb).decode(), "strength": 0},
                     {"prompt": "a", "x": "y" * (70 * 1024)}):                                  # only a picture may be large
            with self.assertRaises(urllib.error.HTTPError) as e:
                self.post(body)
            self.assertEqual(e.exception.code, 400, body.keys())

    def test_img2img_needs_the_encoder(self):
        self.start(Fake(img2img=False))
        rgb = bytes(320 * 256 * 3)
        with self.assertRaises(urllib.error.HTTPError) as e:
            self.post({"prompt": "a", "size": "320x256", "image": base64.b64encode(rgb).decode()})
        self.assertIn("encoder", json.load(e.exception)["error"]["message"])

    def test_stream(self):
        self.start(Fake())
        r = self.post({"prompt": "a cat", "steps": 3, "stream": True})
        events = [json.loads(l[6:]) for l in r.read().decode().splitlines() if l.startswith("data: ")]
        self.assertEqual([e.get("step") for e in events if "step" in e], [1, 2, 3])
        self.assertTrue(events[-1]["done"])
        self.assertEqual(png.decode_size(base64.b64decode(events[-1]["b64_png"])), (256, 256))

    def test_multiple_and_alpha(self):
        self.start(Alpha())
        info = json.load(urllib.request.urlopen("http://127.0.0.1:%d/v1/models" % self.port))["data"][0]
        self.assertEqual(info["can"], ["draw", "img2img", "alpha"])
        out = json.load(self.post({"prompt": "a sticker", "ratio": "4:3"}))
        data = base64.b64decode(out["data"][0]["b64_json"])
        w, h = png.decode_size(data)
        self.assertTrue(w % 32 == 0 and h % 32 == 0 and w > h, (w, h))
        self.assertEqual((data[25], out["alpha"]), (6, True))
        with self.assertRaisesRegex(urllib.error.HTTPError, "400"):
            self.post({"prompt": "a cat", "size": "528x512"})            # a multiple of 16, not of 32

    def test_bad_requests(self):
        self.start(Fake())
        for body in ({"prompt": ""}, {"prompt": "a", "size": "1000x1000"}, {"prompt": "a", "steps": 99},
                     {"prompt": "a", "shift": 50}, {"prompt": "a", "seed": -1}):
            with self.assertRaises(urllib.error.HTTPError) as e:
                self.post(body)
            self.assertEqual(e.exception.code, 400)

    def test_client_gone_stops_between_steps_and_next_works(self):
        fake = Fake(pause=0.2)
        self.start(fake)
        s = socket.create_connection(("127.0.0.1", self.port))
        body = json.dumps({"prompt": "a cat", "steps": 20, "stream": True}).encode()
        s.sendall(b"POST /v1/images/generations HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\n"
                  b"Content-Length: %d\r\n\r\n%s" % (len(body), body))
        got = b""
        while b'"step": 2' not in got:
            got += s.recv(4096)
        s.close()
        deadline = time.time() + 5
        while self.srv.busy and time.time() < deadline:
            time.sleep(0.05)
        self.assertFalse(self.srv.busy)                  # stopped long before its 20 steps (4 s)
        out = json.load(self.post({"prompt": "again", "steps": 1}))
        self.assertIn("b64_json", out["data"][0])


if __name__ == "__main__":
    unittest.main()
