import Foundation
import AIAccounts
import AILocalization

// Stage 5 of docs/LOCAL_AGENT_PLAN.md: a model on this Mac with "hands" (Settings by AI → Hands, off by default)
// answers a chat that has linked folders with the Illuminati loop (LocalAgent) instead of one reply: it reads,
// searches, patches and writes files and runs the registered test itself. The tools are the caller's (the app gives
// the same file bridge, folder rules, backups and Undo as the CLIs get, RunConditions.hands); Runtime decides nothing
// about permissions. Off, or with no folders, the answer is the same one reply as before.
public enum LocalHands {
    static let key = "localHands"   // [account id: on]

    // Stage 8: on unless turned off. A small model gets only the looking tools (the user's call on 2026-12-03, RunConditionsApp);
    // a model that cannot take tools falls back to the one reply (`answer`).
    public static func enabled(_ account: Account, defaults: UserDefaults = .app) -> Bool {
        account.provider == .ollama && (defaults.dictionary(forKey: key) as? [String: Bool])?[account.id] != false
    }

    /// Hands on and a model that takes tools (or one not known yet), so the answer gets the tool loop and its prompt
    /// may say so. Tool-less ones (Gemma 3: Ollama refuses the request) answer with the one reply.
    public static func usable(_ account: Account, defaults: UserDefaults = .app) -> Bool {
        enabled(account, defaults: defaults) && takesTools(account) != false
    }

    // What Ollama says (/api/show capabilities), else what the model showed: its first loop request was refused over
    // tools (`refusedTools`, kept in Illuminati's list). nil: not known, the loop is tried.
    static func takesTools(_ account: Account) -> Bool? {
        guard account.provider == .ollama, !Illuminati.unresolved(account) else { return nil }
        let spec = Illuminati.spec(of: account)
        if sendForTests == nil, !LocalServer.isServer(account), let said = LocalModel.details(LocalModel.variant(account).model).tools {
            if let spec, spec.tools != said { Illuminati.update(spec.id) { $0.tools = said } }
            return said
        }
        return spec?.tools
    }

    // A failed first request whose error is about tools ("does not support tools", llama.cpp's "tools param requires
    // --jinja"): this model is tool-less from now on, so later answers skip the loop and their prompt says no tools.
    static func refusedTools(_ account: Account, why: String) {
        guard why.lowercased().contains("tool"), let spec = Illuminati.spec(of: account), spec.tools != false else { return }
        Illuminati.update(spec.id) { $0.tools = false }
    }

    public static func set(_ on: Bool, for account: Account, defaults: UserDefaults = .app) {
        guard account.provider == .ollama else { return }
        var saved = defaults.dictionary(forKey: key) as? [String: Bool] ?? [:]
        saved[account.id] = on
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
        public var listed: [[String: Any]]  // the bridge's tool list (name, description, inputSchema): tool_search's catalog
        public init(folder: String, others: [String] = [], writes: Bool, call: @escaping LocalAgent.Bridge, offered: [String],
                    listed: [[String: Any]] = [], close: @escaping () -> Void = {}) {
            self.folder = folder; self.others = others; self.writes = writes; self.call = call; self.offered = offered; self.listed = listed; self.close = close
        }
    }

    /// Tests: stands in for the model on this Mac (the requests the loop sends, in the OpenAI format).
    public static var sendForTests: LocalAgent.Send?

