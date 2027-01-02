import Foundation

// Codex answers the user watches (with progress) run through `codex app-server` instead of `codex exec`, so Codex can
// ask while it works (docs/CODEX_APP_SERVER.md, measured with codex-cli 0.173): one server per answer, started like exec
// (the same wrapper, process group and `-c` settings), its approval requests answered by RunConditions.permission (the
// app's card) as Claude's are. Its notifications are written as the exec events they stand for (thread.started, item.*,
// turn.completed), so sessions, the model, tokens and progress read them as before. Calls without progress stay on exec.
enum CodexAppServer {
    struct Plan {
        var arguments: [String]          // the `-c` settings, then "app-server"
        var resume: String?              // thread/resume instead of thread/start
        var cwd: String?                 // exec's -C
        var images: [String] = []
        var ephemeral = false
        var model: String?, effort: String?, instructions: String?
    }

    // With a permission handler, the caller supplies an allowed policy for asking where exec could only refuse.
    // Unknown arguments keep the call on exec.
    static func plan(_ arguments: [String], approvalForRequests: String?) -> Plan? {
        guard let exec = arguments.firstIndex(of: "exec") else { return nil }
        var options: [String] = [], search = false
        var i = 0
        while i < exec {
            if arguments[i] == "-c", i + 1 < exec { options += ["-c", arguments[i + 1]]; i += 2; continue }
            guard arguments[i] == "--search" else { return nil }
            search = true; i += 1
        }
        var plan = Plan(arguments: [])
        var rest = Array(arguments[(exec + 1)...]), positional: [String] = []
        let resumes = rest.first == "resume"
        if resumes { rest.removeFirst() }
        i = 0
        while i < rest.count {
            let a = rest[i], next = i + 1 < rest.count ? rest[i + 1] : nil
            switch a {
            case "--json", "--skip-git-repo-check": i += 1
            case "--ephemeral": plan.ephemeral = true; i += 1
            case "--color", "-o", "--sandbox", "-C", "--image", "-c":
                guard let next else { return nil }
                if a == "--sandbox" { options += ["-c", "sandbox_mode=" + Answerer.tomlString(next)] }
                if a == "-C" { plan.cwd = next }
                if a == "--image" { plan.images.append(next) }
                if a == "-c" { options += ["-c", next] }
                i += 2
            case "--": positional += rest[(i + 1)...]; i = rest.count
            default:
                if a.hasPrefix("-") && a != "-" { return nil }
                positional.append(a); i += 1
            }
        }
        if resumes { guard positional.count >= 2 else { return nil }; plan.resume = positional[0] }
        func value(_ key: String) -> String? {
            options.last { $0.hasPrefix(key + "=") }.flatMap { decoded(String($0.dropFirst(key.count + 1))) }
        }
        // app-server has no --search: exec's live search, unless the settings already chose (the managed policy's pick).
        if search && value("web_search") == nil { options += ["-c", "web_search=\"live\""] }
        // exec answers without asking unless told otherwise; app-server would take the account's own config.toml.
        let approval = value("approval_policy"), sandbox = value("sandbox_mode")
        let askingPolicy = sandbox == "danger-full-access" ? nil : approvalForRequests
        if approval == nil { options += ["-c", "approval_policy=" + Answerer.tomlString(askingPolicy ?? "never")] }
        else if approval == "never", let askingPolicy,
                let at = options.lastIndex(where: { $0.hasPrefix("approval_policy=") }) {
            options[at] = "approval_policy=" + Answerer.tomlString(askingPolicy)
        }
        // Under a managed network proxy (Workspace sets its allow list as features.network_proxy) every new host asks
        // anyway, and app-server can ask: network on, so the listed hosts pass and the others reach the card. Without
        // that proxy, network on would ask nothing, so it stays as the settings say.
        if askingPolicy != nil, sandbox == "workspace-write", options.contains(where: { $0.hasPrefix("features.network_proxy=") }),
           let at = options.lastIndex(where: { $0.hasPrefix("sandbox_workspace_write.network_access=") }) {
            options[at] = "sandbox_workspace_write.network_access=true"
        }
        plan.model = value("model"); plan.effort = value("model_reasoning_effort"); plan.instructions = value("developer_instructions")
        plan.arguments = options + ["app-server"]
        return plan
    }

    // A `-c` value as Answerer.tomlString wrote it (a JSON string), or a bare word.
    static func decoded(_ value: String) -> String? {
        guard value.hasPrefix("\"") else { return value }
        return (try? JSONSerialization.jsonObject(with: Data(("[" + value + "]").utf8)) as? [String])?.first
    }

