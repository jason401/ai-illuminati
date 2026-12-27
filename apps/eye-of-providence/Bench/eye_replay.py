#!/usr/bin/env python3
"""M4/B4: send steps again to a real subscription CLI and compare variants (model, effort, thinking). Not in run_mode2.

Two kinds of steps, each run with every variant (interleaved, so network drift hits each alike):
  --trace <file>   a step Eye recorded (only with `defaults write local.aiilluminati.eyeofprovidence eyeTraceEnabled -bool true`):
                   <id>.json and <id>.png in ~/Library/Logs/Eye of Providence/EyeTrace. Its own prompt is sent as it was;
                   the first action is compared with the one Eye ran (and whether that one was confirmed).
  --cases <dir>    the 20 rendered practice cases (Bench/eye_models.py render): Eye's cloud prompt from
                   Sources/Core/EyePrompt.swift with the case's controls as numbered marks; the first action is
                   right when it clicks the case's answer (or does not click when the answer is none).
Only the files named are read; they are copied into a throwaway folder first. accounts.json is read, never written
(its hash is checked before and after). Only a personal account (as Eye uses): a school or work account is refused.
Records no reply text: the first action and mark, times and token counts.

  python3 apps/eye-of-providence/Bench/eye_replay.py --account <personal Claude account id> --cases ~/Library/Caches/eye-bench/cases \\
      --variant now=haiku:low --variant nothink=haiku:low:0 [--repeat 2] [--out results.json]
  python3 apps/eye-of-providence/Bench/eye_replay.py --list                      # the recorded steps (id, time, lane, action)

A variant is name=model:effort[:thinking tokens]; thinking 0 sets MAX_THINKING_TOKENS=0 for that variant.
"""
import argparse, base64, hashlib, json, os, re, select, shutil, statistics, subprocess, sys, tempfile, time

HOME = os.path.expanduser("~")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))   # apps/eye-of-providence
ACCOUNTS = os.path.join(HOME, "Library/Application Support/AI Illuminati/accounts.json")
TRACES = os.path.join(HOME, "Library/Logs/Eye of Providence/EyeTrace")
CLAUDE = os.path.join(HOME, ".local/bin/claude")
SCHOOL = ["학교", "school", "univ", "edu", "enterprise", "엔터프라이즈", "회사"]   # Account.isSchool
FLAGS = ["-p", "--tools", "", "--no-session-persistence", "--safe-mode", "--strict-mcp-config", "--mcp-config",
         '{"mcpServers":{}}', "--no-chrome", "--input-format", "stream-json", "--output-format", "stream-json",
         "--verbose", "--include-partial-messages"]
WAIT = 90
CASE_SCREEN = (1280, 900)   # eye_models.py render size


def account_dir(account_id):
    with open(ACCOUNTS, "rb") as f:
        data = json.load(f)
    rows = data if isinstance(data, list) else data.get("accounts", [])
    row = next((a for a in rows if a.get("id") == account_id), None)
    if not row or row.get("provider") != "claude" or not row.get("dir"):
        sys.exit(f"no Claude account {account_id} with its own folder")
    school = row.get("school")
    if school or (school is None and any(w in row.get("name", "").lower() for w in SCHOOL)):
        sys.exit("refusing a school/enterprise account: Eye sends the screen only to personal accounts")
    return row["dir"]


