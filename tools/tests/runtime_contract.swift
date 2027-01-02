// contract needs: app resources
import Foundation
import Darwin
import AIAccounts
#if canImport(AIRuntime)
import AIRuntime
#endif
import AIModels
import CoreGraphics

// The promises of the Runtime (AIRuntime), checked from outside with only its public API and a fake command line
// tool (a shell script started as the AI's tool): errors, Stop, time out, the process group, stream events in
// order, sessions saved and resumed. Run with AI_ILLUMINATI_TEST_HOME set to an empty folder (run_mode2.sh).
// No real CLI, home, Keychain or account folder is used; Gemini's fake calls use RunConditions(), without app settings.
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}
let fm = FileManager.default
let home = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] ?? ""
expect(!home.isEmpty && AccountStore.home == home, "the runtime test needs its own home")
let fake = URL(fileURLWithPath: home).appendingPathComponent("fake")
try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
let script = fake.appendingPathComponent("cli")
// FAKE_MODE picks what the tool does. It writes its arguments and its standard input where the test reads them.
try! #"""
#!/bin/sh
printf '%s\n' "$@" > "$FAKE_DIR/args"
pwd -P > "$FAKE_DIR/cwd"
case " $* " in *" app-server "*) exec /usr/bin/python3 "$FAKE_DIR/appserver.py" ;; esac
case "$FAKE_MODE" in steer*) exec /usr/bin/python3 "$FAKE_DIR/steer.py" ;; bgask*) exec /usr/bin/python3 "$FAKE_DIR/askbg.py" ;; ask*) exec /usr/bin/python3 "$FAKE_DIR/ask.py" ;; esac
cat > "$FAKE_DIR/stdin"
out=""; prev=""; sid=""; for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  [ "$prev" = "--session-id" ] || [ "$prev" = "--resume" ] && sid="$a"
  prev="$a"
done
case "$FAKE_MODE" in
  sleep) echo $$ > "$FAKE_DIR/pid"; sh -c 'echo $$ > "$FAKE_DIR/child"; exec sleep 30' &
         /usr/bin/perl -e 'setpgrp(0, 0); exec @ARGV' sh -c 'echo $$ > "$FAKE_DIR/stray"; exec sleep 30' &
         wait ;;
  group) echo $$ > "$FAKE_DIR/pid"; sh -c 'echo $$ > "$FAKE_DIR/child"; exec sleep 30' </dev/null >/dev/null 2>&1 &
         echo 'left one' ;;
  fail) echo "boom from the tool" >&2; exit 3 ;;
  modelgemini) exec /usr/bin/python3 "$FAKE_DIR/models.py" "$out" ;;
  stream) cat "$FAKE_DIR/stream.jsonl" ;;
  session) [ "$sid" = "" ] && sid="$FAKE_SID"
           printf '{"type":"result","session_id":"%s","is_error":false,"result":"TL;DR: short\\n\\nanswer %s"}\n' "$sid" "$FAKE_TURN" ;;
  sessioncompact) [ "$sid" = "" ] && sid="$FAKE_SID"; echo '{"type":"system","subtype":"compact_boundary"}'
           printf '{"type":"result","session_id":"%s","is_error":false,"result":"TL;DR: short\\n\\nanswer %s"}\n' "$sid" "$FAKE_TURN" ;;
  codexsession) echo "{\"type\":\"thread.started\",\"thread_id\":\"$FAKE_SID\"}"; echo '{"type":"turn.completed"}'; printf 'codex session answer' > "$out" ;;
esac
"""#.write(to: script, atomically: true, encoding: .utf8)
try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
ModelHub.toolForTests = script.path

let claude = Account(id: "claude-rt", provider: .claude, name: "Claude", dir: AccountStore.accountsDir + "/claude-rt")
let codex = Account(id: "codex-rt", provider: .codex, name: "Codex", dir: AccountStore.accountsDir + "/codex-rt")
// The project marker is taken off unless asked for: this test may itself run inside project work, and with the
// marker Stop ends the tool's whole group first (checked on its own below).
func run(_ mode: String, sid: String = "", turn: String = "", group: Bool = false, marker: Bool = false) -> RunConditions {
    var run = RunConditions()
    run.environment = { env in
        var env = env; env["FAKE_MODE"] = mode; env["FAKE_DIR"] = fake.path; env["FAKE_SID"] = sid; env["FAKE_TURN"] = turn
        env["HOME"] = home
        env["AI_ILLUMINATI_PROJECT_PROCESS"] = marker ? "1" : nil
        return env
    }
    if group {   // a wrapper that makes the tool lead its own process group (as project_process.py does)
        run.wrapper = ["/usr/bin/perl", "-e", "setpgrp(0, 0); exec @ARGV or die"]
        run.processGroup = true
    }
    return run
}
func read(_ name: String) -> String { (try? String(contentsOf: fake.appendingPathComponent(name), encoding: .utf8)) ?? "" }
func pid(_ name: String) -> pid_t? { pid_t(read(name).trimmingCharacters(in: .whitespacesAndNewlines)) }
func alive(_ pid: pid_t?) -> Bool { pid.map { kill($0, 0) == 0 } ?? false }
func gone(_ name: String, within seconds: Double = 3) -> Bool {
    guard pid(name) != nil else { return false }   // never started: nothing was checked
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if !alive(pid(name)) { return true }; Thread.sleep(forTimeInterval: 0.05) }
    return false
}
func clear() { for name in ["args", "stdin", "pid", "child", "stray", "cwd", "rpc.jsonl", "answers.json", "interrupted"] { try? fm.removeItem(at: fake.appendingPathComponent(name)) } }
func failure(_ result: Result<String, ModelFailure>) -> ModelFailure? { if case .failure(let f) = result { return f }; return nil }
// Answerer is internal (B9): answers go through ModelHub.ask, which hands every argument on to it.
func hubAsk(_ account: Account, prompt: String, timeout: TimeInterval = 240, cancellation: RunCancellation? = nil, images: [URL] = [],
            session: ModelSession? = nil, run: RunConditions, progress: ((RunProgress) -> Void)? = nil) -> Result<String, ModelFailure> {
    ModelHub.ask(account, ModelRequest(prompt: prompt, images: images, session: session, timeout: timeout, run: run), cancel: cancellation, progress: progress)
}

// The caller's preparation runs once per start, before the tool; not at all for a stopped token.
var prepared = 0
var prepare = run("fail"); prepare.beforeStart = { prepared += 1 }
_ = hubAsk(claude, prompt: "hi", run: prepare)
expect(prepared == 1, "beforeStart runs once before the tool starts")

// Errors: the tool's own message (its last 300 letters) on a failed exit; a tool that cannot start is "missing".
clear()
if case .failed(let why)? = failure(hubAsk(claude, prompt: "hi", run: run("fail"))) { expect(why.contains("boom from the tool"), "a failed tool's message is passed on") }
else { expect(false, "a tool that exits with an error is a failure") }
ModelHub.toolForTests = fake.appendingPathComponent("not-there").path
if case .missingTool? = failure(hubAsk(claude, prompt: "hi", run: run("fail"))) {} else { expect(false, "a tool that cannot start is missingTool") }
ModelHub.toolForTests = script.path

// Stop: a cancelled token starts nothing; Stop while it runs ends the tool and what it started, at once.
clear()
let stopped = DebateCancellation(); stopped.cancel()
if case .failed("Cancelled")? = failure(hubAsk(claude, prompt: "hi", cancellation: stopped, run: run("sleep"))) {} else { expect(false, "a stopped token gives Cancelled") }
expect(!fm.fileExists(atPath: fake.appendingPathComponent("args").path), "a stopped token starts no tool")
var stoppedPrepare = run("sleep"); stoppedPrepare.beforeStart = { prepared += 1 }
_ = hubAsk(claude, prompt: "hi", cancellation: stopped, run: stoppedPrepare)
expect(prepared == 1, "a stopped token runs no preparation")
clear()
let token = DebateCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { token.cancel() }
var started = Date()
// It fails; "Cancelled" when the runtime sees the Stop first, the tool's own exit when the tool ends first (both
// happen: callers look at the token, not at the message).
expect(failure(hubAsk(claude, prompt: "hi", timeout: 60, cancellation: token, run: run("sleep"))) != nil, "Stop fails the answer")
expect(Date().timeIntervalSince(started) < 5, "Stop ends the answer at once")
// Two layers: the tool's own group ends with it (Foundation starts it as a group leader); a program that left
// that group is found by parent and ended on its own. Each is checked apart.
expect(gone("pid") && gone("child"), "Stop ends the tool and the programs it started")
expect(gone("stray"), "Stop also ends a program the tool started in a group of its own")

// The project marker (AI_ILLUMINATI_PROJECT_PROCESS=1, project work's own process group): Stop ends that whole group
// at once, before anything else.
clear()
let marked = DebateCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { marked.cancel() }
started = Date()
expect(failure(hubAsk(claude, prompt: "hi", timeout: 60, cancellation: marked, run: run("sleep", marker: true))) != nil, "Stop fails a marked answer")
expect(Date().timeIntervalSince(started) < 5 && gone("pid") && gone("child"), "Stop ends a marked tool's whole group")
if let stray = pid("stray") { kill(stray, SIGKILL) }   // outside the group: the marker's group kill comes first (as before)

// Time out: the tool and its children are ended, the answer is timedOut.
clear()
started = Date()
if case .timedOut? = failure(hubAsk(claude, prompt: "hi", timeout: 1.5, run: run("sleep"))) {} else { expect(false, "a slow tool times out") }
expect(Date().timeIntervalSince(started) < 6, "the time limit is kept")
expect(gone("pid") && gone("child"), "a timed-out tool and its children are ended")
expect(gone("stray"), "a timed-out tool's program in a group of its own is ended too")

// Process group: when the conditions say so, everything left in the tool's group is stopped after a good answer;
// without it, a program the tool left behind is not the runtime's to stop.
clear()
expect((try? hubAsk(claude, prompt: "hi", run: run("group", group: true)).get()) == "left one", "a grouped call still answers")
expect(gone("child"), "the process group is stopped when the call ends")
clear()
expect((try? hubAsk(claude, prompt: "hi", run: run("group")).get()) == "left one", "an ungrouped call answers")
Thread.sleep(forTimeInterval: 0.3)
expect(alive(pid("child")), "without a process group nothing else is stopped")
if let child = pid("child") { kill(child, SIGKILL) }

// Stream events in order, on a background thread: Claude's text within one message (a new message starts over),
// a tool start as activity, the TodoWrite list as it came, the last text of a message always sent; the answer
// is the result line.
func events(_ account: Account, _ lines: [String], mode: String) -> ([String], String?) {
    try! (lines.joined(separator: "\n") + "\n").write(to: fake.appendingPathComponent("stream.jsonl"), atomically: true, encoding: .utf8)
    var seen: [String] = [], main = false
    let lock = NSLock()
    let answer = try? hubAsk(account, prompt: "hi", run: run(mode), progress: { update in
        lock.lock(); defer { lock.unlock() }
        if Thread.isMainThread { main = true }
        switch update {
        case .text(let text): seen.append("text:" + text)
        case .activity(let text): seen.append("activity:" + text)
        case .todos(let todos): seen.append("todos:" + String(describing: (todos as? [[String: Any]])?.compactMap { $0["content"] as? String } ?? ["not a list"]))
        case .model(let name): seen.append("model:" + name)
        case .session(let id): seen.append("session:" + id)
        case .agent: seen.append("agent")
        case .stats: seen.append("stats")
        }
    }).get()
    expect(!main, "progress comes on a background thread")
    return (seen, answer)
}
clear()
let (claudeAll, claudeAnswer) = events(claude, [
    #"{"type":"system","subtype":"init","model":"claude-opus-5-5"}"#,
    #"{"type":"stream_event","event":{"type":"message_start"}}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}}"#,
    #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","name":"TodoWrite"}}}"#,
    #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TodoWrite","input":{"todos":[{"content":"one"},{"content":"two"}]}}]}}"#,
    #"{"type":"stream_event","event":{"type":"message_stop"}}"#,
    #"{"type":"stream_event","event":{"type":"message_start"}}"#,
    #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","name":"WebSearch"}}}"#,
    #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TodoWrite","input":{"todos":"odd"}}]}}"#,
    #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Done"}}}"#,
    #"{"type":"stream_event","event":{"type":"message_stop"}}"#,
    #"{"type":"result","result":"Done","is_error":false}"#,
], mode: "stream")
expect(claudeAnswer == "Done", "Claude's answer is its result line")
expect(claudeAll.filter { $0.hasPrefix("model:") } == ["model:claude-opus-5-5"] && claudeAll.last == "model:claude-opus-5-5", "the model its stream named comes once, last: \(claudeAll)")
let claudeEvents = claudeAll.filter { !$0.hasPrefix("model:") }
expect(read("args").contains("stream-json") && read("args").contains("--include-partial-messages"), "a streamed Claude call asks for partial messages")
// Repeated text of one message (the ~12-a-second limit) is folded: what is left is the order of events.
var folded: [String] = []
for event in claudeEvents {
    if let last = folded.last, last.hasPrefix("text:"), event.hasPrefix("text:"), event.hasPrefix(last) { folded[folded.count - 1] = event } else { folded.append(event) }
}
let activity = claudeEvents.first { $0.hasPrefix("activity:") } ?? ""
expect(["text:Hel", "text:Hello"].contains(folded.first ?? "") && Array(folded.dropFirst()) == [activity, "todos:[\"one\", \"two\"]", "text:Hello", claudeEvents.filter { $0.hasPrefix("activity:") }.last!,
                  "todos:[\"not a list\"]", "text:Hello\n\nDone"], "Claude stream events in order, every message's text kept: \(claudeEvents)")
expect(claudeEvents.first == "text:Hel", "the first piece is sent at once")
expect(claudeEvents.filter { $0.hasPrefix("activity:") }.count == 2, "every tool start is activity")
clear()
// A body written before the last tool call (a face, a memory note) is part of the answer, not only the closing line.
let (_, claudeWhole) = events(claude, [
    #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m1","content":[{"type":"text","text":"Places:\n- Gwangjang Market"}]}}"#,
    #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m1","content":[{"type":"tool_use","name":"set_expression","input":{}}]}}"#,
    #"{"type":"assistant","parent_tool_use_id":null,"message":{"id":"m2","content":[{"type":"text","text":"I've set the face."}]}}"#,
    #"{"type":"result","result":"I've set the face.","is_error":false}"#,
], mode: "stream")
expect(claudeWhole == "Places:\n- Gwangjang Market\n\nI've set the face.", "Claude's answer keeps the text before its last tool call: \(claudeWhole)")
clear()
// Codex with progress answers through app-server (CodexAppServer): a fake one speaks its JSON-RPC (FAKE_MODE picks the
// turn), and every message the app sent is kept in rpc.jsonl. Its notifications become the same progress as exec's.
try! #"""
import json, os, sys, time, uuid, datetime, pathlib
D = os.environ["FAKE_DIR"]; mode = os.environ["FAKE_MODE"]; scenario = os.environ.get("FAKE_TURN", "")
log = open(D + "/rpc.jsonl", "a"); held = []
def send(o): sys.stdout.write(json.dumps(dict(jsonrpc="2.0", **o)) + "\n"); sys.stdout.flush()
def note(method, params): send(dict(method=method, params=params))
def wait(match):
    for m in held:
        if match(m): held.remove(m); return m
    while True:
        line = sys.stdin.readline()
        if not line: sys.exit(0)
        m = json.loads(line); log.write(line); log.flush()
        if match(m): return m
        held.append(m)
def ask(id, method, params):   # a server request; the app's answer
    send(dict(id=id, method=method, params=params)); return wait(lambda m: m.get("id") == id and "method" not in m)
m = wait(lambda m: m.get("method") == "initialize"); send(dict(id=m["id"], result={"userAgent": "fake"}))
wait(lambda m: m.get("method") == "initialized")
start = wait(lambda m: m.get("method") in ("thread/start", "thread/resume"))
tid = start["params"].get("threadId") or str(uuid.uuid4())
if mode == "slowthread": time.sleep(1.5)   # Stop comes before the thread's id: no turn/start may follow
send(dict(id=start["id"], result={"thread": {"id": tid}, "model": "configured-model"}))
turn = wait(lambda m: m.get("method") == "turn/start")
if mode == "lateid":   # Stop before the turn has an id; turn/started only after it
    time.sleep(1.2)
    note("turn/started", {"threadId": tid, "turn": {"id": "turn-late", "status": "inProgress"}})
    m = wait(lambda m: m.get("method") == "turn/interrupt")
    open(D + "/interrupted", "w").write(json.dumps(m["params"])); send(dict(id=m["id"], result={}))
    note("turn/completed", {"threadId": tid, "turn": {"id": "turn-late", "status": "interrupted", "items": []}})
    time.sleep(5); sys.exit(0)
if mode == "lateturn":   # turn/started comes first and turn/start's answer only after Stop
    note("turn/started", {"threadId": tid, "turn": {"id": "turn-early", "status": "inProgress"}})
    m = wait(lambda m: m.get("method") == "turn/interrupt")
    open(D + "/interrupted", "w").write(json.dumps(m["params"])); send(dict(id=m["id"], result={}))
send(dict(id=turn["id"], result={"turn": {"id": "turn-1", "status": "inProgress"}}))
def done(text, status="completed", usage=None, error=None):
    if usage: note("thread/tokenUsage/updated", {"threadId": tid, "turnId": "turn-1", "tokenUsage": {"total": usage, "last": usage}})
    items = [{"type": "agentMessage", "id": "m9", "text": text, "phase": "final_answer"}] if text else []
    note("turn/completed", {"threadId": tid, "turn": {"id": "turn-1", "status": status, "items": items, "error": error}})
if mode == "appserver":
    note("item/started", {"item": {"type": "commandExecution", "id": "c1", "command": "/bin/zsh -lc ls"}})
    for piece in ["fi", "rst"]: note("item/agentMessage/delta", {"itemId": "m1", "delta": piece}); time.sleep(0.12)
    note("item/completed", {"item": {"type": "agentMessage", "id": "m1", "text": "first", "phase": "commentary"}})
    note("item/started", {"item": {"type": "webSearch", "id": "w1"}})
    note("item/completed", {"item": {"type": "agentMessage", "id": "m2", "text": "second", "phase": "final_answer"}})
    done("second", usage={"inputTokens": 120, "cachedInputTokens": 20, "outputTokens": 7, "reasoningOutputTokens": 3, "totalTokens": 127})