    // The command inside Codex's shell wrapper (`/bin/zsh -lc '…'`): the whole command, as Claude's Bash question has it,
    // so the card and the rules check all of it. nil when it is not one shell word after the wrapper.
    static func unwrap(_ command: Any?) -> String? {
        if let parts = command as? [String] {
            guard parts.count == 3, ["-lc", "-c"].contains(parts[1]), shells.contains(parts[0]) else { return nil }
            return parts[2].isEmpty ? nil : parts[2]
        }
        guard let command = command as? String else { return nil }
        for shell in shells { for flag in ["-lc", "-c"] where command.hasPrefix(shell + " " + flag + " ") {
            return word(String(command.dropFirst(shell.count + flag.count + 2)))
        } }
        return nil
    }
    private static let shells = ["/bin/zsh", "/bin/bash", "/bin/sh", "zsh", "bash", "sh"]

    // One shell word: '…', "…" (with its backslash escapes) and \x pieces, nothing after it.
    static func word(_ text: String) -> String? {
        var out = "", chars = Array(text), i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "'":
                guard let end = chars[(i + 1)...].firstIndex(of: "'") else { return nil }
                out += String(chars[(i + 1)..<end]); i = end + 1
            case "\"":
                i += 1
                var closed = false
                while i < chars.count {
                    if chars[i] == "\"" { closed = true; i += 1; break }
                    if chars[i] == "\\", i + 1 < chars.count, "\"\\$`\n".contains(chars[i + 1]) {
                        if chars[i + 1] != "\n" { out.append(chars[i + 1]) }
                        i += 2; continue
                    }
                    out.append(chars[i]); i += 1
                }
                guard closed else { return nil }
            case "\\":
                guard i + 1 < chars.count else { return nil }
                out.append(chars[i + 1]); i += 2
            case " ", "\t", "\n": return nil
            default: out.append(c); i += 1
            }
        }
        return out.isEmpty ? nil : out
    }
}

// One answer's conversation with its app-server: initialize → thread/start (or resume) → turn/start, then the turn's
// notifications until turn/completed, when the input closes and the server ends by itself. Lines come from the reader
// thread (feed); approval questions are answered on their own threads, since a card may wait while the turn goes on.
final class CodexTurn {
    private let plan: CodexAppServer.Plan
    private let prompt: String, cwd: String
    private let input: FileHandle
    private let permission: ((NativePermission) -> NativeVerdict)?
    private let report: ((AnswerProgress) -> Void)?
    private let emit: (String) -> Void      // one exec-shaped event line
    private let call = UUID().uuidString    // NativePermission.call: the card limit of this Codex call
    private let steering: SteerChannel?     // messages the user sends while it works go in as turn/steer
    private let lock = NSLock()
    // Writes go out in order on their own queue, never under `lock`: a server that stops reading must not stop Stop.
    private let writes = DispatchQueue(label: "CodexTurn.input")
    private var inputOpen = true, closing = false
    private var stopping = false                           // Stop or the time limit: no new allow from here on
    private var interruptSent = false                      // turn/interrupt went out (once, when the turn's id is known)
    private var approvals: [Int: Any] = [:], nextApproval = 0   // approval requests still waiting for their answer
    private var pending = Data()
    private var nextID = 0
    private var replies: [Int: (reply: ([String: Any]) -> Void, needed: Bool, failed: ((String) -> Void)?)] = [:]
    private var thread: String?, turn: String?
    private var done = false
    private var changes: [String: [[String: Any]]] = [:]   // fileChange items: what their approval is about
    private var typing: [String: String] = [:], lastSent = Date.distantPast
    private var messages: [String] = [], finalAnswer: String?
    private var total: [String: Any]?
    private var failed: String?, completed = false, ended: Date?
    // Read by the caller's waiting loop while the reader thread writes them: under the lock.
    var failure: String? { lock.lock(); defer { lock.unlock() }; return failed }
    var succeeded: Bool { lock.lock(); defer { lock.unlock() }; return completed }
    var endedAt: Date? { lock.lock(); defer { lock.unlock() }; return ended }

    init(plan: CodexAppServer.Plan, prompt: String, cwd: String, input: FileHandle, permission: ((NativePermission) -> NativeVerdict)?,
         report: ((AnswerProgress) -> Void)?, steering: SteerChannel? = nil, emit: @escaping (String) -> Void) {
        self.plan = plan; self.prompt = prompt; self.cwd = cwd; self.input = input
        self.permission = permission; self.report = report; self.steering = steering; self.emit = emit
        steering?.takeDirect { [weak self] in self?.steer($0) ?? false }
    }

