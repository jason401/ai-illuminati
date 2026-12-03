import Foundation
import AIAccounts
import AILocalization

// Stage 5 of docs/LOCAL_AGENT_PLAN.md: a model on this Mac with "hands" (Settings by AI → Hands, off by default)
// answers a chat that has linked folders with the Illuminati loop (LocalAgent) instead of one reply: it reads,
// searches, patches and writes files and runs the registered test itself. The tools are the caller's (the app gives
// the same file bridge, folder rules, backups and Undo as the CLIs get, RunConditions.hands); Runtime decides nothing
// about permissions. Off, or with no folders, the answer is the same one reply as before.
public enum LocalHands {
    static let key = "localHands"   // [account id: true]

    public static func enabled(_ account: Account, defaults: UserDefaults = .app) -> Bool {
        account.provider == .ollama && (defaults.dictionary(forKey: key) as? [String: Bool])?[account.id] == true
    }

    public static func set(_ on: Bool, for account: Account, defaults: UserDefaults = .app) {
        var saved = defaults.dictionary(forKey: key) as? [String: Bool] ?? [:]
        saved[account.id] = on && account.provider == .ollama ? true : nil
        defaults.set(saved, forKey: key)
    }

    // One answer's tools, opened by the caller when the answer starts and closed when it ends.
    public struct Tools {
        public var folder: String           // the folder paths are relative to (the project, else the first linked folder)
        public var others: [String]         // the other linked folders (absolute paths)
        public var writes: Bool             // false: this answer may only read (no patch, no write_file)
        public var call: LocalAgent.Bridge  // the bridge's own tools by name (read_document, edit_file, …, and the app's: project_run, git_diff)
        public var offered: [String]        // the names the bridge offers
        public var close: () -> Void
        public init(folder: String, others: [String] = [], writes: Bool, call: @escaping LocalAgent.Bridge, offered: [String], close: @escaping () -> Void = {}) {
            self.folder = folder; self.others = others; self.writes = writes; self.call = call; self.offered = offered; self.close = close
        }
    }

    /// Tests: stands in for the model on this Mac (the requests the loop sends, in the OpenAI format).
    public static var sendForTests: LocalAgent.Send?

    static func answer(_ account: Account, prompt: String, tools: Tools, timeout: TimeInterval, cancellation: DebateCancellation?,
                       run: RunConditions, progress: ((AnswerProgress) -> Void)?) -> Result<String, Answerer.Failure> {
        guard LocalModel.enabled || sendForTests != nil else {
            return .failure(.failed(L("로컬 모델이 꺼져 있어요. 메뉴 막대나 설정 → 채팅 → AI별 설정에서 켤 수 있어요.", "Local models are turned off. Turn them on from the menu bar or Settings → Chat → Settings by AI.")))
        }
        let thinking = LocalThinking.level(account, hard: run.thinkHard)
        var limits = LocalAgent.Limits()
        // One reply of the loop, not the whole answer (project work passes hours): a hung request ends.
        limits.turn = LocalThinking.thinks(thinking) ? 1800 : 900
        let model: String, send: LocalAgent.Send
        if let fake = sendForTests {
            (model, send) = (account.model ?? "test", fake)
        } else if LocalServer.isServer(account) {
            guard let address = account.server.flatMap(LocalServer.address), let name = account.model, !name.isEmpty else {
                return .failure(.failed(L("로컬 서버 주소나 모델 이름이 비어 있거나 이 Mac이 아니에요.", "The local server address or model name is missing or not on this Mac.")))
            }
            (model, send) = (name, LocalServer.agentSend(account, address: address, thinking: thinking))
        } else {
            guard LocalModel.ensureServer() else { return .failure(.failed(L("Ollama를 켜지 못했어요.", "Could not start Ollama."))) }
            let variant = LocalModel.variant(account)
            let context = min(contextTokens, LocalModel.details(variant.model).contextLength ?? contextTokens)
            limits.contextTokens = context
            (model, send) = (variant.model, LocalModel.agentSend(variant.model, context: context, thinking: thinking))
        }
        // The model stays loaded between the loop's requests; "unload after each reply" applies when the answer ends.
        defer {
            if sendForTests == nil {
                if let address = account.server.flatMap(LocalServer.address), LocalServer.isServer(account) { LocalServer.keep(address) }
                else if LocalModel.keepAlive == 0 { LocalModel.unload() }
            }
        }
        let (system, task) = brief(prompt, tools)
        let begun = Date()
        let result = LocalAgent.run(model: model, system: system, task: task, tools: agentTools(tools), send: send, limits: limits,
                                    cancellation: cancellation) { event in
            guard let progress else { return }
            switch event {
            case .call(let name, let arguments):
                Answerer.report(.activity(activity(name, LocalAgent.arguments(arguments) ?? [:])), to: progress)
            case .compacted: Answerer.report(.activity(L("긴 작업이라 앞부분을 줄이는 중", "Shortening the earlier part of a long task")), to: progress)
            case .text, .result: break
            }
        }
        if case .success = result, let progress {
            Answerer.report(.stats(LocalStats(tokens: nil, perSecond: nil, firstText: nil, total: Date().timeIntervalSince(begun))), to: progress)
        }
        return result
    }

