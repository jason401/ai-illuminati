import Foundation
import AIAccounts

// Claude Code (`claude -p`): its arguments, environment, result and stream-json events, moved as they were from
// Answerer.askOnce and StreamParser (A3; tools/tests/claude_cli.golden holds the launches from before the move).
struct ClaudeCLI: CLIAdapter {
    var binary: String? { ClaudeUsage.binary }
    func place(_ setup: CLISetup) throws -> CLIPlace { CLIPlace() }

    func arguments(_ call: CLICall) throws -> CLIArguments {
        let run = call.run, web = call.web, searchOnly = call.searchOnly, session = call.session, images = call.images, prompt = call.prompt
        // Chrome (Claude in Chrome extension) only in answers the user watches, never in background calls.
        let chrome = !searchOnly && call.watched && !run.textOnly && call.permissions.chrome
        let webTools = searchOnly ? "WebSearch" : "WebSearch,WebFetch"   // a page read would let a query out another way
        let allowed = (web ? [webTools] : []) + (chrome ? [Answerer.chromeTools] : [])
        let tools = (web ? ["--tools", webTools] : ["--tools", ""]) + (allowed.isEmpty ? [] : ["--allowedTools", allowed.joined(separator: ",")])
        var arguments = ["-p", prompt] + tools + ["--no-session-persistence",
                         "--safe-mode", "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}", chrome ? "--chrome" : "--no-chrome"]
        if let session {
            arguments.removeAll { $0 == "--no-session-persistence" }
            arguments += [session.resume ? "--resume" : "--session-id", session.id,
                          "--output-format", "stream-json", "--verbose", "--permission-mode", "dontAsk"]
            // Every call, resumed or not: after a compaction Claude rebuilds the system prompt from this flag.
            if let system = session.system { arguments += ["--append-system-prompt", system] }
        }
        arguments = run.prefix + arguments
        // Stream: Claude's JSON events carry the text as it is written.
        if call.streamed {
            if !arguments.contains("--output-format") { arguments += ["--output-format", "stream-json", "--verbose"] }
            arguments.append("--include-partial-messages")
        }
        arguments = try call.workspace(arguments)
        // Steering: the input stays open (stream-json) and Claude says which messages it read (replayed).
        let steering = call.streamed && call.live ? run.steering : nil
        // Permission questions: `manual` instead of `dontAsk` (a call with its own mode, bypassPermissions, keeps it),
        // answered on the open input. Measured with Claude Code 2.1.300: `manual` is the mode that asks.
        let modes = arguments.indices.filter { arguments[$0] == "--permission-mode" && $0 + 1 < arguments.count }
        let asks = call.streamed && run.permission != nil && modes.allSatisfy { arguments[$0 + 1] == "dontAsk" }
        if asks {
            for i in modes { arguments[i + 1] = "manual" }
            if modes.isEmpty { arguments += ["--permission-mode", "manual"] }
            arguments += ["--permission-prompt-tool", "stdio"]
        }
        let channel = steering ?? (asks && call.live ? SteerChannel() : nil)
        var inputData: Data?
        if !images.isEmpty || steering != nil || asks || run.prepareScreen != nil {
            arguments.remove(at: (run.screenEphemeral || run.prepareScreen != nil) ? run.prefix.count + 1 : 1)
            arguments += ["--input-format", "stream-json"] + (steering != nil ? ["--replay-user-messages"] : [])
            if session == nil && !arguments.contains("--output-format") { arguments += ["--output-format", "stream-json", "--verbose"] }
            do {
                let pictures = try images.map { url -> [String: Any] in
                    ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": try Data(contentsOf: url).base64EncodedString()]]
                }
                inputData = SteerLink.line(prompt, images: pictures).map { asks ? SteerLink.initialize + $0 : $0 }
            } catch { throw ModelFailure.failed("Could not read an attached image.") }
        }
        if inputData == nil {
            arguments.remove(at: 1)
            inputData = Data(prompt.utf8)
        }
        // A call that leaves no session log returns its usage as JSON, recorded by Answerer (TokenLedger.recordApp).
        let unlogged = arguments.contains("--no-session-persistence")
        let askedJSON = unlogged && !arguments.contains("--output-format")
        if askedJSON { arguments += ["--output-format", "json"] }
        return CLIArguments(arguments: arguments, input: inputData, channel: channel, asks: asks, unlogged: unlogged, askedJSON: askedJSON)
    }