elif mode == "modelcodex":   # the model is read from this thread's own log
    if scenario != "missing":
        path = pathlib.Path(os.environ["CODEX_HOME"]) / "sessions" / ("rollout-" + tid + ".jsonl"); path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"type": "session_meta", "payload": {"id": tid, "cwd": start["params"]["cwd"]}}) + "\n" + json.dumps(
            {"type": "turn_context", "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(), "payload": {"model": "gpt-actual-" + (scenario or "first")}}) + "\n")
    done("codex model answer")
elif mode == "approve":
    note("item/started", {"item": {"type": "fileChange", "id": "f1", "changes": [{"path": "/x/new.txt", "kind": {"type": "add"}, "diff": "+hi"}]}})
    answers = {
        "command": ask(100, "item/commandExecution/requestApproval", {"itemId": "c1", "command": "/bin/zsh -lc 'touch a && echo \"b c\"'", "cwd": "/w", "reason": "needs it"}),
        "network": ask("n-1", "item/commandExecution/requestApproval", {"itemId": "network#1", "command": "curl https://pypi.org",
                       "networkApprovalContext": {"host": "PyPI.org", "protocol": "https"}, "reason": "Network access to pypi.org requires approval"}),
        "file": ask(102, "item/fileChange/requestApproval", {"itemId": "f1", "reason": None}),
        "odd": ask(103, "item/commandExecution/requestApproval", {"itemId": "c2", "command": "weird wrapper", "cwd": "/w"}),
        "input": ask(104, "item/tool/requestUserInput", {"questions": []}),
        "elicit": ask(105, "mcpServer/elicitation/request", {"serverName": "x", "threadId": tid, "turnId": "turn-1"})}
    json.dump({k: v.get("result") or {"error": v.get("error", {}).get("code")} for k, v in answers.items()}, open(D + "/answers.json", "w"))
    done("approved")
elif mode == "hang":   # runs until turn/interrupt
    open(D + "/pid", "w").write(str(os.getpid()))
    note("item/started", {"item": {"type": "commandExecution", "id": "c1", "command": "/bin/zsh -lc 'sleep 60'"}})
    m = wait(lambda m: m.get("method") == "turn/interrupt")
    open(D + "/interrupted", "w").write(json.dumps(m["params"])); send(dict(id=m["id"], result={}))
    done("", status="interrupted")
    time.sleep(30)
elif mode in ("steerok", "steererr"):   # turn/steer while the turn runs: taken, or refused as an older Codex would
    note("item/started", {"item": {"type": "commandExecution", "id": "c1", "command": "/bin/zsh -lc 'sleep 5'"}})
    m = wait(lambda m: m.get("method") == "turn/steer")
    if mode == "steerok": send(dict(id=m["id"], result={"turnId": "turn-1"}))
    else: send(dict(id=m["id"], error={"code": -32601, "message": "unknown method turn/steer"}))
    time.sleep(0.4)
    done("steered" if mode == "steerok" else "not steered")
elif mode == "turnfail":
    note("error", {"error": {"message": "retrying"}, "willRetry": True, "threadId": tid, "turnId": "turn-1"})
    done("", status="failed", error={"message": "You've hit your usage limit."})
elif mode == "stopask":   # Stop while a card is open
    send(dict(id=200, method="item/commandExecution/requestApproval", params={"itemId": "c1", "command": "/bin/zsh -lc 'rm -rf x'", "cwd": "/w"}))
    # As Codex 0.173 does (tools/probes/codex_app_server.py --interrupt-pending): the turn ends without the card's answer,
    # then the request is resolved; an answer sent later is ignored. Real Codex ends at once; here a second passes first,
    # all of it logged by a reader of its own, so the app's decline and any allow it wrongly sent after Stop are in rpc.jsonl.
    m = wait(lambda m: m.get("method") == "turn/interrupt"); send(dict(id=m["id"], result=None))
    import threading
    reader = threading.Thread(target=lambda: [log.write(line) or log.flush() for line in sys.stdin]); reader.start()
    time.sleep(1)
    done("", status="interrupted")
    note("serverRequest/resolved", {"threadId": tid, "requestId": 200})
    reader.join(); sys.exit(0)
elif mode == "lateturn": done("", status="interrupted")
elif mode == "resolved":   # Codex settles its own request: the card closes, nothing is sent for it
    send(dict(id=400, method="item/commandExecution/requestApproval", params={"itemId": "c1", "command": "/bin/zsh -lc make", "cwd": "/w"}))
    time.sleep(0.3); note("serverRequest/resolved", {"threadId": tid, "requestId": 400})
    time.sleep(1.5)
    done("resolved")
elif mode == "early":   # ends without turn/completed, as a crash would
    note("item/completed", {"item": {"type": "agentMessage", "id": "m1", "text": "half way", "phase": "commentary"}})
    sys.exit(0)
elif mode == "fileodd":   # file changes whose files are unknown
    note("item/started", {"item": {"type": "fileChange", "id": "f2", "changes": [{"path": "/x/a.txt", "kind": {"type": "update"}, "diff": "-a+b"}]}})
    answers = {"unknown": ask(300, "item/fileChange/requestApproval", {"itemId": "zz", "reason": None}),
               "root": ask(301, "item/fileChange/requestApproval", {"itemId": "f2", "grantRoot": "/"})}
    json.dump({k: v.get("result") for k, v in answers.items()}, open(D + "/answers.json", "w"))
    done("ok")
for line in sys.stdin: log.write(line); log.flush()   # the app closes its input when the turn is over: the server ends
"""#.write(to: fake.appendingPathComponent("appserver.py"), atomically: true, encoding: .utf8)
func rpc() -> [[String: Any]] {
    read("rpc.jsonl").split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
}
func sent(_ method: String) -> [String: Any]? { rpc().first { $0["method"] as? String == method }?["params"] as? [String: Any] }
clear()
let (codexAll, codexAnswer) = events(codex, [], mode: "appserver")
expect(codexAnswer == "second", "Codex's answer is the turn's final answer: \(codexAnswer ?? "nil")")
let serverArgs = read("args").split(separator: "\n").map(String.init)
expect(serverArgs.last == "app-server" && !serverArgs.contains("exec") && serverArgs.contains("approval_policy=\"never\"") && serverArgs.contains("sandbox_mode=\"read-only\""),
       "a streamed Codex call starts app-server with exec's settings as -c, never asking when nobody answers: \(serverArgs)")
let threadID = (sent("turn/start")?["threadId"] as? String) ?? "?"
expect((sent("turn/start")?["input"] as? [[String: Any]])?.first?["text"] as? String == "hi" && sent("thread/start")?["cwd"] as? String != nil,
       "thread/start gets the folder, turn/start the prompt")
var codexEvents: [String] = []
for event in codexAll where !event.hasPrefix("session:") {
    if let last = codexEvents.last, last.hasPrefix("text:"), event.hasPrefix("text:"), event.hasPrefix(last) { codexEvents[codexEvents.count - 1] = event } else { codexEvents.append(event) }
}
expect(codexAll.contains("text:fi") && codexEvents.count == 5 && codexEvents[0].hasPrefix("activity:") && codexEvents[1] == "text:first"
       && codexEvents[2].hasPrefix("activity:") && codexEvents[3] == "text:second" && codexEvents[4] == "model:", "Codex stream events in order, text as it is written: \(codexAll)")
expect(codexAll.contains("session:" + threadID), "the thread app-server started is the answer's session: \(codexAll)")

// Steering (turn/steer): a message offered once the turn runs goes in as turn/steer and counts as read when the server
// takes it; a server that refuses sends it back (close) and takes no more, so the caller queues as before.
for (mode, taken) in [("steerok", true), ("steererr", false)] {
    clear()
    let channel = SteerChannel()
    var reads: [String] = []
    let readLock = NSLock()
    channel.onRead = { text in readLock.lock(); reads.append(text); readLock.unlock() }
    var offered = false, accepted = false
    var conditions = run(mode); conditions.steering = channel
    _ = hubAsk(codex, prompt: "hi", timeout: 20, run: conditions, progress: { update in
        if !offered, isTool(update) { offered = true; accepted = channel.offer("change course", immediate: true) }
    })
    let stillOpen = channel.offer("later", immediate: true)
    let left = channel.close()
    let steer = sent("turn/steer")
    expect(accepted && (steer?["input"] as? [[String: Any]])?.first?["text"] as? String == "change course"
           && steer?["expectedTurnId"] as? String == "turn-1" && steer?["threadId"] as? String == sent("turn/start")?["threadId"] as? String,
           "\(mode): turn/steer carries the thread, the running turn's id and the message: \(String(describing: steer))")
    readLock.lock(); defer { readLock.unlock() }
    expect(taken ? reads == ["change course"] && left.isEmpty : reads.isEmpty && left == ["change course"],
           "\(mode): a message the server took is read, one it refused comes back: \(reads) \(left)")
    expect(taken || !stillOpen, "\(mode): after a refusal nothing more goes in")
}
let idleChannel = SteerChannel()
expect(!idleChannel.offer("before the call") && !idleChannel.live, "Codex steering: nothing is taken before a call runs")
clear()

// Codex's approval requests go to the caller as Claude's questions (the app's card): a command as Bash with the whole
// command inside its shell wrapper, a host as SandboxNetworkAccess (allowed for the answer: acceptForSession), a file
// change as Write/Edit with its path; one it cannot read is not Bash. Questions the app does not ask are refused.
clear()
var asking = run("approve")
asking.prefix = ["-c", "sandbox_mode=\"workspace-write\"", "-c", "approval_policy=\"never\""]
var questions: [NativePermission] = []
let questionLock = NSLock()
asking.permission = { question in
    questionLock.lock(); questions.append(question); questionLock.unlock()
    return ["Bash", "Write"].contains(question.tool) ? .allow : .deny("no")
}
expect((try? hubAsk(codex, prompt: "hi", run: asking) { _ in }.get()) == "approved", "an answer that asked goes on to its end")
let approvedArgs = read("args").split(separator: "\n").map(String.init)
expect(approvedArgs.contains("approval_policy=\"on-request\"") && !approvedArgs.contains("approval_policy=\"never\""),
       "a sandboxed Codex asks (on-request) when someone answers: \(approvedArgs)")
let answers = (try? JSONSerialization.jsonObject(with: Data(read("answers.json").utf8))) as? [String: [String: Any]] ?? [:]
expect(answers["command"]?["decision"] as? String == "accept" && answers["network"]?["decision"] as? String == "decline"
       && answers["file"]?["decision"] as? String == "accept" && answers["odd"]?["decision"] as? String == "decline"
       && answers["input"]?["error"] as? Int == -32601 && answers["elicit"]?["action"] as? String == "decline", "each request gets its answer: \(answers)")
questionLock.lock(); let asked = questions; questionLock.unlock()
expect(asked.map(\.tool) == ["Bash", "SandboxNetworkAccess", "Write", "Codex command"], "the questions, in order: \(asked.map(\.tool))")
expect(asked.first?.input["command"] as? String == "touch a && echo \"b c\"" && asked.first?.input["description"] as? String == "needs it"
       && asked.first?.suggestions == ["Bash(touch a && echo \"b c\")"], "a command is asked whole, out of its wrapper: \(asked.first?.input ?? [:])")
expect(asked.count == 4 && asked[1].input["host"] as? String == "PyPI.org" && asked[1].suggestions == ["WebFetch(domain:pypi.org)"]
       && asked[2].input["file_path"] as? String == "/x/new.txt" && asked[2].input["diff"] as? String == "+hi"
       && asked[3].input["command"] as? String == "weird wrapper" && asked[3].suggestions.isEmpty, "host, file and an unread wrapper as asked")
expect(Set(asked.map(\.call)).count == 1 && asked.allSatisfy { $0.over() }, "one call's questions share its card limit and end with it")
clear()
var silent = run("approve"); silent.prefix = ["-c", "sandbox_mode=\"workspace-write\"", "-c", "approval_policy=\"never\""]
expect((try? hubAsk(codex, prompt: "hi", run: silent) { _ in }.get()) == "approved", "nobody to ask: the answer still ends")
let refused = (try? JSONSerialization.jsonObject(with: Data(read("answers.json").utf8))) as? [String: [String: Any]] ?? [:]
expect(["command", "network", "file", "odd"].allSatisfy { refused[$0]?["decision"] as? String == "decline" }
       && read("args").contains("approval_policy=\"never\""), "without a question to ask, every approval is declined and the policy stays: \(refused)")

// The caller's managed policy controls whether app-server can ask and use the proxy allow list.
let managedFolders = RunConditions.Folders(directory: fake, arguments: { arguments, directory, _ in
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    var args = arguments
    if let sandbox = args.firstIndex(of: "--sandbox") { args[sandbox + 1] = "workspace-write" }
    return ["-c", "approval_policy=\"never\"", "-c", "sandbox_workspace_write.network_access=false",
            "-c", "features.network_proxy={enabled=true}"] + args
}, read: { _, _, _ in fatalError("the fake Codex requests no files") })
clear()
var managedAsking = asking
managedAsking.prefix = []
managedAsking.folders = managedFolders
managedAsking.codexApprovalPolicyForRequests = "untrusted"
let managedAnswer = hubAsk(codex, prompt: "hi", run: managedAsking) { _ in }
expect((try? managedAnswer.get()) == "approved", "managed Codex answers with an allowed asking policy: \(managedAnswer)")
let managedArgs = read("args").split(separator: "\n")
expect(managedArgs.contains("approval_policy=\"untrusted\"") && !managedArgs.contains("approval_policy=\"on-request\"")
       && managedArgs.contains("sandbox_workspace_write.network_access=true"), "app-server uses the allowed policy with the managed proxy: \(managedArgs)")
clear()
var managedSilent = silent
managedSilent.prefix = []
managedSilent.folders = managedFolders
managedSilent.codexApprovalPolicyForRequests = nil
managedSilent.permission = { _ in expect(false, "a forbidden approval cannot reach the caller"); return .deny("no") }
let managedSilentAnswer = hubAsk(codex, prompt: "hi", run: managedSilent) { _ in }
expect((try? managedSilentAnswer.get()) == "approved", "managed Codex answers without asking when its policy forbids it: \(managedSilentAnswer)")
let managedSilentArgs = read("args").split(separator: "\n")
let managedRefused = (try? JSONSerialization.jsonObject(with: Data(read("answers.json").utf8))) as? [String: [String: Any]] ?? [:]
expect(managedSilentArgs.contains("approval_policy=\"never\"") && managedSilentArgs.contains("sandbox_workspace_write.network_access=false")
       && ["command", "network", "file", "odd"].allSatisfy { managedRefused[$0]?["decision"] as? String == "decline" },
       "when the managed policy forbids asking, app-server keeps never and declines requests with network off")

// Stop: turn/interrupt first (Codex stops its command), then the server is ended.
clear()
let stopTurn = DebateCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { stopTurn.cancel() }
started = Date()
if case .failed("Cancelled")? = failure(hubAsk(codex, prompt: "hi", timeout: 60, cancellation: stopTurn, run: run("hang")) { _ in }) {}
else { expect(false, "Stop fails a Codex app-server answer") }
expect(Date().timeIntervalSince(started) < 5 && read("interrupted").contains("\"turn-1\"") && gone("pid"),
       "Stop interrupts the turn, then ends app-server: \(read("interrupted"))")
// A failed turn: its error, not the retry note before it.
clear()
if case .failed(let why)? = failure(hubAsk(codex, prompt: "hi", run: run("turnfail")) { _ in }) { expect(why.contains("usage limit"), "a failed turn's error is passed on: \(why)") }
else { expect(false, "a failed turn is a failure") }
// Stop while a card is open: the card closes, the request is declined, and an allow given after Stop is never sent.
clear()
let stopAsk = DebateCancellation()
var stopAsking = run("stopask"); stopAsking.prefix = ["-c", "sandbox_mode=\"workspace-write\""]
var cardClosed = false
stopAsking.permission = { question in
    let until = Date().addingTimeInterval(5)
    while !question.over() && Date() < until { Thread.sleep(forTimeInterval: 0.05) }
    questionLock.lock(); cardClosed = question.over(); questionLock.unlock()
    return .allow
}
DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { stopAsk.cancel() }
if case .failed("Cancelled")? = failure(hubAsk(codex, prompt: "hi", timeout: 60, cancellation: stopAsk, run: stopAsking) { _ in }) {}
else { expect(false, "Stop with an open card fails the answer") }
Thread.sleep(forTimeInterval: 0.3)
let stopAnswers = rpc().filter { ($0["id"] as? Int) == 200 && $0["method"] == nil }.map { ($0["result"] as? [String: Any])?["decision"] as? String ?? "?" }
questionLock.lock(); let closedByStop = cardClosed; questionLock.unlock()
expect(stopAnswers == ["decline"] && closedByStop, "Stop closes the open card and declines it, no allow after: \(stopAnswers)")
// turn/started before turn/start's answer: Stop interrupts that turn already.
clear()
let early = DebateCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { early.cancel() }
if case .failed("Cancelled")? = failure(hubAsk(codex, prompt: "hi", timeout: 60, cancellation: early, run: run("lateturn")) { _ in }) {}
else { expect(false, "Stop fails an answer whose turn only started") }
expect(read("interrupted").contains("\"turn-early\""), "the turn's id from turn/started is interrupted: \(read("interrupted"))")
// Stop before the turn has an id: it is interrupted when turn/started comes after Stop.
clear()
let beforeID = DebateCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { beforeID.cancel() }
if case .failed("Cancelled")? = failure(hubAsk(codex, prompt: "hi", timeout: 60, cancellation: beforeID, run: run("lateid")) { _ in }) {}
else { expect(false, "Stop before the turn's id fails the answer") }
expect(read("interrupted").contains("\"turn-late\""), "a turn whose id comes after Stop is still interrupted: \(read("interrupted"))")
// Stop while the thread starts: no turn is started after it.
clear()
let beforeThread = DebateCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { beforeThread.cancel() }
if case .failed("Cancelled")? = failure(hubAsk(codex, prompt: "hi", timeout: 60, cancellation: beforeThread, run: run("slowthread")) { _ in }) {}
else { expect(false, "Stop while the thread starts fails the answer") }
Thread.sleep(forTimeInterval: 0.3)
expect(!rpc().contains { $0["method"] as? String == "turn/start" }, "no turn/start after Stop: \(rpc().compactMap { $0["method"] as? String })")
// A request Codex resolved itself: its card closes and no answer is sent for it.
clear()
var resolving = run("resolved"); resolving.prefix = ["-c", "sandbox_mode=\"workspace-write\""]
var resolvedClosed = false
resolving.permission = { question in
    let until = Date().addingTimeInterval(5)
    while !question.over() && Date() < until { Thread.sleep(forTimeInterval: 0.05) }
    questionLock.lock(); resolvedClosed = question.over(); questionLock.unlock()
    return .allow
}
expect((try? hubAsk(codex, prompt: "hi", run: resolving) { _ in }.get()) == "resolved", "an answer whose request Codex resolved goes on")
questionLock.lock(); let closedByCodex = resolvedClosed; questionLock.unlock()
expect(closedByCodex && !rpc().contains { ($0["id"] as? Int) == 400 && $0["method"] == nil }, "the resolved request's card closes, nothing is sent for it")
// A server that ends without turn/completed (exit 0) did not finish: its message so far is not the answer.
clear()
if case .failed? = failure(hubAsk(codex, prompt: "hi", run: run("early")) { _ in }) {}
else { expect(false, "an answer without turn/completed is a failure") }
// A file change whose files are unknown, or one asking for a whole folder, is declined without a card.
clear()
var oddFiles = run("fileodd"); oddFiles.prefix = ["-c", "sandbox_mode=\"workspace-write\""]
var fileQuestions = 0
oddFiles.permission = { _ in questionLock.lock(); fileQuestions += 1; questionLock.unlock(); return .allow }
expect((try? hubAsk(codex, prompt: "hi", run: oddFiles) { _ in }.get()) == "ok", "declined file changes: the answer still ends")
let oddAnswers = (try? JSONSerialization.jsonObject(with: Data(read("answers.json").utf8))) as? [String: [String: Any]] ?? [:]
questionLock.lock(); let fileAsked = fileQuestions; questionLock.unlock()
expect(fileAsked == 0 && ["unknown", "root"].allSatisfy { oddAnswers[$0]?["decision"] as? String == "decline" },
       "unknown files or a whole folder are not asked: declined: \(oddAnswers)")
// An answer that keeps no log (Mac control, `--ephemeral`): an ephemeral thread, and its tokens in the app's own ledger.
clear()
var ephemeral = run("appserver"); ephemeral.screenTools = RunConditions.ScreenTools(finish: {})
let appLedger = AccountStore.supportDir + "/token-usage-app.jsonl"
expect(!fm.fileExists(atPath: appLedger), "the app's token ledger starts empty here")
_ = hubAsk(codex, prompt: "hi", run: ephemeral.tagged("appserver-test")) { _ in }
let ledgerLine = ((try? String(contentsOfFile: appLedger, encoding: .utf8)) ?? "")
    .split(separator: "\n").last { $0.contains("appserver-test") }.map(String.init) ?? ""
expect(sent("thread/start")?["ephemeral"] as? Bool == true && ledgerLine.contains("\"codex-rt\"") && ledgerLine.contains("\"output\":7") && ledgerLine.contains("\"cacheRead\":20"),
       "an ephemeral Codex answer records its turn's tokens: \(ledgerLine)")
try? fm.removeItem(atPath: appLedger)   // the token tests below start without one

// Real subprocess path for model attribution, entirely under the isolated home. No live CLI or agy settings.
try! #"""
import os, sys, json, uuid, pathlib
scenario = os.environ["FAKE_TURN"]
sid = str(uuid.uuid4())
def write(path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row) + "\n" for row in rows))
# Gemini; Codex's model test runs on the fake app-server above (appserver.py, modelcodex).
root = pathlib.Path(os.environ["HOME"]) / ".gemini/antigravity-cli/brain"
if scenario != "missing":
    write(root / sid / ".system_generated/logs/transcript.jsonl",
          [{"type":"PLANNER_RESPONSE", "model":"gemini-early"},
           {"type":"PLANNER_RESPONSE", "model":"gemini-actual"}])
if scenario.startswith("agy"):  # agy's own stream-json: {"event": ...}
    print(json.dumps({"event":"init", "conversation_id":sid, "init":{"cwd":"x"}}))
    ok = scenario == "agy"
    print(json.dumps({"event":"result", "result":{"conversation_id":sid, "status":"SUCCESS" if ok else "ERROR",
                      "response":"gemini model answer" if ok else "", "error":"" if ok else "print timeout after 2s"}}))
else:
    print(json.dumps({"type":"system", "subtype":"init", "session_id":sid, "model":"selected-alias"}))
    print(json.dumps({"type":"result", "session_id":sid, "is_error":scenario == "fail",
                      "result":"gemini model answer"}))