    // A message from the user while the turn runs: turn/steer adds it to the running turn (no restart). false: not sent
    // (no turn id yet, or the turn is ending): the caller queues it. The server's answer comes later: delivered (the
    // channel's read) or refused (an older Codex, or the turn ended): it goes back to the caller, which queues it.
    func steer(_ text: String) -> Bool {
        lock.lock()
        let ids = (thread, turn), ok = !done && !stopping && !closing && thread != nil && turn != nil
        lock.unlock()
        guard ok, let thread = ids.0, let turn = ids.1 else { return false }
        request("turn/steer", ["threadId": thread, "expectedTurnId": turn, "input": [["type": "text", "text": text]]], needed: false,
                failed: { [weak self] _ in self?.steering?.refuse(text) }) { [weak self] _ in self?.steering?.read(text) }
        return true
    }

    var finished: Bool { lock.lock(); defer { lock.unlock() }; return done }
    // The answer: the turn's final answer, else its last message (what exec's -o file holds).
    var answer: String { lock.lock(); defer { lock.unlock() }; return finalAnswer ?? messages.last ?? "" }

    func start() {
        request("initialize", ["clientInfo": ["name": "ai-illuminati", "version": "1"]]) { [self] _ in
            notify("initialized")
            var params: [String: Any] = ["cwd": cwd]
            if let model = plan.model { params["model"] = model }
            if let instructions = plan.instructions { params["developerInstructions"] = instructions }
            if let id = plan.resume { params["threadId"] = id; params["excludeTurns"] = true }
            else if plan.ephemeral { params["ephemeral"] = true }
            request(plan.resume == nil ? "thread/start" : "thread/resume", params) { [self] result in
                guard let id = (result["thread"] as? [String: Any])?["id"] as? String else { return end(failed: "Codex started no thread.") }
                lock.lock(); thread = id; let stopped = stopping; lock.unlock()
                // Stop came while the thread started: no turn is started after it.
                if stopped { return end(failed: "Cancelled") }
                // No model here: thread/start names the configured one; the model it ran comes from its log (CloudModels.logged).
                line(["type": "thread.started", "thread_id": id])
                var turnParams: [String: Any] = ["threadId": id, "cwd": cwd,
                                                 "input": [["type": "text", "text": prompt]] + plan.images.map { ["type": "localImage", "path": $0] }]
                if let effort = plan.effort { turnParams["effort"] = effort }
                request("turn/start", turnParams) { [self] result in
                    lock.lock(); turn = (result["turn"] as? [String: Any])?["id"] as? String ?? turn; lock.unlock()
                    interruptIfStopped()
                }
            }
        }
    }

    // Stop (Esc) or the time limit: Codex ends the turn and the command it runs, open cards close and are declined (a
    // card allowed now would run a command after Stop); a moment for it, then the caller kills.
    func interrupt(wait: TimeInterval = 2) {
        lock.lock(); let over = done; stopping = true
        let waiting = approvals; approvals = [:]; lock.unlock()
        interruptIfStopped()
        for id in waiting.values { reply(id, ["result": ["decision": "decline"]]) }
        let end = Date().addingTimeInterval(wait)
        while !finished && Date() < end && !over { Thread.sleep(forTimeInterval: 0.05) }
        close()
    }

    // After Stop, the turn is interrupted as soon as its id is known (turn/started or turn/start's answer may come only
    // after Stop, during its wait), once.
    private func interruptIfStopped() {
        lock.lock()
        let ids = (thread, turn), send = stopping && !done && !interruptSent && thread != nil && turn != nil
        if send { interruptSent = true }
        lock.unlock()
        if send, let thread = ids.0, let turn = ids.1 { request("turn/interrupt", ["threadId": thread, "turnId": turn], needed: false) { _ in } }
    }

    // The answer is over, however it ended: open cards close (NativePermission.over) and are declined, then the server
    // reads end of input (after those answers: the same write queue).
    func close() {
        lock.lock(); done = true; if ended == nil { ended = Date() }
        let waiting = approvals, first = !closing; approvals = [:]; replies = [:]; closing = true
        lock.unlock()
        for id in waiting.values { reply(id, ["result": ["decision": "decline"]]) }
        guard first else { return }
        writes.async { [self] in
            lock.lock(); let open = inputOpen; inputOpen = false; lock.unlock()
            if open { try? input.close() }
        }
    }

