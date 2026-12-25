#!/usr/bin/env python3
# Probe: two background Bash tasks of different length in one asking Claude call (as CLISteering.swift runs it: stream-json
# input left open, --permission-prompt-tool stdio). Shows, in order, Claude's task events (background_tasks_changed with
# its list length, task_started/notification), each result and each permission question (can_use_tool).
#
#   python3 tools/probes/claude_background.py                      # keep the input open to the end (what the app does)
#   python3 tools/probes/claude_background.py --close-at-wake 1     # close the input at the first wake-up's result
#                                                                   # (the short task ended, the long one still runs)
#
# Uses the default Claude login (~/.claude), never an app account folder; the work folder is a new temporary folder and
# the session is not saved (--no-session-persistence). Tools: Bash only; no settings or MCP are loaded.
import argparse, json, os, select, signal, subprocess, sys, tempfile, time, uuid

ap = argparse.ArgumentParser()
ap.add_argument("--claude", default=os.path.expanduser("~/.local/bin/claude"))
ap.add_argument("--model", default="haiku")
ap.add_argument("--short", type=int, default=6, help="seconds the short task sleeps")
ap.add_argument("--long", type=int, default=30, help="seconds the long task sleeps")
ap.add_argument("--close-at-wake", type=int, default=0, help="close the input at this wake-up's result (1 = first wake-up)")
ap.add_argument("--limit", type=float, default=150)
opt = ap.parse_args()

work = tempfile.mkdtemp(prefix="claude-bg-")
args = [opt.claude, "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
        "--permission-mode", "manual", "--permission-prompt-tool", "stdio", "--setting-sources", "", "--strict-mcp-config",
        "--model", opt.model, "--tools", "Bash"]
prompt = (f"Use the Bash tool twice with run_in_background set to true: first exactly `sleep {opt.short}; echo short`, then exactly "
          f"`sleep {opt.long}; echo long`. Then end your turn at once with the single word WAITING. Each time you are told a "
          "background command finished: if it was the long one, use the Bash tool (not in background) to run exactly "
          "`echo woke > woke.txt` and then reply DONE; if it was the short one, use the Bash tool (not in background) to run "
          "exactly `echo short > short.txt` and then reply NOTED.")
print("claude", subprocess.run([opt.claude, "--version"], capture_output=True, text=True).stdout.strip(), "\nwork", work)
p = subprocess.Popen(args, cwd=work, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1,
                     start_new_session=True)
open_input = True
def send(o):
    if not open_input: print(t(), "  (input closed: answer not sent)"); return
    try: p.stdin.write(json.dumps(o) + "\n"); p.stdin.flush()
    except BrokenPipeError: print(t(), "  (broken pipe)")
start = time.time(); wakes = -1; asks = []
def t(): return "%6.1f" % (time.time() - start)
send({"type": "control_request", "request_id": str(uuid.uuid4()), "request": {"subtype": "initialize"}})
send({"type": "user", "message": {"role": "user", "content": prompt}})
buffer = b""; ended = False
def lines():   # whole lines from the raw pipe: select() sees only the pipe, never a file object's read-ahead
    global buffer, ended
    while b"\n" not in buffer and not ended:
        ready, _, _ = select.select([p.stdout], [], [], 1)
        if not ready: return []
        chunk = os.read(p.stdout.fileno(), 1 << 20)
        if not chunk: ended = True
        buffer += chunk
    *done, buffer = buffer.split(b"\n")
    if ended and buffer: done.append(buffer); buffer = b""
    return [d.decode() for d in done if d]
def handle(line):   # True: stop reading (the long task's wake-up wrote woke.txt)
    global wakes, open_input
    try: o = json.loads(line)
    except ValueError: print(t(), "RAW", line[:120]); return False
    ty = o.get("type")
    if ty == "control_request":
        r = o["request"]; print(t(), "ASK", r.get("subtype"), json.dumps(r.get("input"))[:120]); asks.append(json.dumps(r.get("input")))
        if r.get("subtype") == "can_use_tool":
            send({"type": "control_response", "response": {"subtype": "success", "request_id": o["request_id"],
                                                           "response": {"behavior": "allow", "updatedInput": r.get("input", {})}}})
    elif ty == "system":
        tasks = o.get("tasks")
        status = o.get("status") or (o.get("patch") or {}).get("status")
        print(t(), "SYSTEM", o.get("subtype"), status or "", "tasks=%s" % (len(tasks) if isinstance(tasks, list) else "-"),
              "bg" if o.get("is_backgrounded") else "", (o.get("tool_use_id") or "")[-6:])
    elif ty == "assistant" and not o.get("parent_tool_use_id"):
        for c in o["message"].get("content", []):
            if c.get("type") == "tool_use": print(t(), "TOOL_USE", c.get("id", "")[-6:], json.dumps(c.get("input"))[:100])
            elif c.get("type") == "text": print(t(), "TEXT", c["text"][:80])
    elif ty == "user" and not o.get("parent_tool_use_id"):
        for c in (o["message"].get("content") or []) if isinstance(o["message"].get("content"), list) else []:
            if c.get("type") == "tool_result": print(t(), "TOOL_RESULT", c.get("tool_use_id", "")[-6:], "error" if c.get("is_error") else "", str(c.get("content"))[:80])
    elif ty == "result":
        wakes += 1
        print(t(), "RESULT", "first" if wakes == 0 else f"wake {wakes}", o.get("subtype"), repr(str(o.get("result"))[:60]))
        if opt.close_at_wake and wakes == opt.close_at_wake and open_input:
            open_input = False; p.stdin.close(); print(t(), "input closed")
        if os.path.exists(os.path.join(work, "woke.txt")): print(t(), "woke.txt exists"); return True
    return False
stop = False
while not stop and time.time() - start < opt.limit:
    got = lines()
    if not got and ended: break
    stop = any(handle(line) for line in got)
if not stop and not ended: print(t(), "TIMEOUT")
if open_input: p.stdin.close()
try: p.wait(timeout=60); print(t(), "exit", p.returncode)
except subprocess.TimeoutExpired:   # its own session (start_new_session): the background shells go with it
    print(t(), "still running; killing"); os.killpg(p.pid, signal.SIGKILL); p.wait()
err = p.stderr.read().strip()
if err: print("stderr:", err[:400])
print("files:", sorted(os.listdir(work)), "questions:", len(asks))
