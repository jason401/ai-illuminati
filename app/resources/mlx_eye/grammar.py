"""The one answer Eye of Providence's model may give each tick, and the check that keeps decoding inside it.

The answer is the JSON Qwen3-VL and Qwen3.5 already write for pointing ({"point_2d": [x, y]}, 0..1000 across and down
the current image); a short line of our own ("click 2 512 300") made the 2B model point far worse on a real screen
(2 of 10 against 9 of 10, 2026-12-21). One spelling only, so a prefix check is enough:

    {"action": "click", "point_2d": [X, Y]}            also double_click, right_click
    {"action": "scroll", "point_2d": [X, Y], "direction": "up"}    or "down"
    {"action": "type", "text": "TEXT"}                 no quote or newline inside: Return is a key
    {"action": "key", "keys": "cmd+l"}                 the app allows a short list
    {"action": "drag", "point_2d": [X, Y], "to": [X2, Y2]}
    {"action": "open_app", "app": "Calculator"}
    {"action": "wait"}
    {"action": "done", "text": "SUMMARY"}
    {"action": "ask", "text": "QUESTION"}

Only the standard library: the tests run it without MLX.
"""
import json

START = '{"action": "'         # the engine writes this itself; the model picks the action from there
POINT = ("click", "double_click", "right_click")
MAX_TEXT = 200
MAX_SAY = 600
INT, MARK, STR, SAY_STR = object(), object(), object(), object()


def _point(verb):
    return [START + verb + '", "point_2d": [', INT, ", ", INT, "]}"]


def _mark(verb):
    return [START + verb + '", "mark": ', MARK, "}"]


TEMPLATES = [_mark(v) for v in POINT] + [_point(v) for v in POINT] + [
    [START + 'point", "mark": ', MARK, ', "text": "', STR, '"}'],
    [START + 'point", "point_2d": [', INT, ", ", INT, '], "text": "', STR, '"}'],
    [START + 'say", "text": "', SAY_STR, '"}'],
    [START + 'scroll", "point_2d": [', INT, ", ", INT, '], "direction": "', ("up", "down"), '"}'],
    [START + 'drag", "point_2d": [', INT, ", ", INT, '], "to": [', INT, ", ", INT, "]}"],
    [START + 'open_app", "app": "', STR, '"}'],
    [START + 'type", "text": "', STR, '"}'],
    [START + 'key", "keys": "', STR, '"}'],
    [START + 'click_type", "mark": ', MARK, ', "text": "', STR, '"}'],
    [START + 'key_type", "keys": "', ("cmd+l", "cmd+f"), '", "text": "', STR, '"}'],
    [START + 'wait"}'],
    [START + 'done", "text": "', STR, '"}'],
    [START + 'ask", "text": "', STR, '"}'],
]


def _match(template, text):
    """'full', 'prefix' or None for `text` against one template."""
    for part in template:
        if text == "":
            return "prefix"
        if part is INT or part is MARK:
            n = 0
            limit = 2 if part is MARK else 4
            while n < len(text) and n < limit + 1 and "0" <= text[n] <= "9":
                n += 1
            digits = text[:n]
            if not digits or (len(digits) > 1 and digits[0] == "0") or len(digits) > limit:
                return None
            val = int(digits)
            if part is MARK and not (1 <= val <= 99):
                return None
            if part is INT and val > 1000:
                return None
            text = text[n:]
        elif part is STR:
            end = text.find('"')
            body = text if end < 0 else text[:end]
            if any(ord(c) < 32 for c in body) or "\\" in body or len(body) > MAX_TEXT:
                return None
            if end < 0:
                return "prefix"
            if end == 0:
                return None
            text = text[end:]
        elif part is SAY_STR:
            # JSON string allowing escaped quotes (\\") and newlines (\\n) up to MAX_SAY chars (W6).
            i, n = 0, len(text)
            closed = False
            while i < n:
                ch = text[i]
                if ord(ch) < 32:
                    return None
                if ch == "\\":
                    if i + 1 >= n:
                        return "prefix" if i <= MAX_SAY else None
                    if text[i + 1] not in ('"', "\\", "n", "t", "/"):
                        return None
                    i += 2
                    continue
                if ch == '"':
                    if i == 0:
                        return None
                    closed = True
                    break
                i += 1
                if i > MAX_SAY:
                    return None
            if not closed:
                return "prefix" if i <= MAX_SAY else None
            text = text[i:]
        else:
            options = part if isinstance(part, tuple) else (part,)
            hit = next((o for o in options if text.startswith(o)), None)
            if hit is None:
                return "prefix" if any(o.startswith(text) for o in options) else None
            text = text[len(hit):]
    return "full" if text == "" else None


def prefix_ok(text):
    """True when `text` can still grow into an answer (or is one). Decoding keeps only tokens for which it holds."""
    return any(_match(t, text) for t in TEMPLATES)


def complete(text):
    return any(_match(t, text) == "full" for t in TEMPLATES)


def finished(text):
    """Whole, and nothing more can follow (every answer ends with "}")."""
    return complete(text)


def parse(text):
    """{"do": action, "x", "y" (0..1000 of the image), "dir", "text"} for a whole answer, else None."""
    if not complete(text.strip()):
        return None
    value = json.loads(text)
    verb = value["action"]
    out = {"do": verb}
    if "mark" in value:
        out["mark"] = value["mark"]
    if "point_2d" in value:
        out["x"], out["y"] = value["point_2d"]
    if verb == "drag":
        out["to"] = value["to"]
    if verb == "open_app":
        out["text"] = value["app"]
    if verb == "scroll":
        out["dir"] = value["direction"]
    if verb == "key_type":
        out["keys"] = value["keys"]
        out["text"] = value["text"]
    else:
        for key in ("text", "keys"):
            if key in value:
                out["text"] = value[key]
    return out


def pick(candidates, produced, decode):
    """The first of `candidates` (token ids, best first) whose text keeps `produced` a valid prefix, or None.
    `decode(id)` gives a token's text, None for the end of the turn (fine only once the answer is whole)."""
    for token in candidates:
        piece = decode(token)
        if piece is None:
            if complete(produced):
                return token
            continue
        if piece and prefix_ok(produced + piece):
            return token
    return None