    // The app's way to Ollama for the loop (/api/chat with num_ctx), for the terminal command's benchmark too.
    public static func ollamaSend(model: String, context: Int = 65_536) -> LocalAgent.Send {
        LocalModel.agentSend(model, context: context, thinking: nil)
    }

    static let contextTokens = 65_536   // Hermes runs no model below 64K; the loop folds older turns to fit

    // Hermes's tools over the caller's bridge (no patch or write_file when it may only read), and the app's
    // registered test and diff when the bridge offers them (project work).
    static func agentTools(_ tools: Tools) -> [LocalAgent.Tool] {
        var list = LocalAgent.hermesTools(folder: tools.folder, bridge: tools.call)
        if !tools.writes { list.removeAll { $0.name == "patch" || $0.name == "write_file" } }
        if tools.offered.contains("project_run") {
            list.append(LocalAgent.Tool(name: "run_check", description: "Run the project's registered test command and get its result. Use it to confirm your change before you finish.",
                                        parameters: ["type": "object", "properties": [:]], aliases: ["check", "run_tests", "run_test", "test", "project_run"]) { _ in
                tools.call("project_run", ["name": "test"])
            })
        }
        if tools.offered.contains("git_diff") {
            list.append(LocalAgent.Tool(name: "git_diff", description: "Show the project's uncommitted changes as a diff (what you changed so far).",
                                        parameters: ["type": "object", "properties": [:]], aliases: ["diff"]) { _ in tools.call("git_diff", [:]) })
        }
        return list
    }

    // The short coding brief first (LocalAgent.shortBrief: better than Hermes's on the benchmark), then the chat's own rules; the chat's earlier turns (the last few) go before the
    // message being answered, so the task is one user message the loop keeps when it folds a long run.
    static func brief(_ prompt: String, _ tools: Tools) -> (String, String) {
        let chat = LocalChat.messages(prompt).messages
        var system = LocalAgent.shortBrief(folder: tools.folder, check: tools.offered.contains("project_run") ? "the project's test" : nil)
        if !tools.others.isEmpty { system += "\n\nOther linked folders (use absolute paths): " + tools.others.joined(separator: ", ") }
        if !tools.writes { system += "\n\nThis answer may only read files: you have no patch or write_file. Answer from what you read." }
        let rules = chat.filter { $0["role"] == "system" }.compactMap { $0["content"] }.joined(separator: "\n\n")
        if !rules.isEmpty { system += "\n\n# The chat you answer in\n" + rules }
        let turns = chat.filter { $0["role"] != "system" }
        var earlier = ""
        for message in turns.dropLast().reversed() {
            let line = (message["role"] == "assistant" ? "Assistant: " : "User: ") + (message["content"] ?? "")
            if earlier.count + line.count > 8000 { break }
            earlier = line + "\n\n" + earlier
        }
        let last = turns.last?["content"] ?? prompt
        return (system, earlier.isEmpty ? last : "[Earlier in this chat]\n" + earlier + "[The message to answer now]\n" + last)
    }