"""#.write(to: fake.appendingPathComponent("models.py"), atomically: true, encoding: .utf8)
let geminiAccount = Account(id: "gemini-rt", provider: .gemini, name: "Gemini")
func modelAnswer(_ account: Account, scenario: String = "") -> (String?, [String]) {
    var names: [String] = []
    let lock = NSLock()
    let result = hubAsk(account, prompt: "hi", run: run(account.provider == .codex ? "modelcodex" : "modelgemini", turn: scenario)) {
        if case .model(let name) = $0 { lock.lock(); names.append(name); lock.unlock() }
    }
    return (try? result.get(), names)
}
let modelC = modelAnswer(codex)
expect(modelC.0 == "codex model answer" && modelC.1 == ["gpt-actual-first"], "Codex model reaches progress from the exact thread log: \(modelC)")
expect(!read("args").contains("--ephemeral"), "a visible Codex answer keeps its model log")
expect(modelAnswer(codex, scenario: "second").1 == ["gpt-actual-second"], "next call uses its own changed model")
expect(modelAnswer(codex, scenario: "missing").1 == [""], "missing Codex log explicitly reports unknown, never the prior call")
let modelG = modelAnswer(geminiAccount)
expect(modelG.0 == "gemini model answer" && modelG.1 == ["gemini-actual"], "Gemini JSON is decoded and its final log model reaches progress")
expect(read("args").contains("--output-format\nstream-json"), "Gemini requests machine-readable output")
expect(modelAnswer(geminiAccount, scenario: "missing").1 == [""], "Gemini init pick never substitutes for a missing actual model")
let failedG = modelAnswer(geminiAccount, scenario: "fail")
expect(failedG.0 == nil && failedG.1.isEmpty, "failed Gemini result emits no successful model")
let agyG = modelAnswer(geminiAccount, scenario: "agy")
expect(agyG.0 == "gemini model answer" && agyG.1 == ["gemini-actual"], "agy's own event stream is decoded with its model: \(agyG)")
let agyFailed = hubAsk(geminiAccount, prompt: "hi", run: run("modelgemini", turn: "agyfail")) { _ in }
if case .failure(.failed(let why)) = agyFailed { expect(why.contains("print timeout"), "agy's error reaches the user: \(why)") }
else { expect(false, "agy ERROR status is a failure: \(agyFailed)") }

// Sessions: a new session is saved in the room's ownership.json (the format older app versions wrote and read),
// the next call resumes it with only what is new, and a file from an older version is read as it is.
// Turns go through SessionStore.ask so their session reaches ModelHub.ask; `sessions` reads the same files.
let sessions = NativeSessions(), room = UUID(), sid = UUID().uuidString
func ask(_ context: String, _ account: Account = claude, sid: String, mode: String = "session", turn: String, appendContext: Bool = false) -> Result<String, ModelFailure> {
    SessionStore.ask(account, room: room, prompt: context + "\n[MODE3 SPEECH]\nanswer", images: [], timeout: 30, token: DebateCancellation(), web: false,
                 speaker: "Claude", appendContext: appendContext, invoke: { text, images, call in
        hubAsk(account, prompt: text, timeout: 30, images: images, session: call, run: run(mode, sid: sid, turn: turn))
    }, note: { _ in })
}
clear()
let first = ask("source", sid: sid, turn: "1"); expect((try? first.get()) == "TL;DR: short\n\nanswer 1", "a session answer is the result: \(first)")
let firstArgs = read("args").split(separator: "\n").map(String.init)
expect(firstArgs.contains("--session-id") && !firstArgs.contains("--resume") && !firstArgs.contains("--no-session-persistence"), "a new session starts with its own id: \(firstArgs)")
let given = firstArgs[firstArgs.firstIndex(of: "--session-id")! + 1]
let ledger = NativeSessions.directory(room).appendingPathComponent("ownership.json")
func records() -> [[String: Any]] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: ledger))) as? [[String: Any]] ?? [] }
expect(records().count == 1 && Set(records()[0].keys) == ["id", "accountID", "provider", "role", "nativeID", "context", "ownBlock", "images", "valid"],
       "ownership.json keeps its fields: \(records())")
let saved = records()[0]
expect(saved["nativeID"] as? String == given && saved["accountID"] as? String == "claude-rt" && saved["provider"] as? String == "claude"
       && saved["role"] as? String == "speaker" && saved["context"] as? String == "source" && saved["valid"] as? Bool == true
       && saved["ownBlock"] as? String == "[Claude]\nanswer 1", "the session id and what it holds are saved: \(saved)")
expect((try? fm.attributesOfItem(atPath: ledger.path)[.posixPermissions] as? Int) == 0o600, "ownership.json is private")
expect(sessions.pinnedAccount(.claude, room: room) == "claude-rt", "a speaker's session pins its account")
clear()
expect((try? ask("source\n\nnew part", sid: sid, turn: "2").get()) == "TL;DR: short\n\nanswer 2", "a resumed session answers")
let secondArgs = read("args").split(separator: "\n").map(String.init)
expect(secondArgs.contains("--resume") && secondArgs[secondArgs.firstIndex(of: "--resume")! + 1] == given, "the next call resumes the saved session: \(secondArgs)")
expect(!read("stdin").contains("source") && read("stdin").contains("new part"), "a resumed session gets only what is new")
// An older version's file: the same fields, written by hand; it is read and resumed as it is.
let oldRoom = UUID(), oldID = UUID(), oldSession = UUID().uuidString
try! fm.createDirectory(at: NativeSessions.directory(oldRoom), withIntermediateDirectories: true)
try! """
[{"id":"\(oldID.uuidString)","accountID":"codex-rt","provider":"codex","role":"speaker","nativeID":"\(oldSession)","context":"old","ownBlock":"","images":[],"valid":true}]
""".write(to: NativeSessions.directory(oldRoom).appendingPathComponent("ownership.json"), atomically: true, encoding: .utf8)
expect(sessions.pinnedAccount(.codex, room: oldRoom) == "codex-rt", "an older ownership.json is read")
clear()
let resumed = SessionStore.ask(codex, room: oldRoom, prompt: "old\n\nmore\n[MODE3 SPEECH]\nspeak", images: [], timeout: 30, token: DebateCancellation(), web: false,
                           speaker: "Codex", invoke: { text, images, call in
    return hubAsk(codex, prompt: text, timeout: 30, images: images, session: call, run: run("codexsession", sid: oldSession, turn: ""))
}, note: { _ in })
expect((try? resumed.get()) == "codex session answer", "a resumed Codex session answers")
let codexArgs = read("args").split(separator: "\n").map(String.init)
expect(read("cwd").trimmingCharacters(in: .newlines).hasSuffix("/" + oldID.uuidString), "the old record's session runs in its own folder")
expect(codexArgs.contains("resume") && codexArgs.contains(oldSession) && !read("stdin").contains("old"), "Codex resumes with exec resume <id> and only what is new: \(codexArgs)")
// The same session in an answer the user watches: app-server's thread/resume with the saved id, only what is new.
clear()
let watched = SessionStore.ask(codex, room: oldRoom, prompt: "old\n\nmore\n\nnewest\n[MODE3 SPEECH]\nspeak", images: [], timeout: 30, token: DebateCancellation(), web: false,
                           speaker: "Codex", invoke: { text, images, call in
    return hubAsk(codex, prompt: text, timeout: 30, images: images, session: call, run: run("appserver")) { _ in }
}, note: { _ in })
let resumedText = ((sent("turn/start")?["input"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
expect((try? watched.get()) == "second" && sent("thread/resume")?["threadId"] as? String == oldSession && sent("thread/start") == nil
       && resumedText.contains("newest") && !resumedText.contains("old"), "app-server resumes the saved thread with only what is new: \(rpc())")
expect(sessions.pinnedAccount(.codex, room: oldRoom) == "codex-rt", "the resumed session stays the room's")
// A stopped answer is not retried and marks the session for a rebuild.
clear()
let stop = DebateCancellation()
var calls = 0
_ = SessionStore.ask(claude, room: room, prompt: "source\n\nnew part\n\nmore\n[SOLO TURN]\nanswer", images: [], timeout: 30, token: stop, web: false, speaker: "Claude",
                 invoke: { text, images, call in calls += 1; stop.cancel(); return hubAsk(claude, prompt: text, cancellation: stop, session: call, run: run("session")) }, note: { _ in })
expect(calls == 1 && records().last?["valid"] as? Bool == false, "a stopped session answer is not retried and the session is rebuilt next time")
// Fixed instructions (before the turn marker) go as the system prompt on every call, never in the text; the CLI's own
// compaction keeps the same session; changed fixed instructions start a new one.
do {
    let fixedRoom = UUID(), fixedSID = UUID().uuidString
    func fixedAsk(_ context: String, fixed: String = "FIXED RULES 9137", turnPart: String, mode: String = "session", provider: Account = claude) -> [String] {
        clear()
        let prompt = context + "\n[SOLO TURN]\n" + fixed + "\n" + NativeSessions.turnMarker + "\n" + turnPart
        _ = SessionStore.ask(provider, room: fixedRoom, prompt: prompt, images: [], timeout: 30, token: DebateCancellation(), web: false, speaker: "Claude",
                         invoke: { text, images, call in
            expect(!text.contains(fixed) && text.contains("[SOLO TURN]") && text.contains(turnPart), "the session text has the turn part, not the fixed one: \(text)")
            return hubAsk(provider, prompt: text, timeout: 30, images: images, session: call, run: run(mode, sid: fixedSID, turn: "f"))
        }, note: { _ in })
        return read("args").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
    func ledger() -> [[String: Any]] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: NativeSessions.directory(fixedRoom).appendingPathComponent("ownership.json")))) as? [[String: Any]] ?? []
    }
    let a1 = fixedAsk("chat", turnPart: "files A", mode: "sessioncompact")
    let started = a1.firstIndex(of: "--session-id").map { a1[$0 + 1] }
    expect(a1.firstIndex(of: "--append-system-prompt").map { a1[$0 + 1] } == "FIXED RULES 9137", "a new session gets the fixed part as its system prompt: \(a1)")
    expect(!read("stdin").contains("FIXED RULES") && !a1.contains { $0.contains("FIXED RULES") && $0 != "FIXED RULES 9137" }, "the fixed part is not in the message")
    expect(ledger().last?["valid"] as? Bool == true && (ledger().last?["system"] as? String)?.count == 64, "a compacted session stays valid and keeps its system digest: \(ledger())")
    let a2 = fixedAsk("chat\n\nmore", turnPart: "files B")
    expect(a2.firstIndex(of: "--resume").map { a2[$0 + 1] } == started && started != nil, "after compaction the same session id is resumed: \(a2)")
    expect(a2.firstIndex(of: "--append-system-prompt").map { a2[$0 + 1] } == "FIXED RULES 9137", "a resumed call passes the system prompt again")
    let a3 = fixedAsk("chat\n\nmore\n\nnext", fixed: "FIXED RULES 2", turnPart: "files C")
    expect(a3.contains("--session-id") && !a3.contains("--resume"), "changed fixed instructions start a new session: \(a3)")
    let c1 = fixedAsk("codex chat", fixed: "FIXED \"R\" /x", turnPart: "files", mode: "codexsession", provider: codex)
    let toml = "developer_instructions=\"FIXED \\\"R\\\" /x\""
    expect(c1.firstIndex(of: toml).map { c1[$0 - 1] == "-c" && $0 < c1.firstIndex(of: "exec")! } == true, "Codex gets the fixed part as developer_instructions: \(c1)")
}
// Steering: a fake Claude that speaks stream-json. Messages go in only while a tool runs; one it reads (replayed) is
// told once and belongs to the answer; one never written, or written but not read before the result, comes back from close().
try! #"""
import json, os, select, sys, time
mode, d = os.environ["FAKE_MODE"], os.environ["FAKE_DIR"]
fd = sys.stdin.fileno(); buf = b""; seen = []
def out(o): sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
def line(wait):
    global buf
    end = time.time() + wait
    while b"\n" not in buf:
        left = end - time.time()
        if left <= 0 or not select.select([fd], [], [], left)[0]: return None
        chunk = os.read(fd, 65536)
        if not chunk: return None
        buf += chunk
    raw, buf = buf.split(b"\n", 1)
    text = "".join(b.get("text", "") for b in json.loads(raw)["message"]["content"])
    seen.append(text); open(d + "/stdin", "w").write("\n".join(seen))
    return text
def eof(wait):
    end = time.time() + wait
    while time.time() < end:
        if select.select([fd], [], [], end - time.time())[0] and not os.read(fd, 65536): return True
    return False
def replay(t): out({"type": "user", "isReplay": True, "parent_tool_use_id": None, "message": {"role": "user", "content": [{"type": "text", "text": t}]}})
replay(line(5))
read = None
if mode in ("steer-tool", "steer-cutoff"):
    out({"type": "stream_event", "event": {"type": "content_block_start", "content_block": {"type": "tool_use", "name": "Bash"}}})
    out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {}}]}})
    if mode == "steer-tool": read = line(5)
    else: time.sleep(1)
    out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}]}})
    if read: replay(read)
elif mode == "steer-background":
    # Claude ends its turn while a background agent runs, then wakes when it ends and writes the real answer.
    out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "a1", "name": "Agent", "input": {"run_in_background": True, "description": "review"}}]}})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "k1"}]})
    out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "a1", "content": "launched"}]}})
    out({"type": "result", "is_error": False, "result": "agents running"})
    time.sleep(1)
    out({"type": "system", "subtype": "task_notification", "task_id": "k1", "tool_use_id": "a1", "status": "completed", "summary": "found 2"})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
    out({"type": "result", "is_error": False, "result": "final review", "origin": {"kind": "task-notification"}})
    sys.exit(0)
elif mode == "steer-batched":
    # As Claude Code 2.1.x writes it: the wake-up results come only after the input closed, together, after the tasks'
    # events (an empty one first, a short note last).
    out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "a1", "name": "Agent", "input": {"run_in_background": True}}, {"type": "tool_use", "id": "a2", "name": "Bash", "input": {"run_in_background": True}}]}})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "k1"}, {"task_id": "k2"}]})
    out({"type": "system", "subtype": "task_started", "task_id": "k1", "tool_use_id": "a1", "is_backgrounded": True})
    out({"type": "system", "subtype": "task_started", "task_id": "k2", "tool_use_id": "a2", "is_backgrounded": True})
    out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "a1"}, {"type": "tool_result", "tool_use_id": "a2"}]}})
    out({"type": "result", "is_error": False, "result": "Waiting for the two background studies to finish."})
    if not eof(10): out({"type": "result", "is_error": False, "result": "the input stayed open"}); sys.exit(0)
    out({"type": "system", "subtype": "task_notification", "task_id": "k1", "tool_use_id": "a1", "status": "completed"})
    out({"type": "system", "subtype": "task_updated", "task_id": "k2", "patch": {"status": "completed"}})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
    for r in ["", "Waiting for both studies to send their completion notices.", "Both studies are done: the full summary of what they found.", "Timer ended."]:
        out({"type": "result", "is_error": False, "result": r})
    sys.exit(0)
elif mode == "steer-answer-first":
    # Claude does the work itself and writes the whole answer while background wait commands still run; their end
    # wakes it only for a short note about them.
    out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "b1", "name": "Bash", "input": {"run_in_background": True}}]}})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "k1"}]})
    out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "b1"}]}})
    out({"type": "result", "is_error": False, "result": "The research is done: games use one head template, sliders store numbers, and here is how it fits our app."})
    time.sleep(1)
    out({"type": "system", "subtype": "task_notification", "task_id": "k1", "tool_use_id": "b1", "status": "stopped"})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
    out({"type": "result", "is_error": False, "result": "The wait command stopped."})
    sys.exit(0)
elif mode == "steer-agent-unread":
    # No background_tasks_changed at all. A message written while a tool runs is read only on the wake-up after the
    # first result: the running agent must not be stopped, and the message is told once.
    out({"type": "stream_event", "event": {"type": "content_block_start", "content_block": {"type": "tool_use", "name": "Bash"}}})
    out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {}}, {"type": "tool_use", "id": "a1", "name": "Agent", "input": {"run_in_background": True}}]}})
    read = line(5)
    out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}, {"type": "tool_result", "tool_use_id": "a1"}]}})
    out({"type": "result", "is_error": False, "result": "agent running"})
    time.sleep(1)
    if read: replay(read)
    out({"type": "system", "subtype": "task_notification", "task_id": "k1", "tool_use_id": "a1", "status": "completed"})
    out({"type": "result", "is_error": False, "result": "final with " + str(read)})
    sys.exit(0)
else:
    out({"type": "stream_event", "event": {"type": "message_start"}})
    out({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "wri"}}})
    time.sleep(1)
out({"type": "result", "is_error": False, "result": "first" + (" read: " + read if read else "")})
late = line(30)   # the input closes after the result; a message still written here would be a second answer
if late: replay(late); out({"type": "result", "is_error": False, "result": "second"})
"""#.write(to: fake.appendingPathComponent("steer.py"), atomically: true, encoding: .utf8)
func steered(_ mode: String, offerOn: @escaping (AnswerProgress) -> Bool) -> (String?, [String], [String], TimeInterval) {
    clear()
    let channel = SteerChannel()
    var reads: [String] = []
    let lock = NSLock()
    channel.onRead = { text in lock.lock(); reads.append(text); lock.unlock() }
    expect(!channel.live && !channel.offer("too early"), "nothing is taken before a call runs")
    var conditions = run(mode); conditions.steering = channel
    var offered = false
    let started = Date()
    let result = hubAsk(claude, prompt: "first prompt", timeout: 20, run: conditions, progress: { update in
        if !offered && offerOn(update) { offered = true; expect(channel.live && channel.offer("change course"), "a running call takes a message") }
    })
    let took = Date().timeIntervalSince(started)
    let left = channel.close()
    expect(!channel.offer("after"), "a closed channel takes nothing")
    lock.lock(); defer { lock.unlock() }
    return (try? result.get(), reads, left, took)
}
func isTool(_ update: AnswerProgress) -> Bool { if case .activity = update { return true }; return false }
func isText(_ update: AnswerProgress) -> Bool { if case .text = update { return true }; return false }
var (answer, reads, left, took) = steered("steer-tool", offerOn: isTool)
let steerArgs = read("args").split(separator: "\n").map(String.init)
expect(steerArgs.contains("--replay-user-messages") && steerArgs.contains("--input-format") && !steerArgs.contains("first prompt"),
       "steering keeps the input open as stream-json and asks for replays: \(steerArgs)")
expect(answer == "first read: change course" && reads == ["change course"] && left.isEmpty, "a message written while a tool runs is read into the answer, once: \(String(describing: answer)) \(reads) \(left)")
(answer, reads, left, took) = steered("steer-late", offerOn: isText)
expect(answer == "first" && reads.isEmpty && left == ["change course"] && !read("stdin").contains("change course"),
       "a message offered while the AI writes is not written; it comes back: \(String(describing: answer)) \(left)")
expect(took < 10, "after the result the input closes and the call ends")
(answer, reads, left, took) = steered("steer-cutoff", offerOn: isTool)
expect(answer == "first" && reads.isEmpty && left == ["change course"] && took < 10,
       "a message written but not read before the result ends the call (no second answer) and comes back: \(String(describing: answer)) \(left) \(took)")
(answer, reads, left, took) = steered("steer-background", offerOn: { _ in false })
expect(answer == "final review" && left.isEmpty,
       "with a background agent running at the first result, the answer is the result written after it ends: \(String(describing: answer))")
(answer, reads, left, took) = steered("steer-batched", offerOn: { _ in false })
expect(answer == "Both studies are done: the full summary of what they found.\n\nTimer ended." && left.isEmpty,
       "wake-up results that come together at the end: the summary (longest after the first) and the last note: \(String(describing: answer))")
(answer, reads, left, took) = steered("steer-answer-first", offerOn: { _ in false })
expect(answer == "The research is done: games use one head template, sliders store numbers, and here is how it fits our app.\n\nThe wait command stopped." && left.isEmpty,
       "a whole answer written before a wait command ended is kept, not replaced by the note about it: \(String(describing: answer))")
(answer, reads, left, took) = steered("steer-agent-unread", offerOn: isTool)
expect(answer == "final with change course" && reads == ["change course"] && left.isEmpty,
       "without background_tasks_changed a background agent still counts (not cut off), and a message read on its wake-up is told once: \(String(describing: answer)) \(reads) \(left)")

// Permission questions: a fake Claude that asks as Claude Code 2.1.300 does (`--permission-prompt-tool stdio`): the
// handshake first, then a can_use_tool control request per question; it waits for each control response.
try! #"""
import json, os, sys
d = os.environ["FAKE_DIR"]; got = []
def out(o): sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
def read():
    line = sys.stdin.readline()
    return json.loads(line) if line else None
first = read(); got.append(first["type"] + ":" + first.get("request", {}).get("subtype", ""))
out({"type": "control_response", "response": {"subtype": "success", "request_id": first["request_id"], "response": {}}})
message = read(); got.append(message["type"])
def ask(n, tool, inp, rules):
    out({"type": "control_request", "request_id": "r%d" % n, "request": {"subtype": "can_use_tool", "tool_name": tool, "input": inp, "description": "why " + tool,
         "permission_suggestions": [{"type": "addRules", "rules": rules, "behavior": "allow", "destination": "localSettings"},
                                    {"type": "addDirectories", "directories": ["/tmp"], "destination": "session"}]}})
    reply = read()
    r = reply["response"]
    got.append("%s:%s:%s" % (r["request_id"], r["response"]["behavior"], r["response"].get("message", json.dumps(r["response"].get("updatedInput")))))
