#!/usr/bin/env python3
# Probe: how `codex app-server` asks for approvals over JSON-RPC and what each answer does (docs/CODEX_APP_SERVER.md).
# Reads an account's login without changing it: auth.json, config.toml and the cloud policy cache are copied into a
# temporary CODEX_HOME, and the work folder is a new temporary folder. Nothing is written back to the account.
#
#   python3 tools/probes/codex_app_server.py --account codex-main --decision accept
#   python3 tools/probes/codex_app_server.py --account codex-main --decision decline --approval untrusted
#   python3 tools/probes/codex_app_server.py --account <id> --network --prompt "Run: curl -sS -o /dev/null -w '%{http_code}' https://pypi.org/simple/"
#   python3 tools/probes/codex_app_server.py --account <id> --network --app-config --decision decline --prompt "..."  # -c settings only, like Workspace.swift
#   python3 tools/probes/codex_app_server.py --account <id> --network --app-config --decision decline --config 'features.network_proxy={enabled=true, domains={"pypi.org"="allow"}}' --prompt "..."  # a listed host asks nothing (needs enabled=true and --network)
#   python3 tools/probes/codex_app_server.py --account codex-main --approval untrusted --interrupt 3 --prompt "Use the shell to run exactly this one command and nothing else: sleep 60 && touch late.txt"
#   python3 tools/probes/codex_app_server.py --account codex-main --resume           # second app-server, thread/resume, one more turn
#   python3 tools/probes/codex_app_server.py --account codex-main --approval untrusted --interrupt-pending 3   # turn/interrupt while an
#        approval waits, then (3 s later) send the --decision anyway: does the command run, when does serverRequest/resolved come
#   python3 tools/probes/codex_app_server.py --account <id> --decision acceptForSession --resume --resume-prompt same  # asked again after resume?
#   python3 tools/probes/codex_app_server.py --account codex-main --approval untrusted --delay 300   # answer the approval after 5 minutes
#   python3 tools/probes/codex_app_server.py --account codex-main --home <temp home> --thread <id> --prompt "..."  # resume an exec thread
#
# Exits 1 when a request fails, the turn does not complete within --limit, or thread/resume fails.
# Prints one line per message (secrets never appear in the protocol; the account email is masked) and keeps the raw
# messages in <temp>/messages.jsonl.
import argparse, json, os, re, select, shutil, signal, subprocess, sys, tempfile, time

CODEX = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
ACCOUNTS = os.path.expanduser("~/.ai-illuminati/accounts")
COPIED = ["auth.json", "config.toml", "cloud-config-bundle-cache.json", "models_cache.json"]
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(\.[\w-]+)+")

ap = argparse.ArgumentParser()
ap.add_argument("--account", required=True, help="folder name under ~/.ai-illuminati/accounts")
ap.add_argument("--decision", default="accept", help="accept | acceptForSession | decline | cancel | allow-host (network amendment)")
ap.add_argument("--delay", type=float, default=0, help="seconds to wait before answering an approval")
ap.add_argument("--approval", default="on-request", help="untrusted | on-request | never")
ap.add_argument("--sandbox", default="workspace-write", help="read-only | workspace-write")
ap.add_argument("--network", action="store_true", help="sandboxPolicy.networkAccess = true")
ap.add_argument("--app-config", action="store_true", help="pass sandbox, approval and network as `app-server -c …` (as Workspace.swift "
                "builds them) and leave them out of thread/turn requests")
ap.add_argument("--config", action="append", default=[], help="one more `app-server -c` setting (repeatable), e.g. "
                "'features.network_proxy={enabled=true, domains={\"pypi.org\"=\"allow\"}}' (only with --network)")
ap.add_argument("--prompt", default="Use the shell to run exactly this one command and nothing else: touch probe.txt && echo done")
ap.add_argument("--interrupt", type=float, default=None, help="send turn/interrupt this many seconds after a command starts")
ap.add_argument("--interrupt-pending", type=float, default=None, help="on the first approval request send turn/interrupt, wait this many "
                "seconds (printing what comes), then send the --decision anyway and watch 15 s more")