    // What the chat shows while the loop works.
    static func activity(_ name: String, _ arguments: [String: Any]) -> String {
        let path = ((arguments["path"] ?? arguments["file_path"]) as? String).map { ($0 as NSString).lastPathComponent } ?? ""
        switch name {
        case "read_file": return path.isEmpty ? L("파일 읽는 중", "Reading a file") : L("파일 읽는 중: \(path)", "Reading \(path)")
        case "search_files": return L("찾는 중: \(arguments["pattern"] as? String ?? "")", "Searching: \(arguments["pattern"] as? String ?? "")")
        case "patch", "write_file": return path.isEmpty ? L("파일 고치는 중", "Editing a file") : L("고치는 중: \(path)", "Editing \(path)")
        case "run_check": return L("테스트 중", "Running the test")
        case "git_diff": return L("바뀐 내용 보는 중", "Looking at the changes")
        default: return L("도구 쓰는 중: \(name)", "Using a tool: \(name)")
        }
    }
}

extension LocalModel {
    // The loop's requests to Ollama: its own /api/chat (the OpenAI-format /v1 ignores num_ctx, and the default 4K
    // context cuts the brief and the tool results off), with the same turn (`gate`), unloading and thinking as a reply.
    // Requests and replies are turned from and into the OpenAI format the loop speaks.
    static func agentSend(_ model: String, context: Int, thinking: String?) -> LocalAgent.Send {
        { body, timeout, cancellation in
            guard ensureServer() else { return .failure(.failed(L("Ollama를 켜지 못했어요.", "Could not start Ollama."))) }
            while gate.wait(timeout: .now() + 0.2) == .timedOut {
                if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            }
            defer { gate.signal() }
            answering(true)
            defer { answering(false) }
            unload(except: model)
            let info = details(model), thinks = info.thinking && LocalThinking.thinks(thinking)
            var options: [String: Any] = ["num_ctx": context, "num_predict": thinks ? 32_768 : 16_384]
            if let sampling = familySampling(model, thinking: thinks) ?? (info.sampled ? nil : commonSampling) { options.merge(sampling.fields) { $1 } }
            var native: [String: Any] = ["model": model, "messages": ollamaMessages(body["messages"] as? [[String: Any]] ?? []), "stream": false,
                                         "options": options, "keep_alive": "\(max(keepAlive, 5))m"]
            if let tools = body["tools"] { native["tools"] = tools }
            if info.thinking, let thinking { native["think"] = thinking == "on" ? true : thinking == "off" ? false : thinking as Any }
            let sent = LocalAgent.http(url: server.appendingPathComponent("api/chat"))(native, timeout, cancellation)
            return sent.map(openAIReply)
        }
    }

    // OpenAI → Ollama: a call's arguments as an object, a tool result named by `tool_name`.
    static func ollamaMessages(_ messages: [[String: Any]]) -> [[String: Any]] {
        messages.map { message in
            var message = message
            if let calls = message["tool_calls"] as? [[String: Any]] {
                message["tool_calls"] = calls.map { call -> [String: Any] in
                    var function = call["function"] as? [String: Any] ?? [:]
                    function["arguments"] = LocalAgent.arguments(function["arguments"]) ?? [:]
                    return ["function": function]
                }
            }
            if message["role"] as? String == "tool" { message["tool_name"] = message["name"]; message["name"] = nil; message["tool_call_id"] = nil }
            return message
        }
    }

    // Ollama → OpenAI: the message under choices, each call with an id.
    static func openAIReply(_ reply: [String: Any]) -> [String: Any] {
        guard var message = reply["message"] as? [String: Any] else { return reply }
        if let calls = message["tool_calls"] as? [[String: Any]] {
            message["tool_calls"] = calls.enumerated().map { index, call -> [String: Any] in
                ["id": call["id"] as? String ?? "call_\(index)_\(UUID().uuidString.prefix(8))", "type": "function", "function": call["function"] ?? [:]]
            }
        }
        message["thinking"] = nil
        return ["choices": [["message": message]]]
    }
}
