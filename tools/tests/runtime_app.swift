import Foundation
import Darwin
import AIAccounts
import AIRuntime
import AIWorkspace
import AISpaces
@testable import AIChat

// The Runtime's promises through the app's own way in: `Discussion.requestDebate` builds `RunConditions.app` and the
// folder rules, and a fake command line tool (ModelHub.toolForTests) is started as the AI's own. runtime_contract.swift
// checks the same promises with hand-made conditions; the app's other tests skip the process (launchForTests,
// replyForTests, fake sessions), so without this file six of them were caught only by the module's own test:
// Stop (F1), the process group at the end (F2), the time limit (F3), a stopped session (F6), a program that left the
// tool's group (F7) and the tool's error message (F8). Gemini is left out (it would touch agy's real settings).
func testRuntimeThroughApp() {
    let fm = FileManager.default
    let fake = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("runtime-app")
    try? fm.removeItem(at: fake)
    try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
    let script = fake.appendingPathComponent("cli")
    // The app makes the tool's environment, so the fake reads what to do from the file "mode" next to it.
    try! (#"""
    #!/bin/sh
    D='\#(fake.path)'
    printf '%s\n' "$@" > "$D/args"
    cat > "$D/stdin"
    sid=""; prev=""; for a in "$@"; do
      { [ "$prev" = "--session-id" ] || [ "$prev" = "--resume" ]; } && sid="$a"
      prev="$a"
    done
    case "$(cat "$D/mode")" in
      sleep) echo $$ > "$D/pid"; sh -c 'echo $$ > "$1/child"; exec sleep 20' sh "$D" &
             /usr/bin/perl -e 'setpgrp(0, 0); exec @ARGV' sh -c 'echo $$ > "$1/stray"; exec sleep 20' sh "$D" &
             wait ;;
      group) # project_process.py's own watchdog (this tool's child) goes first, so only the app's group stop is left.
             /usr/bin/pgrep -P $$ > "$D/watchdog"; for p in $(cat "$D/watchdog"); do kill -9 "$p"; done
             sh -c 'echo $$ > "$1/child"; exec sleep 20' sh "$D" </dev/null >/dev/null 2>&1 &
             # A new program can take seconds to start on a busy Mac: answering before the child wrote its pid let
             # the app stop it unseen, and the check failed with nothing wrong (RC 133 in the full test).
             n=0; while [ ! -s "$D/child" ] && [ $n -lt 1000 ]; do sleep 0.01; n=$((n+1)); done
             echo 'left one' ;;
      fail) echo "boom from the tool" >&2; exit 3 ;;
      session) printf '{"type":"result","session_id":"%s","is_error":false,"result":"session answer"}\n' "$sid" ;;
      slow) echo $$ > "$D/pid"; exec sleep 20 ;;
    esac
    """#).write(to: script, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    // Inside project work the marker is inherited, and with it Stop ends the group first (runtime_contract checks
    // that apart): taken off here, so each layer is the one under test.
    let marker = ProcessInfo.processInfo.environment["AI_ILLUMINATI_PROJECT_PROCESS"]
    unsetenv("AI_ILLUMINATI_PROJECT_PROCESS")
    ModelHub.toolForTests = script.path
    defer {
        ModelHub.toolForTests = nil
        if let marker { setenv("AI_ILLUMINATI_PROJECT_PROCESS", marker, 1) }
    }

    func mode(_ name: String) {
        for file in ["args", "stdin", "pid", "child", "stray", "watchdog"] { try? fm.removeItem(at: fake.appendingPathComponent(file)) }
        try! name.write(to: fake.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    }
    func read(_ name: String) -> String { (try? String(contentsOf: fake.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    func pid(_ name: String) -> pid_t? { pid_t(read(name).trimmingCharacters(in: .whitespacesAndNewlines)) }
    func gone(_ name: String, within seconds: Double = 3) -> Bool {
        guard let pid = pid(name) else { return false }   // never started: nothing was checked
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if kill(pid, 0) != 0 { return true }; Thread.sleep(forTimeInterval: 0.05) }
        return false
    }
    // Stop once the fake tool has written these pid files (at most 10 s): a Stop before that would check nothing.
    // Returns when Stop was pressed, so "at once" is measured from there.
    func stop(_ token: DebateCancellation, after names: [String]) -> () -> Date {
        let lock = NSLock(); var at = Date.distantFuture
        DispatchQueue.global().async {
            let end = Date().addingTimeInterval(10)
            while Date() < end && names.contains(where: { pid($0) == nil }) { Thread.sleep(forTimeInterval: 0.05) }
            lock.lock(); at = Date(); lock.unlock()
            token.cancel()
        }
        return { lock.lock(); defer { lock.unlock() }; return at }
    }
    func leftovers() { for name in ["pid", "child", "stray"] { if let pid = pid(name) { kill(pid, SIGKILL) } } }
    func failure(_ result: Result<String, ModelFailure>) -> ModelFailure? { if case .failure(let f) = result { return f }; return nil }

    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("runtime-app-root")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    let claude = Account(id: "runtime-app-claude", provider: .claude, name: "Claude", dir: AccountStore.accountsDir + "/runtime-app-claude")
    let codex = Account(id: "runtime-app-codex", provider: .codex, name: "ChatGPT", dir: AccountStore.accountsDir + "/runtime-app-codex")
    let model = AppModel()
    model.accounts = [claude, codex]
    model.sharedFolders = []
    let chat = Discussion(model: model)
    let folder = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)])

    for account in [claude, codex] {
        let name = account.provider.rawValue
        // F1, F7: Stop while the tool runs ends the answer at once, the tool, what it started, and a program it
        // started in a group of its own.
        mode("sleep")
        let token = DebateCancellation()
        let pressed = stop(token, after: ["pid", "child", "stray"])
        expect(failure(chat.requestDebate(answerTurn(chat), account, "Say hi.", 60, token, workspace: folder)) != nil, "\(name): Stop fails the answer (app)")
        expect(Date().timeIntervalSince(pressed()) < 4, "\(name): Stop ends the answer at once (app)")
        expect(gone("pid") && gone("child"), "\(name): Stop ends the tool and what it started (app)")
        expect(gone("stray"), "\(name): Stop ends a program the tool started in a group of its own (app)")
        leftovers()

        // F3: the time limit the app asks for is kept; the tool and its programs are ended. A late start (seen: 3 s
        // before the tool ran a line) can use up the limit before the programs exist, which checks nothing: again,
        // at most 3 times.
        for _ in 0..<3 {
            mode("sleep")
            let started = Date()
            if case .timedOut? = failure(chat.requestDebate(answerTurn(chat), account, "Say hi.", 1.5, DebateCancellation(), workspace: folder)) {}
            else { expect(false, "\(name): a slow tool times out (app)") }
            expect(Date().timeIntervalSince(started) < 6, "\(name): the time limit is kept (app)")
            if !["pid", "child", "stray"].contains(where: { pid($0) == nil }) { break }
        }
        expect(gone("pid") && gone("child") && gone("stray"), "\(name): a timed-out tool and its programs are ended (app)")
        leftovers()

        // F8: the tool's own error message reaches the app.
        mode("fail")
        if case .failed(let why)? = failure(chat.requestDebate(answerTurn(chat), account, "Say hi.", 30, DebateCancellation(), workspace: folder)) {
            expect(why.contains("boom from the tool"), "\(name): a failed tool's message reaches the app: \(why)")
        } else { expect(false, "\(name): a tool that exits with an error is a failure (app)") }

        // F2: project work (project_process.py's group); with its watchdog gone, the app's run still stops the
        // whole group when the answer ends. Two layers, each checked: the watchdog was there, the group is stopped.
        mode("group")
        var off = WorkspaceBinding(roots: folder.roots, level: .execute, projectRunID: UUID(), projectGeneration: 1); off.fullAuto = false
        let answer = try? chat.requestDebate(answerTurn(chat), account, "Say hi.", 30, DebateCancellation(), workspace: off).get()
        expect(account.provider == .codex || answer == "left one", "\(name): project work answers (app): \(answer ?? "failure")")
        expect(read("watchdog").split(separator: "\n").count == 1, "\(name): project work runs under project_process.py's watchdog (app)")
        expect(gone("child", within: 2), "\(name): project work's process group is stopped when the answer ends (app)")
        leftovers()
    }

    // F6: a session answer that was stopped is not kept: the next message starts a new session, not a resume.
    let sessions = Discussion(model: model)
    sessions.activeSessionRoom = sessions.currentID   // a room the app does not know is locked (Enterprise)
    let prompt = "source\n[SOLO TURN]\nanswer"
    mode("session")
    let firstAnswer = sessions.requestDebate(answerTurn(sessions), claude, prompt, 30, DebateCancellation())
    expect((try? firstAnswer.get()) == "session answer", "a session answer (app): \(firstAnswer)")
    let first = read("args").split(separator: "\n").map(String.init)
    expect(first.contains("--session-id"), "the first message starts a session (app): \(first)")
    mode("session")
    _ = sessions.requestDebate(answerTurn(sessions), claude, prompt, 30, DebateCancellation())
    expect(read("args").split(separator: "\n").contains("--resume"), "the next message resumes it (app)")
    mode("slow")
    let stopped = DebateCancellation()
    _ = stop(stopped, after: ["pid"])
    expect(failure(sessions.requestDebate(answerTurn(sessions), claude, prompt, 60, stopped)) != nil && gone("pid"), "Stop ends a session answer (app)")
    mode("session")
    _ = sessions.requestDebate(answerTurn(sessions), claude, prompt, 30, DebateCancellation())
    let after = read("args").split(separator: "\n").map(String.init)
    expect(after.contains("--session-id") && !after.contains("--resume"), "after a stopped answer the next message starts a new session (app): \(after)")
    leftovers()
    print("PASS: Runtime through the app (Stop, a program in its own group, time limit, the tool's error, project work's group, a stopped session)")
}

// Stage 5 through the app: a local account with hands gets `RunConditions.app`'s hands, which open the app's own
// file bridge (workspace_mcp.py) on the answer's folders, with the same rules as the CLIs: a folder of its own may be
// changed, a linked folder that is only read may not. A model (LocalHands.sendForTests) that reads and patches through
// Answerer.ask changes the file on disk; without hands there are none.
func testLocalHandsThroughApp() {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("local-hands")
    try? fm.removeItem(at: base)
    let work = base.appendingPathComponent("work"), shared = base.appendingPathComponent("shared")
    try! fm.createDirectory(at: work, withIntermediateDirectories: true)
    try! fm.createDirectory(at: shared, withIntermediateDirectories: true)
    try! "def add(a, b):\n    return a - b\n".write(to: work.appendingPathComponent("calc.py"), atomically: true, encoding: .utf8)
    try! "notes\n".write(to: shared.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    let account = Account(id: "hands-app", provider: .ollama, name: "Qwen", model: "qwen-test:8b")
    // As the chat lists them: its own folder first (the bridge's root 0, where a bare relative path would go), then the linked ones.
    let room = UUID()
    let own = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("chats/\(room.uuidString).work/files")
    try! fm.createDirectory(at: own, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: own.deletingLastPathComponent()) }
    let ownRoot = WorkspaceRoot(path: own.path, directory: true, writable: true)
    let binding = WorkspaceBinding(roots: [ownRoot, WorkspaceRoot(path: work.path, directory: true, writable: true), WorkspaceRoot(path: shared.path, directory: true)])
    let invocation = WorkspaceInvocation(binding: binding, room: room)
    LocalHands.set(false, for: account)
    expect(RunConditions.app(account, invocation).hands == nil, "no hands while they are turned off")
    LocalHands.set(true, for: account)
    // Stage 8: a plain chat (its own folder and the Spaces folder) gets hands too, working in its own folder.
    let plainChat = WorkspaceInvocation(binding: WorkspaceBinding(roots: [ownRoot, WorkspaceRoot(path: SpaceStore.root.path, directory: true, writable: true)]), room: room)
    let plainTools = RunConditions.app(account, plainChat).hands?(nil, .medium)
    expect(plainTools?.folder == own.path && plainTools?.writes == true, "a plain chat's hands work in the chat's own folder: \(String(describing: plainTools?.folder))")
    plainTools?.close()
    defer { LocalHands.set(false, for: account); LocalHands.sendForTests = nil }
    let run = RunConditions.app(account, invocation)
    guard let tools = run.hands?(nil, .medium) else { expect(false, "hands open the app's file bridge"); return }
    expect(tools.folder == work.path && tools.others == [own.path, shared.path] && tools.writes && tools.offered.contains("edit_file"),
           "the folder of its own leads, the other linked folder is named: \(tools.folder) \(tools.others) \(tools.offered)")
    let denied = tools.call("write_file", ["path": shared.appendingPathComponent("notes.txt").path, "content": "changed"])
    expect(denied.failed && (try? String(contentsOf: shared.appendingPathComponent("notes.txt"), encoding: .utf8)) == "notes\n",
           "a linked folder that is only read is not changed through the hands: \(denied.text)")
    tools.close()
    var replies: [[String: Any]] = [
        ["tool_calls": [["id": "a1", "type": "function", "function": ["name": "read_file", "arguments": #"{"path": "calc.py"}"#]]]],
        ["tool_calls": [["id": "a2", "type": "function", "function": ["name": "patch", "arguments": #"{"path": "calc.py", "old_string": "return a - b", "new_string": "return a + b"}"#]]]],
        ["content": "Fixed add()."]]
    var sent: [[String: Any]] = []
    LocalHands.sendForTests = { body, _, _ in sent.append(body); return .success(["choices": [["message": replies.isEmpty ? ["content": ""] : replies.removeFirst()]]]) }
    let answer = ModelHub.ask(account, ModelRequest(prompt: "fix add in calc.py", run: run), cancel: nil, progress: nil)
    let results = (sent.last?["messages"] as? [[String: Any]] ?? []).filter { $0["role"] as? String == "tool" }.compactMap { $0["content"] as? String }
    expect((try? answer.get()) == "Fixed add()." && (try? String(contentsOf: work.appendingPathComponent("calc.py"), encoding: .utf8)) == "def add(a, b):\n    return a + b\n"
           && results.first?.hasPrefix("1|def add(a, b):") == true && results.last?.contains("+    return a + b") == true
           && !fm.fileExists(atPath: own.appendingPathComponent("calc.py").path),
           "the loop reads and patches the real file in the linked folder (not the chat's own) through the app's bridge: \(answer) \(results)")
    let readOnly = WorkspaceInvocation(binding: WorkspaceBinding(roots: [ownRoot, WorkspaceRoot(path: shared.path, directory: true)]), room: room)
    let viewTools = RunConditions.app(account, readOnly).hands?(nil, .medium)
    expect(viewTools?.folder == shared.path && viewTools?.writes == false, "a linked folder that is only read gets no patch or write_file, even with the chat's folder writable")
    viewTools?.close()
    try? fm.removeItem(at: base)
}

// Stage 8 through the app: every local model's hands get the finding tools, the syntax check and the web (the AI's web
// switch on), the terminal only where a CLI gets a shell (Write + execute, terminal switch on), the bridge's own tool list
// for tool_search; and the loop's new parts with a fake bridge: tool_search/tool_call, todo_list kept, a <tool_call> left
// in the text, write_file refused on an unread file, clarify's question to the inbox, a helper, and the one reply when the
// model takes no tools.
func testLocalToolsStage8() {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("local-tools")
    try? fm.removeItem(at: base)
    let work = base.appendingPathComponent("work")
    try! fm.createDirectory(at: work.appendingPathComponent("src"), withIntermediateDirectories: true)
    try! "print('hi')\n".write(to: work.appendingPathComponent("src/app.py"), atomically: true, encoding: .utf8)
    try! "x = (\n".write(to: work.appendingPathComponent("src/broken.py"), atomically: true, encoding: .utf8)
    defer { try? fm.removeItem(at: base) }
    let account = Account(id: "tools-app", provider: .ollama, name: "Qwen", model: "qwen-test:8b")
    LocalHands.set(true, for: account)
    defer { LocalHands.set(false, for: account); LocalHands.sendForTests = nil; AICapabilities.set(.on, for: account, .web); AICapabilities.set(.on, for: account, .terminal) }
    var binding = WorkspaceBinding(roots: [WorkspaceRoot(path: work.path, directory: true, writable: true)])
    binding.level = .write
    let room = UUID()
    guard let written = RunConditions.app(account, WorkspaceInvocation(binding: binding, room: room)).hands?(nil, .medium) else { expect(false, "hands open"); return }
    expect(["find_files", "list_dir", "spotlight_search", "check_syntax", "web_search", "web_fetch"].allSatisfy(written.offered.contains) && !written.offered.contains("terminal")
           && !written.listed.isEmpty, "the finding tools, the syntax check and the web, no terminal below execute, and the bridge's list: \(written.offered)")
    let found = written.call("find_files", ["pattern": "**/*.py", "sort": "name"])
    expect(!found.failed && found.text.contains("src/app.py") && found.text.contains("src/broken.py"), "find_files goes to FileFinder in the answer's folder: \(found.text)")
    let broken = written.call("check_syntax", ["path": work.appendingPathComponent("src/broken.py").path])
    let fine = written.call("check_syntax", ["path": work.appendingPathComponent("src/app.py").path])
    expect(broken.failed && !fine.failed && written.call("check_syntax", ["path": "/etc/hosts"]).failed, "check_syntax: a broken file fails, a good one passes, outside the folders refused: \(broken.text)")
    written.close()
    // The terminal, like a CLI's shell: Write + execute, once the answer's backup is made (Undo covers what it changes).
    binding.level = .execute
    let backup = try! WorkspaceBackup.begin(binding, room: room, runID: UUID()).directory
    let executingCall = WorkspaceInvocation(binding: binding, room: room, readOnly: false, backupPath: backup)
    let executing = RunConditions.app(account, executingCall).hands?(nil, .medium)
    let ran = executing?.call("terminal", ["command": "echo stage8 && pwd"])
    expect(executing?.offered.contains("terminal") == true && ran?.failed == false && ran?.text.contains("stage8") == true && ran?.text.contains(work.path) == true,
           "at Write + execute the terminal runs in the folder: \(String(describing: ran?.text))")
    executing?.close()
    // A small model in the same folder only looks: reading, finding and the web, no writing, terminal, check or app tools.
    let looking = RunConditions.app(account, executingCall).hands?(nil, .small)
    let lookingWrite = looking?.call("write_file", ["path": work.appendingPathComponent("src/app.py").path, "content": "x"])
    expect(looking.map { !$0.writes && $0.listed.isEmpty && Set($0.offered).isSubset(of: LocalToolsApp.looking) && $0.offered.contains("read_document")
                         && $0.offered.contains("web_search") && !$0.offered.contains("terminal") && !$0.offered.contains("edit_file") } == true
           && lookingWrite?.failed == true && (try? String(contentsOf: work.appendingPathComponent("src/app.py"), encoding: .utf8)) == "print('hi')\n",
           "a small model: only looking tools, and a write by name is refused: \(String(describing: looking?.offered))")
    looking?.close()
    AICapabilities.set(.off, for: account, .terminal); AICapabilities.set(.off, for: account, .web)
    let switchedOff = RunConditions.app(account, executingCall).hands?(nil, .medium)
    expect(switchedOff.map { !$0.offered.contains("terminal") && !$0.offered.contains("web_search") && !$0.offered.contains("web_fetch") } == true,
           "the AI's terminal and web switches off: neither is offered: \(String(describing: switchedOff?.offered))")
    switchedOff?.close()

    // The loop's parts with a fake bridge (the same Answerer path as a real answer).
    var files = ["/f/a.txt": "alpha\n"]
    var calls: [String] = []
    let listed: [[String: Any]] = [["name": "project_memory_search", "description": "Search the project's shared memory notes", "inputSchema": ["type": "object", "properties": ["query": ["type": "string"]], "required": ["query"]]],
                                   ["name": "read_document", "description": "covered"]]
    func fakeCall(_ name: String, _ arguments: [String: Any]) -> LocalAgent.Output {
        calls.append(name)
        let path = arguments["path"] as? String ?? ""
        switch name {
        case "read_document":
            guard let text = files[path] else { return LocalAgent.Output(#"{"read_failed": {"error": "No such file"}}"#, failed: true) }
            return LocalAgent.Output(String(decoding: try! JSONSerialization.data(withJSONObject: ["text": "[lines 1-1 of 1]\n" + text, "total_lines": 1, "next_offset": NSNull()]), as: UTF8.self))
        case "write_file": files[path] = arguments["content"] as? String; return LocalAgent.Output(#"{"bytes": 1}"#)
        case "project_memory_search": return LocalAgent.Output("note: use λ/4 layers")
        default: return LocalAgent.Output("no", failed: true)
        }
    }
    var run = RunConditions()
    run.hands = { _, _ in LocalHands.Tools(folder: "/f", writes: true, call: fakeCall, offered: ["read_document", "write_file", "edit_file", "project_memory_search"], listed: listed) }
    var bodies: [[String: Any]] = []
    func model(_ replies: [[String: Any]]) -> LocalAgent.Send {
        var left = replies
        return { body, _, _ in bodies.append(body); return .success(["choices": [["message": left.isEmpty ? ["content": ""] : left.removeFirst()]]]) }
    }
    func call(_ id: String, _ name: String, _ arguments: String) -> [String: Any] { ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]] }
    UserDefaults.app.set(false, forKey: "localEnabled")
    defer { UserDefaults.app.removeObject(forKey: "localEnabled") }
    LocalHands.sendForTests = model([
        ["tool_calls": [call("t1", "tool_search", #"{"query": "memory notes"}"#)]],
        ["tool_calls": [call("t2", "tool_call", #"{"name": "project_memory_search", "arguments": {"query": "layers"}}"#), call("t3", "todo_list", #"{"todos": [{"id": "1", "content": "write b", "status": "in_progress"}]}"#)]],
        ["content": "Writing.\n<tool_call>\n{\"name\": \"write_file\", \"arguments\": {\"path\": \"a.txt\", \"content\": \"beta\"}}\n</tool_call>"],
        ["tool_calls": [call("t5", "read_file", #"{"path": "a.txt"}"#)]],
        ["content": "<tool_call><function=write_file><parameter=path>a.txt</parameter><parameter=content>beta\n</parameter></function></tool_call>"],
        ["tool_calls": [call("t7", "clarify", #"{"question": "Keep alpha too?", "choices": ["yes", "no"]}"#)]],
        ["content": "I need one answer from you."]])
    let answer = ModelHub.ask(account, ModelRequest(prompt: "write beta to a.txt", run: run), cancel: nil, progress: nil)
    let results = (bodies.last?["messages"] as? [[String: Any]] ?? []).filter { $0["role"] as? String == "tool" }.compactMap { $0["content"] as? String }
    let offered = ((bodies.first?["tools"] as? [[String: Any]]) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
    expect(offered.contains("tool_search") && offered.contains("tool_call") && !offered.contains("project_memory_search") && offered.contains("todo_list"),
           "the app's other tools wait behind tool_search: \(offered)")
    expect(results.count >= 6 && results[0].contains("project_memory_search") && results[0].contains("query*") && !results[0].contains("read_document")
           && results[1].contains("λ/4") && results[2].contains("[>] 1. write b"),
           "tool_search lists the app's tools (not the covered ones), tool_call calls one, todo_list keeps the plan: \(results.prefix(3))")
    expect(results[3].contains("have not read") && files["/f/a.txt"] == "beta" && results[5].contains("bytes_written"),
           "a <tool_call> left in the text runs; write_file is refused on an unread file, then goes through after read_file (Qwen Coder's <function=> form): \(results) \(files)")
    expect((try? answer.get())?.hasSuffix("<needs-you>Keep alpha too? (yes / no)</needs-you>") == true, "clarify's question goes to the inbox: \(answer)")

    // A helper: delegate_task runs a fresh loop with the reading tools only, and its report comes back as the result.
    bodies = []
    LocalHands.sendForTests = model([
        ["tool_calls": [call("d1", "delegate_task", #"{"task": "what is in a.txt?"}"#)]],
        ["tool_calls": [call("d2", "read_file", #"{"path": "a.txt"}"#)]],
        ["content": "a.txt says beta."],
        ["content": "It says beta."]])
    let delegated = ModelHub.ask(account, ModelRequest(prompt: "what is in a.txt?", run: run), cancel: nil, progress: nil)
    let helperTools = ((bodies.count > 1 ? bodies[1]["tools"] as? [[String: Any]] : nil) ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
    let delegateResult = (bodies.last?["messages"] as? [[String: Any]] ?? []).last { $0["role"] as? String == "tool" }?["content"] as? String ?? ""
    expect((try? delegated.get()) == "It says beta." && delegateResult == "a.txt says beta." && helperTools.contains("read_file") && !helperTools.contains("write_file")
           && !helperTools.contains("delegate_task"), "the helper reads in its own context and reports: \(helperTools) \(delegateResult)")

    // A model that takes no tools (its first request fails before any call): the one reply answers instead.
    bodies = []
    LocalHands.sendForTests = { body, _, _ in bodies.append(body); return .failure(.failed("registry.ollama.ai/library/gemma3 does not support tools")) }
    let fellBack = ModelHub.ask(account, ModelRequest(prompt: "hi", run: run), cancel: nil, progress: nil)
    var fellText = ""
    if case .failure(let why) = fellBack { fellText = "\(why)" }
    expect(bodies.count == 1 && !fellText.isEmpty && !fellText.contains("does not support tools"),
           "a model without tools falls back to the one reply (here: local models off): \(fellBack)")
    print("PASS: Local tools stage 8 (finding, syntax check, terminal at execute, web switch, tool_search, todo_list, <tool_call> text, read guard, clarify, helper, fallback)")
}