def accounts_hash():
    with open(ACCOUNTS, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def swift_prompt():
    """EyePrompt.prompt(goal:note:screen:instructions:) as a Python function, read from the Swift source each run so
    the bench never drifts from what Eye sends."""
    src = open(os.path.join(ROOT, "Sources/Core/EyePrompt.swift"), encoding="utf-8").read()
    most = int(re.search(r"static let most = (\d+)", src).group(1))
    found = re.search(r'static func prompt\(goal: String, note: String, screen: CGSize[^{]*\{(.*?)"""\n(.*?)\n\s*"""', src, re.S)
    if not found:
        sys.exit("EyePrompt.prompt changed shape; update swift_prompt()")
    head, body = found.group(1), found.group(2)
    # The practice cases are whole screens: the whole-screen sentence (V5 sends a crop only for a smaller front window).
    whole = re.search(r'"(The attached picture is the whole screen now[^"]*)"', head)
    if whole:
        body = body.replace(r"\(viewSentence)", whole.group(1))
    lines = [l.strip() for l in body.split("\n")]
    text = ""
    for line in lines:
        text += line[:-1] if line.endswith("\\") else line + "\n"
    def build(goal, note, screen, instructions=""):
        out = text.replace(r"\(Int(screen.width))", str(screen[0])).replace(r"\(Int(screen.height))", str(screen[1]))
        out = out.replace(r"\(most)", str(most)).replace(r"\(instructions)", instructions).replace(r"\(note)", note)
        return out.replace(r"\(goal)", goal).rstrip("\n")
    if "\\(" in build("g", "n", (1, 1)):
        sys.exit("EyePrompt.prompt has an interpolation this bench does not know; update swift_prompt()")
    return build


def case_steps(folder):
    build = swift_prompt()
    cases = json.load(open(os.path.join(folder, "cases.json")))
    steps = []
    for i, q in enumerate(cases):
        controls = [c for c in q["choices"] if c["id"] != "none"]
        rows = [f'#{n} {("AXButton" if c["role"] in ("button", "a") else "AX" + c["role"].title())} "{c["label"][:60]}"'
                for n, c in enumerate(controls, 1)]
        note = "Numbered controls on screen (prefer {\"action\": \"click\", \"mark\": N}):\n" + "\n".join(rows) + "\n"
        want = next((n for n, c in enumerate(controls, 1) if c["id"] == q["answer"]), None)
        steps.append(dict(name=f'{q["page"]}-{q["lang"]}', png=os.path.join(folder, q["png"]),
                          prompt=build(q["request"], note, CASE_SCREEN), want=want, kind="case"))
    return steps


def trace_steps(files, scratch):
    steps = []
    for path in files:
        base = path[:-5] if path.endswith(".json") else path
        row = json.load(open(base + ".json"))
        if not row.get("prompt") or not os.path.exists(base + ".png"):
            print(f"skip {os.path.basename(base)}: no prompt or screen (a rule or local step, or an older trace)", file=sys.stderr)
            continue
        copy = os.path.join(scratch, os.path.basename(base) + ".png")
        shutil.copyfile(base + ".png", copy); os.chmod(copy, 0o600)
        steps.append(dict(name=os.path.basename(base)[:8], png=copy, prompt=row["prompt"], kind="trace",
                          ran=(row.get("action"), row.get("mark")), confirmed=row.get("result") == "confirmed"))
    return steps


def first_action(reply):
    for line in reply.splitlines():
        try:
            obj = json.loads(line.strip())
        except ValueError:
            continue
        if isinstance(obj, dict) and obj.get("action"):
            return str(obj["action"])[:20], obj.get("mark") if isinstance(obj.get("mark"), int) else None
    return None, None


def call(step, variant, config_dir, cwd):
    model, effort, thinking = variant["model"], variant["effort"], variant["thinking"]
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "ANTHROPIC", "MAX_THINKING"))}
    env.update(CLAUDE_CONFIG_DIR=config_dir, CLAUDE_CODE_DISABLE_AUTO_MEMORY="1")
    if thinking is not None:
        env["MAX_THINKING_TOKENS"] = str(thinking)
    picture = {"type": "image", "source": {"type": "base64", "media_type": "image/png",
                                           "data": base64.b64encode(open(step["png"], "rb").read()).decode()}}
    data = json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": step["prompt"]}, picture]}}) + "\n"
    path = os.path.join(cwd, "input.jsonl")   # as Answerer: the message in a 0600 file on stdin
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.write(fd, data.encode()); os.close(fd)
    args = [CLAUDE] + FLAGS + ["--model", model] + (["--effort", effort] if effort else [])
    with open(path, "rb") as stdin:
        sent = time.monotonic()
        proc = subprocess.Popen(args, stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, cwd=cwd)
        row, buffer, fd_out = {"first_s": None}, b"", proc.stdout.fileno()
        while time.monotonic() < sent + WAIT and "result_s" not in row:
            ready, _, _ = select.select([fd_out], [], [], 0.5)
            if not ready:
                continue
            chunk = os.read(fd_out, 1 << 16)
            if not chunk:
                break
            buffer += chunk
            while b"\n" in buffer:
                line, buffer = buffer.split(b"\n", 1)
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if event.get("type") == "stream_event" and row["first_s"] is None:
                    delta = event.get("event", {}).get("delta", {})
                    if delta.get("type") == "text_delta" and delta.get("text"):
                        row["first_s"] = round(time.monotonic() - sent, 3)
                elif event.get("type") == "result":
                    usage, reply = event.get("usage") or {}, event.get("result") or ""
                    action, mark = first_action(reply)
                    row.update(result_s=round(time.monotonic() - sent, 3), error=bool(event.get("is_error")),
                               output=usage.get("output_tokens"), api_s=round((event.get("duration_api_ms") or 0) / 1000, 3),
                               action=action, mark=mark)
                    break
        try:
            proc.wait(15)
        except subprocess.TimeoutExpired:
            proc.kill()
    os.remove(path)
    if "result_s" not in row:
        row.update(error=True, action=None, mark=None)
    return row