    // nil: the model took no tools (its first request failed before any call: a model Ollama runs without tool support,
    // a template that refuses them), so the caller answers with the one reply instead.
    static func answer(_ account: Account, prompt: String, tools: Tools, timeout: TimeInterval, cancellation: DebateCancellation?,
                       run: RunConditions, progress: ((AnswerProgress) -> Void)?) -> Result<String, Answerer.Failure>? {
        guard LocalModel.enabled || sendForTests != nil else {
            return .failure(.failed(L("Illuminati가 꺼져 있어요. 설정 → 채팅 → AI별 설정의 모델 칸에서 켤 수 있어요.", "Illuminati is turned off. Turn it on in the Model column of Settings → Chat → Settings by AI.")))
        }
        let thinking = LocalThinking.level(account, hard: run.thinkHard)
        var limits = LocalAgent.Limits()
        // One reply of the loop, not the whole answer (project work passes hours): a hung request ends.
        limits.turn = LocalThinking.thinks(thinking) ? 1800 : 900
        // A small model gets fewer tools (the app gives it only looking ones, RunConditions.hands) and no plan, helper or
        // question to the user: a 4B model calls tools at the wrong time and breaks in long tool chains (Goose's test of
        // Gemma 3, OpenClaw's local-model notes; a community BFCL run: Gemma 4 E4B 7 in 100 where searches go in a row).
        let small = LocalModel.tier(account) == .small
        limits.todoList = !small
        let model: String, send: LocalAgent.Send
        if let fake = sendForTests {
            (model, send) = (account.model ?? "test", fake)
        } else if LocalServer.isServer(account) {
            guard let address = account.server.flatMap(LocalServer.address), let name = account.model, !name.isEmpty else {
                return .failure(.failed(L("로컬 서버 주소나 모델 이름이 비어 있거나 이 Mac이 아니에요.", "The local server address or model name is missing or not on this Mac.")))
            }
            (model, send) = (name, LocalServer.agentSend(account, address: address, thinking: thinking))
        } else {
            guard LocalModel.ensureServer() else {
                return .failure(.failed(LocalStorage.ollamaMissingReason() ?? L("Ollama를 켜지 못했어요.", "Could not start Ollama.")))
            }
            let variant = LocalModel.variant(account)
            let context = min(contextTokens, LocalModel.details(variant.model).contextLength ?? contextTokens)
            limits.contextTokens = context
            (model, send) = (variant.model, LocalModel.agentSend(variant.model, context: context, thinking: thinking))
        }
        // The model stays loaded between the loop's requests; "unload after each reply" applies when the answer ends.
        defer {
            if sendForTests == nil {
                // A server's keep time starts again only for the one this loop used: refused by a two-Mac model on the
                // same address (pairBlock), it must not keep that one longer.
                if let address = account.server.flatMap(LocalServer.address), LocalServer.isServer(account) {
                    if LocalServer.pairBlock(for: account) == nil { LocalServer.keep(address) }
                }
                else if LocalModel.keepAlive == 0 { LocalModel.unload(keepPair: true) }   // an Ollama model's; a two-Mac one keeps its own time
            }
        }
        let asked = small ? nil : Question()
        let toolList = agentTools(tools, asked: asked, delegate: small ? nil : { task in
            // A helper run in a fresh context with the reading tools only; its report is the result (Hermes's delegate_task).
            var helper = limits
            helper.calls = 25; helper.todoList = false
            let reading = agentTools(tools, asked: nil, delegate: nil).filter { Self.reading.contains($0.name) }
            let result = LocalAgent.run(model: model, system: Self.helperBrief(tools), task: task, tools: reading, send: send, limits: helper, cancellation: cancellation)
            switch result {
            case .success(let report): return LocalAgent.Output(report)
            case .failure(let failure): return LocalAgent.Output("{\"error\": \"The helper stopped: \(failure)\"}", failed: true)
            }
        })
        let (system, earlier, task) = brief(prompt, tools, toolList)
        let begun = Date()
        var called = false
        let result = LocalAgent.run(model: model, system: system, earlier: earlier, task: task, tools: toolList, send: send, limits: limits,
                                    cancellation: cancellation) { event in
            if case .call = event { called = true }
            guard let progress else { return }
            switch event {
            case .call(let name, let arguments):
                Answerer.report(.activity(activity(name, LocalAgent.arguments(arguments) ?? [:])), to: progress)
            case .compacted: Answerer.report(.activity(L("긴 작업이라 앞부분을 줄이는 중", "Shortening the earlier part of a long task")), to: progress)
            case .text, .result: break
            }
        }
        // No call and a failure: the model may take no tools, so one reply is tried, unless the model never started (the same
        // start would fail again; Answerer.ask moves on to another model).
        if case .failure(.failed(let why)) = result, !called, why != "Cancelled", cancellation?.isCancelled != true,
           Illuminati.startFailure(why) == nil { refusedTools(account, why: why); return nil }
        if case .success = result, let progress {
            Answerer.report(.stats(LocalStats(tokens: nil, perSecond: nil, firstText: nil, total: Date().timeIntervalSince(begun))), to: progress)
        }
        // clarify: the question goes to the user's inbox the way a CLI's <needs-you> line does.
        if let question = asked?.text, case .success(let answer) = result, !answer.contains("<needs-you>") {
            return .success(answer + "\n\n<needs-you>" + String(question.prefix(280)) + "</needs-you>")
        }
        return result
    }