ap.add_argument("--resume", action="store_true", help="after the turn, restart app-server and continue with thread/resume")
ap.add_argument("--again", action="store_true", help="after the turn, one more turn with --resume-prompt on the same app-server")
ap.add_argument("--resume-prompt", default=None, help="prompt of the --resume/--again turn; 'same' repeats --prompt "
                "(default: asks which command ran before)")
ap.add_argument("--thread", default=None, help="resume this thread id (e.g. one `codex exec` made) instead of thread/start")
ap.add_argument("--home", default=None, help="use this temporary CODEX_HOME (made by an earlier run) instead of a new copy")
ap.add_argument("--model", default=None)
ap.add_argument("--limit", type=float, default=600, help="give up after this many seconds per turn")
opt = ap.parse_args()

source = os.path.join(ACCOUNTS, opt.account)
if not os.path.isfile(os.path.join(source, "auth.json")): sys.exit("no login in " + source)
home = os.path.realpath(opt.home) if opt.home else tempfile.mkdtemp(prefix="codex-home-")
if opt.home:  # only a copy an earlier run made: resolved inside the temp folder, never at or under an account folder
    temp, accounts = os.path.realpath(tempfile.gettempdir()), os.path.realpath(ACCOUNTS)
    inside = lambda path, root: os.path.commonpath([path, root]) == root
    if (not inside(home, temp) or not os.path.basename(home).startswith("codex-home-") or inside(home, accounts)
            or inside(accounts, home) or not os.path.isfile(os.path.join(home, "messages.jsonl"))):
        sys.exit("--home must be a codex-home-* copy made by an earlier run")
work = tempfile.mkdtemp(prefix="codex-work-")
for name in COPIED if not opt.home else []:
    if os.path.exists(os.path.join(source, name)): shutil.copy2(os.path.join(source, name), os.path.join(home, name))
os.chmod(os.path.join(home, "auth.json"), 0o600)
refreshed_at = json.load(open(os.path.join(home, "auth.json"))).get("last_refresh")
log = open(os.path.join(home, "messages.jsonl"), "w")
print("CODEX_HOME (copy)", home, "\nwork", work)
t0 = time.time()

def say(*parts): print(f"[{time.time() - t0:7.1f}s]", *parts); sys.stdout.flush()
def short(o, n=600): return EMAIL.sub("<email>", json.dumps(o, ensure_ascii=False))[:n]

def app_config():
    """The `-c` settings Workspace.swift passes to codex today (sandbox part), for --app-config."""
    q = json.dumps
    return ["-c", "sandbox_mode=" + q(opt.sandbox), "-c", "approval_policy=" + q(opt.approval),
            "-c", "sandbox_workspace_write.writable_roots=" + q([work]), "-c", "sandbox_workspace_write.exclude_slash_tmp=true",
            "-c", "sandbox_workspace_write.exclude_tmpdir_env_var=true",
            "-c", "sandbox_workspace_write.network_access=" + ("true" if opt.network else "false")]

failed = []
def fail(why): failed.append(why); say("FAILED:", why)

class Server:
    def __init__(self):
        env = dict(os.environ, CODEX_HOME=home)
        self.p = subprocess.Popen([CODEX, "app-server"] + (app_config() if opt.app_config else []) + [a for c in opt.config for a in ("-c", c)], cwd=work, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=open(os.path.join(home, "stderr.log"), "a"), text=True, bufsize=1, start_new_session=True)
        self.next = 0; self.buffer = ""
    def send(self, o): log.write(json.dumps({"out": o}) + "\n"); self.p.stdin.write(json.dumps(o) + "\n"); self.p.stdin.flush()
    def request(self, method, params):
        self.next += 1; self.send({"jsonrpc": "2.0", "id": self.next, "method": method, "params": params}); return self.next
    def read(self, timeout):
        if "\n" not in self.buffer:
            ready, _, _ = select.select([self.p.stdout], [], [], timeout)
            if not ready: return None
            chunk = os.read(self.p.stdout.fileno(), 1 << 20).decode()
            if not chunk: raise EOFError
            self.buffer += chunk
            if "\n" not in self.buffer: return None
        line, self.buffer = self.buffer.split("\n", 1)
        log.write(line + "\n"); log.flush()
        try: return json.loads(line)
        except ValueError: say("RAW", line[:200]); return None
    def wait(self, id, timeout=60):
        end = time.time() + timeout
        while time.time() < end:
            m = self.read(1)
            if m and m.get("id") == id and "method" not in m: return m
            if m: say("(while waiting)", m.get("method"), short(m.get("params"), 200))
        raise TimeoutError(id)
    def stop(self):
        try: os.killpg(self.p.pid, signal.SIGTERM)
        except ProcessLookupError: pass
        self.p.wait(5)