out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "touch x"}}]}})
ask(1, "Bash", {"command": "touch x"}, [{"toolName": "Bash", "ruleContent": "touch x"}, {"toolName": "Bash"}])
ask(2, "SandboxNetworkAccess", {"host": "pypi.org"}, [{"toolName": "WebFetch", "ruleContent": "domain:pypi.org"}])
out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "t1"}]}})
open(d + "/stdin", "w").write("\n".join(got))
out({"type": "result", "is_error": False, "result": "asked twice"})
"""#.write(to: fake.appendingPathComponent("ask.py"), atomically: true, encoding: .utf8)
do {
    clear()
    var asked: [String] = []
    var calls: Set<String> = []
    var suggested: [[String]] = []
    let lock = NSLock()
    var conditions = run("ask")
    func mode(_ name: String) -> RunConditions.Folders {
        RunConditions.Folders(directory: fake, arguments: { args, dir, _ in
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)   // the run folder Workspace would make
            return args + ["--permission-mode", name]
        }, read: { _, _, _ in ("", []) })
    }
    conditions.folders = mode("dontAsk")
    conditions.permission = { question in
        lock.lock(); asked.append(question.tool + ":" + (question.summary ?? "") + ":\(question.over())"); calls.insert(question.call)
        suggested.append(question.suggestions); lock.unlock()
        return question.tool == "Bash" ? .allow : .deny("no network")
    }
    let result = hubAsk(claude, prompt: "work", timeout: 20, run: conditions, progress: { _ in })
    let args = read("args").split(separator: "\n").map(String.init)
    expect((try? result.get()) == "asked twice", "a call that asks still gives its answer: \(result)")
    expect(args.contains("manual") && !args.contains("dontAsk") && args.contains("--permission-prompt-tool") && args.contains("stdio")
           && args.contains("--input-format") && !args.contains("--replay-user-messages") && !args.contains("work"),
           "with a permission handler dontAsk becomes manual and the questions come on the open input: \(args)")
    let lines = read("stdin").split(separator: "\n").map(String.init)
    expect(lines.first == "control_request:initialize" && lines.dropFirst().first == "user",
           "the handshake goes before the first message: \(lines)")
    expect(lines.contains("r1:allow:{\"command\": \"touch x\"}") && lines.contains("r2:deny:no network"),
           "each question gets the caller's verdict (allow keeps the input, deny says why): \(lines)")
    lock.lock()
    expect(asked == ["Bash:why Bash:false", "SandboxNetworkAccess:why SandboxNetworkAccess:false"], "the caller sees each question while the answer runs: \(asked)")
    expect(calls.count == 1 && calls.first?.isEmpty == false, "one call's questions share one call id: \(calls)")
    // Claude's suggested rules as rule strings: only addRules with a tool and its content (a bare "Bash" is every command).
    expect(suggested == [["Bash(touch x)"], ["WebFetch(domain:pypi.org)"]], "each question carries Claude's own rules: \(suggested)")
    lock.unlock()
    // Background work still running at the first result can ask too: the input stays open for that answer and closes
    // once the work ended (so Claude is not kept waiting for input). Each call has its own id for its card limit.
    try! #"""
    import json, os, sys
    d = os.environ["FAKE_DIR"]; got = []
    def out(o): sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
    def read():
        line = sys.stdin.readline()
        return json.loads(line) if line else None
    first = read()
    out({"type": "control_response", "response": {"subtype": "success", "request_id": first["request_id"], "response": {}}})
    read()
    out({"type": "assistant", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_use", "id": "b1", "name": "Bash", "input": {"command": "pip install x", "run_in_background": True}}]}})
    out({"type": "user", "parent_tool_use_id": None, "message": {"content": [{"type": "tool_result", "tool_use_id": "b1"}]}})
    out({"type": "system", "subtype": "task_started", "task_id": "k1", "tool_use_id": "b1"})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "k1"}]})
    if os.environ["FAKE_MODE"] == "bgask2":
        # A second task this app did not see start (no run_in_background, no task_started): Claude still lists it.
        out({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "k1"}, {"task_id": "k2"}]})
        out({"type": "result", "is_error": False, "result": "started"})
        # As 2.1.300 does (tools/probes/claude_background.py): each end is task_updated, task_notification, the shorter
        # list, then a wake-up turn that can ask; closing the input at the first wake-up's result fails the last question.
        out({"type": "system", "subtype": "task_updated", "task_id": "k1", "patch": {"status": "completed"}})
        out({"type": "system", "subtype": "task_notification", "task_id": "k1", "tool_use_id": "b1", "status": "completed"})
        out({"type": "system", "subtype": "background_tasks_changed", "tasks": [{"task_id": "k2"}]})
        out({"type": "system", "subtype": "init"})
        out({"type": "control_request", "request_id": "wake1", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "echo short"}}})
        reply = read()
        got.append("wake1:" + (reply["response"]["response"]["behavior"] if reply else "closed"))
        out({"type": "result", "is_error": False, "result": "one done"})
        out({"type": "system", "subtype": "task_updated", "task_id": "k2", "patch": {"status": "completed"}})
        out({"type": "system", "subtype": "task_notification", "task_id": "k2", "status": "completed"})
        out({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
        out({"type": "system", "subtype": "init"})
        out({"type": "control_request", "request_id": "wake2", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "echo woke"}}})
        reply = read()
        got.append("wake2:" + (reply["response"]["response"]["behavior"] if reply else "closed"))
        out({"type": "result", "is_error": False, "result": "both done"})
        got.append("eof" if read() is None else "open")
        open(d + "/stdin", "w").write("\n".join(got)); sys.exit(0)
    out({"type": "result", "is_error": False, "result": "started"})
    out({"type": "control_request", "request_id": "bg", "request": {"subtype": "can_use_tool", "tool_name": "SandboxNetworkAccess", "input": {"host": "pypi.org"}}})
    reply = read()
    got.append("bg:" + (reply["response"]["response"]["behavior"] if reply else "closed"))
    out({"type": "system", "subtype": "task_notification", "task_id": "k1", "tool_use_id": "b1", "status": "completed"})
    out({"type": "system", "subtype": "background_tasks_changed", "tasks": []})
    # The wake-up turn (measured with 2.1.300: the input still open, it asks again), then its result closes the input.
    out({"type": "control_request", "request_id": "wake", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "echo woke"}}})
    reply = read()
    got.append("wake:" + (reply["response"]["response"]["behavior"] if reply else "closed"))
    out({"type": "result", "is_error": False, "result": "installed and done"})
    got.append("eof" if read() is None else "open")
    open(d + "/stdin", "w").write("\n".join(got))
    """#.write(to: fake.appendingPathComponent("askbg.py"), atomically: true, encoding: .utf8)
    var background = run("bgask")
    background.folders = mode("dontAsk")
    background.permission = { question in lock.lock(); asked.append(question.tool + "@" + question.call); lock.unlock(); return .allow }
    lock.lock(); asked = []; lock.unlock()
    _ = hubAsk(claude, prompt: "work", timeout: 20, run: background, progress: { _ in })
    expect(read("stdin").split(separator: "\n").map(String.init) == ["bg:allow", "wake:allow", "eof"],
           "a question from background work after the first result is answered, so is one from the wake-up after it, and the input closes at the wake-up's result: \(read("stdin"))")
    lock.lock()
    let id = asked.first.map { String($0.dropFirst("SandboxNetworkAccess@".count)) } ?? ""
    expect(asked.count == 2 && asked[0].hasPrefix("SandboxNetworkAccess@") && !id.isEmpty && !calls.contains(id),
           "the background question reaches the caller, with this call's own id: \(asked)")
    lock.unlock()
    // Two tasks, one this app did not see start: the input stays open until Claude's own list is empty.
    var twoTasks = run("bgask2")
    twoTasks.folders = mode("dontAsk")
    twoTasks.permission = background.permission
    _ = hubAsk(claude, prompt: "work", timeout: 20, run: twoTasks, progress: { _ in })
    expect(read("stdin").split(separator: "\n").map(String.init) == ["wake1:allow", "wake2:allow", "eof"],
           "a wake-up while Claude still lists a task does not close the input; the last one's question is answered: \(read("stdin"))")
    // The user's own MCP servers go in a 0600 claude-mcp-<id>.json (Workspace): removed when the call ends.
    let mcpFile = fake.appendingPathComponent("claude-mcp-test.json").path
    conditions.folders = RunConditions.Folders(directory: fake, arguments: { args, dir, _ in
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fm.createFile(atPath: mcpFile, contents: Data("{\"token\": \"x\"}".utf8), attributes: [.posixPermissions: 0o600])
        var args = args
        if let i = args.firstIndex(of: "--mcp-config") { args[i + 1] = mcpFile } else { args += ["--mcp-config", mcpFile] }
        return args + ["--permission-mode", "dontAsk"]
    }, read: { _, _, _ in ("", []) })
    _ = hubAsk(claude, prompt: "work", timeout: 5, run: conditions, progress: { _ in })
    expect(read("args").contains(mcpFile) && !fm.fileExists(atPath: mcpFile), "a personal MCP file is gone when the call ends")
    // Its own mode (full access: bypassPermissions) is kept, and without progress nothing is asked.
    conditions.folders = mode("bypassPermissions")
    _ = hubAsk(claude, prompt: "work", timeout: 5, run: conditions, progress: { _ in })
    let bypass = read("args").split(separator: "\n").map(String.init)
    expect(bypass.contains("bypassPermissions") && !bypass.contains("manual") && !bypass.contains("--permission-prompt-tool"), "full access keeps its mode: \(bypass)")
}

// Token counts from the CLIs' own logs (TokenLedger), everything in the test home: a Claude message counts once with
// each field at its highest (a later line that grew adds only the rise, to the hour of its first line); one seen in
// another file is not counted again; a Codex session counts up to its highest total once, wherever it is (moved to the
// archive, compressed as .zst, copied); reasoning is a part of output; a deleted log keeps its sums; the older format's
// deleted logs stay as day sums and their archived copy adds only what came after; tool folders no account uses are
// outside the app; Gemini's shared log has no account; app calls without a log are recorded from the CLI's reply.
let tokHome = home + "/tokens"
let tokClaude = Account(id: "tok-claude", provider: .claude, name: "C", dir: tokHome + "/claude-a")
let tokCodex = Account(id: "tok-codex", provider: .codex, name: "X", dir: tokHome + "/codex-a")
func tokWrite(_ path: String, _ lines: [String], append: Bool = false) {
    try! fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    let text = lines.map { $0 + "\n" }.joined()
    if append, let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try! h.close() }
    else { try! text.write(toFile: path, atomically: true, encoding: .utf8) }
}
func tokHour(_ iso: String) -> Date { let d = ISO8601DateFormatter().date(from: iso)!; return Date(timeIntervalSince1970: floor(d.timeIntervalSince1970 / 3600) * 3600) }
func tokSum(_ r: TokenReport, _ keep: (TokenEntry) -> Bool) -> TokenCounts { r.entries.filter(keep).reduce(TokenCounts()) { $0 + $1.counts } }
func tokClaudeLine(_ id: String, _ at: String, out: Int, model: String = "claude-test") -> String {
    #"{"type":"assistant","timestamp":"\#(at)","sessionId":"sess-c","cwd":"/work/app","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":100,"output_tokens":\#(out)}}}"#
}
func tokCodexLine(_ at: String, input: Int, cached: Int, out: Int) -> String {
    #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(out)}}}}"#
}
let tokA = "2026-03-10T12:00:00Z", tokA2 = "2026-03-10T23:59:30Z", tokB = "2026-03-11T12:00:00Z"
let claudeLog = tokHome + "/claude-a/projects/p/s.jsonl"
tokWrite(claudeLog, [tokClaudeLine("m1", tokA, out: 5), tokClaudeLine("m1", tokA, out: 5),
                     #"{"type":"user","timestamp":"\#(tokA)","message":{"content":"usage"}}"#, tokClaudeLine("m2", tokB, out: 7)])
tokWrite(tokHome + "/codex-a/sessions/2026/03/10/r.jsonl", [tokCodexLine(tokA, input: 100, cached: 60, out: 3),
                                                           tokCodexLine(tokB, input: 250, cached: 160, out: 8)])
tokWrite(tokHome + "/.claude/projects/q/o.jsonl", [tokClaudeLine("o1", tokA, out: 4)])
var tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
let isC: (TokenEntry) -> Bool = { $0.accountID == "tok-claude" }, isX: (TokenEntry) -> Bool = { $0.accountID == "tok-codex" }
expect(tokSum(tokens) { isC($0) && $0.start == tokHour(tokA) } == TokenCounts(input: 2, cacheWrite: 10, cacheRead: 100, output: 5)
       && tokSum(tokens) { isC($0) && $0.start == tokHour(tokB) }.output == 7, "a Claude message split over lines counts once, by its hour: \(tokens.entries.filter(isC))")
let tokC1 = tokens.entries.first { isC($0) }!
expect(tokC1.model == "claude-test" && tokC1.session == "sess-c" && tokC1.project == "/work/app" && tokC1.hourly && tokC1.source == .log,
       "a Claude sum keeps its model, session and working folder: \(tokC1)")
expect(tokSum(tokens) { isX($0) && $0.start == tokHour(tokA) } == TokenCounts(input: 40, cacheRead: 60, output: 3)
       && tokSum(tokens) { isX($0) && $0.start == tokHour(tokB) } == TokenCounts(input: 50, cacheRead: 100, output: 5),
       "a Codex running total is split by the hour of each rise, cached input taken out: \(tokens.entries.filter(isX))")
expect(Set(tokens.entries.filter { $0.accountID == nil }.map(\.folder)) == [tokHome + "/.claude"] && tokSum(tokens) { $0.accountID == nil }.output == 4,
       "a tool folder no account uses is outside the app: \(tokens.entries.map(\.folder))")
expect(tokens.folders.first { $0.folder == tokHome + "/.codex" }?.exists == false && tokens.folders.first { $0.accountID == "tok-claude" }?.files == 1,
       "each folder says whether it is there and how many logs it has: \(tokens.folders)")
// A later line of the same message with more output (it streamed), past midnight: only the rise, to the first line's hour.
tokWrite(claudeLog, [tokClaudeLine("m2", tokB, out: 7), tokClaudeLine("m3", tokB, out: 1), tokClaudeLine("m1", tokA2, out: 9)], append: true)
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens) { isC($0) && $0.start == tokHour(tokB) }.output == 8 && tokSum(tokens) { isC($0) && $0.start == tokHour(tokA) }.output == 9
       && tokSum(tokens, isC).cacheRead == 300, "a grown message adds only the rise, in its first hour; a repeated one counts once: \(tokens.entries.filter(isC))")
expect(fm.fileExists(atPath: AccountStore.supportDir + "/token-usage.json"), "what was read is kept in the support folder")
// The same message in another file (a copied or forked session) is not counted again.
tokWrite(tokHome + "/claude-a/projects/copy/s2.jsonl", [tokClaudeLine("m2", tokB, out: 7), tokClaudeLine("m4", tokB, out: 2)])
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens, isC).output == 19, "a message already counted in another file is not counted again: \(tokSum(tokens, isC))")
// A deleted log (Claude Code removes them after 30 days) keeps its sums; when it comes back it is not counted twice.
try! fm.moveItem(atPath: claudeLog, toPath: claudeLog + ".bak")
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens, isC).output == 19 && tokens.folders.first { $0.accountID == "tok-claude" }?.deleted == 1, "a deleted log keeps its sums")
try! fm.moveItem(atPath: claudeLog + ".bak", toPath: claudeLog)
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens, isC).output == 19, "a log that comes back is not counted twice")
// A file rewritten shorter is read again from the start, without counting what it had twice.
tokWrite(claudeLog, [tokClaudeLine("m1", tokA, out: 9)])
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens, isC).output == 11, "a rewritten log counts what it has now: \(tokSum(tokens, isC))")
// Codex: a session moved to the archive and compressed (.zst) adds only what came after; a copy adds nothing.
let tokZst = Data(base64Encoded: "KLUv/WSnkKUfADaxgx1QdQ4MpdphHPJ2+5hQOvZmelrmpqQka0rZXTWi15EAjABmABTVmKTJ8iKUw5okruld3mW9S3BRHJLJlXnXRC0SU2W5AJ0OW7zMS2Qeg1owiFXUFU2SQ6ooFmAQqqIMIhWFGWAWLMAUjN0fRYqNhsAbjEiQrzmBY2zBdypG2BjEGBLjQIwRURJNRGEBFl1vkpgoybKexSD2KJqLBZihNag1KLHQUKBN0NmSQYwyiS7rTaSLcQLq/C67UXnTqdvcRG2I/tv+61qbkxv3dRMR0WGOSXqeRHpgnqc9DorxaDaRpHoX6rEoEwvkyVCNZ8JQleKJLCRLBXre43oa1NOeN0kEBrEDxK4puizJsiIJVbGA9SaTd0mJZ00UxXpVp4MJxyRNlBW9igX0slCdYLzHIlqwQGsIMeuyUKbniCxLQhJdAdlu2W0qamYjf3PVb84TnXL38+7iq27uY+Pm/LndpXPvZc7cd8VOVkRs7d/tvi61HblXX9nzkRu/Ort3zc762+qYqejbtr/dER1rY/P7ZupyuqPLptzv3tjtty7j7672pzImtmzuNYBOp9PJdYns/86ulXnf6aI+dlvHT3Vf193OiMuq2PmOmU2X391dOu5O5Ma7r7qJj7st+x+VHRMdNteoysi/mK2ImoiYrqHb33R16L3Nv9uqnNmI3xruozeHvfzbqJzZir/ttx/d1W2BTagxWJuIiKQgKUhpGQMBW5CRJqUOIhgUBEEQgoQAQQgQhCAhSAgSgj9BCMAFROAH1l3pgUDvBwmFQS17Kcsel8yXjAfZeCS64eeVXkbyySiMSZdNlkGaoS5LIoNWtiZTSXaVTClWtUxSBvFkt6Ll3XE1ZFZk0svSZKHKrGIpxtaMqWMqxyrGlMeqOYbSyq7FIsaspUzlyVwiqyRTTrZORk1mucnwFcnykA2DFrsUYxFrLXZpMVnF1sSijK2KUcFWcgyJxoAeWxKDqDLLE1NBbK2YWswSDGVM8li6GNSYtdhKsaVi6mIrLUY1YZTHosdIx6TFRIwtFVMXWxajFKs2thwDPTYdE1ExkzOmSuyymKKYO7G3N8a8xLzFrMRCbozFxagQWyqmLLY0VhkLPTY5Bl0sNaZS7KqYsthqMZXAUP0xSzHQY9MxkWJSxpTFVospxajBVsdIjqWLRcmYtSazFJsco4aYyBuz190w0mHTYZFgU8IoMZh9MZgCmBrYtbKY+oT4tJTPrJ9RRc/Dmc8QoTDifwBMHyDzfcDsV0xLGUD7/KQzo5yX71kP86l6/v7n5tuJzAeA9SGneBaTJcmjP0sEepmOTjqPTveOrlcNJfd1KF/pAV4AViFPaDSlKg1NfRVfujw1")!
let tokSession = "rollout-2026-03-10T12-00-00-01a13269-6157-70e2-adf8-ff13aa96615b"
let tokPlain = tokHome + "/codex-a/sessions/2026/03/10/" + tokSession + ".jsonl"
tokWrite(tokPlain, [#"{"timestamp":"\#(tokA)","type":"session_meta","payload":{"id":"01a13269-6157-70e2-adf8-ff13aa96615b","cwd":"/work/proj","originator":"codex_exec"}}"#,
                    #"{"timestamp":"\#(tokA)","type":"turn_context","payload":{"model":"gpt-test"}}"#,
                    #"{"timestamp":"\#(tokA)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":3,"reasoning_output_tokens":1}}}}"#])
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
let isS: (TokenEntry) -> Bool = { $0.session == "01a13269-6157-70e2-adf8-ff13aa96615b" }
expect(tokSum(tokens, isS) == TokenCounts(input: 40, cacheRead: 60, output: 3, reasoning: 1) && tokens.entries.first(where: isS)?.model == "gpt-test"
       && tokens.entries.first(where: isS)?.project == "/work/proj", "a Codex session keeps its model, folder and reasoning (part of output): \(tokens.entries.filter(isS))")
try! fm.removeItem(atPath: tokPlain)
try! fm.createDirectory(atPath: tokHome + "/codex-a/archived_sessions", withIntermediateDirectories: true)
try! tokZst.write(to: URL(fileURLWithPath: tokHome + "/codex-a/archived_sessions/" + tokSession + ".jsonl.zst"))
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens, isS) == TokenCounts(input: 50, cacheRead: 70, output: 4, reasoning: 2)
       && tokSum(tokens) { isS($0) && $0.start == tokHour(tokB) } == TokenCounts(input: 10, cacheRead: 10, output: 1, reasoning: 1),
       "the archived .zst copy of a session adds only what came after: \(tokens.entries.filter(isS))")
try! tokZst.write(to: URL(fileURLWithPath: tokHome + "/codex-a/archived_sessions/copy-" + tokSession + ".jsonl.zst"))
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokSum(tokens, isS).total == 124 && tokens.folders.first { $0.accountID == "tok-codex" }?.compressed == 2, "a copy of a session adds nothing")
try! Data("not zstd".utf8).write(to: URL(fileURLWithPath: tokHome + "/codex-a/archived_sessions/rollout-broken.jsonl.zst"))
tokens = TokenLedger.read([tokClaude, tokCodex], toolHome: tokHome)
expect(tokens.folders.first { $0.accountID == "tok-codex" }?.failed == 1 && tokSum(tokens, isS).total == 124, "a broken .zst is counted as unreadable, nothing else changes")
// Gemini (agy) steps: its one folder has no account in it; outside the app split by the program that wrote the logs.
let tokGemini = Account(id: "tok-gemini", provider: .gemini, name: "G")
tokWrite(tokHome + "/.gemini/antigravity-cli/brain/b1/.system_generated/logs/transcript.jsonl", [
    #"{"step_index":0,"type":"USER_INPUT","created_at":"\#(tokA)","content":"output_tokens"}"#,
    #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"\#(tokA)","model":"gemini-test","input_tokens":300,"cache_read_tokens":0,"output_tokens":20}"#,
    #"{"step_index":3,"type":"PLANNER_RESPONSE","created_at":"\#(tokA)","input_tokens":40,"cache_read_tokens":300,"output_tokens":6}"#])
tokWrite(tokHome + "/.codex/sessions/2026/03/10/d.jsonl", [
    #"{"timestamp":"\#(tokA)","type":"session_meta","payload":{"originator":"Codex Desktop"}}"#, tokCodexLine(tokA, input: 10, cached: 0, out: 1)])
tokWrite(tokHome + "/.codex/sessions/2026/03/10/t.jsonl", [
    #"{"timestamp":"\#(tokA)","type":"session_meta","payload":{"originator":"codex_cli_rs"}}"#, tokCodexLine(tokA, input: 20, cached: 0, out: 2)])
tokens = TokenLedger.read([tokClaude, tokCodex, tokGemini], toolHome: tokHome)
let tokG = tokens.entries.filter { $0.provider == .gemini }
expect(tokG.reduce(TokenCounts()) { $0 + $1.counts } == TokenCounts(input: 340, cacheRead: 300, output: 26) && tokG.allSatisfy { $0.accountID == nil && $0.session == "b1" },
       "Gemini's model steps are counted with no account (its log has none): \(tokG)")
let tokOut = tokens.entries.filter { $0.accountID == nil && $0.provider == .codex }
expect(tokOut.first { $0.origin == .desktop }?.counts.output == 1 && tokOut.first { $0.origin == .terminal }?.counts.output == 2,
       "outside the app, the desktop app and Terminal are told apart: \(tokOut.map { ($0.origin, $0.counts) })")
// App calls that leave no log: the CLI's own usage, what the call was for; the same call written twice counts once.
let tokResult = #"{"type":"result","session_id":"call-1","is_error":false,"result":"ok","usage":{"input_tokens":5,"cache_creation_input_tokens":7,"cache_read_input_tokens":11,"output_tokens":13},"modelUsage":{"claude-haiku":{}}}"#
TokenLedger.recordApp(tokClaude, output: tokResult, model: nil, kind: "routing", folder: home + "/.ai-illuminati/chat")
TokenLedger.recordApp(tokClaude, output: tokResult, model: nil, kind: "routing", folder: home + "/.ai-illuminati/chat")
TokenLedger.recordApp(tokCodex, output: #"{"type":"thread.started","thread_id":"t-1"}"# + "\n" + #"{"type":"turn.completed","usage":{"input_tokens":30,"cached_input_tokens":10,"output_tokens":4,"reasoning_output_tokens":2}}"#,
                      model: "gpt-test", kind: "meeting", folder: nil)
TokenLedger.recordApp(tokCodex, output: "plain text, no usage", model: nil, kind: "chat", folder: nil)
tokens = TokenLedger.read([tokClaude, tokCodex, tokGemini], toolHome: tokHome)
let tokApp = tokens.entries.filter { $0.source == .app }
expect(tokApp.count == 2 && tokApp.first { $0.kind == "routing" }?.counts == TokenCounts(input: 5, cacheWrite: 7, cacheRead: 11, output: 13)
       && tokApp.first { $0.kind == "routing" }?.model == "claude-haiku" && tokApp.first { $0.kind == "routing" }?.accountID == "tok-claude"
       && tokApp.first { $0.kind == "meeting" }?.counts == TokenCounts(input: 20, cacheRead: 10, output: 4, reasoning: 2),
       "app calls without a log are counted once, with what they were for: \(tokApp)")
// The older format (version 2, daily sums): read again, but its deleted logs stay as day sums (nothing else known), and
// a Codex session among them that is now in the archive adds only what came after its last total.
let tokHome2 = home + "/tokens2"
let tokCodex2 = Account(id: "tok-codex2", provider: .codex, name: "X2", dir: tokHome2 + "/codex-b")
let tokCache = AccountStore.supportDir + "/token-usage.json"
let tokOld: [String: Any] = ["version": 2, "files": [
    tokHome2 + "/codex-b/sessions/2026/03/10/" + tokSession + ".jsonl": ["size": 10, "offset": 10, "gone": true, "last": [100, 60, 0, 3],
        "days": ["2026-03-10": ["input": 40, "cacheWrite": 0, "cacheRead": 60, "output": 3]]],
    tokHome2 + "/codex-b/sessions/2026/01/05/rollout-old.jsonl": ["size": 10, "offset": 10, "gone": true,
        "days": ["2026-01-05": ["input": 1, "cacheWrite": 0, "cacheRead": 0, "output": 50]]],
    tokHome2 + "/codex-b/sessions/2026/03/10/live.jsonl": ["size": 1, "offset": 1, "days": ["2026-03-10": ["input": 999, "cacheWrite": 0, "cacheRead": 0, "output": 999]]]]]
try! JSONSerialization.data(withJSONObject: tokOld).write(to: URL(fileURLWithPath: tokCache))
tokWrite(tokHome2 + "/codex-b/sessions/2026/03/10/live.jsonl", [tokCodexLine(tokA, input: 10, cached: 0, out: 1)])
try! fm.createDirectory(atPath: tokHome2 + "/codex-b/archived_sessions", withIntermediateDirectories: true)
try! tokZst.write(to: URL(fileURLWithPath: tokHome2 + "/codex-b/archived_sessions/" + tokSession + ".jsonl.zst"))
tokens = TokenLedger.read([tokCodex2], toolHome: tokHome2)
let tokLegacy = tokens.entries.filter { $0.source == .legacy }
expect(tokLegacy.count == 2 && tokLegacy.allSatisfy { !$0.hourly && $0.model == nil } && tokLegacy.reduce(0) { $0 + $1.counts.output } == 53,
       "the older format's deleted logs stay as day sums: \(tokLegacy)")
expect(tokSum(tokens, isS) == TokenCounts(input: 10, cacheRead: 10, output: 1, reasoning: 1) && tokSum(tokens) { $0.source == .log && !isS($0) }.output == 1
       && tokens.folders[0].legacy == 2, "an archived copy of an old-format session adds only what came after; a live log is read again, once: \(tokens.entries)")
// Folders: a Git worktree goes with its repository.
try! fm.createDirectory(atPath: home + "/repo/.git/worktrees/wt", withIntermediateDirectories: true)
try! fm.createDirectory(atPath: home + "/wt/sub", withIntermediateDirectories: true)
try! "gitdir: \(home)/repo/.git/worktrees/wt\n".write(toFile: home + "/wt/.git", atomically: true, encoding: .utf8)
expect(TokenLedger.projectRoot(home + "/wt/sub") == home + "/repo" && TokenLedger.projectRoot(home + "/repo") == home + "/repo"
       && TokenLedger.projectRoot("/no/such/folder") == "/no/such/folder", "a worktree's project is its repository")
// Every Mac together: a session found on two Macs (its log copied) counts once; sums without a session never merge.
func tokEntry(_ session: String?, _ out: Int, source: TokenEntry.Source = .log) -> TokenEntry {
    TokenEntry(provider: .claude, accountID: nil, accountName: "C", folder: "", origin: nil, source: source, start: tokHour(tokA), hourly: true,
               model: nil, session: session, project: nil, kind: nil, counts: TokenCounts(output: out))
}
let tokPeer = TokenDevice(id: "mac-b", name: "Mac mini", writtenAt: Date(), revision: 1, entries: [tokEntry("s1", 5), tokEntry("s2", 7), tokEntry(nil, 3), tokEntry(nil, 4, source: .app)])
let tokAll = TokenLedger.together([tokEntry("s1", 5), tokEntry(nil, 3)], [tokPeer])
let tokAllOut: Int = tokAll.reduce(0) { $0 + $1.counts.output }
let tokS1: [String] = tokAll.filter { $0.session == "s1" }.map(\.device)
expect(tokAllOut == 22 && tokS1 == [""], "a session on two Macs counts once (this Mac's); sums without a session add up: \(tokAllOut) \(tokS1)")
// Other Macs (TokenSync): each writes only its own file, whole; syncing again changes nothing; a correction replaces
// the old numbers; a half-written file keeps the last whole copy; an older app's file is read as day sums; a removed one leaves.
let tokSync = URL(fileURLWithPath: home + "/sync-root/AI Illuminati Sync")
try! fm.createDirectory(at: tokSync.deletingLastPathComponent(), withIntermediateDirectories: true)
expect(TokenSync.exchange([tokEntry("s9", 9)], folder: tokSync, deviceID: "mac-b", deviceName: "Mac mini").isEmpty, "no other Mac yet")
var tokPeers = TokenSync.exchange([tokEntry("s1", 2)], folder: tokSync, deviceID: "mac-a", deviceName: "MacBook")
expect(tokPeers.count == 1 && tokPeers[0].name == "Mac mini" && tokPeers[0].entries.map(\.counts.output) == [9] && tokPeers[0].entries[0].accountName == "C"
       && tokPeers[0].entries[0].session == "s9" && tokPeers[0].revision == 1, "another Mac's ledger comes back whole, with account names: \(tokPeers)")
_ = TokenSync.exchange([tokEntry("s9", 9)], folder: tokSync, deviceID: "mac-b", deviceName: "Mac mini")
tokPeers = TokenSync.exchange([tokEntry("s1", 2)], folder: tokSync, deviceID: "mac-a", deviceName: "MacBook")
expect(tokPeers[0].revision == 1 && tokPeers[0].entries.map(\.counts.output) == [9], "syncing again changes nothing")
_ = TokenSync.exchange([tokEntry("s9", 6)], folder: tokSync, deviceID: "mac-b", deviceName: "Mac mini")
tokPeers = TokenSync.exchange([], folder: tokSync, deviceID: "mac-a", deviceName: "MacBook")
expect(tokPeers[0].revision == 2 && tokPeers[0].entries.map(\.counts.output) == [6], "a correction (fewer tokens) replaces the old copy: \(tokPeers)")
try! "{\"version\":2,\"id\":\"mac-b\",\"na".write(to: tokSync.appendingPathComponent("token-usage/mac-b.json"), atomically: true, encoding: .utf8)
tokPeers = TokenSync.exchange([], folder: tokSync, deviceID: "mac-a", deviceName: "MacBook")
expect(tokPeers.first?.entries.map(\.counts.output) == [6], "a half-synced file keeps the last whole copy")
try! #"{"version":1,"id":"mac-c","name":"Old Mac","writtenAt":"2026-03-12T00:00:00Z","shares":[{"provider":"codex","name":"X","outside":false,"days":{"2026-03-10":{"input":1,"cacheWrite":0,"cacheRead":0,"output":2}}}]}"#
    .write(to: tokSync.appendingPathComponent("token-usage/mac-c.json"), atomically: true, encoding: .utf8)
tokPeers = TokenSync.exchange([], folder: tokSync, deviceID: "mac-a", deviceName: "MacBook")
let tokOldMac = tokPeers.first { $0.id == "mac-c" }
expect(tokOldMac?.entries.count == 1 && tokOldMac?.entries[0].source == .legacy && tokOldMac?.entries[0].accountName == "X" && tokOldMac?.entries[0].hourly == false,
       "an older app's daily sums are read as day sums: \(String(describing: tokOldMac))")
TokenSync.removeMine(folder: tokSync, deviceID: "mac-b")
TokenSync.removeMine(folder: tokSync, deviceID: "mac-c")
tokPeers = TokenSync.exchange([], folder: tokSync, deviceID: "mac-a", deviceName: "MacBook")
expect(tokPeers.isEmpty && TokenSync.cached().isEmpty, "a Mac that removed its copy leaves")
expect(TokenSync.exchange([tokEntry("s1", 1)], folder: URL(fileURLWithPath: home + "/no-icloud/AI Illuminati Sync"), deviceID: "mac-a", deviceName: "MacBook").isEmpty
       && !fm.fileExists(atPath: home + "/no-icloud"), "no folder is made when iCloud Drive is off")

// The Illuminati loop (LocalAgent) with a fake model: each tool call is run and sent back under its id, an unknown
// tool or broken arguments come back as an error the model can fix (broken ones after one silent second try), the
// call limit ends in one answer without tools, a stopped token sends nothing, and an empty reply is asked about once.
var agentBodies: [[String: Any]] = []
func agentModel(_ replies: [[String: Any]]) -> LocalAgent.Send {
    var left = replies
    return { body, _, _ in agentBodies.append(body); return .success(["choices": [["message": left.isEmpty ? ["content": ""] : left.removeFirst()]]]) }
}
func agentCall(_ id: String, _ name: String, _ arguments: Any) -> [String: Any] { ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]] }
var agentRan: [String] = []
let agentTools = [LocalAgent.Tool(name: "read_file", description: "Read a file", parameters: ["type": "object", "properties": ["path": ["type": "string"]]]) {
    agentRan.append($0["path"] as? String ?? "?"); return LocalAgent.Output("contents of " + ($0["path"] as? String ?? "?"))
}]
var agentEvents: [String] = []
let agentAnswer = LocalAgent.run(model: "m", system: "sys", task: "fix it", tools: agentTools, send: agentModel([
    ["content": "", "tool_calls": [agentCall("c1", "read_file", #"{"path":"a.py"}"#), agentCall("c2", "read_file", ["path": "b.py"])]],
    ["content": "next", "tool_calls": [agentCall("c3", "shell", "{}"), agentCall("c4", "read_file", "{broken")]],
    ["content": "next", "tool_calls": [agentCall("c3", "shell", "{}"), agentCall("c4", "read_file", "{broken")]],
    ["content": "<think>hidden</think>done"]])) { event in
    switch event {
    case .text(let text): agentEvents.append("text:" + text)
    case .call(let name, _): agentEvents.append("call:" + name)
    case .result(let name, _, let failed): agentEvents.append("result:" + name + (failed ? ":failed" : ""))
    case .compacted: agentEvents.append("compacted")
    }
}
expect(agentBodies.count == 4, "broken arguments are first asked again without a word: \(agentBodies.count) requests")
expect((try? agentAnswer.get()) == "done", "the loop ends with the answer that has no tool call, without its <think> block: \(agentAnswer)")
expect(agentRan == ["a.py", "b.py"], "each tool call is run once with its arguments (a JSON string or an object): \(agentRan)")
expect(agentEvents == ["call:read_file", "result:read_file", "call:read_file", "result:read_file", "text:next", "call:shell", "result:shell:failed", "call:read_file", "result:read_file:failed"],
       "events come in order and an unknown tool or broken arguments fail: \(agentEvents)")
let agentLast = agentBodies.last?["messages"] as? [[String: Any]] ?? []
expect(agentLast.first?["role"] as? String == "system" && agentLast[1]["content"] as? String == "fix it"
       && agentLast.filter { $0["role"] as? String == "tool" }.compactMap { $0["tool_call_id"] as? String } == ["c1", "c2", "c3", "c4"],
       "every result goes back as a tool message under its call's id: \(agentLast)")
expect((agentLast.last?["content"] as? String ?? "").contains("JSON") && (agentLast[agentLast.count - 2]["content"] as? String ?? "").contains("read_file"),
       "broken arguments ask for valid JSON; an unknown tool names the tools there are")
expect(((agentBodies.first?["tools"] as? [[String: Any]])?.first?["function"] as? [String: Any])?["name"] as? String == "read_file" && agentBodies.first?["stream"] as? Bool == false,
       "the tools go out in the OpenAI function format")
agentBodies = []
var agentLimits = LocalAgent.Limits(); agentLimits.calls = 2
let agentCapped = LocalAgent.run(model: "m", system: "s", task: "t", tools: agentTools, send: agentModel([
    ["tool_calls": [agentCall("1", "read_file", #"{"path":"x"}"#)]], ["tool_calls": [agentCall("2", "read_file", #"{"path":"y"}"#)]],
    ["content": "summary", "tool_calls": [agentCall("3", "read_file", #"{"path":"z"}"#)]]]), limits: agentLimits)
expect((try? agentCapped.get()) == "summary" && agentBodies.count == 3 && agentBodies.last?["tools"] == nil && !agentRan.contains("z"),
       "at the call limit the model is asked once without tools and its answer is the result: \(agentCapped)")
agentBodies = []
let agentStop = DebateCancellation(); agentStop.cancel()
let agentStopped = LocalAgent.run(model: "m", system: "s", task: "t", tools: agentTools, send: agentModel([["content": "x"]]), cancellation: agentStop)
expect(failure(agentStopped).map { if case .failed("Cancelled") = $0 { return true }; return false } == true && agentBodies.isEmpty, "a stopped token sends nothing")
let agentEmpty = LocalAgent.run(model: "m", system: "s", task: "t", tools: agentTools, send: agentModel([["content": ""], ["content": "  "]]))
expect(failure(agentEmpty) != nil && agentBodies.count == 4, "an empty reply is asked about up to three times, then the run fails: \(agentBodies.count)")
let agentSaid = LocalAgent.run(model: "m", system: "s", task: "t", tools: agentTools, send: agentModel([
    ["content": "Fixed it; the check passes.", "tool_calls": [agentCall("s1", "read_file", #"{"path":"a"}"#)]], ["content": ""], ["content": ""]]))
expect((try? agentSaid.get()) == "Fixed it; the check passes.", "after two empty replies the report written beside the last calls is the answer: \(agentSaid)")
// The Hermes tools over a fake file bridge: Hermes's names and arguments become the bridge's calls, results come back
// in Hermes's shapes with paths relative to the folder, and the bridge's edit errors become Hermes's wording.
var hermesCalls: [String] = []
let hermesFile = "def add(a, b):\n    return a - b\n"
let hermesTools = LocalAgent.hermesTools(folder: "/w") { name, arguments in
    hermesCalls.append(name + ":" + ((arguments["path"] as? String) ?? (arguments["query"] as? String) ?? ""))
    switch name {
    case "read_document":
        let start = arguments["start"] as? Int ?? 1, end = arguments["end"] as? Int ?? 1
        let rows = hermesFile.split(separator: "\n").map(String.init), last = min(end, rows.count)
        let text = "[lines \(start)-\(last) of \(rows.count)]\n" + rows[(start - 1)..<last].map { $0 + "\n" }.joined()
        return LocalAgent.Output(String(decoding: try! JSONSerialization.data(withJSONObject: ["text": text, "total_lines": rows.count, "next_offset": NSNull()]), as: UTF8.self))
    case "search_files": return LocalAgent.Output(#"{"matches": [{"path": "/w/calc.py", "line": 2, "text": "return a - b"}], "truncated": false}"#)
    case "edit_file": return (arguments["old_string"] as? String) == "return a - b" ? LocalAgent.Output(#"{"edited": "/w/calc.py"}"#) : LocalAgent.Output("old_string matches 2 places; add context or set replace_all", failed: true)
    default: return LocalAgent.Output("no", failed: true)
    }
}
func hermes(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
    let output = hermesTools.first { $0.name == name }!.run(arguments)
    var object = (try? JSONSerialization.jsonObject(with: Data(output.text.utf8))) as? [String: Any] ?? [:]
    object["failed"] = output.failed; return object
}
expect(hermesTools.map(\.name) == ["read_file", "search_files", "patch", "write_file"], "the Hermes tool names")
func hermesText(_ name: String, _ arguments: [String: Any]) -> String { hermesTools.first { $0.name == name }!.run(arguments).text }
let hermesRead = hermesText("read_file", ["path": "calc.py", "offset": "1", "limit": 1])
expect(hermesRead == "1|def add(a, b):\n[lines 1-1 of 2. Use offset=2 to read more.]" && hermesText("read_file", ["path": "calc.py", "offset": 2]) == "2|    return a - b",
       "read_file numbers the lines (LINE|text) in plain text, takes numbers sent as strings: \(hermesRead)")
expect(hermesText("search_files", ["pattern": "return"]) == "calc.py:2:return a - b", "search results are path:line:text, relative to the folder")
let hermesPatched = hermesText("patch", ["path": "calc.py", "old_string": "return a - b", "new_string": "return a + b"])
expect(hermesPatched.contains("-    return a - b\n+    return a + b"), "patch returns a diff: \(hermesPatched)")
let hermesTwice = hermes("patch", ["path": "calc.py", "old_string": "a", "new_string": "b"])
expect(hermesTwice["failed"] as? Bool == true && (hermesTwice["error"] as? String ?? "").hasPrefix("Found 2 matches for old_string"), "a bridge error comes back in Hermes's wording: \(hermesTwice)")
let hermesEdits = hermesCalls.count
expect(hermes("patch", ["path": "calc.py", "old_string": "x", "new_string": "x"])["failed"] as? Bool == true && hermesCalls.count == hermesEdits,
       "an edit that changes nothing is refused before the bridge")
let hermesBrief = LocalAgent.codingBrief(folder: "/w", check: "python3 -m unittest")
expect(hermesBrief.contains("# Tool-use enforcement") && hermesBrief.contains("`python3 -m unittest`") && !LocalAgent.codingBrief(folder: "/w", check: nil).contains("run_check"),
       "the brief always has the tool-use enforcement block, and names run_check only when there is a check")

// Stage 3, mistakes a small model makes, over a fake bridge that keeps files in memory like workspace_mcp (exact
// old_string once, "outside linked roots" for a path not in /w): a patch whose old_string is off by indentation,
// copied line numbers, curly quotes or trailing spaces still lands (sent to the bridge as the file's real text), a
// patch sent twice is "already applied", a miss shows the nearest lines and from the third miss says to re-read or
// rewrite, paths that lost or gained a leading "/" and other tools' argument names work.
final class FakeFiles {
    var files: [String: String] = [:], edits: [String] = []
    func call(_ name: String, _ arguments: [String: Any]) -> LocalAgent.Output {
        let given = arguments["path"] as? String ?? ""
        let path = given.hasPrefix("/") ? given : "/w/" + given
        func json(_ object: Any) -> LocalAgent.Output { LocalAgent.Output(String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)) }
        if !path.hasPrefix("/w/") && path != "/w" { return LocalAgent.Output("Path is outside linked roots (including symlink targets)", failed: true) }
        switch name {
        case "read_document":
            if files.keys.contains(where: { $0.hasPrefix(path + "/") }) { return LocalAgent.Output("Not a regular file", failed: true) }
            guard let text = files[path] else { return json(["read_failed": ["path": given, "error": "No such file", "hint": "Not found."]]).failing }
            let rows = text.hasSuffix("\n") ? text.dropLast().components(separatedBy: "\n") : text.components(separatedBy: "\n")
            let start = arguments["start"] as? Int ?? 1, end = min(arguments["end"] as? Int ?? 1, rows.count)
            return json(["text": "[lines \(start)-\(end) of \(rows.count)]\n" + rows[(start - 1)..<end].map { $0 + "\n" }.joined(), "total_lines": rows.count, "next_offset": NSNull()])
        case "edit_file":
            guard let text = files[path] else { return LocalAgent.Output("No such file", failed: true) }
            let old = arguments["old_string"] as? String ?? "", count = text.components(separatedBy: old).count - 1
            if old.isEmpty || count == 0 { return LocalAgent.Output("old_string not found", failed: true) }
            if count > 1 { return LocalAgent.Output("old_string matches \(count) places; add context or set replace_all", failed: true) }
            edits.append(old)
            files[path] = text.replacingOccurrences(of: old, with: arguments["new_string"] as? String ?? "")
            return json(["edited": path])
        case "write_file": files[path] = arguments["content"] as? String ?? ""; return json(["bytes": (arguments["content"] as? String ?? "").utf8.count])
        case "list_files": return json(files.keys.filter { $0.hasPrefix(path == "/w" ? "/w/" : path) }.sorted().map { ["path": $0, "bytes": 1] })
        default: return LocalAgent.Output("no", failed: true)
        }
    }
}
extension LocalAgent.Output { var failing: LocalAgent.Output { LocalAgent.Output(text, failed: true) } }
let fakeFiles = FakeFiles()
let fixTools = LocalAgent.hermesTools(folder: "/w", bridge: fakeFiles.call)
func fix(_ name: String, _ arguments: [String: Any]) -> LocalAgent.Output { fixTools.first { $0.name == name }!.run(arguments) }
fakeFiles.files["/w/f.py"] = "def f(x):\n    if x:\n        return 1\n    return 0\n"
let fixIndent = fix("patch", ["path": "f.py", "old_string": "if x:\n    return 1", "new_string": "if x:\n    return 2"])
expect(!fixIndent.failed && fakeFiles.files["/w/f.py"] == "def f(x):\n    if x:\n        return 2\n    return 0\n" && fakeFiles.edits.last == "    if x:\n        return 1",
       "an old_string with the wrong indentation is found, and new_string moves to the file's indentation: \(fixIndent.text) \(fakeFiles.files["/w/f.py"] ?? "")")
let fixNumbered = fix("patch", ["path": "f.py", "old_string": "4|    return 0", "new_string": "4|    return -1"])
expect(!fixNumbered.failed && fakeFiles.files["/w/f.py"]!.hasSuffix("    return -1\n"), "line numbers copied from read_file are taken off both strings: \(fixNumbered.text)")
fakeFiles.files["/w/q.py"] = "print(\"hi\")   \nx = 1\n"
let fixQuotes = fix("patch", ["file_path": "q.py", "old_str": "print(\u{201C}hi\u{201D})\nx = 1", "new_str": "print(\"hello\")\nx = 1"])
expect(!fixQuotes.failed && fakeFiles.files["/w/q.py"] == "print(\"hello\")\nx = 1\n", "curly quotes and trailing spaces are set aside, other tools' argument names work: \(fixQuotes.text)")
let fixAgain = fix("patch", ["path": "q.py", "old_string": "print(\u{201C}hi\u{201D})\nx = 1", "new_string": "print(\"hello\")\nx = 1"])
let fixOther = fix("patch", ["path": "q.py", "old_string": "print(\"bye\")", "new_string": "x = 1"])
expect(!fixAgain.failed && fixAgain.text.contains("already") && fixOther.failed,
       "a patch sent twice is reported as already applied; another whose new text happens to be there is a miss: \(fixAgain.text) \(fixOther.text)")
fakeFiles.files["/w/m.py"] = "def area(w, h):\n    return w * h\n\ndef perimeter(w, h):\n    return 2 * (w + h)\n"
let fixMiss = fix("patch", ["path": "m.py", "old_string": "return w*h*1", "new_string": "return w * h * 1"])
let fixMissed = (try? JSONSerialization.jsonObject(with: Data(fixMiss.text.utf8))) as? [String: Any] ?? [:]
expect(fixMiss.failed && (fixMissed["closest_lines"] as? [String] ?? []).first == "2|    return w * h" && !(fixMissed["hint"] as? String ?? "").contains("write_file"),
       "a miss shows the nearest lines with their numbers: \(fixMiss.text)")
_ = fix("patch", ["path": "m.py", "old_string": "nothing like it", "new_string": "x"])
let fixThird = fix("patch", ["path": "m.py", "old_string": "nothing like it", "new_string": "y"])
expect(fixThird.failed && fixThird.text.contains("write_file"), "the third miss on one file says to re-read or rewrite it: \(fixThird.text)")
fakeFiles.files["/w/d.py"] = "    a = 1\nb = 2\n  a = 1\n"
fakeFiles.files["/w/sub/old.py"] = ""
let fixMany = fix("patch", ["path": "d.py", "old_string": "a = 1 ", "new_string": "a = 3"])
expect(fixMany.failed && fixMany.text.contains("lines 1, 3"), "a loose match in two places is not changed and says where: \(fixMany.text)")
expect(fix("read_file", ["path": "/f.py"]).text.hasPrefix("1|def f(x):") && fix("read_file", ["path": "w/f.py"]).text.hasPrefix("1|def f(x):"),
       "a path written from '/' is read in the folder, and one that lost its leading '/' is put back")
expect(fix("write_file", ["path": "/elsewhere/new.py", "content": "x"]).failed && fakeFiles.files["/w/elsewhere/new.py"] == nil
       && !fix("write_file", ["path": "/sub/new.py", "content": "x"]).failed && fakeFiles.files["/w/sub/new.py"] == "x",
       "a new file written from '/' goes into the folder only when its folder is there: \(fakeFiles.files.keys.sorted())")
// The loop: a tool's other names, arguments a small model breaks, the same call again and again, one tool failing on
// one file, and a long run folded to fit its context.
var loopRan: [String] = []
let loopTools = [LocalAgent.Tool(name: "read_file", description: "r", parameters: ["type": "object"], aliases: ["cat"]) { arguments in
    loopRan.append(arguments["path"] as? String ?? "?")
    return arguments["path"] as? String == "bad" ? LocalAgent.Output("{\"error\": \"no\"}", failed: true) : LocalAgent.Output(String(repeating: "x", count: arguments["size"] as? Int ?? 10))
}]
agentBodies = []
let loopNames = LocalAgent.run(model: "m", system: "s", task: "t", tools: loopTools, send: agentModel([
    ["tool_calls": [agentCall("1", "Read-File", "```json\n{\"path\": \"a\",}\n```"), agentCall("2", "functions.cat", "\"{\\\"path\\\": \\\"b\\\"}\""),
                    agentCall("3", "read_file_tool", ["arguments": ["path": "c"]])]], ["content": "ok"]]))
expect((try? loopNames.get()) == "ok" && loopRan == ["a", "b", "c"],
       "names in another case, with a prefix, an alias or '_tool' find the tool; fenced, trailing-comma, doubly encoded and wrapped arguments are read: \(loopRan)")
loopRan = []
var loopNotes: [String] = []
let same = agentCall("r", "read_file", #"{"path": "a"}"#)
let loopRepeat = LocalAgent.run(model: "m", system: "s", task: "t", tools: loopTools, send: agentModel(Array(repeating: ["tool_calls": [same]], count: 5) + [["content": "fine"]])) {
    if case .result(_, let text, _) = $0 { loopNotes.append(text) }
}
expect((try? loopRepeat.get()) == "fine" && loopRan.count == 4 && loopNotes[2].contains("3 times") && !loopNotes[1].contains("times") && loopNotes[4].contains("Blocked"),
       "the same call with the same result warns on the third time and is not run from the fifth: \(loopRan.count) \(loopNotes)")
agentBodies = []
let bad = agentCall("b", "read_file", #"{"path": "bad", "n": 1}"#)
let loopFailing = LocalAgent.run(model: "m", system: "s", task: "t", tools: loopTools, send: agentModel(
    (1...5).map { ["tool_calls": [agentCall("b\($0)", "read_file", "{\"path\": \"bad\", \"n\": \($0)}")]] } + [["content": "stopped: bad is missing", "tool_calls": [bad]]]))
expect((try? loopFailing.get()) == "stopped: bad is missing" && agentBodies.last?["tools"] == nil
       && ((agentBodies.last?["messages"] as? [[String: Any]])?.last?["content"] as? String ?? "").contains("failed 5 times in a row"),
       "one tool failing on one file five times in a row ends the run with an answer without tools: \(loopFailing)")
agentBodies = []
var loopFolds: [String] = []
var foldLimits = LocalAgent.Limits(); foldLimits.contextTokens = 3000
let loopLong = LocalAgent.run(model: "m", system: "brief", task: "the task", tools: loopTools, send: agentModel(
    (1...12).map { ["tool_calls": [agentCall("l\($0)", "read_file", "{\"path\": \"p\($0)\", \"size\": 1500}")]] } + [["content": "all read"]]), limits: foldLimits) {
    if case .compacted(let note) = $0 { loopFolds.append(note) }
}
let foldLast = agentBodies.last?["messages"] as? [[String: Any]] ?? []
let foldTokens = foldLast.reduce(0) { $0 + (($1["content"] as? String)?.count ?? 0) / 3 }
expect((try? loopLong.get()) == "all read" && loopFolds.contains { $0.hasPrefix("folded") } && foldTokens < 3000 * 3 / 4
       && foldLast[0]["content"] as? String == "brief" && (foldLast[1]["content"] as? String ?? "").hasPrefix("the task\n\n")
       && (foldLast[1]["content"] as? String ?? "").contains("read_file p1 — ok") && foldLast[2]["role"] as? String == "assistant",
       "a long run shrinks older results, then folds the middle into a summary that goes with the task (no two user turns in a row); the brief and the task stay: \(loopFolds) \(foldTokens)")
// One reply with more calls than the limit: the rest are answered without running; a call with no id gets one, the same
// for the call and its result; after a successful patch the same read is not a repeat any more.
agentBodies = []; loopRan = []
var capLimits = LocalAgent.Limits(); capLimits.calls = 2
let loopCap = LocalAgent.run(model: "m", system: "s", task: "t", tools: loopTools, send: agentModel([
    ["tool_calls": [agentCall("x1", "read_file", #"{"path": "a"}"#), agentCall("x2", "read_file", #"{"path": "b"}"#), ["type": "function", "function": ["name": "read_file", "arguments": #"{"path": "c"}"#]]]],
    ["content": "done"]]), limits: capLimits)
let capMessages = agentBodies.last?["messages"] as? [[String: Any]] ?? []
let capIDs = ((capMessages.first { $0["role"] as? String == "assistant" })?["tool_calls"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
expect((try? loopCap.get()) == "done" && loopRan == ["a", "b"] && capIDs.count == 3
       && capMessages.filter { $0["role"] as? String == "tool" }.compactMap { $0["tool_call_id"] as? String } == capIDs,
       "calls past the limit in one reply are not run, and a call without an id gets the one its result carries: \(loopRan) \(capIDs)")


// Stage 5: hands, on by default since stage 8 and only for a model on this Mac; on, an answer whose run has hands goes through the
// loop with Hermes's tools over the caller's bridge (no patch or write_file when it may only read, run_check when the
// bridge offers project_run), shows what it does, and closes the bridge at the end. Off, the hands are never opened.
let handsAccount = Account(id: "hands-local", provider: .ollama, name: "Qwen", model: "qwen-test:8b")
let handsDefaults = UserDefaults(suiteName: NSTemporaryDirectory() + "hands-\(UUID().uuidString)")!
expect(LocalHands.enabled(handsAccount, defaults: handsDefaults), "hands are on at first (stage 8)")
LocalHands.set(true, for: handsAccount, defaults: handsDefaults)
LocalHands.set(true, for: Account(id: "hands-cloud", provider: .claude, name: "Claude"), defaults: handsDefaults)
expect(LocalHands.enabled(handsAccount, defaults: handsDefaults) && !LocalHands.enabled(Account(id: "hands-cloud", provider: .claude, name: "Claude"), defaults: handsDefaults),
       "hands are saved per local account; a cloud account has none")
LocalHands.set(false, for: handsAccount, defaults: handsDefaults)
expect(!LocalHands.enabled(handsAccount, defaults: handsDefaults), "hands turn off again")
let handsFiles = FakeFiles()
handsFiles.files["/w/calc.py"] = "def add(a, b):\n    return a - b\n"
var handsOpened = 0, handsClosed = 0, handsWrites = true
var handsRun = RunConditions()
handsRun.hands = { _, _ in
    handsOpened += 1
    return LocalHands.Tools(folder: "/w", writes: handsWrites, call: handsFiles.call, offered: ["read_document", "edit_file", "project_run"], close: { handsClosed += 1 })
}
agentBodies = []
LocalHands.sendForTests = agentModel([["tool_calls": [agentCall("h1", "read_file", #"{"path": "calc.py"}"#)]],
                                      ["tool_calls": [agentCall("h2", "patch", #"{"path": "calc.py", "old_string": "return a - b", "new_string": "return a + b"}"#)]],
                                      ["content": "Fixed add()."]])
UserDefaults.app.set(false, forKey: "localEnabled")   // the reply without hands fails at once instead of asking Ollama
LocalHands.set(false, for: handsAccount)
let handsOff = hubAsk(handsAccount, prompt: "fix add", run: handsRun)
expect(handsOpened == 0 && agentBodies.isEmpty, "with hands off the loop is not used and the hands are not opened: \(handsOff)")
LocalHands.set(true, for: handsAccount)
var handsActivities: [String] = []
let handsAnswer = hubAsk(handsAccount, prompt: "fix add", run: handsRun) { if case .activity(let text) = $0 { handsActivities.append(text) } }
let handsTools = ((agentBodies.first?["tools"] as? [[String: Any]]) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
expect((try? handsAnswer.get()) == "Fixed add()." && handsFiles.files["/w/calc.py"] == "def add(a, b):\n    return a + b\n" && handsOpened == 1 && handsClosed == 1,
       "with hands on the answer is the loop's: it read and patched through the bridge, opened and closed once: \(handsAnswer)")
expect(handsTools == ["read_file", "search_files", "patch", "write_file", "run_check", "delegate_task", "clarify", "todo_list"] && handsActivities.count == 2 && handsActivities[1].contains("calc.py"),
       "Hermes's tools, run_check for the project's test, the helper, the question and the task list, and what it does is shown: \(handsTools) \(handsActivities)")
expect(((agentBodies.first?["messages"] as? [[String: Any]])?.first?["content"] as? String ?? "").hasPrefix("You are a coding agent working in the folder /w."), "the short coding brief leads the system prompt")
_ = hubAsk(handsAccount, prompt: "what is in this picture?", images: [URL(fileURLWithPath: home + "/no-picture.png")], run: handsRun)
expect(handsOpened == 1, "an answer with pictures attached skips the loop (it sends no pictures) and takes the one reply, which shows them")
agentBodies = []; handsWrites = false
LocalHands.sendForTests = agentModel([["content": "It subtracts."]])
let handsRead = hubAsk(handsAccount, prompt: LocalChat.encode(system: "Be brief.", turns: [(user: "hi", assistant: "hello")], user: "what does add do?"), run: handsRun)
let handsReadTools = ((agentBodies.first?["tools"] as? [[String: Any]]) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
let handsMessages = agentBodies.first?["messages"] as? [[String: Any]] ?? []
expect((try? handsRead.get()) == "It subtracts." && !handsReadTools.contains("patch") && !handsReadTools.contains("write_file")
       && (handsMessages.first?["content"] as? String ?? "").hasSuffix("Be brief.")
       && handsMessages.dropFirst().map { "\($0["role"] ?? ""):\($0["content"] ?? "")" } == ["user:hi", "assistant:hello", "user:what does add do?"],
       "an answer that may only read gets no patch or write_file; a chat's rules follow the brief and its turns go before the message as user and assistant messages: \(handsMessages)")
// A small model's loop: no helper, question or task list beside the tools it was given.
let smallHands = Account(id: "hands-small", provider: .ollama, name: "Small", model: "small-test:4b")
LocalHands.set(true, for: smallHands)
agentBodies = []
LocalHands.sendForTests = agentModel([["content": "It subtracts."]])
_ = hubAsk(smallHands, prompt: "what does add do?", run: handsRun)
let smallTools = ((agentBodies.first?["tools"] as? [[String: Any]]) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
expect(smallTools == ["read_file", "search_files", "run_check"], "a small model gets no delegate_task, clarify or todo_list: \(smallTools)")
LocalHands.set(false, for: smallHands)
LocalHands.set(false, for: handsAccount); LocalHands.sendForTests = nil; UserDefaults.app.removeObject(forKey: "localEnabled")
print("PASS: Runtime promises (errors, Stop, time out, process group, stream order, background thread, sessions saved, resumed and read from older files, steering, token logs by hour/model/session, Claude usage updates, Codex .zst and archive once, deleted and older-format logs, Gemini, app calls, other Macs' ledgers, the local tool loop, its Hermes tools and their mistake recovery, hands)")

// LocalWeb and SearXNG (stage 8): the network is faked (LocalWeb.loadForTests), and the SearXNG helper is a fake one
// in a temporary resources folder, so nothing is installed or started and the real home is never touched.
var webRequests: [URLRequest] = []
var webPages: [String: (String, Int)] = [:]
LocalWeb.loadForTests = { request in
    webRequests.append(request)
    return webPages[request.url!.absoluteString].map { (Data($0.0.utf8), $0.1) }
}
// Names resolve here too: inside.example to a LAN address, tailnet.example to Tailscale's, rebound.example to loopback in
// its IPv4-mapped form; any other to a public address.
LocalWeb.resolveForTests = { host in
    ["inside.example": ["192.168.1.10"], "tailnet.example": ["100.101.102.103"], "rebound.example": ["93.184.215.14", "::ffff:127.0.0.1"],
     "gone.example": []][host] ?? ["93.184.215.14", "2606:2800:21f:cb07:6820:80da:af6b:8b2c"]
}
func webFetch(_ arguments: [String: Any], cancellation: DebateCancellation? = nil) -> LocalAgent.Output {
    webRequests = []; return LocalWeb.fetch(arguments, cancellation: cancellation)
}
expect(webFetch(["url": "file:///etc/passwd"]).failed && webFetch(["url": "ftp://example.com/a"]).failed && webFetch([:]).failed && webRequests.isEmpty,
       "web_fetch refuses other schemes and a missing url without asking the network")
webPages["https://example.com/page"] = (#"""
<!DOCTYPE html><html><head><meta charset="utf-8"><title>Caf&eacute; &amp; Tea</title>
<style>body { color: red }</style><script>var x = "<p>not this</p>";</script></head>
<body><noscript>Turn on JavaScript</noscript><svg><text>icon</text></svg>
<h1>Main   heading</h1><p>First&nbsp;line with <a href="/docs?a=1&amp;b=2">the docs</a> and
   <b>bold</b>   words &#8212; &#x41;&lt;B&gt;.</p><!-- a comment <p>hidden</p> -->