    // The app's way to Ollama for the loop (/api/chat with num_ctx), for the terminal command's benchmark too.
    public static func ollamaSend(model: String, context: Int = 65_536) -> LocalAgent.Send {
        LocalModel.agentSend(model, context: context, thinking: nil)
    }

    static let contextTokens = 65_536   // Hermes runs no model below 64K; the loop folds older turns to fit

    final class Question { var text: String? }
    // What a delegate_task helper may use: looking, never changing.
    static let reading: Set<String> = ["read_file", "search_files", "find_files", "list_dir", "spotlight_search", "web_search", "web_fetch", "git_diff"]
    // The bridge's tools the Hermes tools and the named ones below already cover: not repeated in tool_search.
    static let covered: Set<String> = ["list_files", "search_files", "read_document", "write_file", "edit_file", "project_run", "git_diff",
                                       "find_files", "list_dir", "spotlight_search", "terminal", "web_fetch", "web_search", "check_syntax"]

    // Stage 8: every tool the answer's bridge and the app offer. The files (Hermes's four, over the bridge), finding,
    // the terminal, the web, the registered check and the diff by name; the app's other tools (memory, TODOs, ask_ai,
    // connected services…) behind tool_search and tool_call so a small model does not get dozens of schemas at once
    // (Hermes's tool search); todo_list (the loop's), delegate_task and clarify. The caller decides what is offered.
    static func agentTools(_ tools: Tools, asked: Question?, delegate: ((String) -> LocalAgent.Output)?) -> [LocalAgent.Tool] {
        let offered = Set(tools.offered)
        func has(_ name: String) -> Bool { offered.contains(name) }
        func tool(_ name: String, _ description: String, _ properties: [String: [String: Any]], _ required: [String] = [], aliases: [String] = [],
                  run: (([String: Any]) -> LocalAgent.Output)? = nil) -> LocalAgent.Tool {
            LocalAgent.Tool(name: name, description: description, parameters: ["type": "object", "properties": properties, "required": required],
                            aliases: aliases, run: run ?? { tools.call(name, $0) })
        }
        let string: [String: Any] = ["type": "string"], integer: [String: Any] = ["type": "integer"], flag: [String: Any] = ["type": "boolean"]
        func with(_ base: [String: Any], _ description: String) -> [String: Any] { base.merging(["description": description]) { $1 } }
        var list: [LocalAgent.Tool] = []
        if has("read_document") {
            list = LocalAgent.hermesTools(folder: tools.folder, checks: has("check_syntax"), bridge: tools.call)
            if !tools.writes { list.removeAll { $0.name == "patch" || $0.name == "write_file" } }
        }
        if has("find_files") {
            list.append(tool("find_files", "Find files and folders by path pattern, kind, date and size (not by content: use search_files for that). One line per hit with size and modified date.", [
                "pattern": with(string, "Glob. With a '/' it matches the path ('src/**/*.swift'), without one the name ('*.pdf', 'report*'). Default '*'."),
                "path": with(string, "Folder to search in (default: the working folder)."),
                "type": ["type": "string", "enum": ["file", "folder", "any"], "description": "Default 'file'."],
                "modified_within_days": with(["type": "number"], "Only items changed in the last N days."),
                "modified_before_days": with(["type": "number"], "Only items not changed in the last N days."),
                "min_bytes": with(integer, "Smallest size."), "max_bytes": with(integer, "Largest size."),
                "sort": ["type": "string", "enum": ["name", "modified", "size"], "description": "'modified': newest first; 'size': largest first."],
                "limit": with(integer, "At most this many (default 50)."), "offset": with(integer, "Skip the first N."),
                "hidden": with(flag, "Include hidden files.")], aliases: ["glob", "find", "find_file", "locate"]))
        }
        if has("list_dir") {
            list.append(tool("list_dir", "List a folder's files and subfolders with sizes and dates.", [
                "path": with(string, "Folder (default: the working folder)."), "depth": with(integer, "1 to 3 levels (default 1)."),
                "hidden": with(flag, "Include hidden files.")], aliases: ["ls", "list", "list_directory", "list_folder"]))
        }
        if has("spotlight_search") {
            list.append(tool("spotlight_search", "macOS Spotlight: find files whose names or contents (PDF, Word, slides too) contain words.", [
                "query": with(string, "Words to look for."), "path": with(string, "Folder to look in (default: all linked folders)."),
                "kind": with(string, "Optional: pdf, image, presentation, spreadsheet, document, folder…"),
                "limit": with(integer, "At most this many (default 20).")], ["query"], aliases: ["spotlight", "mdfind"]))
        }
        if has("terminal") {
            list.append(tool("terminal", "Run a shell command (zsh) in the working folder and get its output and exit status. Writes only inside the linked folders; prefer the file tools to read and edit files.", [
                "command": with(string, "The command line."), "timeout": with(integer, "Seconds before it is stopped (default 180, at most 1800).")],
                ["command"], aliases: ["shell", "bash", "run_command", "execute", "exec", "run"]))
        }
        if has("web_search") {
            list.append(tool("web_search", "Search the web. Returns titles, links and snippets; read a page with web_fetch.", [
                "query": with(string, "What to search for."), "limit": with(integer, "Results (default 8).")], ["query"], aliases: ["search_web", "websearch", "google"]))
        }
        if has("web_fetch") {
            list.append(tool("web_fetch", "Read a web page (http or https) as text.", [
                "url": with(string, "The page's address."), "max_chars": with(integer, "Cut the text here (default 40000).")], ["url"],
                aliases: ["fetch", "webfetch", "open_url", "read_url", "browse"]))
        }
        if has("project_run") {
            list.append(tool("run_check", "Run the project's registered test command and get its result. Use it to confirm your change before you finish.", [:],
                             aliases: ["check", "run_tests", "run_test", "test", "project_run"]) { _ in tools.call("project_run", ["name": "test"]) })
        }
        if has("git_diff") {
            list.append(tool("git_diff", "Show the project's uncommitted changes as a diff (what you changed so far).", [:], aliases: ["diff"]))
        }
        // The app's other tools, found by words and called by name.
        let catalog = tools.listed.filter { ($0["name"] as? String).map { !covered.contains($0) } ?? false }
        if !catalog.isEmpty {
            let names = Set(catalog.compactMap { $0["name"] as? String })
            list.append(tool("tool_search", "Find more of the app's tools by words (memory, TODOs, asking other AIs, Git, Notion, Google Drive, Mendeley, calendar, pictures…). Returns each tool's name, what it does and its arguments; then use tool_call.", [
                "query": with(string, "Words for what you need; empty lists them all."), "limit": with(integer, "At most this many (default 8).")],
                aliases: ["search_tools", "find_tool", "tool_describe"]) { arguments in
                    LocalAgent.Output(search(catalog, arguments["query"] as? String ?? "", limit: HermesFiles.number(arguments["limit"]) ?? 8))
                })
            list.append(tool("tool_call", "Call one of the app's tools found with tool_search.", [
                "name": with(string, "The tool's name as tool_search showed it."),
                "arguments": ["type": "object", "description": "Its arguments as an object."]], ["name"], aliases: ["call_tool", "use_tool"]) { arguments in
                    guard let name = arguments["name"] as? String, names.contains(name) else {
                        return LocalAgent.Output("{\"error\": \"No app tool named '\(arguments["name"] as? String ?? "")'. Use tool_search to find one.\"}", failed: true)
                    }
                    return tools.call(name, LocalAgent.arguments(arguments["arguments"]) ?? [:])
                })
        }
        if let delegate {
            list.append(tool("delegate_task", "Hand a looking-up job (read and search files, the web) to a helper with a fresh context; you get its short report. Use it for broad searches so your own context stays small. It cannot change files.", [
                "task": with(string, "What to find out, with everything the helper needs to know."),
                "context": with(string, "Optional background.")], ["task"], aliases: ["delegate", "subagent", "task"]) { arguments in
                    let task = (arguments["task"] as? String ?? "") + ((arguments["context"] as? String).map { "\n\nBackground: " + $0 } ?? "")
                    return task.trimmingCharacters(in: .whitespaces).isEmpty ? LocalAgent.Output("{\"error\": \"task is required.\"}", failed: true) : delegate(task)
                })
        }
        if let asked {
            list.append(tool("clarify", "Ask the user when you cannot go on without their answer (a choice only they can make, missing information). The question goes to their inbox; then end your turn.", [
                "question": with(string, "The exact question."), "choices": ["type": "array", "items": string, "description": "Optional choices, best first."]],
                ["question"], aliases: ["ask_user", "question", "ask"]) { arguments in
                    guard let question = arguments["question"] as? String, !question.isEmpty else { return LocalAgent.Output("{\"error\": \"question is required.\"}", failed: true) }
                    let choices = (arguments["choices"] as? [String] ?? []).prefix(4)
                    asked.text = question + (choices.isEmpty ? "" : " (" + choices.joined(separator: " / ") + ")")
                    return LocalAgent.Output("The question will be shown to the user. End your turn now with a short message that says what you need and why.")
                })
        }
        return list
    }