def judge(step, row):
    if row.get("error"):
        return False
    clicked = row["action"] in ("click", "click_type", "double_click") and row["mark"] is not None
    if step["kind"] == "case":
        return (clicked and row["mark"] == step["want"]) if step["want"] is not None else not clicked
    return (row["action"], row["mark"]) == tuple(step["ran"])


def median(values):
    values = [v for v in values if v is not None]
    return round(statistics.median(values), 2) if values else None


def table(steps, variants, rows):
    out = ["| Variant | Right | Errors | First token p50 s | Result p50 s | API p50 s | Output tokens p50 |", "|---|---:|---:|---:|---:|---:|---:|"]
    for v in variants:
        mine = [r for r in rows if r["variant"] == v["name"]]
        right = sum(r["right"] for r in mine)
        out.append(f'| {v["name"]} ({v["spec"]}) | {right}/{len(mine)} | {sum(r["error"] for r in mine)} | {median(r["first_s"] for r in mine)} '
                   f'| {median(r.get("result_s") for r in mine)} | {median(r.get("api_s") for r in mine)} | {median(r.get("output") for r in mine)} |')
    return "\n".join(out)


def parse_variant(text):
    name, _, spec = text.partition("=")
    parts = spec.split(":")
    if not name or not parts[0]:
        sys.exit(f"variant {text!r}: name=model:effort[:thinking]")
    return dict(name=name, spec=spec, model=parts[0], effort=parts[1] if len(parts) > 1 and parts[1] else None,
                thinking=int(parts[2]) if len(parts) > 2 and parts[2] != "" else None)


def list_traces():
    if not os.path.isdir(TRACES):
        sys.exit("no recorded steps: Eye records them only after `defaults write local.aiilluminati.eyeofprovidence eyeTraceEnabled -bool true`")
    for name in sorted(os.listdir(TRACES)):
        if name.endswith(".json"):
            row = json.load(open(os.path.join(TRACES, name)))
            print(name[:-5], row.get("at", ""), row.get("route", ""), row.get("action", ""), row.get("result", ""),
                  "prompt" if row.get("prompt") else "-")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--account")
    ap.add_argument("--cases")
    ap.add_argument("--trace", action="append", default=[])
    ap.add_argument("--variant", action="append", default=[])
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--out")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    if a.list:
        return list_traces()
    if not a.account or not (a.cases or a.trace) or len(a.variant) < 2:
        ap.error("--account, --cases or --trace, and two or more --variant")
    variants = [parse_variant(v) for v in a.variant]
    config_dir, before = account_dir(a.account), accounts_hash()
    scratch = tempfile.mkdtemp(prefix="eye-replay-")
    os.chmod(scratch, 0o700)
    try:
        steps = (case_steps(a.cases) if a.cases else []) + trace_steps(a.trace, scratch)
        rows = []
        for rep in range(a.repeat):
            for step in steps:
                for v in (variants if (rep + steps.index(step)) % 2 == 0 else variants[::-1]):
                    row = call(step, v, config_dir, scratch)
                    row.update(variant=v["name"], step=step["name"], rep=rep, right=judge(step, row))
                    rows.append(row)
                    print(json.dumps(row), file=sys.stderr)
        report = table(steps, variants, rows)
        print(report)
        if a.out:
            with open(a.out, "w") as f:
                json.dump(dict(variants=variants, steps=[s["name"] for s in steps], rows=rows, table=report), f, indent=1)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
        if accounts_hash() != before:
            print("WARNING: accounts.json changed during the run (not by this script)", file=sys.stderr)


if __name__ == "__main__":
    main()