<ul><li>One</li><li>Two <a href="https://example.com/page">https://example.com/page</a></li><li><div>Three</div></li><li><div></div></li></ul>
<pre>line 1
  line 2</pre><p>a &unknown; b</p></body></html>
"""#, 200)
let webPage = webFetch(["url": "https://example.com/page"])
expect(!webPage.failed && webPage.text == """
    Café & Tea
    # Main heading
    First line with the docs (https://example.com/docs?a=1&b=2) and bold words — A<B>.
    - One
    - Two https://example.com/page
    - Three
    line 1
      line 2
    a &unknown; b
    """, "an HTML page becomes readable lines: title first, no script/style/noscript/svg/comments, links with their address, entities decoded: \(webPage.text)")
expect((webRequests.first?.value(forHTTPHeaderField: "User-Agent") ?? "").hasPrefix("Mozilla/5.0 (Macintosh;") && webRequests.first?.timeoutInterval == 30,
       "a desktop browser's User-Agent and a 30 s time out")
webPages["http://example.com/old"] = ("https://example.com/new", 301)
webPages["https://example.com/new"] = ("/data.json", 302)
webPages["https://example.com/data.json"] = (#"{"a": [1, 2], "b": "<p>"}"#, 200)
let webMoved = webFetch(["url": "http://example.com/old"])
expect(!webMoved.failed && webMoved.text == #"{"a": [1, 2], "b": "<p>"}"# && webRequests.map { $0.url!.absoluteString } == ["http://example.com/old", "https://example.com/new", "https://example.com/data.json"],
       "redirects are followed (relative ones too) and JSON comes back as it is: \(webMoved.text) \(webRequests.map { $0.url!.absoluteString })")
webPages["https://example.com/loop"] = ("https://example.com/loop", 302)
webPages["https://example.com/away"] = ("file:///etc/hosts", 302)
expect(webFetch(["url": "https://example.com/loop"]).text.contains("redirects") && webRequests.count == 11 && webFetch(["url": "https://example.com/away"]).failed,
       "endless redirects stop, and a redirect to another scheme is not followed")
webPages["https://example.com/missing"] = ("<html><body>Not here</body></html>", 404)
let webMissing = webFetch(["url": "https://example.com/missing"])
expect(webMissing.failed && webMissing.text.contains("404"), "an HTTP error status fails with the status: \(webMissing.text)")
webPages["https://example.com/paper.pdf"] = ("%PDF-1.7\n%binary", 200)
let webPDF = webFetch(["url": "https://example.com/paper.pdf"])
expect(webPDF.failed && webPDF.text.contains("PDF"), "a PDF is refused with the reason: \(webPDF.text)")
webPages["https://example.com/blob"] = ("ab\u{0}cd", 200)
expect(webFetch(["url": "https://example.com/blob"]).failed, "binary bytes are refused")
webPages["https://example.com/long.txt"] = (String(repeating: "0123456789", count: 10), 200)
let webCut = webFetch(["url": "https://example.com/long.txt", "max_chars": 25])
expect(!webCut.failed && webCut.text.hasPrefix("0123456789012345678901234\n[cut at 25 of 100"), "plain text is cut to max_chars, keeping the start: \(webCut.text)")
expect(webFetch(["url": "https://nowhere.example/"]).failed, "no connection fails")
for inside in ["http://127.0.0.1:11434/api/tags", "http://localhost:8888/", "http://printer.local/", "http://10.0.0.1/", "http://169.254.169.254/latest",
               "http://[::1]:8080/", "http://[fe80::1]/", "http://[fd00::5]/", "http://0.0.0.0/", "https://inside.example/admin",
               "https://tailnet.example/", "https://rebound.example/"] {
    let refused = webFetch(["url": inside])
    expect(refused.failed && refused.text.contains("local network") && webRequests.isEmpty, "an address on this Mac, the LAN or the tailnet is never asked: \(inside) \(refused.text)")
}
webPages["https://example.com/to-inside"] = ("http://127.0.0.1:11434/api/tags", 302)
let webInside = webFetch(["url": "https://example.com/to-inside"])
expect(webInside.failed && webInside.text.contains("local network") && webRequests.count == 1, "a redirect to this Mac is not followed: \(webInside.text)")
expect(webFetch(["url": "https://gone.example/"]).text.contains("could not find") && webRequests.isEmpty, "a name that does not resolve is not asked")
for inside in ["http://172.20.1.1/", "http://[64:ff9b::a00:1]/", "http://[2002::1]/", "http://[::ffff:10.1.2.3]/"] {
    expect(webFetch(["url": inside]).failed && webRequests.isEmpty, "a private address inside NAT64, 6to4 or the IPv4-mapped form is refused too: \(inside)")
}
let webStop = DebateCancellation(); webStop.cancel()
expect(webFetch(["url": "https://example.com/page"], cancellation: webStop).text == "Cancelled", "a stopped answer's fetch is Cancelled")

// SearXNG: a fake helper stands in for searxng_helper.py; "up" in its home makes the fake /healthz answer.
let webResources = URL(fileURLWithPath: home).appendingPathComponent("web-resources")
let searxHome = AccountStore.home + "/.ai-illuminati/searxng"
try! fm.createDirectory(at: webResources, withIntermediateDirectories: true)
try! #"""
import json, os, signal, sys, time
home = os.environ["SEARXNG_HELPER_HOME"]; here = os.path.dirname(os.path.abspath(__file__))
os.makedirs(home, exist_ok=True)
with open(os.path.join(here, "calls"), "a") as f: f.write(" ".join(sys.argv[1:]) + "|" + home + "\n")
signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))
def put(name, text): open(os.path.join(home, name), "w").write(text)
if sys.argv[1] == "install":
    put("install.json", json.dumps({"state": "installing", "pid": os.getpid()})); open(os.path.join(here, "installer"), "w").write(str(os.getpid()))
    time.sleep(60)