APPROVALS = ("item/commandExecution/requestApproval", "item/fileChange/requestApproval", "item/permissions/requestApproval")

def answer(params, method):
    """The client's reply to one approval request."""
    d = opt.decision
    if method == "item/permissions/requestApproval":
        return {"permissions": params.get("permissions", {}) if d.startswith("accept") else {}, "scope": "turn"}
    if d == "allow-host" and method == "item/commandExecution/requestApproval":
        host = ((params.get("networkApprovalContext") or {}).get("host") or "")
        amend = (params.get("proposedNetworkPolicyAmendments") or [{"action": "allow", "host": host}])[0]
        return {"decision": {"applyNetworkPolicyAmendment": {"network_policy_amendment": amend}}}
    return {"decision": d}

def start(server):
    r = server.wait(server.request("initialize", {"clientInfo": {"name": "ai-illuminati-probe", "version": "0.1"}}))
    say("initialize →", short(r.get("result") or r.get("error"), 300))
    if "error" in r: raise RuntimeError("initialize failed")
    server.send({"jsonrpc": "2.0", "method": "initialized"})
    r = server.wait(server.request("configRequirements/read", {}))
    say("configRequirements/read →", short(r.get("result") or r.get("error"), 900))

def sandbox_policy():
    if opt.sandbox == "read-only": return {"type": "readOnly", "networkAccess": opt.network}
    return {"type": "workspaceWrite", "writableRoots": [work], "networkAccess": opt.network}