    // tool_search: the catalog's tools whose name or description has the most of the query's words.
    static func search(_ catalog: [[String: Any]], _ query: String, limit: Int) -> String {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 }
        let scored = catalog.compactMap { entry -> (Int, [String: Any])? in
            let name = (entry["name"] as? String ?? "").lowercased(), about = (entry["description"] as? String ?? "").lowercased()
            let score = words.reduce(0) { $0 + (name.contains($1) ? 3 : 0) + (about.contains($1) ? 1 : 0) }
            return words.isEmpty || score > 0 ? (score, entry) : nil
        }.sorted { $0.0 > $1.0 }
        guard !scored.isEmpty else { return "[no app tool matches. Try other words, or an empty query for the whole list.]" }
        return scored.prefix(max(1, min(limit, 30))).map { _, entry in
            let schema = entry["inputSchema"] as? [String: Any] ?? [:]
            let required = Set(schema["required"] as? [String] ?? [])
            let arguments = (schema["properties"] as? [String: Any] ?? [:]).keys.sorted().map { required.contains($0) ? $0 + "*" : $0 }
            return "- \(entry["name"] as? String ?? ""): \(String((entry["description"] as? String ?? "").prefix(200)))"
                + (arguments.isEmpty ? "" : "\n  arguments: " + arguments.joined(separator: ", ") + " (* required)")
        }.joined(separator: "\n") + (scored.count > limit ? "\n[\(scored.count - limit) more; use more words]" : "")
    }

    // The brief: the short coding brief for project work (LocalAgent.shortBrief: better than Hermes's on the benchmark),
    // else a plain assistant's; then what else there is, the chat's own rules and its earlier turns (the last few) before
    // the message being answered. The earlier turns go as user and assistant messages before the task, which stays the one
    // user message the loop keeps when it folds a long run.
    static func brief(_ prompt: String, _ tools: Tools, _ list: [LocalAgent.Tool] = []) -> (system: String, earlier: [[String: String]], task: String) {
        let chat = LocalChat.messages(prompt).messages
        let names = Set(list.map(\.name))
        var system = tools.offered.contains("project_run")
            ? LocalAgent.shortBrief(folder: tools.folder, check: "the project's test")
            : tools.offered.contains("read_document")
                ? "You are an assistant answering in a chat on the user's Mac, with tools. Files: the folder \(tools.folder) (paths may be relative to it). "
                    + "Use a tool when the question needs files, the web, a command or the app's data; otherwise just answer. "
                    + (tools.writes ? "Change files only with the tools. " : "")
                : "You are an assistant answering in a chat on the user's Mac, with tools. Use a tool when the question needs it; otherwise just answer."
        var more: [String] = []
        if names.contains("find_files") { more.append("find_files/list_dir/spotlight_search find files by name, date, size or content words") }
        if names.contains("terminal") { more.append("terminal runs commands in the folder") }
        if names.contains("web_search") { more.append("web_search and web_fetch read the web") }
        if names.contains("tool_search") { more.append("tool_search and tool_call reach the app's other tools (memory, TODOs, other AIs, connected services)") }
        if names.contains("todo_list") || tools.offered.contains("project_run") { more.append("todo_list keeps your plan for work with several steps") }
        if names.contains("delegate_task") { more.append("delegate_task hands a broad search to a helper") }
        if names.contains("clarify") { more.append("clarify asks the user when only they can decide") }
        if !more.isEmpty { system += "\n\nAlso: " + more.joined(separator: "; ") + "." }
        if !tools.others.isEmpty { system += "\n\nOther linked folders (use absolute paths): " + tools.others.joined(separator: ", ") }
        if !tools.writes && tools.offered.contains("read_document") { system += "\n\nThis answer may only read files: you have no patch or write_file. Answer from what you read." }
        let rules = chat.filter { $0["role"] == "system" }.compactMap { $0["content"] }.joined(separator: "\n\n")
        if !rules.isEmpty { system += "\n\n# The chat you answer in\n" + rules }
        let turns = chat.filter { $0["role"] != "system" }
        // The last turns that fit (pairs, newest first), as the real messages they were: written into the task as a transcript
        // under "[Earlier in this chat]", Gemma 4 E4B read only the new message and asked "비 온데?" (is it raining?) which
        // place, one answer after Stanford's weather.
        var earlier: [[String: String]] = [], size = 0
        let pairs = stride(from: turns.count - 3, through: 0, by: -2).map { Array(turns[$0...($0 + 1)]) }
        for pair in pairs {
            guard pair[0]["role"] == "user", pair[1]["role"] == "assistant" else { break }
            size += pair.reduce(0) { $0 + ($1["content"]?.count ?? 0) }
            if size > 8000 { break }
            earlier = pair + earlier
        }
        return (system, earlier, turns.last?["content"] ?? prompt)
    }

    static func helperBrief(_ tools: Tools) -> String {
        "You are a helper that looks things up for another assistant. Folder: \(tools.folder) (paths may be relative to it)"
            + (tools.others.isEmpty ? "" : "; also " + tools.others.joined(separator: ", ")) + ". "
            + "Use the tools to find what the task asks, then answer with a short, exact report: what you found, with file paths, line numbers or links. You cannot change anything."
    }

    // What the chat shows while the loop works.
    static func activity(_ name: String, _ arguments: [String: Any]) -> String {
        let path = ((arguments["path"] ?? arguments["file_path"]) as? String).map { ($0 as NSString).lastPathComponent } ?? ""
        func short(_ key: String) -> String { String((arguments[key] as? String ?? "").prefix(60)) }
        switch name {
        case "read_file": return path.isEmpty ? L("파일 읽는 중", "Reading a file") : L("파일 읽는 중: \(path)", "Reading \(path)")
        case "search_files": return L("찾는 중: \(arguments["pattern"] as? String ?? "")", "Searching: \(arguments["pattern"] as? String ?? "")")
        case "patch", "write_file": return path.isEmpty ? L("파일 고치는 중", "Editing a file") : L("고치는 중: \(path)", "Editing \(path)")
        case "find_files", "list_dir", "spotlight_search": return L("파일 찾는 중", "Finding files") + (short("pattern") + short("query")).nonEmpty.map { ": " + $0 }.orEmpty
        case "terminal": return L("명령 실행 중: \(short("command"))", "Running: \(short("command"))")
        case "web_search": return L("웹 검색 중: \(short("query"))", "Searching the web: \(short("query"))")
        case "web_fetch": return L("웹 페이지 읽는 중", "Reading a web page") + short("url").nonEmpty.map { ": " + $0 }.orEmpty
        case "tool_search": return L("도구 찾는 중", "Looking for a tool")
        case "tool_call": return L("도구 쓰는 중: \(short("name"))", "Using a tool: \(short("name"))")
        case "todo_list": return L("할 일 정리 중", "Updating the task list")
        case "delegate_task": return L("도우미에게 찾기 맡기는 중", "A helper is looking things up")
        case "clarify": return L("질문 남기는 중", "Writing a question for you")
        case "run_check": return L("테스트 중", "Running the test")
        case "git_diff": return L("바뀐 내용 보는 중", "Looking at the changes")
        default: return L("도구 쓰는 중: \(name)", "Using a tool: \(name)")
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

extension LocalModel {
    // The loop's requests to Ollama: its own /api/chat (the OpenAI-format /v1 ignores num_ctx, and the default 4K
    // context cuts the brief and the tool results off), with the same turn (`gate`), unloading and thinking as a reply.
    // Requests and replies are turned from and into the OpenAI format the loop speaks.
    static func agentSend(_ model: String, context: Int, thinking: String?) -> LocalAgent.Send {
        { body, timeout, cancellation in
            guard ensureServer() else {
                return .failure(.failed(LocalStorage.ollamaMissingReason() ?? L("Ollama를 켜지 못했어요.", "Could not start Ollama.")))
            }
            while gate.wait(timeout: .now() + 0.2) == .timedOut {
                if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            }
            defer { gate.signal() }
            if let why = LocalServer.pairBlock(for: nil) { return .failure(.failed(why)) }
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