elif sys.argv[1] == "serve":
    if os.path.exists(os.path.join(here, "broken")):
        put("serve.json", json.dumps({"error": "boom from SearXNG"})); sys.exit(2)
    open(os.path.join(here, "server"), "w").write(str(os.getpid())); put("run.json", json.dumps({"pid": os.getpid()}))
    time.sleep(0.5); put("up", "")
    try: time.sleep(60)
    finally: os.remove(os.path.join(home, "up")); os.remove(os.path.join(home, "run.json"))
"""#.write(to: webResources.appendingPathComponent("searxng_helper.py"), atomically: true, encoding: .utf8)
let contractResources = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"]
setenv("AI_ILLUMINATI_TEST_RESOURCES", webResources.path, 1)
func webCalls() -> [String] { ((try? String(contentsOf: webResources.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
func webPid(_ name: String) -> pid_t? { (try? String(contentsOf: webResources.appendingPathComponent(name), encoding: .utf8)).flatMap { pid_t($0) } }
func webWait(_ until: () -> Bool) -> Bool { let end = Date().addingTimeInterval(5); while Date() < end { if until() { return true }; Thread.sleep(forTimeInterval: 0.05) }; return false }
webPages = [:]
LocalWeb.loadForTests = { request in
    webRequests.append(request)
    let url = request.url!
    if url.path == "/healthz" { return fm.fileExists(atPath: searxHome + "/up") ? (Data("OK".utf8), 200) : nil }
    return webPages[url.path].map { (Data($0.0.utf8), $0.1) }
}
let webAsked = Date()
let webInstall = SearXNG.ensure()
expect(Date().timeIntervalSince(webAsked) < 3 && webInstall != nil && webWait { webCalls().count == 1 }, "not installed: the install starts in the background and ensure returns at once: \(String(describing: webInstall))")
expect(webCalls().first == "install --parent \(getpid())|" + searxHome, "the helper installs in the app's (here the test's) home and ends with the app: \(webCalls())")
expect(webWait { webPid("installer") != nil } && SearXNG.ensure() != nil && webCalls().count == 1, "while it installs, ensure says so and starts nothing more")
let webSearchWhileInstalling = LocalWeb.search(["query": "swift"])
expect(webSearchWhileInstalling.failed && !webSearchWhileInstalling.text.isEmpty, "web_search fails with the reason while SearXNG is not ready: \(webSearchWhileInstalling.text)")
SearXNG.stop()
expect(webWait { !alive(webPid("installer")) }, "stop ends the install the app started")
fm.createFile(atPath: searxHome + "/.ready", contents: Data("{}".utf8))
expect(SearXNG.ensure() == nil && webCalls().last == "serve --idle 900 --parent \(getpid())|" + searxHome && fm.fileExists(atPath: searxHome + "/used"),
       "installed but stopped: SearXNG is started (stopping itself after 15 idle minutes) and ensure waits until it answers: \(webCalls())")
expect(SearXNG.ensure() == nil && webCalls().count == 2, "a running SearXNG is not started again")
webPages["/search"] = (#"""
{"query": "swift", "results": [
 {"title": "Swift.org", "url": "https://swift.org/", "content": "Swift is a\n  general-purpose language."},
 {"title": "", "url": "https://example.com/swift", "content": ""},
 {"title": "Third", "url": "https://example.com/3", "content": "three"}], "unresponsive_engines": []}