def turn(server, thread, text):
    params = {"threadId": thread, "input": [{"type": "text", "text": text}], "cwd": work}
    if not opt.app_config: params.update(approvalPolicy=opt.approval, sandboxPolicy=sandbox_policy())
    if opt.model: params["model"] = opt.model
    rid = server.request("turn/start", params)
    turn_id = None; final = ""; deltas = 0; command_at = None; interrupted = False; completed = False; asked = 0
    end = time.time() + opt.limit
    while time.time() < end:
        if opt.interrupt is not None and command_at and not interrupted and time.time() - command_at >= opt.interrupt:
            interrupted = True; say("→ turn/interrupt")
            server.request("turn/interrupt", {"threadId": thread, "turnId": turn_id})
        m = server.read(0.5)
        if not m: continue
        method = m.get("method"); p = m.get("params") or {}
        if "id" in m and method:          # a server request: an approval or a question
            say("SERVER REQUEST", method, short(p, 1500))
            if method in APPROVALS: asked += 1
            if opt.interrupt_pending is not None and method in APPROVALS and not interrupted:
                interrupted = True; turn_id = turn_id or p.get("turnId"); say("→ turn/interrupt while the approval waits")
                server.request("turn/interrupt", {"threadId": thread, "turnId": turn_id})
                until = time.time() + opt.interrupt_pending
                while time.time() < until:
                    n = server.read(0.3)
                    if n:
                        say("  (pending)", n.get("method") or f"response {n.get('id')}", short(n.get("params") or n.get("result") or n.get("error"), 300))
                        completed = completed or n.get("method") == "turn/completed"
                body = answer(p, method); say("→ late answer after interrupt", short(body))
                server.send({"jsonrpc": "2.0", "id": m["id"], "result": body})
                until = time.time() + 15
                while time.time() < until:
                    n = server.read(0.3)
                    if n:
                        say("  (after answer)", n.get("method") or f"response {n.get('id')}", short(n.get("params") or n.get("result") or n.get("error"), 300))
                        completed = completed or n.get("method") == "turn/completed"
                break
            if method not in APPROVALS:  # tokens refresh, MCP questions…: other answer shapes, so say "not supported"
                say("→ error (not supported)")
                server.send({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "not supported by probe"}}); continue
            if opt.delay: say(f"waiting {opt.delay:.0f}s before answering"); time.sleep(opt.delay)
            body = answer(p, method); say("→ answer", short(body))
            server.send({"jsonrpc": "2.0", "id": m["id"], "result": body}); continue
        if m.get("id") == rid:
            say("turn/start →", short(m.get("result") or m.get("error"), 300))
            if "error" in m: fail("turn/start"); break
            turn_id = ((m.get("result") or {}).get("turn") or {}).get("id"); continue
        if "id" in m:
            say("response", m["id"], short(m.get("result") or m.get("error"), 300))
            if "error" in m: fail(f"request {m['id']}")
            continue
        if method == "item/agentMessage/delta": deltas += 1; continue
        if method in ("item/started", "item/completed"):
            item = p.get("item") or {}
            if method == "item/started" and item.get("type") == "commandExecution": command_at = command_at or time.time()
            if method == "item/completed" and item.get("type") == "agentMessage": final = item.get("text") or final
            say(method, item.get("type"), short({k: item.get(k) for k in ("command", "cwd", "status", "exitCode", "aggregatedOutput", "text", "changes") if k in item}, 500))
            continue
        if method in ("item/commandExecution/outputDelta", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta",
                      "thread/tokenUsage/updated", "account/rateLimits/updated", "item/reasoning/summaryPartAdded"): continue
        say(method, short(p, 500))
        if method == "turn/completed": completed = True; break
    if not completed and not failed: fail(f"no turn/completed within {opt.limit:.0f}s")
    say(f"approval requests: {asked}; agentMessage deltas: {deltas}; final answer: {final!r}")
    return final

server = Server()
try:
    start(server)
    if opt.thread:
        r = server.wait(server.request("thread/resume", {"threadId": opt.thread, "cwd": work, "approvalPolicy": opt.approval,
                                                         "sandbox": opt.sandbox, "excludeTurns": True}))
        say("thread/resume →", short(r.get("result") or r.get("error"), 900))
    else:
        r = server.wait(server.request("thread/start", {"cwd": work} if opt.app_config else
                                       {"cwd": work, "approvalPolicy": opt.approval, "sandbox": opt.sandbox}))
        say("thread/start →", short(r.get("result") or r.get("error"), 900))
    thread = ((r.get("result") or {}).get("thread") or {}).get("id")
    if not thread: raise RuntimeError("no thread")
    turn(server, thread, opt.prompt)
    again = {None: "What exact shell command did you run in your previous turn? Answer with only the command, run nothing.",
             "same": opt.prompt}.get(opt.resume_prompt, opt.resume_prompt)
    if opt.again and not failed:
        say("one more turn on the same app-server"); turn(server, thread, again)
    if opt.resume and not failed:
        server.stop(); say("server stopped; new server, thread/resume", thread)
        server = Server(); start(server)
        r = server.wait(server.request("thread/resume", {"threadId": thread, "cwd": work, "approvalPolicy": opt.approval,
                                                         "sandbox": opt.sandbox, "excludeTurns": True}))
        say("thread/resume →", short(r.get("result") or r.get("error"), 600))
        if "error" in r or not ((r.get("result") or {}).get("thread") or {}).get("id"): raise RuntimeError("thread/resume failed")
        turn(server, thread, again)
except (RuntimeError, TimeoutError, EOFError) as e:
    fail(f"{type(e).__name__}: {e}")
finally:
    server.stop()
    print("files in work:", sorted(os.listdir(work)))
    now = json.load(open(os.path.join(home, "auth.json"))).get("last_refresh")
    if now != refreshed_at: print("WARNING: the copied login was refreshed; the account's own auth.json was not changed.")
    print("messages:", os.path.join(home, "messages.jsonl"))
sys.exit(1 if failed else 0)
