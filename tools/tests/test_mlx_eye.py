"""Eye of Providence's engine without MLX (app/resources/mlx_eye): the answer grammar, mRoPE positions of appended
pieces, the session's turns with a fake model, and the HTTP server. The real model is checked by tools/eye_bench.py."""
import math
import base64, json, os, pathlib, sys, tempfile, threading, time, unittest, urllib.error, urllib.request

ROOT = pathlib.Path(__file__).parents[2]
sys.path.insert(0, str(ROOT / "app/resources"))
os.environ["MLX_CLUSTER_HOME"] = tempfile.mkdtemp()   # never the real ~/.ai-illuminati/mlx
from mlx_eye import engine, grammar, server
import mlx_cluster

PNG = b"\x89PNG\r\n\x1a\n" + b"\0" * 16
IMAGE = 900_000


class FakeBackend:
    """Characters are tokens (id = code point, 0 ends the turn). It answers `script`, but ranks a wrong token first
    each step, so only the grammar keeps the answer whole."""
    merge, unit = 2, 32

    def __init__(self, script):
        self.script, self.fed, self.closed = script, [], []
        self.calls = []
        self.reset()

    def reset(self):
        self.length, self.at = 0, 0
        self.fed = []

    def checkpoint(self):
        return {"length": self.length, "at": self.at, "fed": list(self.fed)}

    def restore(self, cp):
        self.length, self.at = cp["length"], cp["at"]
        self.fed = list(cp["fed"])

    fork = restore

    def image(self, png, budget, size=None):
        w, h = size or (budget, budget * 2 // 3)
        return {"grid": [1, h // 16, w // 16], "tokens": (h // 32) * (w // 32), "anchor": None, "key": False}

    def feed(self, parts):
        n = sum(len(p) if isinstance(p, str) else p["tokens"] + 2 for p in parts)
        self.length += n
        self.calls.append((self.length - n, parts))
        self.fed.append(parts)
        return {"vision_ms": 1, "prefill_ms": 2, "new_tokens": n, "_logits": None}

    def prompt(self, text):
        self.at = len(grammar.START)
        self.feed([text])
        return self.at, {"prefill_ms": 3}

    def encode(self, text):
        return list(map(ord, text))

    def log_probs(self, at, tokens):
        # A, B and the rest have masses 1, 2 and 1. Each next step halves A and B.
        return [math.log((2 if t == ord("B") else 1) / 4) - (at - len(grammar.START)) * math.log(2)
                for t in tokens]

    def top(self, at, k):
        want = self.script[at] if at < len(self.script) else None
        return [ord("\n"), ord("X")] + ([ord(want)] if want else [0])

    def piece(self, token):
        return None if token == 0 else chr(token)

    def step(self, token):
        self.length += 1
        self.at += 1
        return self.at

    def text(self, ids):
        return "".join(chr(i) for i in ids)

    def close(self, tail, text):
        self.closed.append((list(tail), text))
        self.length += len(tail) + len(text)


class Grammar(unittest.TestCase):
    def test_answers(self):
        self.assertEqual(grammar.parse('{"action": "click", "mark": 7}'), {"do": "click", "mark": 7})
        self.assertEqual(grammar.parse('{"action": "double_click", "mark": 12}'), {"do": "double_click", "mark": 12})
        self.assertEqual(grammar.parse('{"action": "right_click", "mark": 1}'), {"do": "right_click", "mark": 1})
        self.assertEqual(grammar.parse('{"action": "point", "mark": 4, "text": "여기"}'), {"do": "point", "mark": 4, "text": "여기"})
        self.assertEqual(grammar.parse('{"action": "point", "point_2d": [200, 300], "text": "Here"}'), {"do": "point", "x": 200, "y": 300, "text": "Here"})
        self.assertEqual(grammar.parse('{"action": "say", "text": "제목은 \\"회의록\\"\\n2줄 요약"}'), {"do": "say", "text": "제목은 \"회의록\"\n2줄 요약"})
        self.assertTrue(grammar.prefix_ok('{"action": "say", "text": "안녕\\'))
        self.assertIsNone(grammar.parse('{"action": "say", "text": ""}'))
        for bad_mark in ('{"action": "click", "mark": 0}', '{"action": "click", "mark": 01}', '{"action": "click", "mark": 100}'):
            self.assertIsNone(grammar.parse(bad_mark), bad_mark)
        self.assertEqual(grammar.parse('{"action": "click", "point_2d": [854, 291]}'), {"do": "click", "x": 854, "y": 291})
        self.assertEqual(grammar.parse('{"action": "scroll", "point_2d": [1, 2], "direction": "down"}'),
                         {"do": "scroll", "x": 1, "y": 2, "dir": "down"})
        self.assertEqual(grammar.parse('{"action": "type", "text": "안녕 hello"}'), {"do": "type", "text": "안녕 hello"})
        self.assertEqual(grammar.parse('{"action": "key", "keys": "cmd+l"}'), {"do": "key", "text": "cmd+l"})
        self.assertEqual(grammar.parse('{"action": "click_type", "mark": 7, "text": "apple.com"}'),
                         {"do": "click_type", "mark": 7, "text": "apple.com"})
        self.assertEqual(grammar.parse('{"action": "key_type", "keys": "cmd+l", "text": "apple.com"}'),
                         {"do": "key_type", "keys": "cmd+l", "text": "apple.com"})
        self.assertEqual(grammar.parse('{"action": "key_type", "keys": "cmd+f", "text": "hello"}'),
                         {"do": "key_type", "keys": "cmd+f", "text": "hello"})
        self.assertIsNone(grammar.parse('{"action": "key_type", "keys": "cmd+q", "text": "x"}'))
        self.assertIsNone(grammar.parse('{"action": "key_type", "keys": "return", "text": "x"}'))
        self.assertEqual(grammar.parse('{"action": "wait"}'), {"do": "wait"})
        for bad in ('{"action": "click", "point_2d": [1001, 2]}', '{"action": "click", "point_2d": [1,2]}',
                    '{"action": "type", "text": ""}', '{"action": "type", "text": "a\\nb"}', '{"action": "wait"}}',
                    '{"action": "open", "app": "Mail"}', 'click 1 2 3'):
            self.assertIsNone(grammar.parse(bad), bad)

    def test_drag_and_launch(self):
        self.assertEqual(grammar.parse('{"action": "open_app", "app": "Safari"}'), {"do": "open_app", "text": "Safari"})
        self.assertEqual(grammar.parse('{"action": "open_app", "app": "Mail"}'), {"do": "open_app", "text": "Mail"})
        self.assertEqual(grammar.parse('{"action": "open_app", "app": "Visual Studio Code"}'), {"do": "open_app", "text": "Visual Studio Code"})
        for app in ("", "Calculator\\n", "a\tb"):
            self.assertIsNone(grammar.parse(json.dumps({"action": "open_app", "app": app})))
        for x in ("-1", "01", "²", "1001"):
            self.assertIsNone(grammar.parse('{"action": "drag", "point_2d": [1, 2], "to": [' + x + ', 3]}'))

    def test_prefix(self):
        self.assertTrue(grammar.prefix_ok(grammar.START))
        self.assertTrue(grammar.prefix_ok('{"action": "cl'))
        self.assertTrue(grammar.prefix_ok('{"action": "click", "point_2d": [85'))
        self.assertTrue(grammar.prefix_ok('{"action": "type", "text": "half'))
        self.assertFalse(grammar.prefix_ok('{"action": "click", "point_2d": [12345'))
        self.assertFalse(grammar.prefix_ok('{"action": "type", "text": "a\n'))
        self.assertFalse(grammar.prefix_ok('{"action": "wait"}x'))
        self.assertFalse(grammar.prefix_ok('{"action": "type", "text": "' + "a" * 201))
        self.assertTrue(grammar.finished('{"action": "wait"}'))

    def test_rules_keep_sends_to_the_goal(self):
        # Eye's full access shows no card before Send: the local model's rules hold it to what the goal asks, as the cloud's.
        for system in (engine.SYSTEM, engine.LOCAL_SYSTEM):
            self.assertIn("Send, delete, buy, pay or confirm only what the goal asks for", system)

    def test_pick_skips_what_cannot_follow(self):
        piece = lambda t: None if t == 0 else chr(t)
        self.assertEqual(grammar.pick([ord("\n"), ord("w")], grammar.START, piece), ord("w"))
        self.assertIsNone(grammar.pick([0], grammar.START, piece))          # the end only once the answer is whole
        self.assertEqual(grammar.pick([0], '{"action": "wait"}', piece), 0)


class Positions(unittest.TestCase):
    IMG, MERGE = 9, 2

    def piece(self, n_text, grid):
        return [1] * n_text + [self.IMG] * (grid[1] // 2 * grid[2] // 2)

    def test_pieces_equal_one_pass(self):
        a, b = self.piece(5, (1, 4, 6)), self.piece(3, (1, 2, 2)) + [1, 1]
        whole, end, _ = engine.positions(a + b, [((1, 4, 6), None, False), ((1, 2, 2), None, False)], self.IMG, self.MERGE, 0)
        first, mid, _ = engine.positions(a, [((1, 4, 6), None, False)], self.IMG, self.MERGE, 0)
        second, end2, _ = engine.positions(b, [((1, 2, 2), None, False)], self.IMG, self.MERGE, mid)
        self.assertEqual([r1 + r2 for r1, r2 in zip(first, second)], whole)
        self.assertEqual(end, end2)
        # Qwen3-VL's rule: text before an image counts up, the image's rows and columns start where the text ended,
        # and the next text starts past the largest position.
        self.assertEqual(whole[0][:5], [0, 1, 2, 3, 4])
        self.assertEqual((whole[1][5], whole[2][5]), (5, 5))
        self.assertEqual((whole[1][5 + 5], whole[2][5 + 5]), (6, 7))      # row 1, column 2 of a 2 x 3 grid
        self.assertEqual(mid, 5 + 3)

    def test_anchored_change_takes_the_keyframes_rows_and_columns(self):
        key = self.piece(2, (1, 8, 8))
        _, after_key, base = engine.positions(key, [((1, 8, 8), None, True)], self.IMG, self.MERGE, 0)
        self.assertEqual(base, 2)
        change = [1] + [self.IMG] * 2                                       # one row of two tokens at row 3, column 1
        pos, nxt, _ = engine.positions(change, [((1, 2, 4), (3, 1), False)], self.IMG, self.MERGE, after_key, base)
        t0 = after_key + 1
        self.assertEqual([pos[0][1], pos[1][1], pos[2][1]], [t0, base + 3, base + 1])
        self.assertEqual([pos[0][2], pos[1][2], pos[2][2]], [t0, base + 3, base + 2])
        self.assertEqual(nxt, t0 + 1)                                       # time moves on; text continues after it


class ScoringMath(unittest.TestCase):
    def test_full_vocabulary_normalization_and_gather(self):
        # Third logit belongs to no candidate. Normalizing only over choices is wrong.
        class Vector(list):
            def astype(self, dtype):
                return self

            def __getitem__(self, index):
                if isinstance(index, list):
                    return Vector(list.__getitem__(self, i) for i in index)
                return list.__getitem__(self, index)

            def __sub__(self, value):
                return Vector(v - value for v in self)

            def tolist(self):
                return list(self)

        class MX:
            float32 = float
            array = list
            logsumexp = staticmethod(lambda values: math.log(sum(math.exp(x) for x in values)))

        b = object.__new__(engine.MLXBackend)
        b.mx = MX()
        scores = b.log_probs(Vector([0, math.log(2), math.log(5)]), [1, 0, 1])
        for got, p in zip(scores, [.25, .125, .25]):
            self.assertAlmostEqual(got, math.log(p))


class SessionTurns(unittest.TestCase):
    def session(self, answer, **kw):
        backend = FakeBackend(answer)
        return backend, engine.Session(backend, **kw)

    def test_click_on_the_screen(self):
        backend, s = self.session('{"action": "click", "point_2d": [500, 250]}')
        with self.assertRaises(ValueError):
            s.decide("x")
        k = s.keyframe(PNG, [1000, 600])
        self.assertEqual(k["pictures"], [1])
        self.assertEqual(k["unit_pt"], 1000 / 40)                         # 1280 wide: 40 tokens across
        r = s.decide("Open Mail")
        self.assertTrue(r["valid"])
        self.assertEqual(r["action"], {"do": "click", "x": 500, "y": 250})
        self.assertEqual(r["point"], [500.0, 150.0])
        # The goal closes the user's turn and the answer starts inside the assistant's (thinking off)
        self.assertIn("Goal: Open Mail\n<|im_end|>\n<|im_start|>assistant\n" + engine.THINK_OFF + grammar.START, backend.fed[-1][0])
        # The closing "}" was never fed to the model: it goes with the end of the turn
        self.assertEqual(backend.closed[-1], ([ord("}")], "<|im_end|>\n<|im_start|>user\n"))

    def test_change_is_placed_on_the_keyframe_grid(self):
        backend, s = self.session('{"action": "wait"}')
        s.keyframe(PNG, [1280, 832])                                       # 32 points per token
        d = s.delta([(PNG, [320, 64, 100, 60])])
        self.assertEqual(d["pictures"], [2])
        text, image = backend.fed[-1][0], backend.fed[-1][1]
        self.assertEqual(text, "Change: picture 2, box [250, 77, 328, 149]:\n")
        self.assertEqual(image["anchor"], (2, 10))
        self.assertEqual(image["grid"], [1, 4, 6])                         # 3 x 2 tokens: 100 x 60 points rounded
        self.assertEqual(s.decide()["action"], {"do": "wait"})
        plain = engine.Session(FakeBackend("x"), anchored=False)
        plain.keyframe(PNG, [1280, 832])
        plain.delta([(PNG, [320, 64, 100, 60])])
        self.assertIsNone(plain.backend.fed[-1][1]["anchor"])

    def test_crop_points_are_absolute_and_reset(self):
        _, s = self.session('{"action": "drag", "point_2d": [500, 250], "to": [250, 750]}', local=True)
        s.keyframe(PNG, [1000, 500])
        crop = (PNG, [300, 100, 200, 80])
        for crops in ([crop, crop], [(PNG, [-1, 0, 10, 10])], [(PNG, [0, 490, 10, 11])]):
            with self.assertRaises(ValueError):
                s.delta(crops)
        s.delta([crop], thumbnail=PNG)
        r = s.decide("drag")
        self.assertEqual(r["point"], [400, 120])
        self.assertEqual(r["destination"], [350, 160])
        self.assertEqual(r["action"], {"do": "drag", "x": 400, "y": 240, "to": [350, 320]})
        s.keyframe(PNG, [1000, 500])
        self.assertEqual(s.decide("drag")["destination"], [250, 375])

    def test_an_answer_that_never_fits_is_a_wait(self):
        backend, s = self.session('{"action": "fly"}')
        s.keyframe(PNG, [100, 100])
        r = s.decide("go")
        self.assertFalse(r["valid"])
        self.assertEqual(r["action"], {"do": "wait"})
        self.assertEqual(backend.closed[-1][0], [])                         # everything chosen was fed already

    def test_full_memory_asks_for_a_keyframe(self):
        backend, s = self.session('{"action": "wait"}', max_context=500)
        s.keyframe(PNG, [100, 100])
        r = s.decide()
        self.assertTrue(r["need_keyframe"])
        s.keyframe(PNG, [100, 100])                                         # the old memory goes
        self.assertLess(s.length, r["tokens"])

    def test_checkpoint_restore_and_branching(self):
        backend, s = self.session('{"action": "click", "mark": 2}', local=True)
        s.keyframe(PNG, [1000, 600])
        cp = s.checkpoint("clean")
        self.assertTrue(cp["ok"])
        clean_len = s.length
        # Speculative decide restores immediately
        r1 = s.decide("open safari", from_checkpoint="clean", restore_after=True)
        self.assertEqual(r1["action"], {"do": "click", "mark": 2})
        self.assertEqual(s.length, clean_len)
        # Normal decide advances branch, then restore brings back clean C
        r2 = s.decide("open safari", from_checkpoint="clean")
        self.assertGreater(s.length, clean_len)
        s.restore("clean")
        self.assertEqual(s.length, clean_len)
        # Multi-crop background delta allowed when allow_multi=True, and atomic save_checkpoint updates C in one step
        d = s.delta([(PNG, [0, 0, 100, 100]), (PNG, [200, 200, 100, 100])], allow_multi=True, save_checkpoint="clean")
        self.assertEqual(len(d["pictures"]), 2)
        self.assertIsNone(s.focus)
        updated_clean = s.length
        # Mid-goal keyframe without save_checkpoint must preserve existing clean checkpoint C
        s.keyframe(PNG, [1000, 600], note="mid-goal refresh")
        self.assertTrue(s.has_checkpoint("clean"))
        s.restore("clean")
        self.assertEqual(s.length, updated_clean)

    def test_score_branches_and_reuses_screen(self):
        b, s = self.session("")
        s.keyframe(PNG, [1000, 500], instructions="Fixed", save_checkpoint="base")
        base = s.length
        s.delta([(PNG, [0, 0, 64, 32])])
        live = b.checkpoint()
        result = s.score("Which?", ["B", "AB", "AAA", "AB", "A"], "base")
        for got, p in zip(result["scores"], [.5, .25*.25, .25*.125*.0625, .25*.25, .25]):
            self.assertAlmostEqual(got, math.log(p))
        self.assertEqual(b.checkpoint(), live)
        self.assertEqual(b.calls[-1][0], base)
        s.score("다음?", ["A", "B"])
        self.assertEqual(b.calls[-1][0], live["length"])
        self.assertEqual(len(b.calls), 4)  # keyframe, change, two suffixes
        self.assertTrue(b.calls[-1][1][0].startswith("다음?<|im_end|>"))
        self.assertEqual(b.checkpoint(), live)
        self.assertFalse(b.closed)
        b.step = lambda token: 1 / 0
        with self.assertRaises(ZeroDivisionError):
            s.score("Again?", ["yes"], "base")
        self.assertEqual(b.checkpoint(), live)
        s.restore("base")
        self.assertEqual(s.length, base)

    def test_custom_instructions_in_keyframe_system_prompt(self):
        backend, s = self.session('{"action": "wait"}')
        s.keyframe(PNG, [1000, 600], instructions="Keep answers concise.")
        self.assertIn("Keep answers concise.", backend.fed[0][0])
        self.assertIn("You operate this Mac", backend.fed[0][0])


class Replay(unittest.TestCase):
    def test_drag_requires_both_boxes(self):
        sys.path.insert(0, str(ROOT / "tools"))
        try:
            import live_replay as replay
        finally:
            sys.path.pop(0)
        answer = {"action": {"do": "drag"}, "valid": True, "point": [11, 13]}
        expected = {"do": "drag", "box": [10, 10, 16, 16], "drop_box": [80, 80, 95, 95]}
        self.assertFalse(replay.score(answer, expected))
        self.assertFalse(replay.score(dict(answer, destination=[95, 90]), expected))
        self.assertTrue(replay.score(dict(answer, destination=[94, 90]), expected))

    def test_both_paths_skip_idle_and_score_the_same_targets(self):
        sys.path.insert(0, str(ROOT / "tools"))
        try:
            import live_replay as replay
        finally:
            sys.path.pop(0)
        frames = [{"png": PNG, "size": [1000, 600], "goal": "click", "expected": {"do": "click", "box": [490, 149, 510, 151]}},
                  {"crops": []},
                  {"png": PNG, "size": [1000, 600], "crops": [(PNG, [0, 0, 50, 50])], "expected": {"do": "click", "box": [0, 0, 10, 10]}}]
        for full in (False, True):
            session = engine.Session(FakeBackend('{"action": "click", "point_2d": [500, 250]}'))
            rows = replay.compare(session, frames, full)
            self.assertEqual([r["kind"] for r in rows], ["keyframe", "keyframe" if full else "delta"])
            self.assertEqual(replay.summary(rows)["accuracy"], .5)
            self.assertEqual(rows[0]["prefill_ms"], 5)
        self.assertIsNone(replay.summary([])["accuracy"])
        self.assertFalse(replay.score({"action": {"do": "wait"}, "valid": False}, {"do": "wait"}))


class Server(unittest.TestCase):
    def setUp(self):
        self.backend = FakeBackend('{"action": "click", "point_2d": [100, 900]}')
        self.token_file = os.path.join(tempfile.mkdtemp(), "eye.token")
        self.srv = server.Server(0, engine.Session(self.backend), "fake/eye", server.write_token(self.token_file))
        self.port = self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()

    def call(self, path, body=None, token=True):
        req = urllib.request.Request("http://127.0.0.1:%d%s" % (self.port, path), data=None if body is None else json.dumps(body).encode())
        if token:
            req.add_header("X-Eye-Token", pathlib.Path(self.token_file).read_text())
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.load(r)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)

    def test_score(self):
        path = "/eye/score"
        body = {"question": "Pick", "candidates": ["B", "A", "B"]}
        self.assertEqual(self.call(path, body, token=False)[0], 403)
        self.assertEqual(self.call(path, body)[0], 409)
        for bad in ({"question": ""}, {"candidates": "AB"}, {"candidates": []}, {"candidates": [1]},
                    {"candidates": [""]}, {"from_checkpoint": []}):
            self.assertEqual(self.call(path, dict(body, **bad))[0], 400)
        self.call("/eye/keyframe", {"image": base64.b64encode(PNG).decode(), "screen": [800, 600], "save_checkpoint": "c"})
        self.assertEqual(self.call(path, dict(body, from_checkpoint="absent"))[0], 409)
        for request in [body, dict(body, from_checkpoint="c")]:
            code, reply = self.call(path, request)
            self.assertEqual(code, 200)
            self.assertEqual(set(reply), {"scores", "prefill_ms", "total_ms"})
            self.assertEqual(reply["scores"], [math.log(.5), math.log(.25), math.log(.5)])
            self.assertEqual(reply["prefill_ms"], 3)
            self.assertGreaterEqual(reply["total_ms"], 0)

    def test_protocol(self):
        self.assertEqual(self.call("/v1/models", token=False)[1]["data"][0]["kind"], "eye")
        self.assertEqual(oct(os.stat(self.token_file).st_mode & 0o777), "0o600")
        self.assertEqual(self.call("/eye/reset", {}, token=False)[0], 403)          # a web page cannot send the header
        self.assertEqual(self.call("/eye/decide", {"goal": "x"})[0], 409)
        image = base64.b64encode(PNG).decode()
        self.assertEqual(self.call("/eye/keyframe", {"image": image, "screen": [0, 10]})[0], 400)
        self.assertEqual(self.call("/eye/keyframe", {"image": base64.b64encode(b"GIF89a").decode(), "screen": [10, 10]})[0], 400)
        code, k = self.call("/eye/keyframe", {"image": image, "screen": [1000, 500], "instructions": "Answer in Korean."})
        self.assertEqual((code, k["pictures"]), (200, [1]))
        self.assertIn("Answer in Korean.", self.backend.fed[0][0])
        self.assertEqual(self.call("/eye/delta", {"crops": [{"image": image, "rect": [0, 0, 0, 5]}]})[0], 400)
        self.assertEqual(self.call("/eye/delta", {"crops": [{"image": image, "rect": [10, 10, 64, 32]}]})[1]["pictures"], [2])
        code, d = self.call("/eye/decide", {"goal": "Open the dock item"})
        self.assertEqual((code, d["action"]["do"], d["point"]), (200, "click", [100.0, 450.0]))
        self.assertTrue(self.call("/health")[1]["started"])
        # Checkpoint, restore and speculative decide over HTTP
        self.assertEqual(self.call("/eye/checkpoint", {"name": "clean"})[0], 200)
        self.assertTrue(self.call("/health")[1]["has_clean"])
        c_tokens = self.call("/health")[1]["tokens"]
        code, spec = self.call("/eye/decide", {"goal": "speculative", "from_checkpoint": "clean", "restore_after": True})
        self.assertEqual(code, 200)
        self.assertEqual(self.call("/health")[1]["tokens"], c_tokens)
        self.assertEqual(self.call("/eye/restore", {"name": "clean"})[0], 200)
        self.assertEqual(self.call("/eye/reset", {})[1], {"ok": True})
        self.assertFalse(self.call("/health")[1]["started"])

    def test_priority_and_background_coalescing(self):
        order = []
        gate = threading.Event()
        started = threading.Event()
        t_block = threading.Thread(target=lambda: self.srv.submit(1, False, lambda s: (started.set(), gate.wait(2), order.append("block"))[2]))
        t_block.start()
        started.wait(2)
        bg1_res = {}
        t_bg1 = threading.Thread(target=lambda: bg1_res.update(self.srv.submit(4, True, lambda s: (order.append("bg1"), {"ok": 1})[1])[0]))
        t_bg2 = threading.Thread(target=lambda: self.srv.submit(4, True, lambda s: (order.append("bg2"), {"ok": 2})[1]))
        t_dec = threading.Thread(target=lambda: self.srv.submit(0, False, lambda s: (order.append("decide"), {"ok": 0})[1]))
        t_bg1.start()
        time.sleep(0.02)
        t_bg2.start()
        time.sleep(0.02)
        t_dec.start()
        time.sleep(0.02)
        gate.set()
        for t in (t_block, t_bg1, t_bg2, t_dec):
            t.join(2)
        self.assertTrue(bg1_res.get("skipped"))
        self.assertEqual(order, ["block", "decide", "bg2"])


class Helper(unittest.TestCase):
    def test_eye_server_is_one_of_ours(self):
        home = os.path.realpath(mlx_cluster.HOME)
        line = "%s/eye-venv-0.8.5/bin/python3.15 -m mlx_eye.server --model m --port 8091" % home
        self.assertTrue(mlx_cluster.SERVER.search(line))
        self.assertFalse(mlx_cluster.SERVER.search("/elsewhere/eye-venv-0.8.5/bin/python -m mlx_eye.server"))

    def test_eye_venvs_are_apart_from_the_mlx_lm_venvs(self):
        home = mlx_cluster.HOME
        for name, ready in (("eye-venv-0.8.5", {"mlx_vlm": "0.8.5"}), ("eye-venv-0.9.0", {"mlx_vlm": "0.9.0"}),
                            ("venv-1-2", {"mlx": "1", "mlx_lm": "2"})):
            os.makedirs(os.path.join(home, name), exist_ok=True)
            with open(os.path.join(home, name, ".ready"), "w") as f:
                json.dump(ready, f)
        self.assertEqual([v["name"] for v in mlx_cluster.eye_venvs()], ["eye-venv-0.9.0", "eye-venv-0.8.5"])
        self.assertEqual([v["name"] for v in mlx_cluster.venvs()], ["venv-1-2"])


if __name__ == "__main__":
    unittest.main()