"""#, 200)
webRequests = []
let webFound = LocalWeb.search(["query": "swift  lang", "limit": 2, "page": 2])
let webQuery = webRequests.last.flatMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false) }
expect(!webFound.failed && webFound.text == "1. Swift.org\n   https://swift.org/\n   Swift is a general-purpose language.\n\n2. https://example.com/swift\n   https://example.com/swift",
       "results come one block each, cut to limit: \(webFound.text)")
expect(webQuery?.host == "127.0.0.1" && webQuery?.port == 8888 && Set(webQuery?.queryItems ?? []) == [URLQueryItem(name: "q", value: "swift  lang"), URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "pageno", value: "2")],
       "the JSON API of SearXNG on this Mac is asked: \(String(describing: webQuery))")
webPages["/search"] = (#"{"results": [], "unresponsive_engines": [["google", "CAPTCHA"], ["brave", "timeout"]]}"#, 200)
let webDown = LocalWeb.search(["query": "x"])
expect(webDown.failed && webDown.text.contains("google: CAPTCHA"), "no results because every engine failed: failed, so another way is tried: \(webDown.text)")
webPages["/search"] = (#"{"results": [], "unresponsive_engines": []}"#, 200)
expect(!LocalWeb.search(["query": "x"]).failed && LocalWeb.search([:]).failed, "no results is an answer; no query is not")
SearXNG.stop()
expect(webWait { !alive(webPid("server")) && !fm.fileExists(atPath: searxHome + "/up") }, "stop ends the SearXNG the app started")
fm.createFile(atPath: webResources.appendingPathComponent("broken").path, contents: Data())
let webBroken = SearXNG.ensure()
expect(webBroken?.contains("boom from SearXNG") == true, "a SearXNG that does not start says why: \(String(describing: webBroken))")
if let contractResources { setenv("AI_ILLUMINATI_TEST_RESOURCES", contractResources, 1) }
else { unsetenv("AI_ILLUMINATI_TEST_RESOURCES") }
LocalWeb.loadForTests = nil; LocalWeb.resolveForTests = nil
print("PASS: LocalWeb and SearXNG (fetch: schemes, HTML to text, entities, redirects, status errors, binary types, max_chars, Stop; search: install in the background, start and wait, results, engines down, stop)")

// F6: a screen session's multiple choice, with fake engines (no Eye server). A session that cannot score says so with
// `unsupported`, for score and yesNo alike; one that scores gives each candidate's log-probability in the order asked,
// its shares sum to 1, yesNo is the share of "yes" against "no", and unsure stays nil.
struct OldScreenEngine: ScreenModelSession {
    var isOn: Bool { true }
    var profile: ScreenProfile { ScreenProfile(budget: 960, contextCrop: true, rekeyShare: 0.35, measured: false) }
    func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String? { nil }
    func stop() {}
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> { .failure(ScreenFailure("no screen")) }
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> { .failure(ScreenFailure("no screen")) }
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure> {
        .failure(ScreenFailure("no screen"))
    }
    func checkpoint(_ name: String) -> Result<Int, ScreenFailure> { .success(0) }
    func restore(_ name: String) -> Result<Int, ScreenFailure> { .success(0) }
    func reset() {}
}
struct ScoringScreenEngine: ScreenModelSession {
    let logProbs: [String: Double]
    var isOn: Bool { true }
    var profile: ScreenProfile { OldScreenEngine().profile }
    func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String? { nil }
    func stop() {}
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> { .failure(ScreenFailure("no screen")) }
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> { .failure(ScreenFailure("no screen")) }
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure> {
        .failure(ScreenFailure("no screen"))
    }
    func checkpoint(_ name: String) -> Result<Int, ScreenFailure> { .success(0) }
    func restore(_ name: String) -> Result<Int, ScreenFailure> { .success(0) }
    func reset() {}
    func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure> {
        .success(ScreenScores(scores: candidates.map { ScreenScore(candidate: $0, logProb: logProbs[$0] ?? -20) }, prefillMS: 3, totalMS: 9))
    }
}
let oldScreen: ScreenModelSession = OldScreenEngine()
if case .failure(let f) = oldScreen.score(["A", "B"], question: "Which opens Settings?", fromCheckpoint: nil) {
    expect(f.unsupported && !f.message.isEmpty, "an engine without multiple choice fails plainly as unsupported: \(f)")
} else { expect(false, "an engine without multiple choice cannot score") }
if case .failure(let f) = oldScreen.yesNo("Is the dialog closed?", fromCheckpoint: nil) {
    expect(f.unsupported, "and cannot answer yes/no either: \(f)")
} else { expect(false, "an engine without multiple choice cannot answer yes/no") }
expect(ScreenFailure("no screen").unsupported == false, "other failures are not unsupported")

let scoring: ScreenModelSession = ScoringScreenEngine(logProbs: ["A": -0.2, "B": -2.0, "none": -3.0, "yes": -0.05, "no": -3.0])
if case .success(let s) = scoring.score(["B", "A", "none"], question: "Which opens Settings?", fromCheckpoint: "clean") {
    expect(s.scores.map(\.candidate) == ["B", "A", "none"] && s.scores[1].logProb == -0.2 && s.prefillMS == 3 && s.totalMS == 9,
           "scores come in the order asked with the engine's numbers")
    expect(abs(s.shares.reduce(0, +) - 1) < 1e-9 && s.shares[1] > s.shares[0] && s.best?.candidate == "A" && (s.best?.share ?? 0) > 0.7,
           "shares sum to 1 and the best is the likeliest: \(s.shares)")
} else { expect(false, "a scoring engine scores") }
expect(ScreenScores(scores: [], prefillMS: 0, totalMS: 0).best == nil, "nothing scored has no best")
if case .success(let yn) = scoring.yesNo("Is the dialog closed?", fromCheckpoint: nil) {
    expect(yn.yes > 0.9 && yn.answer(sure: 0.9) == true && yn.totalMS == 9, "yes/no is the share of yes: \(yn.yes)")
} else { expect(false, "a scoring engine answers yes/no") }
let unsure = ScreenYesNo(yes: 0.6, prefillMS: 0, totalMS: 0)
expect(unsure.answer(sure: 0.8) == nil && unsure.answer(sure: 0.55) == true && ScreenYesNo(yes: 0.1, prefillMS: 0, totalMS: 0).answer(sure: 0.8) == false,
       "unsure is nil, so the next lane decides")
print("PASS: screen multiple choice (unsupported engines, scores in order, shares, yes/no, unsure)")

// MARK: - ModelHub API v1 (modelhub.sock: wire framing, LOCAL_PEERTOKEN, auth, infer.*, screen.session.*, cleanup)
do {
    // 1. Wire framing & DTO boundary tests (Item #1)
    if case .failure(let e) = ModelHubWire.decodeRequest(Data()) {
        expect(e.code == ModelHubErrorCode.invalidRequest, "empty request fails invalid_request")
    } else { expect(false, "empty request must fail") }
    if case .failure(let e) = ModelHubWire.decodeRequest(Data("{\"id\":\"1\"".utf8)) {
        expect(e.code == ModelHubErrorCode.invalidRequest, "truncated JSON fails invalid_request")
    } else { expect(false, "truncated JSON must fail") }
    if case .failure(let e) = ModelHubWire.decodeRequest(Data(repeating: 0x41, count: ModelHubWire.maxRequestBytes + 1)) {
        expect(e.code == ModelHubErrorCode.frameTooLarge, "oversized request fails frame_too_large")
    } else { expect(false, "oversized request must fail") }
    if case .success(let decoded) = ModelHubWire.decodeRequest(Data(#"{"id":"r1","op":"status","params":{"x":1}}"#.utf8)) {
        expect(decoded.id == "r1" && decoded.op == "status" && decoded.params?["x"]?.intValue == 1, "valid request decodes cleanly")
    } else { expect(false, "valid request should decode") }
    // Double -> Int boundary safety (2^63 rounds from Double(Int.max) and must NEVER trap!).
    expect(ModelHubJSON.double(9223372036854775808.0).intValue == nil, "2^63 double must return nil, not trap")
    expect(ModelHubJSON.double(-1e19).intValue == nil, "below Int.min double must return nil")
    expect(ModelHubJSON.double(-9223372036854775808.0).intValue == Int.min, "exact Int.min double converts cleanly")
    expect(ModelHubJSON.double(.infinity).intValue == nil && ModelHubJSON.double(.nan).intValue == nil, "inf/nan double must return nil")
    expect(ModelHubJSON.double(42.0).intValue == 42 && ModelHubJSON.double(1.5).intValue == nil, "exact integral double converts cleanly")

    // DTO round-trips
    let sampleRef = ModelRef.cloud(accountID: "acc-1", model: "claude-haiku", effort: "low")
    expect(ModelRefDTO(sampleRef).modelRef == sampleRef, "cloud ModelRefDTO round-trip")
    let localRef = ModelRef.local(recordID: "eye:mlx-community/Qwen3.5-2B-4bit")
    expect(ModelRefDTO(localRef).modelRef == localRef, "local ModelRefDTO round-trip")
    let choiceDTO = ModelHubChoiceDTO(.auto(.medium))
    expect(choiceDTO.modelChoice == .auto(.medium), "auto ModelHubChoiceDTO round-trip")
    expect(ModelHubChoiceDTO(.localOnly).modelChoice == .localOnly, "localOnly ModelHubChoiceDTO round-trip")
    let feedDTO = ScreenFeedDTO(ScreenFeed(tokens: 42, visionMS: 10, prefillMS: 20, unitPoints: 14.0, needKeyframe: false, skipped: false))
    let feedJSON = try! ModelHubJSON.from(feedDTO)
    expect((try? feedJSON.decode(ScreenFeedDTO.self)) == feedDTO, "ScreenFeedDTO round-trip")
    let ansDTO = ScreenAnswerDTO(ScreenAnswer(action: "click", mark: 3, x: 100, y: 200, point: CGPoint(x: 50, y: 60),
                                              destination: nil, direction: nil, keys: nil, text: nil, url: nil, valid: true,
                                              raw: "click 3", prefillMS: 5, decodeMS: 6, totalMS: 11, needKeyframe: false))
    expect((try? ModelHubJSON.from(ansDTO).decode(ScreenAnswerDTO.self)) == ansDTO, "ScreenAnswerDTO round-trip")
    let scoresDTO = ScreenScoresDTO(ScreenScores(scores: [ScreenScore(candidate: "yes", logProb: -0.1), ScreenScore(candidate: "no", logProb: -2.0)], prefillMS: 2, totalMS: 5))
    expect((try? ModelHubJSON.from(scoresDTO).decode(ScreenScoresDTO.self)) == scoresDTO && scoresDTO.shares.count == 2, "ScreenScoresDTO round-trip")

    // Image input validation: peer-owned regular file, symlink rejection, '..' rejection, inline base64
    let imgDir = URL(fileURLWithPath: home).appendingPathComponent("mh-img")
    try! fm.createDirectory(at: imgDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let imgFile = imgDir.appendingPathComponent("ok.png")
    let pngStub = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
    try! pngStub.write(to: imgFile)
    if case .success(let loaded) = ModelHubWire.loadImage(ModelHubImageInput(path: imgFile.path), peerUID: geteuid()) {
        expect(loaded == pngStub, "owned regular image file loads")
    } else { expect(false, "owned regular image file should load") }
    let symFile = imgDir.appendingPathComponent("link.png")
    try? fm.removeItem(at: symFile)
    try! fm.createSymbolicLink(at: symFile, withDestinationURL: imgFile)
    if case .failure(let e) = ModelHubWire.loadImage(ModelHubImageInput(path: symFile.path), peerUID: geteuid()) {
        expect(e.code == ModelHubErrorCode.invalidRequest, "symlink image rejected: \(e)")
    } else { expect(false, "symlink image must be rejected") }
    if case .failure(let e) = ModelHubWire.loadImage(ModelHubImageInput(path: imgDir.path + "/../mh-img/ok.png"), peerUID: geteuid()) {
        expect(e.code == ModelHubErrorCode.invalidRequest, "'..' path rejected")
    } else { expect(false, "'..' path must be rejected") }
    if case .failure(let e) = ModelHubWire.loadImage(ModelHubImageInput(path: imgFile.path), peerUID: geteuid() &+ 1) {
        expect(e.code == ModelHubErrorCode.forbidden, "wrong owner UID rejected")
    } else { expect(false, "wrong owner UID must be rejected") }
    if case .success(let b64) = ModelHubWire.loadImage(ModelHubImageInput(base64: pngStub.base64EncodedString()), peerUID: geteuid()) {
        expect(b64 == pngStub, "valid inline base64 image loads")
    } else { expect(false, "valid inline base64 image should load") }
    let bigB64 = Data(repeating: 0x42, count: ModelHubWire.maxInlineImageBytes + 16).base64EncodedString()
    if case .failure(let e) = ModelHubWire.loadImage(ModelHubImageInput(base64: bigB64), peerUID: geteuid()) {
        expect(e.code == ModelHubErrorCode.frameTooLarge, "oversized inline base64 rejected")
    } else { expect(false, "oversized inline base64 must be rejected") }

    // 2. Real macOS LOCAL_PEERTOKEN kernel syscall verification over a real AF_UNIX socketpair!
    var pairFDs: [Int32] = [-1, -1]
    expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pairFDs) == 0, "socketpair created")
    defer { close(pairFDs[0]); close(pairFDs[1]) }
    let audit = KernelPeerVerifier.readAuditToken(fd: pairFDs[0])
    expect(audit?.pid == getpid() && audit?.euid == geteuid(), "LOCAL_PEERTOKEN returns our real pid and euid: \(String(describing: audit))")
    // Production KernelPeerVerifier must reject this unsigned/ad-hoc test binary!
    if case .failure(let e) = KernelPeerVerifier().verify(fd: pairFDs[0]) {
        expect(e.code == ModelHubErrorCode.unauthorized, "KernelPeerVerifier rejects unsigned test binary: \(e.message)")
    } else { expect(false, "KernelPeerVerifier must reject unsigned test binary") }

    // 3. Full ModelHubServer end-to-end tests over a temp UDS (Items #2 & #3)
    final class StubVerifier: ModelHubPeerVerifier, @unchecked Sendable {
        let lock = NSLock()
        var allow = true
        var peer = ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "local.test.app", signingCertSHA256: "cert123")
        func verify(fd: Int32) -> Result<ModelHubPeer, ModelHubWireError> {
            lock.withLock {
                allow ? .success(peer) : .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "unsigned peer"))
            }
        }
    }
    final class StubAuthorizer: ModelHubAuthorizer, @unchecked Sendable {
        let lock = NSLock()
        let validToken = "tok-secret-1234"
        var revokedIDs: Set<String> = []
        let client = ModelHubClientRecord(id: "cli-eye-1", displayName: "Test Eye", bundleID: "local.test.app",
                                          signingCertSHA256: "cert123", tokenHash: ModelHubCrypto.sha256Hex("tok-secret-1234"))
        func authenticate(peer: ModelHubPeer, appName: String, token: String?, cancel: RunCancellation) -> ModelHubAuthResult {
            if token == validToken { return .approved(client: client, issuedToken: nil) }
            if token == nil { return .approved(client: client, issuedToken: validToken) }
            return .denied(code: ModelHubErrorCode.unauthorized, message: "bad token")
        }
        func isRevoked(clientID: String) -> Bool { lock.withLock { revokedIDs.contains(clientID) } }
        func allowedForScreen(_ account: Account) -> Bool { !account.isSchool }
    }
    final class TrackingCaller: ScreenCloudCall, @unchecked Sendable {
        let ref: ModelRef
        let run: RunConditions
        let lock = NSLock()
        var warmed = 0, sent = 0, cancelled = 0
        var sleepSec: Double = 0
        init(ref: ModelRef, run: RunConditions) { self.ref = ref; self.run = run }
        func warm() { lock.withLock { warmed += 1 } }
        func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
                  event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
            lock.withLock { sent += 1 }
            // Verify server stripped privileged fields and stamped external client usageKind!
            expect(run.folders == nil && run.screenTools == nil && run.permission == nil && run.steering == nil && run.hands == nil,
                   "server RunConditions has zero privileged fields")
            expect(run.usageKind == "external:cli-eye-1", "server stamped external:<clientId> usageKind: \(String(describing: run.usageKind))")
            event("launch")
            onText?("Hel")
            event("first")
            if sleepSec > 0 {
                let end = Date().addingTimeInterval(sleepSec)
                while Date() < end {
                    if cancel.isCancelled { return .failure(.failed("Cancelled")) }
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
            onText?("Hello world")
            event("result")
            event("exit")
            return .success("Hello world")
        }
        func cancel() { lock.withLock { cancelled += 1 } }
    }
    final class FakeScreenSession: ScreenModelSession, @unchecked Sendable {
        let lock = NSLock()
        var isOn: Bool { lock.withLock { _on } }
        private var _on = false
        var stoppedCount = 0
        var lastKeyframeBytes = 0
        var profile: ScreenProfile { ScreenProfile(budget: 960, contextCrop: true, rekeyShare: 0.35, measured: true) }
        func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String? {
            progress?("loading")
            lock.withLock { _on = true }
            return nil
        }
        func stop() { lock.withLock { _on = false; stoppedCount += 1 } }
        func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                      saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
            lock.withLock { lastKeyframeBytes = png.count }
            return .success(ScreenFeed(tokens: 100, visionMS: 12, prefillMS: 18, unitPoints: 14, needKeyframe: false, skipped: false))
        }
        func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
                   saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
            .success(ScreenFeed(tokens: 112, visionMS: 4, prefillMS: 6, unitPoints: nil, needKeyframe: false, skipped: false))
        }
        func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure> {
            .success(ScreenAnswer(action: "click", mark: 2, x: 500, y: 300, point: CGPoint(x: 400, y: 200),
                                  destination: nil, direction: nil, keys: nil, text: nil, url: nil, valid: true,
                                  raw: "click #2", prefillMS: 5, decodeMS: 7, totalMS: 12, needKeyframe: false))
        }
        func checkpoint(_ name: String) -> Result<Int, ScreenFailure> { .success(100) }
        func restore(_ name: String) -> Result<Int, ScreenFailure> { .success(100) }
        func reset() {}
        func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure> {
            .success(ScreenScores(scores: candidates.enumerated().map { ScreenScore(candidate: $1, logProb: $0 == 0 ? -0.1 : -3.0) }, prefillMS: 2, totalMS: 4))
        }
    }

    let verifier = StubVerifier()
    let auth = StubAuthorizer()
    // Dedicated 0700 temp directory (never chmod shared /tmp!).
    let sockDir = "/tmp/mh-rt-\(UUID().uuidString.prefix(8))"
    let sockPath = sockDir + "/s.sock"
    defer { try? fm.removeItem(atPath: sockDir) }
    let server = ModelHubServer(socketPath: sockPath, peerVerifier: verifier, authorizer: auth)
    var createdCallers: [TrackingCaller] = []
    let callerLock = NSLock()
    var nextSleep: Double = 0
    server.screenCallerFactory = { ref, run in
        let c = TrackingCaller(ref: ref, run: run)
        callerLock.withLock { c.sleepSec = nextSleep; createdCallers.append(c) }
        return c
    }
    let fakeSession = FakeScreenSession()
    server.screenSessionFactory = { _ in fakeSession }

    let personalClaude = Account(id: "mh-personal", provider: .claude, name: "Personal", dir: AccountStore.accountsDir + "/mh-personal", school: false)
    let schoolClaude = Account(id: "mh-school", provider: .claude, name: "Stanford", dir: AccountStore.accountsDir + "/mh-school", school: true)
    ModelHub.update(accounts: [personalClaude, schoolClaude], usage: [:])

    try! server.start()
    defer { server.stop() }
    var sockStat = stat()
    expect(stat(sockPath, &sockStat) == 0 && (sockStat.st_mode & 0o777) == 0o600, "modelhub.sock has 0600 permissions")

    func openClient() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        expect(fd >= 0, "socket() ok")
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        expect(rc == 0, "connect() ok")
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }
    func sendJSON(_ fd: Int32, _ req: ModelHubRequest) {
        var data = try! JSONEncoder().encode(req)
        data.append(0x0A)
        data.withUnsafeBytes { raw in _ = write(fd, raw.baseAddress!, raw.count) }
    }
    func readMsg(_ fd: Int32) -> ModelHubServerMessage? {
        var buf = Data(), b: UInt8 = 0
        while read(fd, &b, 1) == 1 {
            if b == 0x0A { break }
            buf.append(b)
        }
        return buf.isEmpty ? nil : try? JSONDecoder().decode(ModelHubServerMessage.self, from: buf)
    }
    func readUntilFinal(_ fd: Int32, id: String) -> [ModelHubServerMessage] {
        var out: [ModelHubServerMessage] = []
        while let m = readMsg(fd) {
            out.append(m)
            if m.id == id && (m.type == "ok" || m.type == "error") { break }
        }
        return out
    }

    // 3a. Failing peer verifier -> fail-closed unauthorized error and disconnect.
    verifier.lock.withLock { verifier.allow = false }
    let badPeerFD = openClient()
    let badPeerMsg = readMsg(badPeerFD)
    expect(badPeerMsg?.type == "error" && badPeerMsg?.code == ModelHubErrorCode.unauthorized, "unsigned peer rejected on accept")
    close(badPeerFD)
    verifier.lock.withLock { verifier.allow = true }

    // 3b. Unauthenticated request before hello -> unauthorized; overflow protocol -> invalid_request; wrong protocol -> protocol_mismatch.
    let c1 = openClient()
    sendJSON(c1, ModelHubRequest(id: "u1", op: "status"))
    let unauth = readMsg(c1)
    expect(unauth?.type == "error" && unauth?.code == ModelHubErrorCode.unauthorized, "op before hello rejected")
    let rawOverflow = Data("{\"id\":\"h-ov\",\"op\":\"hello\",\"params\":{\"protocol\":9223372036854775808.0,\"appName\":\"Eye\"}}\n".utf8)
    rawOverflow.withUnsafeBytes { raw in _ = write(c1, raw.baseAddress!, raw.count) }
    let ovReply = readMsg(c1)
    expect(ovReply?.type == "error" && ovReply?.code == ModelHubErrorCode.invalidRequest, "2^63 protocol returns invalid_request without crashing")
    sendJSON(c1, ModelHubRequest(id: "h-bad", op: "hello", params: ["protocol": .int(99), "appName": .string("Eye")]))
    let mismatch = readMsg(c1)
    expect(mismatch?.type == "error" && mismatch?.code == ModelHubErrorCode.protocolMismatch, "wrong protocol returns protocol_mismatch")
    sendJSON(c1, ModelHubRequest(id: "h-ok", op: "hello", params: ["protocol": .int(1), "appName": .string("Eye"), "token": .string(auth.validToken)]))
    let helloOK = readMsg(c1)
    expect(helloOK?.type == "ok" && helloOK?.data?.objectValue?["clientId"]?.stringValue == "cli-eye-1", "valid hello succeeds")

    // 3c. status & models.list & models.pick (school excluded for ALL purposes: screen AND chat/text!)
    sendJSON(c1, ModelHubRequest(id: "st", op: "status"))
    let st = readMsg(c1)
    expect(st?.type == "ok" && st?.data?.objectValue?["online"] != nil, "status returns online & defaultScreenModel")

    sendJSON(c1, ModelHubRequest(id: "ml", op: "models.list", params: ["purpose": .string("screen")]))
    let ml = readMsg(c1)
    let excluded = ml?.data?.objectValue?["excluded"]?.arrayValue ?? []
    expect(ml?.type == "ok" && excluded.contains(where: { $0.objectValue?["accountId"]?.stringValue == "mh-school" }),
           "models.list(screen) excludes school account")

    sendJSON(c1, ModelHubRequest(id: "ml-chat", op: "models.list", params: ["purpose": .string("chat")]))
    let mlChat = readMsg(c1)
    let excludedChat = mlChat?.data?.objectValue?["excluded"]?.arrayValue ?? []
    let modelsChat = mlChat?.data?.objectValue?["models"]?.arrayValue ?? []
    expect(mlChat?.type == "ok"
           && excludedChat.contains(where: { $0.objectValue?["accountId"]?.stringValue == "mh-school" })
           && !modelsChat.contains(where: { $0.objectValue?["ref"]?.objectValue?["accountId"]?.stringValue == "mh-school" }),
           "models.list(chat) also excludes school account")

    let second = Account(id: "mh-second", provider: .claude, name: "Other", dir: AccountStore.accountsDir + "/mh-second")
    ModelHub.update(accounts: [schoolClaude, personalClaude, second], usage: [:])
    func pickedID(_ previous: String? = nil, allowed: [String]? = nil) -> String? {
        var params: [String: ModelHubJSON] = ["purpose": .string("chat"), "choice": try! ModelHubJSON.from(ModelHubChoiceDTO(.auto(.small)))]
        if let previous { params["previous"] = .string(previous) }
        if let allowed { params["allowed"] = .array(allowed.map(ModelHubJSON.string)) }
        sendJSON(c1, ModelHubRequest(id: "pick-" + UUID().uuidString, op: "models.pick", params: params))
        let picked = readMsg(c1)?.data?.objectValue?["picked"]
        return picked?.objectValue?["ref"]?.objectValue?["accountId"]?.stringValue
    }
    expect(pickedID() == personalClaude.id, "models.pick without previous keeps the first eligible personal account")
    expect(pickedID(second.id) == second.id, "socket Auto keeps a previous account")
    expect(pickedID(schoolClaude.id) == personalClaude.id, "previous cannot reintroduce a school account")
    expect(pickedID(personalClaude.id, allowed: [schoolClaude.id, second.id]) == second.id, "client consent only narrows access")
    let malformed: [String: ModelHubJSON] = ["previous": .int(1), "allowed": .null, "scores": .object(["haiku": .string("bad")])]
    for (field, value) in malformed {
        sendJSON(c1, ModelHubRequest(id: "invalid-" + field, op: "models.pick", params: [
            "choice": try! ModelHubJSON.from(ModelHubChoiceDTO(.auto(.small))), field: value
        ]))
        expect(readMsg(c1)?.code == ModelHubErrorCode.invalidRequest, "models.pick rejects malformed " + field)
    }
    ModelHub.update(accounts: [personalClaude, schoolClaude], usage: [:])

    // 3d. School account MUST be forbidden for BOTH screen AND text infer.run!
    let schoolRef = try! ModelHubJSON.from(ModelRefDTO(.cloud(accountID: "mh-school", model: "claude-haiku", effort: nil)))
    sendJSON(c1, ModelHubRequest(id: "inf-school", op: "infer.run", params: [
        "ref": schoolRef, "prompt": .string("click"), "purpose": .string("screen"),
        "images": try! ModelHubJSON.from([ModelHubImageInput(base64: pngStub.base64EncodedString())])
    ]))
    let schoolRes = readMsg(c1)
    expect(schoolRes?.type == "error" && schoolRes?.code == ModelHubErrorCode.forbidden, "school account blocked on infer.run(screen)")

    sendJSON(c1, ModelHubRequest(id: "inf-school-text", op: "infer.run", params: [
        "ref": schoolRef, "previous": .string(personalClaude.id), "prompt": .string("hello"), "purpose": .string("text")
    ]))
    let schoolTextRes = readMsg(c1)
    expect(schoolTextRes?.type == "error" && schoolTextRes?.code == ModelHubErrorCode.forbidden, "school account blocked on infer.run(text)")

    // 3e. infer.warm + infer.run streaming + warm caller reuse!
    let personalRef = try! ModelHubJSON.from(ModelRefDTO(.cloud(accountID: "mh-personal", model: "claude-haiku", effort: nil)))
    sendJSON(c1, ModelHubRequest(id: "w1", op: "infer.warm", params: ["callerId": .string("slot-1"), "ref": personalRef, "purpose": .string("screen")]))
    expect(readMsg(c1)?.type == "ok", "infer.warm succeeds")
    expect(callerLock.withLock { createdCallers.count == 1 && createdCallers[0].warmed == 1 }, "warm() called once")

    sendJSON(c1, ModelHubRequest(id: "r1", op: "infer.run", params: [
        "callerId": .string("slot-1"), "ref": personalRef, "previous": .string(schoolClaude.id), "prompt": .string("what is on screen?"),
        "purpose": .string("screen"), "ephemeral": .bool(true), "stream": .bool(true),
        "images": try! ModelHubJSON.from([ModelHubImageInput(path: imgFile.path)])
    ]))
    let streamMsgs = readUntilFinal(c1, id: "r1")
    expect(streamMsgs.contains(where: { $0.type == "event" && $0.name == "first" }), "stream sent first event")
    expect(streamMsgs.contains(where: { $0.type == "chunk" && $0.text == "Hel" }), "stream sent chunk")
    expect(streamMsgs.last?.type == "ok" && streamMsgs.last?.data?.objectValue?["text"]?.stringValue == "Hello world", "stream finished with ok text")
    expect(callerLock.withLock { createdCallers.count == 1 && createdCallers[0].sent == 1 }, "warm caller reused without recreating")

    // 3f. Mid-stream cancel interrupts in-flight infer.run immediately!
    callerLock.withLock { nextSleep = 10.0 }
    sendJSON(c1, ModelHubRequest(id: "w2", op: "infer.warm", params: ["callerId": .string("slot-slow"), "ref": personalRef]))
    expect(readMsg(c1)?.type == "ok", "slow caller warmed")
    sendJSON(c1, ModelHubRequest(id: "r-slow", op: "infer.run", params: [
        "callerId": .string("slot-slow"), "ref": personalRef, "prompt": .string("slow"),
        "images": try! ModelHubJSON.from([ModelHubImageInput(base64: pngStub.base64EncodedString())])
    ]))
    // Wait until first event confirms worker is running, then send cancel on the SAME persistent connection!
    var sawLaunch = false
    while let m = readMsg(c1) {
        if m.id == "r-slow" && m.type == "event" && m.name == "first" { sawLaunch = true; break }
    }
    expect(sawLaunch, "slow call started streaming")
    sendJSON(c1, ModelHubRequest(id: "c-slow", op: "cancel", params: ["target": .string("r-slow")]))
    var gotCancelOK = false, gotSlowCancelled = false
    let cancelDeadline = Date().addingTimeInterval(3)
    while Date() < cancelDeadline && (!gotCancelOK || !gotSlowCancelled) {
        guard let m = readMsg(c1) else { break }
        if m.id == "c-slow" && m.type == "ok" && m.data?.objectValue?["cancelled"]?.boolValue == true { gotCancelOK = true }
        if m.id == "r-slow" && m.type == "error" && m.code == ModelHubErrorCode.cancelled { gotSlowCancelled = true }
    }
    expect(gotCancelOK && gotSlowCancelled, "cancel interrupted slow infer.run immediately on persistent connection")
    callerLock.withLock { nextSleep = 0 }

    // 3g. Local screen session full round-trip: start -> keyframe -> delta -> decide -> checkpoint -> restore -> score -> reset
    sendJSON(c1, ModelHubRequest(id: "ss-start", op: "screen.session.start", params: ["sessionId": .string("s1")]))
    let ssStart = readUntilFinal(c1, id: "ss-start")
    expect(ssStart.contains(where: { $0.type == "progress" && $0.text == "loading" }) && ssStart.last?.type == "ok",
           "screen.session.start streamed progress and returned profile")
    sendJSON(c1, ModelHubRequest(id: "ss-kf", op: "screen.session.keyframe", params: [
        "sessionId": .string("s1"), "image": try! ModelHubJSON.from(ModelHubImageInput(path: imgFile.path)),
        "screen": .object(["w": .double(1440), "h": .double(900)]), "budget": .int(960), "priority": .string("normal")
    ]))
    expect(readMsg(c1)?.data?.objectValue?["tokens"]?.intValue == 100 && fakeSession.lastKeyframeBytes == pngStub.count, "keyframe round-trip")
    sendJSON(c1, ModelHubRequest(id: "ss-delta", op: "screen.session.delta", params: [
        "sessionId": .string("s1"),
        "crops": try! ModelHubJSON.from([ModelHubCropInput(image: ModelHubImageInput(base64: pngStub.base64EncodedString()), rect: ScreenRectDTO(x: 0, y: 0, w: 100, h: 100))]),
        "budget": .int(200)
    ]))
    expect(readMsg(c1)?.data?.objectValue?["tokens"]?.intValue == 112, "delta round-trip")
    // delta rejects > maxImagesPerRequest (3) crops
    let fourCrops = Array(repeating: ModelHubCropInput(image: ModelHubImageInput(base64: pngStub.base64EncodedString()), rect: ScreenRectDTO(x: 0, y: 0, w: 10, h: 10)), count: 4)
    sendJSON(c1, ModelHubRequest(id: "ss-delta-4", op: "screen.session.delta", params: [
        "sessionId": .string("s1"), "crops": try! ModelHubJSON.from(fourCrops), "budget": .int(200)
    ]))
    expect(readMsg(c1)?.code == ModelHubErrorCode.invalidRequest, "delta enforces maxImagesPerRequest = 3")
    sendJSON(c1, ModelHubRequest(id: "ss-dec", op: "screen.session.decide", params: ["sessionId": .string("s1"), "goal": .string("open settings")]))
    expect(readMsg(c1)?.data?.objectValue?["action"]?.stringValue == "click", "decide round-trip")
    sendJSON(c1, ModelHubRequest(id: "ss-cp", op: "screen.session.checkpoint", params: ["sessionId": .string("s1"), "name": .string("clean")]))
    expect(readMsg(c1)?.data?.objectValue?["tokens"]?.intValue == 100, "checkpoint round-trip")
    sendJSON(c1, ModelHubRequest(id: "ss-rs", op: "screen.session.restore", params: ["sessionId": .string("s1"), "name": .string("clean")]))
    expect(readMsg(c1)?.data?.objectValue?["tokens"]?.intValue == 100, "restore round-trip")
    sendJSON(c1, ModelHubRequest(id: "ss-sc", op: "screen.session.score", params: [
        "sessionId": .string("s1"), "candidates": .array([.string("yes"), .string("no")]), "question": .string("done?")
    ]))
    let scMsg = readMsg(c1)
    expect(scMsg?.type == "ok" && (scMsg?.data?.objectValue?["shares"]?.arrayValue?.first?.doubleValue ?? 0) > 0.9, "score round-trip")
    sendJSON(c1, ModelHubRequest(id: "ss-rst", op: "screen.session.reset", params: ["sessionId": .string("s1")]))
    expect(readMsg(c1)?.type == "ok", "reset round-trip")

    // 3g-2. Real fake-CLI subprocess test via ModelHub.stream (NO screenCallerFactory mock!)
    let savedFactory = server.screenCallerFactory
    server.screenCallerFactory = nil
    let realStreamLines = [
        #"{"type":"system","subtype":"init","model":"claude-haiku-test"}"#,
        #"{"type":"stream_event","event":{"type":"message_start"}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Real "}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"CLI!"}}}"#,
        #"{"type":"stream_event","event":{"type":"message_stop"}}"#,
        #"{"type":"result","result":"Real CLI!","is_error":false}"#,
    ].joined(separator: "\n") + "\n"
    try! realStreamLines.write(to: fake.appendingPathComponent("stream.jsonl"), atomically: true, encoding: .utf8)
    setenv("FAKE_MODE", "stream", 1); setenv("FAKE_DIR", fake.path, 1)
    defer { unsetenv("FAKE_MODE"); unsetenv("FAKE_DIR"); server.screenCallerFactory = savedFactory }
    sendJSON(c1, ModelHubRequest(id: "r-real-cli", op: "infer.run", params: [
        "ref": personalRef, "prompt": .string("say hi"), "purpose": .string("text"),
        "ephemeral": .bool(true), "stream": .bool(true)
    ]))
    let realCliMsgs = readUntilFinal(c1, id: "r-real-cli")
    expect(realCliMsgs.contains(where: { $0.type == "chunk" && ($0.text?.contains("Real") == true) })
           && realCliMsgs.last?.type == "ok" && realCliMsgs.last?.data?.objectValue?["text"]?.stringValue == "Real CLI!",
           "real fake-CLI subprocess streams chunks and finishes over modelhub.sock: \(realCliMsgs)")
    unsetenv("FAKE_MODE"); unsetenv("FAKE_DIR")
    server.screenCallerFactory = savedFactory

    // 3g-3. Concurrent second client stays healthy while first client closes!
    let c2 = openClient()
    defer { close(c2) }
    sendJSON(c2, ModelHubRequest(id: "h2", op: "hello", params: ["protocol": .int(1), "appName": .string("Skyfall"), "token": .string(auth.validToken)]))
    expect(readMsg(c2)?.type == "ok", "second concurrent client authenticated")
    expect(server.activeConnectionCount == 2, "two simultaneous connections active")

    // 3h. Client 1 EOF automatically cancels its active callers and stops its local screen session, leaving Client 2 intact!
    close(c1)
    let cleanupDeadline = Date().addingTimeInterval(3)
    while Date() < cleanupDeadline && (fakeSession.isOn || server.activeConnectionCount > 1) {
        Thread.sleep(forTimeInterval: 0.05)
    }
    expect(!fakeSession.isOn && fakeSession.stoppedCount == 1, "disconnect automatically stops local screen session")
    expect(callerLock.withLock { createdCallers.allSatisfy { $0.cancelled >= 1 } }, "disconnect automatically cancels warm callers")
    expect(server.activeConnectionCount == 1, "closing client 1 leaves client 2 active")
    sendJSON(c2, ModelHubRequest(id: "st2", op: "status"))
    expect(readMsg(c2)?.type == "ok", "client 2 still responds after client 1 disconnected")
    print("PASS: ModelHub API v1 (framing, Double->Int boundary, DTOs, image guards, LOCAL_PEERTOKEN, auth, streaming, real CLI, cancel, school block all purposes, screen.session.*, concurrent clients, EOF cleanup)")
}

guard let fixture = ScreenModelCheck.fixture else { fatalError("FAIL: app resources have mlx_eye/check.json") }
expect(fixture.goals.count == 5 && fixture.goals.allSatisfy { g in fixture.boxes.contains { $0.label == g.target } }, "every goal names a drawn box")