    func environment(_ call: CLICall) -> [String: String] {
        var environment: [String: String] = [:]
        // The app's own memory (MemoryStore, project memory) is the only one: Claude Code's auto memory would be a second,
        // hidden one per account folder that no other AI reads and no cleanup sees.
        environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        if call.run.searchOnly { environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1" }
        if call.run.screenTools != nil {
            if call.run.folders == nil {
                environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
                environment["CLAUDE_CODE_DISABLE_FILE_MENTIONS"] = "1"
            }
        }
        if call.streamed {
            // Older CLIs can ignore the environment option without rejecting an unknown flag.
            environment["CLAUDE_CODE_FORWARD_SUBAGENT_TEXT"] = "1"
        }
        return environment
    }

    func result(output: String, outFile: String, call: CLICall, end: CLIEnd) -> CLIAnswer {
        guard end.arguments.contains("--output-format") else { return .text(output) }
        let results = output.split(separator: "\n").compactMap { line -> [String: Any]? in
            guard let data = String(line).data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if json["type"] as? String == "result" { return json }
            return nil
        }
        // With steering, background agents can wake Claude for more results after the first one (SteerLink.answer).
        let result = end.steer.map { SteerLink.answer(results, cutAt: $0.cutOff ? $0.results : nil) } ?? results.last
        // JSON asked only for the usage, and the tool answered in plain text: that text is the answer.
        if result == nil && end.askedJSON && end.status == 0 {
            return .text(output)
        } else if let result, result["is_error"] as? Bool != true, let answer = result["result"] as? String {
            // Steering may join two results into a new one (no match): its text starts in the first and ends in the last.
            func said(_ i: Int) -> String { ((results[i]["result"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            let chosen = results.lastIndex { ($0["result"] as? String) == answer }
            let first = chosen ?? results.indices.first { !said($0).isEmpty && answer.hasPrefix(said($0)) } ?? results.count - 1
            return .text(Self.wholeAnswer(answer, stream: output, from: first, to: chosen ?? results.count - 1))
        } else {
            return .failed((result?["result"] as? String) ?? String(data: end.stderr, encoding: .utf8) ?? "Session response failed.")
        }
    }

    // Its stream names the model; nil when it does not (plain output). No log is read.
    func reportedModel(_ output: String, events: Bool, ran: CLIRan) -> String? { outputModel(output, events: events) }
    func outputModel(_ output: String, events: Bool) -> String? { events ? Self.resolved(output) : nil }
    func session(_ output: String) -> String? { nil }   // the session id is the caller's (--session-id)
    var streamsText: Bool { true }
    func newPictures(_ account: Account, since: Date, sessions: Set<String>?) -> [URL] { [] }
    func appServer(_ arguments: [String], call: CLICall) -> CodexAppServer.Plan? { nil }
    // Claude's opinion mode has Bash in a sandbox that writes only its own folder (Workspace), so `ls` needs no card.
    func unlogged(watched: Bool, run: RunConditions, session: Bool) -> Bool { !session }   // only a session drops the flag (arguments)
    func promptNotes(terminal: Bool) -> String {
        terminal ? "Run commands only to look (ls, grep, rg) when you have a shell; do not change files with them." : ""
    }

    // Model and level go at the end. Claude Code takes all five levels on every model (the server may lower xhigh and
    // max), checked 2026-11-22.
    func withModel(_ arguments: [String], model: String) -> [String] { arguments + ["--model", model] }
    func withEffort(_ arguments: [String], level: String, model: String?) -> [String] { arguments + ["--effort", level] }
    func effortLevels(_ account: Account, model: String?) -> [String] { Array(CloudEffort.all.prefix(5)) }
    var effortOrder: [String] { CloudEffort.all }
    func takes(effort level: String) -> Bool { CloudEffort.all.contains(level) }
    static let models = [CloudModels.Choice(id: "fable", title: "Fable"), CloudModels.Choice(id: "opus", title: "Opus"),
                         CloudModels.Choice(id: "sonnet", title: "Sonnet"), CloudModels.Choice(id: "haiku", title: "Haiku")]
    var fixedModels: [CloudModels.Choice] { Self.models }
    func readsScreen(model: String) -> Bool { true }   // all four read pictures
    func quickPick(_ models: () -> [String], googleReachable: () -> Bool) -> (model: String?, effort: String?)? { ("haiku", "low") }
    var tokenLog: TokenLog? { TokenLedger.claudeLog }

    // Its `result` event holds the call's usage, and the model when it used one.
    func appUsage(_ json: [String: Any], into usage: inout CLIUsage) {
        guard json["type"] as? String == "result", let u = json["usage"] as? [String: Any] else { return }
        usage.session = json["session_id"] as? String ?? usage.session
        if let models = json["modelUsage"] as? [String: Any], models.count == 1 { usage.model = models.keys.first }
        usage.counts = TokenCounts(input: CLIUsage.int(u["input_tokens"]), cacheWrite: CLIUsage.int(u["cache_creation_input_tokens"]),
                                   cacheRead: CLIUsage.int(u["cache_read_input_tokens"]), output: CLIUsage.int(u["output_tokens"]))
        usage.found = true
    }

    // The model of the first assistant message or the init line in Claude's stream-json output.
    static func resolved(_ output: String) -> String? {
        for line in output.split(separator: "\n") where line.contains("\"model\"") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let name = (json["type"] as? String == "system" ? json["model"] : (json["message"] as? [String: Any])?["model"]) as? String
            if let name, CloudModels.valid(name), name.hasPrefix("claude-") { return name }
        }
        return nil
    }

    // Claude's result holds only what it wrote after its last tool call, so a body written before a tool (a face, a memory
    // note, a file read) was lost and only a closing line was kept. The answer is everything the main conversation wrote
    // for the result events it came from, in order, as Claude Code shows it; subagents' text stays out. `from`…`to`: those
    // result events (one unless steering joined two), counted among the stream's result events. A part said again later
    // (an answer written twice around a tool) is kept once, the later; a JSON answer stays as it is. When the stream does
    // not hold what the result said, the result is all there is.
    static func wholeAnswer(_ answer: String, stream: String, from: Int, to: Int) -> String {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("```json") || (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) is [Any] { return answer }
        func squash(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        // Per result event: its messages' text (blocks of one message id joined as written) and its own result.
        var messages: [[(id: String?, text: String)]] = [[]], said: [String] = []
        scan: for line in stream.split(separator: "\n") {
            guard let data = line.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            switch json["type"] as? String {
            case "result":
                said.append((json["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                if said.count > to { break scan }
                messages.append([])
            case "assistant":
                guard json["parent_tool_use_id"] == nil || json["parent_tool_use_id"] is NSNull,
                      let message = json["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] else { continue }
                let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                guard !text.isEmpty else { continue }
                let id = message["id"] as? String, g = messages.count - 1
                if let id, messages[g].last?.id == id { messages[g][messages[g].count - 1].text += text } else { messages[g].append((id, text)) }
            default: continue
            }
        }
        guard said.count > to, squash(trimmed) == squash(from == to ? said[to] : said[from] + said[to]) else { return answer }
        var parts: [String] = []
        for r in from == to ? [to] : [from, to] {
            var texts = messages[r].map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let last = texts.last, squash(last) == squash(said[r]) { texts.removeLast() }
            parts += texts + [said[r]]
        }
        let block = try! NSRegularExpression(pattern: "```[ \\t]*(?:picture[ \\t]*|svg[^\\n]*)\\n[\\s\\S]*?```", options: [.caseInsensitive])
        func blocks(_ text: String) -> [String] {
            block.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        }
        var kept: [String] = []
        for (i, part) in parts.enumerated() {
            let later = parts[(i + 1)...], flat = squash(part)
            if flat.isEmpty || later.contains(where: { squash($0).contains(flat) }) { continue }
            // A picture block drawn again later is drawn once, where it comes last.
            var text = part
            for piece in blocks(part) where later.contains(where: { $0.contains(piece) }) { text = text.replacingOccurrences(of: piece, with: "") }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { kept.append(text) }
        }
        return kept.joined(separator: "\n\n")
    }

    // Stream: text deltas of the main conversation, every message in order (like wholeAnswer), tool starts, TodoWrite
    // lists and subagents (Agent/Task, foreground and background).
    struct Agent {
        let parent: String?
        let background: Bool
        var taskID: String?
    }

    func streamEvent(_ json: [String: Any], into state: inout StreamState) {
        let type = json["type"] as? String
        let rawParent = json["parent_tool_use_id"]
        let isMain = rawParent == nil || rawParent is NSNull
        let parent = rawParent as? String
        guard isMain || parent?.isEmpty == false else { return }
        if type == "system" {
            task(json, &state)
            return
        }
        if type == "assistant" || type == "user" {
            guard let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
            if type == "assistant" {
                assistant(content, parent: parent, &state)
            } else {
                finishAgents(content, parent: parent, &state)
            }
            return
        }
        // A result ends what the answer of that result shows; a woken Claude (steering) starts a new one.
        if isMain, type == "result" { state.text = ""; state.separate = false; return }
        guard isMain, type == "stream_event", let event = json["event"] as? [String: Any] else { return }
        switch event["type"] as? String {
        case "message_start":
            // The text of every message stays (a body written before a tool call is part of the answer); a new one
            // starts a new paragraph.
            state.separate = !state.text.isEmpty
        case "content_block_start":
            if let block = event["content_block"] as? [String: Any], block["type"] as? String == "tool_use", let name = block["name"] as? String {
                state.report(.activity(StreamParser.activity(tool: name)))
            }
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let piece = delta["text"] as? String else { return }
            if state.separate { state.text += "\n\n"; state.separate = false }
            state.text += piece
            // At most about 12 updates a second: each one redraws the chat (`stream`: every piece, a line is acted on).
            if state.every == 0 || Date().timeIntervalSince(state.lastSent) > state.every { state.lastSent = Date(); state.report(.text(state.text)) }
        case "message_stop":
            if !state.text.isEmpty { state.report(.text(state.text)) }
        default: break
        }
    }

    private func assistant(_ content: [[String: Any]], parent: String?, _ state: inout StreamState) {
        if let parent {
            guard state.agents[parent] != nil else { return }
            // Complete assistant messages carry the subagent text and tool inputs.
            var messageText = ""
            for block in content {
                switch block["type"] as? String {
                case "text":
                    messageText += block["text"] as? String ?? ""
                case "tool_use":
                    guard let name = block["name"] as? String else { continue }
                    if !messageText.isEmpty {
                        state.report(.agent(.init(toolUseID: parent, kind: .text, text: messageText)))
                        messageText = ""
                    }
                    let input = block["input"] as? [String: Any] ?? [:]
                    let summary = Self.toolSummary(input)
                    state.report(.agent(.init(toolUseID: parent, kind: .tool, text: summary, toolName: name)))
                    if name == "Agent" || name == "Task" {
                        startAgent(block, input: input, parent: parent, &state)
                    }
                default: break
                }
            }
            if !messageText.isEmpty {
                state.report(.agent(.init(toolUseID: parent, kind: .text, text: messageText)))
            }
            return
        }

        for block in content where block["type"] as? String == "tool_use" {
            let input = block["input"] as? [String: Any]
            switch block["name"] as? String {
            case "TodoWrite":
                state.report(.todos(input?["todos"]))
            case "Agent", "Task":
                startAgent(block, input: input ?? [:], parent: nil, &state)
            default: break
            }
        }
    }

    private func startAgent(_ block: [String: Any], input: [String: Any], parent: String?, _ state: inout StreamState) {
        guard let id = block["id"] as? String, !id.isEmpty, state.agents[id] == nil else { return }
        state.agents[id] = Agent(parent: parent, background: input["run_in_background"] as? Bool == true)
        state.report(.agent(.init(toolUseID: id, kind: .started, description: input["description"] as? String,
                                  subagentType: input["subagent_type"] as? String, prompt: input["prompt"] as? String)))
    }

    private static func toolSummary(_ input: [String: Any]) -> String? {
        for key in ["command", "file_path", "path", "pattern", "query"] {
            if let value = input[key] as? String { return String(value.prefix(120)) }
        }
        guard !input.isEmpty, let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) else { return nil }
        return String(String(decoding: data, as: UTF8.self).prefix(120))
    }

    private func finishAgents(_ content: [[String: Any]], parent: String?, _ state: inout StreamState) {
        for block in content where block["type"] as? String == "tool_result" {
            guard let id = block["tool_use_id"] as? String, let agent = state.agents[id], agent.parent == parent else { continue }
            let failed = block["is_error"] as? Bool == true
            // A successful background tool result only acknowledges launch.
            guard !agent.background || failed else { continue }
            let result = block["content"] as? String ?? (block["content"] as? [[String: Any]])?
                .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
            finishAgent(id, text: result, failed: failed, &state)
        }
    }

    private func finishAgent(_ id: String, text: String?, failed: Bool, _ state: inout StreamState) {
        guard state.agents.removeValue(forKey: id) != nil else { return }
        state.report(.agent(.init(toolUseID: id, kind: .finished, text: text.map { String($0.prefix(300)) }, failed: failed)))
    }

    private func task(_ json: [String: Any], _ state: inout StreamState) {
        let toolUseID = json["tool_use_id"] as? String
        switch json["subtype"] as? String {
        case "task_started":
            guard let id = toolUseID, state.agents[id]?.background == true,
                  let taskID = json["task_id"] as? String, !taskID.isEmpty else { return }
            state.agents[id]?.taskID = taskID
        case "task_notification":
            guard let status = json["status"] as? String, ["completed", "failed", "stopped"].contains(status) else { return }
            let id = toolUseID ?? (json["task_id"] as? String).flatMap { taskID in
                state.agents.first { $0.value.taskID == taskID }?.key
            }
            guard let id, state.agents[id]?.background == true else { return }
            finishAgent(id, text: json["summary"] as? String, failed: status != "completed", &state)
        default: break
        }
    }
}