    func feed(_ chunk: Data) {
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 0x0A) {
            let data = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { handle(json) }
        }
    }

    private func handle(_ json: [String: Any]) {
        let method = json["method"] as? String, params = json["params"] as? [String: Any] ?? [:]
        if let id = json["id"], let method { return answer(id, method, params) }
        if let id = json["id"] as? Int, method == nil {
            lock.lock(); let reply = replies.removeValue(forKey: id); lock.unlock()
            guard let reply else { return }
            if let error = json["error"] as? [String: Any] {
                let why = error["message"] as? String ?? "Codex app-server error"
                if reply.needed { end(failed: why) } else { reply.failed?(why) }
                return
            }
            reply.reply(json["result"] as? [String: Any] ?? [:])
            return
        }
        switch method {
        case "item/started":
            guard let item = params["item"] as? [String: Any], let kind = item["type"] as? String else { return }
            if kind == "fileChange", let id = item["id"] as? String {
                lock.lock(); changes[id] = item["changes"] as? [[String: Any]] ?? []; lock.unlock()
            }
            if kind == "contextCompaction" { line(["type": "context_compacted"]); return }
            let names = ["commandExecution": "command_execution", "mcpToolCall": "mcp_tool_call", "webSearch": "web_search", "fileChange": "file_change"]
            guard let name = names[kind] else { return }
            line(["type": "item.started", "item": ["type": name, "tool": item["tool"] as? String ?? ""]])
        case "item/agentMessage/delta":
            guard let id = params["itemId"] as? String, let piece = params["delta"] as? String else { return }
            lock.lock(); typing[id, default: ""] += piece; let text = typing[id]!
            let send = Date().timeIntervalSince(lastSent) > 0.08 && !text.hasPrefix("{"); if send { lastSent = Date() }
            lock.unlock()
            if send { report?(.text(text)) }   // written as it comes, like Claude's; the whole message follows
        case "item/completed":
            guard let item = params["item"] as? [String: Any], item["type"] as? String == "agentMessage", let text = item["text"] as? String else { return }
            lock.lock(); messages.append(text); if item["phase"] as? String == "final_answer" { finalAnswer = text }; lock.unlock()
            line(["type": "item.completed", "item": ["type": "agent_message", "text": text]])
        case "thread/compacted": line(["type": "context_compacted"])
        case "thread/tokenUsage/updated":
            lock.lock(); total = (params["tokenUsage"] as? [String: Any])?["total"] as? [String: Any] ?? total; lock.unlock()
        case "error":
            guard params["willRetry"] as? Bool != true, let message = (params["error"] as? [String: Any])?["message"] as? String else { return }
            lock.lock(); if failed == nil { failed = message }; lock.unlock()
        // The turn's id as soon as it starts (it may come before turn/start's answer): Stop can interrupt it then.
        case "turn/started":
            lock.lock(); turn = (params["turn"] as? [String: Any])?["id"] as? String ?? turn; lock.unlock()
            interruptIfStopped()
        // Codex settled one of its requests itself (the turn was interrupted, or it no longer waits): that card closes.
        // Measured with 0.173: turn/interrupt ends the turn at once and this comes right after; a later answer is ignored.
        case "serverRequest/resolved":
            guard let request = params["requestId"] else { return }
            lock.lock(); approvals = approvals.filter { "\($0.value)" != "\(request)" }; lock.unlock()
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            for item in turn["items"] as? [[String: Any]] ?? [] where item["type"] as? String == "agentMessage" && item["phase"] as? String == "final_answer" {
                lock.lock(); finalAnswer = item["text"] as? String ?? finalAnswer; lock.unlock()
            }
            switch turn["status"] as? String {
            case "completed":
                lock.lock(); let usage = plan.resume == nil ? total : nil; completed = true; failed = nil; lock.unlock()
                // A new thread's total is this turn's (what TokenLedger.recordApp reads for an ephemeral call).
                var event: [String: Any] = ["type": "turn.completed"]
                if let usage {
                    func n(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
                    event["usage"] = ["input_tokens": n("inputTokens"), "cached_input_tokens": n("cachedInputTokens"),
                                      "output_tokens": n("outputTokens"), "reasoning_output_tokens": n("reasoningOutputTokens")]
                }
                line(event)
                close()
            case "interrupted": end(failed: "Cancelled")
            default: end(failed: ((turn["error"] as? [String: Any])?["message"] as? String) ?? "Codex turn failed.")
            }
        default: break
        }
    }

    private func end(failed message: String) {
        lock.lock(); if failed == nil { failed = message }; let why = failed!; lock.unlock()
        line(["type": "turn.failed", "error": ["message": why]])
        close()
    }

    // A server request: approvals go to the caller's question (none, or the answer ended: declined); questions this app
    // does not ask are refused at once, or the turn would wait for ever.
    private func answer(_ id: Any, _ method: String, _ params: [String: Any]) {
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            let network = (params["networkApprovalContext"] as? [String: Any])?["host"] != nil
            lock.lock(); let open = permission != nil && !done && !stopping; nextApproval += 1; let key = nextApproval
            if open { approvals[key] = id }; lock.unlock()
            guard open, let ask = permission, let question = question(method, params, key: key) else {
                lock.lock(); approvals[key] = nil; lock.unlock()
                return reply(id, ["result": ["decision": "decline"]])
            }
            DispatchQueue.global().async { [weak self] in
                let verdict = ask(question)
                guard let self else { return }
                // Stop, the end or Codex itself has settled it already. The answer is queued under the lock that Stop
                // takes first: an allow never goes out after Stop's decline and turn/interrupt.
                lock.lock()
                if approvals.removeValue(forKey: key) != nil, !done, !stopping {
                    reply(id, ["result": ["decision": verdict == .allow ? (network ? "acceptForSession" : "accept") : "decline"]])
                }
                lock.unlock()
            }
        case "mcpServer/elicitation/request": reply(id, ["result": ["action": "decline"]])
        default: reply(id, ["error": ["code": -32601, "message": "Not supported by this app."]])
        }
    }

    private func reply(_ id: Any, _ body: [String: Any]) {
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id]
        message.merge(body) { $1 }
        write(message)
    }

    // The same questions Claude asks (AskLink.describe's words): a host as SandboxNetworkAccess, a command as Bash with
    // the whole command, a file change as Edit/Write. acceptForSession for a host: the same host is not asked again in
    // this answer. A command whose wrapper cannot be read is shown as it came and is never auto-approved; a file change
    // whose files are unknown (no item/started) or that asks for a whole folder (grantRoot) is not asked: declined.
    private func question(_ method: String, _ params: [String: Any], key: Int) -> NativePermission? {
        let reason = (params["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        // Over when the answer ends or stops, or this request no longer waits (Codex resolved it).
        let over: () -> Bool = { [weak self] in
            guard let self else { return true }
            lock.lock(); defer { lock.unlock() }
            return done || stopping || approvals[key] == nil
        }
        if method == "item/fileChange/requestApproval" {
            lock.lock(); let items = changes[params["itemId"] as? String ?? ""] ?? []; lock.unlock()
            let paths = items.compactMap { $0["path"] as? String }
            guard !paths.isEmpty, paths.count == items.count, (params["grantRoot"] as? String) == nil else { return nil }
            let adds = items.allSatisfy { (($0["kind"] as? [String: Any])?["type"] ?? $0["kind"]) as? String == "add" }
            var input: [String: Any] = ["file_path": paths.joined(separator: "\n")]
            let diff = items.compactMap { $0["diff"] as? String }.joined(separator: "\n")
            if !diff.isEmpty { input["diff"] = String(diff.prefix(4000)) }
            return NativePermission(tool: adds ? "Write" : "Edit", input: input, summary: reason, call: call, over: over)
        }
        if let host = (params["networkApprovalContext"] as? [String: Any])?["host"] as? String {
            return NativePermission(tool: "SandboxNetworkAccess", input: ["host": host], summary: reason, call: call,
                                    suggestions: ["WebFetch(domain:" + host.lowercased() + ")"], over: over)
        }
        var input: [String: Any] = [:]
        if let cwd = params["cwd"] as? String { input["cwd"] = cwd }
        if let reason { input["description"] = reason }
        guard let whole = CodexAppServer.unwrap(params["command"]) else {
            input["command"] = params["command"] ?? ""
            return NativePermission(tool: "Codex command", input: input, summary: reason, call: call, over: over)
        }
        input["command"] = whole
        return NativePermission(tool: "Bash", input: input, summary: reason, call: call, suggestions: ["Bash(" + whole + ")"], over: over)
    }

    private func line(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        emit(String(decoding: data, as: UTF8.self))
    }

    // needed: an error ends the answer (every step of the start); turn/interrupt's may come after the turn ended.
    private func request(_ method: String, _ params: [String: Any], needed: Bool = true, failed: ((String) -> Void)? = nil,
                         reply: @escaping ([String: Any]) -> Void) {
        lock.lock(); nextID += 1; let id = nextID; replies[id] = (reply, needed, failed); lock.unlock()
        write(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    }
    private func notify(_ method: String) { write(["jsonrpc": "2.0", "method": method]) }

    private func write(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        writes.async { [self] in
            lock.lock(); let open = inputOpen; lock.unlock()
            guard open else { return }
            do { try input.write(contentsOf: data) } catch { lock.lock(); inputOpen = false; lock.unlock() }
        }
    }
}
