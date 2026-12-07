import Foundation
import AILocalization

// The Illuminati loop (docs/LOCAL_AGENT_PLAN.md, stage 1): a model on this Mac gets a list of tools in the OpenAI
// chat format (Ollama, mlx_lm and other local servers all take POST /v1/chat/completions with `tools`), and each
// `tool_calls` it returns is run and sent back as a `tool` message, until it answers without one.
// Runtime runs nothing itself and decides no permission: every tool comes from the caller (the terminal command
// `tools/illuminati_agent`, later the app through RunConditions), which keeps the folder rules and backups.
public enum LocalAgent {
    public struct Output {
        public var text: String
        public var failed: Bool
        public init(_ text: String, failed: Bool = false) { self.text = text; self.failed = failed }
    }
    public struct Tool {
        public var name: String
        public var description: String
        public var parameters: [String: Any]   // JSON Schema of the arguments
        public var run: ([String: Any]) -> Output
        public var aliases: [String] = []      // other names a small model calls it by (edit_file for patch)
        public init(name: String, description: String, parameters: [String: Any], aliases: [String] = [], run: @escaping ([String: Any]) -> Output) {
            self.name = name; self.description = description; self.parameters = parameters; self.aliases = aliases; self.run = run
        }
    }
    public enum Event {
        case text(String)                                  // what the model wrote beside its calls
        case call(name: String, arguments: String)         // a tool call as the model sent it
        case result(name: String, text: String, failed: Bool)
        case compacted(String)                             // older turns were shortened to fit the context
    }
    public struct Limits {
        public var calls = 40                   // tool calls in one run; then one summary answer without tools
        public var turn: TimeInterval = 600     // one model reply
        public var resultCharacters = 50_000    // one tool result sent back (start and end kept)
        public var contextTokens = 65_536       // the model's context; past 3/4 of it older turns are shortened (stage 4)
        public var sameFailures = 5             // one tool failing on one file this many times in a row ends the run
        public var todoList = false             // stage 8: the loop's own todo_list, kept through folding (Hermes's)
        public init() {}
    }
    // One request (the JSON body) → the decoded reply. `http(address:)` is the real one; tests give a fake model.
    public typealias Send = ([String: Any], TimeInterval, DebateCancellation?) -> Result<[String: Any], Answerer.Failure>

