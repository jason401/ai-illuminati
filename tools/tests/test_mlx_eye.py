"""Eye of Providence's engine without MLX (app/resources/mlx_eye): the answer grammar, mRoPE positions of appended
pieces, the session's turns with a fake model, the multiple choice (/eye/score, F7) and the HTTP server, and
tools/bench/eye_score.py (F9) against that server with a fake model. The real model is checked by tools/eye_bench.py
and measured by eye_score.py serve-run; nothing here loads a model or counts as a model's result."""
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

    def __init__(self, script, prefs=None):
        self.script, self.fed, self.closed = script, [], []
        self.prefs, self.prompts = prefs or {}, []      # candidate -> log-probability; (length, text) of each prompt
        self.reset()

    def reset(self):
        self.length, self.at = 0, 0
        self.fed = []

    def checkpoint(self, copy=False):
        return {"length": self.length, "at": self.at, "fed_len": len(self.fed)}

    def restore(self, cp):
        self.length, self.at = cp["length"], cp["at"]
        self.fed = self.fed[:cp["fed_len"]]

    def image(self, png, budget, size=None):
        w, h = size or (budget, budget * 2 // 3)
        return {"grid": [1, h // 16, w // 16], "tokens": (h // 32) * (w // 32), "anchor": None, "key": False}

    def feed(self, parts):
        n = sum(len(p) if isinstance(p, str) else p["tokens"] + 2 for p in parts)
        self.length += n
        self.fed.append(parts)
        return {"vision_ms": 1, "prefill_ms": 2, "new_tokens": n, "_logits": None}

    def prompt(self, text):
        self.prompts.append((self.length, text))
        self.at = len(grammar.START)
        self.feed([text])
        return self.at, {"prefill_ms": 3}

    def encode(self, text):
        return [ord(c) for c in text]

    def logprob(self, logits, ids):
        self.length += max(0, len(ids) - 1)              # the candidate goes into the cache, as on MLX
        return self.prefs.get("".join(map(chr, ids)), -5.0 - len(ids))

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

    def test_custom_instructions_in_keyframe_system_prompt(self):
        backend, s = self.session('{"action": "wait"}')
        s.keyframe(PNG, [1000, 600], instructions="Keep answers concise.")
        self.assertIn("Keep answers concise.", backend.fed[0][0])
        self.assertIn("You operate this Mac", backend.fed[0][0])


class Scoring(unittest.TestCase):
    QUESTION = "Is the Save button visible?"

    def test_scores_in_order_and_the_memory_stays(self):
        backend = FakeBackend('{"action": "wait"}', prefs={"yes": -0.1, "no": -2.5})
        s = engine.Session(backend, local=True)
        with self.assertRaises(ValueError):
            s.score(self.QUESTION, ["yes"])                                  # nothing seen yet
        s.keyframe(PNG, [1000, 600])
        with self.assertRaises(ValueError):
            s.score(self.QUESTION, [])
        length, version, fed = s.length, s.version, len(backend.fed)
        r = s.score(self.QUESTION, ["yes", "no", "maybe"])
        self.assertEqual(r["scores"], [-0.1, -2.5, -10.0])
        self.assertFalse(r["reused"])
        self.assertEqual((s.length, s.version, len(backend.fed)), (length, version, fed))
        # The question closes the user's turn; candidates follow the assistant's opening (thinking off), no grammar start
        self.assertTrue(backend.prompts[-1][1].endswith(self.QUESTION + "\n<|im_end|>\n<|im_start|>assistant\n" + engine.THINK_OFF))

    def test_the_question_prefill_is_reused_while_the_memory_is_the_same(self):
        backend = FakeBackend('{"action": "wait"}', prefs={"yes": -0.1, "no": -2.5})
        s = engine.Session(backend, local=True)
        s.keyframe(PNG, [1000, 600])
        s.score(self.QUESTION, ["yes", "no"])
        asked = len(backend.prompts)
        again = s.score(self.QUESTION, ["no", "yes"])                        # a shuffled re-check
        self.assertEqual((again["reused"], again["prefill_ms"], again["scores"]), (True, 0, [-2.5, -0.1]))
        self.assertEqual(len(backend.prompts), asked)
        self.assertFalse(s.score("Another question?", ["yes"])["reused"])
        self.assertFalse(s.score(self.QUESTION, ["yes"])["reused"])        # the other question took the kept prefill
        s.delta([(PNG, [0, 0, 100, 100])])
        self.assertFalse(s.score(self.QUESTION, ["yes"])["reused"])        # the screen changed
        s.decide("x")
        self.assertFalse(s.score(self.QUESTION, ["yes"])["reused"])        # an answer is in memory now

    def test_from_a_checkpoint(self):
        backend = FakeBackend('{"action": "wait"}', prefs={"yes": -0.2})
        s = engine.Session(backend, local=True)
        s.keyframe(PNG, [1000, 600])
        s.checkpoint("clean")
        clean = s.length
        s.delta([(PNG, [0, 0, 100, 100])])
        live, version = s.length, s.version
        r = s.score(self.QUESTION, ["yes"], from_checkpoint="clean")
        self.assertEqual(backend.prompts[-1][0], clean)                     # scored on the clean screen
        self.assertEqual((s.length, s.version), (live, version))            # and left where it was
        self.assertTrue(s.score(self.QUESTION, ["yes"], from_checkpoint="clean")["reused"])
        s.restore("clean")
        self.assertTrue(s.score(self.QUESTION, ["yes"])["reused"])          # the same memory as the checkpoint
        with self.assertRaises(ValueError):
            s.score(self.QUESTION, ["yes"], from_checkpoint="nope")
        self.assertEqual(s.length, clean)
        self.assertEqual(r["scores"], [-0.2])

    def test_a_decision_after_scoring_is_the_same(self):
        runs = []
        for score_first in (False, True):
            backend = FakeBackend('{"action": "click", "mark": 3}', prefs={"yes": -1})
            s = engine.Session(backend, local=True)
            s.keyframe(PNG, [1000, 600])
            if score_first:
                s.score(self.QUESTION, ["yes", "no"])
            r = s.decide("go")
            runs.append((r["action"], r["tokens"], backend.closed, len(backend.fed)))
        self.assertEqual(runs[0], runs[1])

    def test_a_candidate_the_model_cannot_say(self):
        s = engine.Session(FakeBackend("x", prefs={"a": float("-inf"), "b": float("nan")}), local=True)
        s.keyframe(PNG, [100, 100])
        self.assertEqual(s.score("q", ["a", "b"])["scores"], [engine.MIN_LOGPROB, engine.MIN_LOGPROB])
        self.assertEqual(engine.MLXBackend.ENGINE, "mlx")


class SharedKV(FakeBackend):
    """A cache written in place, as mlx-lm's KVCache is: a list with room to spare, tokens written at the offset, a
    checkpoint holding the same list unless it copies. `seen` is what the memory held at each candidate."""

    def reset(self):
        super().reset()
        self.kv, self.offset, self.seen = [], 0, []

    def write(self, tokens):
        if self.offset + len(tokens) > len(self.kv):
            self.kv = self.kv[:self.offset] + [None] * 8192                # grows into a new list, as KVCache does
        self.kv[self.offset:self.offset + len(tokens)] = tokens
        self.offset += len(tokens)

    def feed(self, parts):
        for p in parts:
            self.write(list(p) if isinstance(p, str) else ["I"] * (p["tokens"] + 2))
        return super().feed(parts)

    def step(self, token):
        self.write([chr(token)])
        return super().step(token)

    def close(self, tail, text):
        self.write([chr(t) for t in tail] + list(text))
        super().close(tail, text)

    def logprob(self, logits, ids):
        self.seen.append("".join(self.kv[:self.offset]))
        self.write([chr(i) for i in ids[:-1]])
        return super().logprob(logits, ids)

    def checkpoint(self, copy=False):
        return dict(super().checkpoint(), kv=self.kv[:self.offset] if copy else self.kv, offset=self.offset)

    def restore(self, cp):
        super().restore(cp)
        self.kv, self.offset = cp["kv"], cp["offset"]

    def memory(self):
        return "".join(self.kv[:self.offset])


class ScoringInPlace(unittest.TestCase):
    def test_scoring_from_a_checkpoint_keeps_the_live_memory(self):
        b = SharedKV('{"action": "wait"}')
        s = engine.Session(b, local=True)
        s.keyframe(PNG, [1000, 600])
        s.checkpoint("clean")
        clean = b.memory()
        s.delta([(PNG, [0, 0, 100, 100])], note="after")
        live = b.memory()
        s.score("Which?", ["yes", "no"], from_checkpoint="clean")
        self.assertEqual(b.memory(), live)                                  # the question did not land on the change
        self.assertTrue(all(m.startswith(clean) and "after" not in m for m in b.seen))
        s.decide("next")                                                     # and the live memory goes on from there
        self.assertTrue(b.memory().startswith(live))

    def test_the_kept_question_is_not_overwritten_by_later_turns(self):
        b = SharedKV('{"action": "wait"}')
        s = engine.Session(b, local=True)
        s.keyframe(PNG, [1000, 600])
        s.checkpoint("clean")
        s.score("Which?", ["yes"], from_checkpoint="clean")
        s.restore("clean")
        s.decide("a goal that writes where the question was")
        r = s.score("Which?", ["yes"], from_checkpoint="clean")
        self.assertTrue(r["reused"])
        self.assertNotIn("a goal", b.seen[-1])
        self.assertIn("Which?", b.seen[-1])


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
            req.add_header("X-Eye-Token", open(self.token_file).read())
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.load(r)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)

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

    def test_score(self):
        image = base64.b64encode(PNG).decode()
        self.backend.prefs = {"A": -0.5, "B": float("-inf")}
        body = {"question": "Which?", "candidates": ["A", "B", "C"]}
        self.assertEqual(self.call("/eye/score", body, token=False)[0], 403)
        self.assertEqual(self.call("/eye/score", body)[0], 409)                     # no screen yet
        for bad in ({"candidates": ["A"]}, {"question": " ", "candidates": ["A"]}, {"question": "q", "candidates": []},
                    {"question": "q", "candidates": "A"}, {"question": "q", "candidates": [""]}, {"question": "q", "candidates": [1]},
                    {"question": "q", "candidates": ["x"] * 65}, {"question": "q" * 8001, "candidates": ["A"]}):
            self.assertEqual(self.call("/eye/score", bad)[0], 400, bad)
        self.call("/eye/keyframe", {"image": image, "screen": [1000, 500], "save_checkpoint": "clean"})
        tokens = self.call("/health")[1]["tokens"]
        code, r = self.call("/eye/score", dict(body, from_checkpoint="clean"))
        # AIRuntime's ScreenScoring reads "scores" (one number per candidate, in order), "prefill_ms" and "total_ms"
        self.assertEqual((code, r["scores"], r["reused"]), (200, [-0.5, engine.MIN_LOGPROB, -6.0], False))
        self.assertIsInstance(r["prefill_ms"], int)
        self.assertIsInstance(r["total_ms"], int)
        self.assertTrue(self.call("/eye/score", dict(body, from_checkpoint="clean"))[1]["reused"])
        self.assertEqual(self.call("/health")[1]["tokens"], tokens)
        self.assertEqual(self.call("/eye/score", dict(body, from_checkpoint="other"))[0], 409)
        models = self.call("/v1/models", token=False)[1]["data"][0]
        self.assertEqual(models["engine"], "unknown")                               # a fake model is never a real engine
        self.assertIsNone(self.call("/health")[1]["peak_memory_mb"])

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


def load_eye_score():
    import importlib.util
    spec = importlib.util.spec_from_file_location("eye_score", ROOT / "tools/bench/eye_score.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class OracleBackend(FakeBackend):
    """Picks the letter whose control is named in the goal, except for the Settings goal, where it always says A."""

    def logprob(self, logits, ids):
        text = self.prompts[-1][1]
        goal = text.split("Goal: ")[1].split("\n")[0]
        letter = "".join(map(chr, ids))
        if "Settings" in goal:
            return 0.0 if letter == "A" else -4.0
        for line in text.split("\n"):
            if line.startswith(letter + ". ") and line.split('"')[1].lower() in goal.lower():
                return 0.0
        return -4.0


class EyeScore(unittest.TestCase):
    def test_questions(self):
        es = load_eye_score()
        spec = json.loads((ROOT / "app/resources/mlx_eye/check.json").read_text())
        qset = es.make_set([spec], png_of=lambda _: PNG)
        screen = qset["screens"][0]
        self.assertEqual(len(screen["questions"]), 5)
        for q in screen["questions"]:
            self.assertNotEqual(q["orders"][0], q["orders"][1])
            self.assertEqual(sorted(q["orders"][0]), sorted(q["orders"][1]))
            self.assertIn(q["target"], q["orders"][0])
        text, letters = es.question(["Save", "Search"], {"Save": "button", "Search": "field"}, "Click Save")
        self.assertEqual(letters, ["A", "B"])
        self.assertIn('A. button "Save"\nB. field "Search"\nGoal: Click Save', text)
        self.assertEqual(len(es.LETTERS), 51)

    def test_run_against_a_fake_model_is_synthetic(self):
        es = load_eye_score()
        backend = OracleBackend("x")
        token_file = os.path.join(tempfile.mkdtemp(), "eye.token")
        srv = server.Server(0, engine.Session(backend, local=True), "fake/oracle", server.write_token(token_file))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        try:
            spec = json.loads((ROOT / "app/resources/mlx_eye/check.json").read_text())
            qset = es.make_set([spec], png_of=lambda _: PNG)
            client = es.Client("http://127.0.0.1:%d" % srv.server_address[1], pathlib.Path(token_file).read_text())
            res = es.evaluate(client, qset, "qwen3.5-2b-mlx")
        finally:
            srv.shutdown()
            srv.server_close()
        s = res["summary"]
        self.assertEqual((s["questions"], s["accuracy"], s["both_right"]), (5, 0.8, 0.8))
        self.assertTrue(res["synthetic"])
        self.assertEqual(res["engine"]["engine"], "unknown")
        self.assertIsNone(s["peak_memory_mb"])
        md = es.table([res])
        # The fake result is listed apart and every planned candidate is shown as not measured
        self.assertIn("세지 않은 합성 결과", md)
        for c in es.CANDIDATES:
            self.assertIn("| %s | %s | 미측정 |" % (c["name"], c["engine"]), md)
        self.assertNotIn("계획 8절", md)
        real = dict(res, synthetic=False, engine={"id": "mlx-community/Qwen3.5-2B-4bit", "engine": "mlx", "context": 24000},
                    summary=dict(s, accuracy=0.95))
        md = es.table([real])
        self.assertIn("| Qwen3.5 2B (MLX) | mlx (mlx-community/Qwen3.5-2B-4bit) | 95% (5) |", md)
        self.assertIn("90% 이상이라 넣지 않음", md)
        self.assertIn("Kamil 개조 Gemma (LiteRT): no LiteRT server", md)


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
