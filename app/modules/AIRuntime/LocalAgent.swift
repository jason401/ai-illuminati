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
        public init(name: String, description: String, parameters: [String: Any], run: @escaping ([String: Any]) -> Output) {
            self.name = name; self.description = description; self.parameters = parameters; self.run = run
        }
    }
    public enum Event {
        case text(String)                                  // what the model wrote beside its calls
        case call(name: String, arguments: String)         // a tool call as the model sent it
        case result(name: String, text: String, failed: Bool)
    }
    public struct Limits {
        public var calls = 40                   // tool calls in one run; then one summary answer without tools
        public var turn: TimeInterval = 600     // one model reply
        public var resultCharacters = 50_000    // one tool result sent back (start and end kept)
        public init() {}
    }
    // One request (the JSON body) → the decoded reply. `http(address:)` is the real one; tests give a fake model.
    public typealias Send = ([String: Any], TimeInterval, DebateCancellation?) -> Result<[String: Any], Answerer.Failure>

    public static func run(model: String, system: String, task: String, tools: [Tool], send: Send, limits: Limits = Limits(),
                           cancellation: DebateCancellation? = nil, events: ((Event) -> Void)? = nil) -> Result<String, Answerer.Failure> {
        var messages: [[String: Any]] = [["role": "system", "content": system], ["role": "user", "content": task]]
        let listed: [[String: Any]] = tools.map {
            ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.parameters]]
        }
        var calls = 0, empty = 0
        while true {
            if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            let atLimit = calls >= limits.calls
            if atLimit {
                messages.append(["role": "user", "content": "The tool call limit (\(limits.calls)) is reached. Do not call tools. Answer now: what you changed, what is left, and the last error."])
            }
            var body: [String: Any] = ["model": model, "messages": messages, "stream": false]
            if !atLimit && !listed.isEmpty { body["tools"] = listed }
            let reply: [String: Any]
            switch send(body, limits.turn, cancellation) {
            case .failure(let failure): return .failure(failure)
            case .success(let value): reply = value
            }
            guard let message = ((reply["choices"] as? [[String: Any]])?.first)?["message"] as? [String: Any] else {
                let error = ((reply["error"] as? [String: Any])?["message"] as? String) ?? (reply["error"] as? String)
                return .failure(.failed(error ?? L("로컬 모델 답의 형식을 읽지 못했어요.", "Could not read the local model's reply.")))
            }
            let text = visible(message["content"] as? String ?? "")
            let toolCalls = atLimit ? [] : (message["tool_calls"] as? [[String: Any]] ?? [])
            if toolCalls.isEmpty {
                if !text.isEmpty || atLimit { return text.isEmpty ? .failure(.failed(L("빈 답이 왔어요.", "Empty reply."))) : .success(text) }
                // An empty reply (it only thought): asked once to go on, then it fails.
                empty += 1
                if empty > 1 { return .failure(.failed(L("빈 답이 왔어요.", "Empty reply."))) }
                messages.append(["role": "user", "content": "Your reply was empty. Continue the task: call a tool, or give your final answer."])
                continue
            }
            if !text.isEmpty { events?(.text(text)) }
            // The assistant turn goes back as it came (its calls with their ids), without the hidden reasoning.
            messages.append(["role": "assistant", "content": text, "tool_calls": toolCalls])
            for (index, call) in toolCalls.enumerated() {
                if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
                let function = call["function"] as? [String: Any] ?? [:]
                let name = function["name"] as? String ?? ""
                let raw = function["arguments"]
                let rawText = (raw as? String) ?? (raw.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? "{}")
                events?(.call(name: name, arguments: rawText))
                calls += 1
                let output: Output
                if let tool = tools.first(where: { $0.name == name }) {
                    if let arguments = arguments(raw) { output = tool.run(arguments) }
                    else { output = Output("{\"error\": \"The arguments are not a JSON object. Send the call again with valid JSON arguments.\"}", failed: true) }
                } else {
                    output = Output("{\"error\": \"Unknown tool '\(name)'. Available tools: \(tools.map(\.name).joined(separator: ", "))\"}", failed: true)
                }
                let sent = trimmed(output.text, limits.resultCharacters)
                events?(.result(name: name, text: sent, failed: output.failed))
                var result: [String: Any] = ["role": "tool", "content": sent]
                result["tool_call_id"] = call["id"] as? String ?? "call_\(calls)_\(index)"
                result["name"] = name
                messages.append(result)
            }
        }
    }

    // The real model: POST <address>/v1/chat/completions, the whole reply at once. Stop and the time limit end the request.
    public static func http(address: String) -> Send {
        { body, timeout, cancellation in
            guard let url = URL(string: address + "/v1/chat/completions"), let data = try? JSONSerialization.data(withJSONObject: body) else {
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

    // Arguments come as a JSON string (OpenAI) or already as an object (some servers); anything else is broken.
    static func arguments(_ raw: Any?) -> [String: Any]? {
        if let object = raw as? [String: Any] { return object }
        guard let text = raw as? String else { return raw == nil ? [:] : nil }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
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