    // `earlier`: the chat's earlier turns, user and assistant in turn, before the task; they stay through folding.
    public static func run(model: String, system: String, earlier: [[String: String]] = [], task: String, tools: [Tool], send: Send,
                           limits: Limits = Limits(), cancellation: DebateCancellation? = nil,
                           events: ((Event) -> Void)? = nil) -> Result<String, Answerer.Failure> {
        var messages: [[String: Any]] = [["role": "system", "content": system]] + earlier.map { $0 as [String: Any] } + [["role": "user", "content": task]]
        let front = messages.count   // the brief, the earlier turns and the task: never folded
        // Stage 8: a plan the model keeps with todo_list; it goes into the summary when the middle of a long run is folded.
        let plan = Plan()
        let tools = limits.todoList && !tools.contains(where: { $0.name == "todo_list" }) ? tools + [planTool(plan)] : tools
        let listed: [[String: Any]] = tools.map {
            ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.parameters]]
        }
        var calls = 0, empty = 0, resent = 0, resending = false
        var said = ""                                             // the last text the model wrote beside its calls
        var stop: String?, stopAsked = false
        var seen: [String: (result: String, count: Int)] = [:]   // the same call with the same result (stage 3)
        var failing: [String: Int] = [:]                          // tool + path → failures in a row
        var done: [Step] = []                                     // for the summary when the middle is folded
        while true {
            if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            if stop == nil && calls >= limits.calls { stop = "The tool call limit (\(limits.calls)) is reached." }
            if empty > 0 && messages.last?["role"] as? String != "user" { empty = 0 }   // a reply came in between: the ladder starts again
            if let stop, !stopAsked {
                stopAsked = true
                messages.append(["role": "user", "content": stop + " Do not call tools. Answer now: what you changed, what is left, and the last error."])
            }
            if let note = compact(&messages, task: task, limit: limits.contextTokens, steps: done, plan: plan.text, front: front) {
                if note.hasPrefix("folded") { seen = [:] }   // earlier contents are gone: reading them again is not a repeat
                events?(.compacted(note))
            }
            var body: [String: Any] = ["model": model, "messages": messages, "stream": false]
            if stop == nil && !listed.isEmpty { body["tools"] = listed }
            let reply: [String: Any]
            switch send(body, limits.turn, cancellation) {
            case .failure(let failure): return .failure(failure)
            case .success(let value): reply = value
            }
            guard let message = ((reply["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any] else {
                let error = ((reply["error"] as? [String: Any])?["message"] as? String) ?? (reply["error"] as? String)
                return .failure(.failed(error ?? L("로컬 모델 답의 형식을 읽지 못했어요.", "Could not read the local model's reply.")))
            }
            var text = visible(message["content"] as? String ?? "")
            var sentCalls = message["tool_calls"] as? [[String: Any]] ?? []
            // Stage 8: a call the server did not take apart, left in the text as Hermes's <tool_call>{…}</tool_call> or
            // Qwen Coder's <function=…> (mlx_lm logged "Failed to parse tool call" and the run ended empty).
            if sentCalls.isEmpty && stop == nil && !listed.isEmpty {
                let found = textCalls(text)
                if !found.calls.isEmpty { (sentCalls, text) = (found.calls, found.text) }
            }
            // Each call keeps an id (a server that sends none gets one), so its result goes back under the same one.
            let toolCalls = (stop != nil ? [] : sentCalls).enumerated().map { index, call -> [String: Any] in
                var call = call
                if (call["id"] as? String ?? "").isEmpty { call["id"] = "call_\(calls)_\(index)" }
                return call
            }
            if toolCalls.isEmpty {
                if !text.isEmpty || stop != nil { return text.isEmpty ? .failure(.failed(L("빈 답이 왔어요.", "Empty reply."))) : .success(text) }
                // An empty reply: asked to go on, in Hermes's words for what came before (tool results, or only thinking),
                // up to three times; then the report it wrote beside its last calls is the answer (benchmark 06: the work
                // was done and reported, then empty replies), else it fails.
                empty += 1
                if empty > 3 { return said.isEmpty ? .failure(.failed(L("빈 답이 왔어요.", "Empty reply."))) : .success(said) }
                let thought = !((message["reasoning_content"] ?? message["reasoning"] ?? message["thinking"]) as? String ?? "").isEmpty
                    || (message["content"] as? String ?? "").contains("<think>")
                let afterTools = messages.last?["role"] as? String == "tool"
                messages.append(["role": "user", "content": afterTools && empty == 1
                    ? "You got the tool results above but wrote nothing. Continue the task: call the next tool, or give your final answer."
                    : thought ? "You only thought and wrote no answer. Write your answer now, or call a tool."
                    : "Your reply was empty. Continue the task: call a tool, or give your final answer."])
                continue
            }
            // Broken arguments: the same request is sent once more without a word (a sampled model often gets it
            // right the second time); only then the model is told, in the call's result.
            if !resending && resent < 3 && toolCalls.contains(where: { arguments(($0["function"] as? [String: Any])?["arguments"]) == nil }) {
                resending = true; resent += 1; continue   // `resending` stays set: the next reply is not resent again
            }
            resending = false
            if !text.isEmpty { events?(.text(text)); said = text }
            // The assistant turn goes back as it came (its calls with their ids), without the hidden reasoning.
            messages.append(["role": "assistant", "content": text, "tool_calls": toolCalls])
            for (index, call) in toolCalls.enumerated() {
                if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
                let function = call["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                let raw = function["arguments"]
                // isValidJSONObject first: null or a number would raise an ObjC exception that try? does not catch.
                let rawText = (raw as? String) ?? (raw.flatMap { JSONSerialization.isValidJSONObject($0) ? $0 : nil }.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? "{}")
                events?(.call(name: name, arguments: rawText))
                let tool = resolve(name, in: tools)
                let parsed = arguments(raw)
                let path = parsed.flatMap(Self.path)
                var output: Output
                if calls >= limits.calls || stop != nil {
                    // Past the limit inside one reply (41 calls at once): the rest are answered, not run.
                    output = Output("{\"error\": \"Not run: \(stop ?? "the tool call limit (\(limits.calls)) is reached.")\"}", failed: true)
                } else if let tool, let parsed {
                    calls += 1
                    let key = tool.name + " " + canonical(parsed)
                    if let before = seen[key], before.count >= 4 {
                        output = Output("{\"error\": \"Blocked: you made this exact call \(before.count) times and got the same result each time. It will not run again. Do something different, or give your final answer.\"}", failed: true)
                    } else {
                        output = tool.run(parsed)
                        let count = seen[key]?.result == output.text ? (seen[key]?.count ?? 0) + 1 : 1
                        seen[key] = (output.text, count)
                        if count >= 3 { output.text += "\n[You made this exact call \(count) times with the same result. Do not repeat it: change your approach.]" }
                        // A file changed: the same read or check may now give something new.
                        if !output.failed && Self.changing.contains(tool.name) { seen = [:] }
                    }
                    let place = tool.name + " " + (path ?? "")
                    failing[place] = output.failed ? (failing[place] ?? 0) + 1 : 0
                    if let count = failing[place], count >= limits.sameFailures, stop == nil {
                        stop = "\(tool.name)\(path.map { " on " + $0 } ?? "") failed \(count) times in a row, so the run stops here."
                    }
                } else if tool == nil {
                    calls += 1
                    output = Output("{\"error\": \"Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", "))\"}", failed: true)
                } else {
                    calls += 1
                    output = Output("{\"error\": \"The arguments are not a JSON object. Send the call again with valid JSON arguments, e.g. {\\\"path\\\": \\\"file.py\\\"}.\"}", failed: true)
                }
                let used = tool?.name ?? name
                let sent = trimmed(output.text, limits.resultCharacters)
                events?(.result(name: used, text: sent, failed: output.failed))
                done.append(Step(name: used, path: path, failed: output.failed,
                                 note: output.failed ? String(sent.prefix(200)) : ""))
                var result: [String: Any] = ["role": "tool", "content": sent]
                result["tool_call_id"] = call["id"] as? String ?? "call_\(calls)_\(index)"   // always set above
                result["name"] = used
                messages.append(result)
            }
        }
    }

    // Stage 8: the run's task list (Hermes's todo_list): written whole or merged by id, read with no arguments.
    final class Plan {
        var items: [(id: String, content: String, status: String)] = []
        var text: String {
            items.map { item in
                let mark = ["completed": "[x]", "in_progress": "[>]", "cancelled": "[-]"][item.status] ?? "[ ]"
                return "\(mark) \(item.id). \(item.content)"
            }.joined(separator: "\n")
        }
    }
    static let planStates = ["pending", "in_progress", "completed", "cancelled"]
    static func planTool(_ plan: Plan) -> Tool {
        let item: [String: Any] = ["type": "object", "properties": [
            "id": ["type": "string", "description": "Short id of the item (1, 2, …)"],
            "content": ["type": "string", "description": "What to do"],
            "status": ["type": "string", "enum": planStates]], "required": ["content", "status"]]
        return Tool(name: "todo_list", description: "Your task list for work with 3 or more steps. Pass `todos` to write it (the whole list, or with merge=true only the items to change, by id); call with no arguments to read it. Keep one item in_progress and mark items completed as you finish them. The list stays when older messages are shortened.",
                    parameters: ["type": "object", "properties": ["todos": ["type": "array", "items": item, "description": "Task items to write."],
                                                                  "merge": ["type": "boolean", "description": "true: update the items with these ids and keep the rest"]]],
                    aliases: ["todo", "todo_write", "todowrite", "plan", "update_plan"]) { arguments in
            if let todos = arguments["todos"] as? [[String: Any]] {
                let merge = arguments["merge"] as? Bool ?? (arguments["merge"] as? String == "true")
                var items = merge ? plan.items : []
                for (index, todo) in todos.prefix(100).enumerated() {
                    let id = (todo["id"] as? String) ?? (todo["id"] as? Int).map(String.init) ?? String((merge ? plan.items.count : 0) + index + 1)
                    let status = planStates.contains(todo["status"] as? String ?? "") ? todo["status"] as! String : "pending"
                    let content = String((todo["content"] as? String ?? todo["task"] as? String ?? "").prefix(500))
                    if let at = items.firstIndex(where: { $0.id == id }) {
                        items[at] = (id, content.isEmpty ? items[at].content : content, status)
                    } else if !content.isEmpty { items.append((id, content, status)) }
                }
                plan.items = items
            } else if arguments["todos"] != nil {
                return Output("{\"error\": \"todos must be a list of {id, content, status} objects.\"}", failed: true)
            }
            return Output(plan.items.isEmpty ? "[the task list is empty]" : plan.text)
        }
    }

    // Calls the server left in the text: Hermes's <tool_call>{"name": …, "arguments": {…}}</tool_call> (the closing tag
    // may be missing at the end) and Qwen Coder's <tool_call><function=name><parameter=key>value</parameter></function>.
    // The text around them stays the reply's text.
    static func textCalls(_ content: String) -> (calls: [[String: Any]], text: String) {
        guard content.contains("<tool_call>") || content.contains("<function=") else { return ([], content) }
        var calls: [[String: Any]] = [], rest = content
        let block = try! NSRegularExpression(pattern: #"<tool_call>\s*([\s\S]*?)\s*(?:</tool_call>|$)|(<function=[\s\S]*?</function>)"#)
        let whole = content as NSString
        for match in block.matches(in: content, range: NSRange(location: 0, length: whole.length)).reversed() {
            let inner = match.range(at: 1).location != NSNotFound ? whole.substring(with: match.range(at: 1)) : whole.substring(with: match.range(at: 2))
            var name: String?, arguments: Any?
            if let object = (try? JSONSerialization.jsonObject(with: Data(inner.utf8))) as? [String: Any] ?? Self.arguments(inner) {
                name = object["name"] as? String
                arguments = object["arguments"] ?? object["parameters"] ?? [String: Any]()
            } else if let function = inner.range(of: #"<function=([^>\s]+)>"#, options: .regularExpression) {
                name = String(inner[function].dropFirst(10).dropLast())
                var values: [String: Any] = [:]
                let parameter = try! NSRegularExpression(pattern: #"<parameter=([^>\s]+)>\n?([\s\S]*?)\n?</parameter>"#)
                for found in parameter.matches(in: inner, range: NSRange(location: 0, length: (inner as NSString).length)) {
                    let key = (inner as NSString).substring(with: found.range(at: 1)), value = (inner as NSString).substring(with: found.range(at: 2))
                    values[key] = (try? JSONSerialization.jsonObject(with: Data(value.utf8), options: [.fragmentsAllowed])).flatMap { $0 is String ? nil : $0 } ?? value
                }
                arguments = values
            }
            guard let name, !name.isEmpty else { continue }
            let object = arguments.flatMap { JSONSerialization.isValidJSONObject($0) ? $0 : nil } ?? [String: Any]()   // "arguments": null or 1
            let text = arguments is String ? arguments as! String : (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            calls.insert(["id": "text_call_\(calls.count)_\(UUID().uuidString.prefix(6))", "type": "function", "function": ["name": name, "arguments": text]], at: 0)
            rest = (rest as NSString).replacingCharacters(in: match.range, with: "")
        }
        return (calls, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // A tool by the name the model used: exact, then without case, '-', a "functions." prefix or a "_tool" end, then an alias.
    static func resolve(_ name: String, in tools: [Tool]) -> Tool? {
        if let tool = tools.first(where: { $0.name == name }) { return tool }
        func plain(_ text: String) -> String {
            var text = text.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
            for prefix in ["functions.", "function.", "tools.", "tool."] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
            if text.hasSuffix("_tool") { text.removeLast(5) }
            return text
        }
        let wanted = plain(name)
        return tools.first { plain($0.name) == wanted } ?? tools.first { $0.aliases.map(plain).contains(wanted) }
    }

    static let changing: Set<String> = ["patch", "write_file", "edit_file"]
    // The file a call is about, under the names models use for it.
    static func path(_ arguments: [String: Any]) -> String? {
        ["path", "file_path", "filepath", "file", "filename", "file_name", "target_file"].lazy.compactMap { arguments[$0] as? String }.first
    }

    static func canonical(_ object: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // Stage 4: what was done, kept for the summary that replaces the middle of a long run.
    struct Step { var name: String; var path: String?; var failed: Bool; var note: String }

    // About 3 characters a token (code is denser than prose), a little for each message.
    static func tokens(_ messages: [[String: Any]]) -> Int {
        messages.reduce(0) { sum, message in
            let calls = (message["tool_calls"] as? [[String: Any]] ?? []).reduce(0) { $0 + canonical($1).count }
            return sum + ((message["content"] as? String)?.count ?? 0) / 3 + calls / 3 + 4
        }
    }

    // Past 3/4 of the context: first every older tool result shrinks to one line (the last four stay whole); if that is
    // not enough, the middle (everything between the task and the last turns) becomes one summary of what was done.
    // The brief and the task always stay. The front only changes when it is shrunk, so a prompt cache holds between.
    // `front`: the messages up to and with the task (the brief, the chat's earlier turns, the task).
    static func compact(_ messages: inout [[String: Any]], task: String, limit: Int, steps: [Step], plan: String = "", front: Int = 2) -> String? {
        let budget = limit * 3 / 4, aim = limit / 2   // aim: what the kept tail may fill
        guard tokens(messages) > budget else { return nil }
        var shortened = 0
        let results = messages.indices.filter { messages[$0]["role"] as? String == "tool" }
        // All of them at once: shrinking a few at a time ran over again two calls later, and each change of the front makes
        // a local server read the whole conversation again (benchmark 09: 45 s a call).
        // The last four stay whole (two in a small context, where four whole files fill it and it shrinks again every call).
        for index in results.dropLast(limit >= 32_768 ? 4 : 2) {
            let content = messages[index]["content"] as? String ?? ""
            guard content.count > 300, !content.hasPrefix("[older result") else { continue }
            let first = content.split(separator: "\n", maxSplits: 1).first.map { String($0.prefix(160)) } ?? ""
            messages[index]["content"] = "[older result of \(messages[index]["name"] as? String ?? "a tool"), \(content.count) characters, cut to save room; call the tool again if you need it. It began: \(first)]"
            shortened += 1
        }
        if tokens(messages) <= budget { return "shortened \(shortened) older tool results" }
        // The tail kept whole starts at an assistant turn (its tool results must follow their call).
        let turns = messages.indices.filter { $0 > front && messages[$0]["role"] as? String == "assistant" }
        guard let last = turns.last else {
            // Nothing to fold (one turn's results fill it): those results are cut down in place.
            for index in messages.indices where messages[index]["role"] as? String == "tool" && tokens(messages) > budget {
                messages[index]["content"] = trimmed(messages[index]["content"] as? String ?? "", limit / 2)
            }
            return "cut the latest tool results to fit"
        }
        let cut = turns.first { tokens(Array(messages[$0...])) <= limit / 3 } ?? last
        let folded = messages[front..<cut].count
        var tail = Array(messages[cut...])
        for index in tail.indices where tokens(tail) > aim && tail[index]["role"] as? String == "tool" {
            tail[index]["content"] = trimmed(tail[index]["content"] as? String ?? "", limit / 2)
        }
        // The summary goes with the task in its one user message: some templates refuse two user turns in a row.
        messages = Array(messages[..<(front - 1)]) + [["role": "user", "content": task + "\n\n" + summary(steps) + (plan.isEmpty ? "" : "\nYour task list (todo_list):\n" + plan)]] + tail
        return "folded \(folded) earlier messages into a summary"
    }

    static func summary(_ steps: [Step]) -> String {
        let changed = Array(Set(steps.filter { !$0.failed && changing.contains($0.name) }.compactMap(\.path))).sorted()
        var lines = ["[The earlier part of this task was folded to fit the context. The task above is still the goal.]", "Done so far (oldest first):"]
        lines += steps.suffix(30).map { "- \($0.name)\($0.path.map { " " + $0 } ?? "") — \($0.failed ? "failed" : "ok")" }
        if steps.count > 30 { lines.insert("- (\(steps.count - 30) earlier calls not listed)", at: 2) }
        lines.append("Files changed: " + (changed.isEmpty ? "none yet" : changed.joined(separator: ", ")))
        if let error = steps.last(where: \.failed) { lines.append("Last error: " + error.note) }
        lines.append("Left: go on with the task from here. Earlier file contents are no longer shown: read a file again before you change it.")
        return lines.joined(separator: "\n")
    }

    // The real model: POST <address>/v1/chat/completions, the whole reply at once. Stop and the time limit end the request.
    public static func http(address: String) -> Send {
        guard let url = URL(string: address + "/v1/chat/completions") else {
            return { _, _, _ in .failure(.failed(L("로컬 모델 주소가 잘못됐어요.", "The local model address is not valid."))) }
        }
        return http(url: url)
    }
    static func http(url: URL) -> Send {
        { body, timeout, cancellation in
            guard let data = try? JSONSerialization.data(withJSONObject: body) else {
                return .failure(.failed(L("로컬 모델 주소가 잘못됐어요.", "The local model address is not valid.")))
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = timeout
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            let done = DispatchSemaphore(value: 0)
            var received: (Data?, URLResponse?, Error?) = (nil, nil, nil)
            let session = URLSession(configuration: .ephemeral)
            let task = session.dataTask(with: request) { data, response, error in received = (data, response, error); done.signal() }
            task.resume()
            let deadline = Date().addingTimeInterval(timeout)
            while done.wait(timeout: .now() + 0.1) == .timedOut {
                if cancellation?.isCancelled == true || Date() >= deadline {
                    task.cancel(); session.invalidateAndCancel()
                    return .failure(cancellation?.isCancelled == true ? .failed("Cancelled") : .timedOut)
                }
            }
            session.finishTasksAndInvalidate()
            if let error = received.2 { return .failure(.failed(error.localizedDescription)) }
            guard let data = received.0, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let status = (received.1 as? HTTPURLResponse)?.statusCode ?? 0
                return .failure(.failed(L("로컬 모델 서버가 읽을 수 없는 답을 보냈어요 (HTTP \(status)).", "The local model server sent a reply that could not be read (HTTP \(status)).")))
            }
            return .success(object)
        }
    }

    // Arguments come as a JSON string (OpenAI) or already as an object (some servers). Small models also send a code
    // fence around it, a trailing comma, a missing last brace, the object as a JSON string inside the string, or the
    // object wrapped once more ({"arguments": {...}}). Anything else is broken.
    static func arguments(_ raw: Any?) -> [String: Any]? {
        if let object = raw as? [String: Any] { return unwrapped(object) }
        guard let text = raw as? String else { return raw == nil ? [:] : nil }
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        if trimmed.hasPrefix("```") {
            trimmed = trimmed.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
            if trimmed.hasSuffix("```") { trimmed.removeLast(3) }
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var tries = [trimmed, trimmed.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)]
        if trimmed.hasPrefix("{") && !trimmed.hasSuffix("}") { tries.append(trimmed + "}") }
        for candidate in tries {
            guard let value = try? JSONSerialization.jsonObject(with: Data(candidate.utf8), options: [.fragmentsAllowed]) else { continue }
            if let object = value as? [String: Any] { return unwrapped(object) }
            if let inner = value as? String, let object = (try? JSONSerialization.jsonObject(with: Data(inner.utf8))) as? [String: Any] { return unwrapped(object) }
        }
        return nil
    }

    static func unwrapped(_ object: [String: Any]) -> [String: Any] {
        guard object.count == 1, let key = object.keys.first, ["arguments", "args", "parameters", "input"].contains(key) else { return object }
        if let inner = object[key] as? [String: Any] { return inner }
        if let text = object[key] as? String, let inner = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] { return inner }
        return object
    }

    // The answer without a <think> block some templates leave in the text.
    static func visible(_ text: String) -> String {
        var text = text
        while let start = text.range(of: "<think>") {
            guard let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) else { text.removeSubrange(start.lowerBound...); break }
            text.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // A long result keeps its start (40%) and end (60%): a test's failure is usually at the end.
    static func trimmed(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = limit * 2 / 5, tail = limit - head
        return String(text.prefix(head)) + "\n[… \(text.count - limit) characters cut …]\n" + String(text.suffix(tail))
    }
}
