import Foundation
import AIAccounts

// How a model on this Mac is run for its size. A small model follows a long app instruction badly: it answers the
// instruction's protocols instead of the question (Raon-1 nano returned {"workspace_reads":[]} for "what's your
// name"), and following falls as instructions and input grow (IFScale, arXiv 2507.11538; Chroma "Context Rot"). So
// each size gets its own prompt (AIChat's Discussion.briefPrompt for small and medium, the app's full one for large),
// conversation length, answer limit and sampling.
extension LocalModel {
    public enum Tier: String, CaseIterable { case small, medium, large
        public var letter: String { self == .small ? "S" : self == .medium ? "M" : "L" }
    }

    // The recommended list's `tier` first (Gemma 4 E4B counts about 8B with its embeddings but runs like a 4B), then
    // the size in the name ("qwen3:14b", "Qwen3.5-9B-4bit", "e4b"), then Ollama's parameter count; else small, the safe
    // side. `probe`: false on the main thread, where only an earlier answer of Ollama is used. `unknown`: what a size
    // nothing tells counts as (the [Skills] list takes medium: leaving it out of a big model costs more).
    public static func tier(_ account: Account, probe: Bool = true, unknown: Tier = .small) -> Tier {
        let model = variant(account).model
        if account.server != nil { return tier(model: model, parameters: nil, unknown: unknown) }
        return tier(model: model, parameters: probe ? details(model).parameters : cachedDetails(model)?.parameters, unknown: unknown)
    }
    static func tier(model: String, parameters: Int?, unknown: Tier = .small) -> Tier {
        if let named = catalog.first(where: { same($0.name, model) })?.tier.flatMap(Tier.init(rawValue:)) { return named }
        if let billions = billions(inName: model) ?? parameters.map({ Double($0) / 1e9 }) { return tier(billions: billions) }
        return unknown
    }
    static func tier(billions: Double) -> Tier { billions < 5 ? .small : billions < 16 ? .medium : .large }
    // "gemma4:e4b" → 4, "Qwen3.5-9B-MLX-4bit" → 9, "16x17b" → 272, "qwen3:0.6b" → 0.6; a bit count ("4bit") is not a size.
    static func billions(inName name: String) -> Double? {
        let text = name.lowercased()
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|[^a-z0-9.])e?(?:(\d+)x)?(\d+(?:\.\d+)?)([bm])(?![a-z0-9])"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range).reversed() {
            guard let size = Range(match.range(at: 2), in: text).flatMap({ Double(text[$0]) }),
                  let unit = Range(match.range(at: 3), in: text).map({ text[$0] }) else { continue }
            let experts = Range(match.range(at: 1), in: text).flatMap { Double(text[$0]) } ?? 1
            return experts * (unit == "m" ? size / 1000 : size)
        }
        return nil
    }

    // What each size gets. `context`: Ollama's num_ctx for the short prompt (it reserves the whole KV cache when the
    // model loads: Qwen3 8B, f16, about 144 KB per token, so 32K ≈ 4.8 GB, 8K ≈ 1.2 GB); the full prompt keeps 32K, it
    // is that long. One value per model, since another num_ctx reloads the model. `turns`: earlier turns as messages;
    // `facts`: saved facts that match the message, besides the fixed ones; `answer`: the reply limit, twice when it thinks
    // (always sent: mlx_lm's own default, 512, cuts most answers short, and Ollama's none lets a repeat run on).
    // A small model gets no matching facts and a medium one two: a fact that does not belong pulls a small model off the
    // question (2026-12-03, "야, 산호세는?" with two unrelated facts: Gemma 4 E4B brought them up 3 times in 6, Qwen3.5 9B once,
    // without them never), and apps that run small models give them chores without memory (Open WebUI's task model,
    // Aider's weak model, Apple's 3B on-device model "not for general world knowledge chat").
    public struct Budget: Equatable { public let context, turns, facts, answer: Int }
    public static func budget(_ tier: Tier) -> Budget {
        switch tier {
        case .small: return Budget(context: 8192, turns: 6, facts: 0, answer: 2048)
        case .medium: return Budget(context: 16384, turns: 10, facts: 2, answer: 2048)
        case .large: return Budget(context: 32768, turns: 10, facts: 5, answer: 8192)
        }
    }
    static let fullContext = 32768   // Ollama's default (4K) is too short for the full prompt with files

    // Does this account get the app's full instruction (with the file-reading protocol)? Auto: only a large model.
    public static func fullPrompt(_ account: Account) -> Bool {
        switch prompt(account) {
        case .full: return true
        case .auto: return tier(account) == .large
        case .facts, .brief: return false
        }
    }

    // Sampling. Without it mlx_lm samples greedily (its --temp default 0.0), which Qwen's card warns against (endless
    // repeats). A known family gets its makers' values; another keeps the model's own (Ollama Modelfile, the MLX
    // download's generation_config.json), else a common middle.
    // Qwen3: https://huggingface.co/Qwen/Qwen3-8B · Gemma 4: https://ai.google.dev/gemma/docs/core/model_card_4 ·
    // gpt-oss: https://huggingface.co/openai/gpt-oss-20b · DeepSeek-R1: https://huggingface.co/deepseek-ai/DeepSeek-R1 ·
    // Llama 3.1: its generation_config.json.
    struct Sampling: Equatable {
        let temperature, topP: Double
        let topK: Int?
        var fields: [String: Any] { ["temperature": temperature, "top_p": topP].merging(topK.map { ["top_k": $0] } ?? [:]) { $1 } }
    }
    static let commonSampling = Sampling(temperature: 0.7, topP: 0.9, topK: 40)
    static func familySampling(_ model: String, thinking: Bool) -> Sampling? {
        let name = model.lowercased()
        if name.contains("qwen3") { return thinking ? Sampling(temperature: 0.6, topP: 0.95, topK: 20) : Sampling(temperature: 0.7, topP: 0.8, topK: 20) }
        if name.contains("gemma") { return Sampling(temperature: 1.0, topP: 0.95, topK: 64) }
        if name.contains("gpt-oss") { return Sampling(temperature: 1.0, topP: 1.0, topK: nil) }
        if name.contains("deepseek-r1") { return Sampling(temperature: 0.6, topP: 0.95, topK: nil) }
        if name.contains("llama") { return Sampling(temperature: 0.6, topP: 0.9, topK: nil) }
        return nil
    }
    // The sampling for one MLX call: the family, else the download's generation_config.json, else the common one.
    static func serverSampling(_ model: String, thinking: Bool) -> Sampling {
        familySampling(model, thinking: thinking) ?? downloadedSampling(model) ?? commonSampling
    }
    static func downloadedSampling(_ repo: String) -> Sampling? {
        let snapshots = URL(fileURLWithPath: MLXCluster.hub + "/models--" + repo.replacingOccurrences(of: "/", with: "--") + "/snapshots")
        let folders = (try? FileManager.default.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("generation_config.json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["do_sample"] as? Bool != false, let temperature = (json["temperature"] as? NSNumber)?.doubleValue else { continue }
            return Sampling(temperature: temperature, topP: (json["top_p"] as? NSNumber)?.doubleValue ?? 1, topK: (json["top_k"] as? NSNumber)?.intValue)
        }
        return nil
    }
}

// A chat for a model on this Mac in the shape its template was trained on: a short system message, the earlier turns
// as real user and assistant messages, and the latest message, instead of one user message holding a transcript.
// AIChat builds it, but every chat path (sessions, pictures, folders, meetings) hands one prompt string on, so it
// travels encoded in that string. Text a path adds around it (the chat's documents, picture notes) joins the latest
// message, before it. A prompt without it is one user message, as before.
// It may hold a second chat for a small model (`encode(_:small:)`): the prompt is built before the model that answers is
// sure (another answers when the first cannot start, Answerer.ask), so that one gets the chat for its size (`fitted`).
public enum LocalChat {
    static let open = "<<ai-illuminati-local-chat>>", close = "<</ai-illuminati-local-chat>>"

    public static func encode(system: String, turns: [(user: String, assistant: String)], user: String) -> String {
        encode(system: system, messages: turns.flatMap { [("user", $0.user), ("assistant", $0.assistant)] }, user: user)
    }
    // The turns as role and text (ModelHub.encodeChat).
    static func encode(system: String, messages turns: [(role: String, text: String)], user: String) -> String {
        var messages = [["role": "system", "content": system]]
        for turn in turns { messages.append(["role": turn.role, "content": turn.text]) }
        messages.append(["role": "user", "content": user])
        return wrap(messages)
    }
    // `chat` with `small` (both encoded) for a small model.
    public static func encode(_ chat: String, small: String) -> String {
        guard let main = payload(chat)?.list, let lean = payload(small)?.list else { return chat }
        return wrap(["messages": main, "small": lean])
    }
    public static func isEncoded(_ prompt: String) -> Bool { prompt.contains(open) && prompt.contains(close) }

    // The prompt with only the chat for this size, what a chat path added around it kept.
    static func fitted(_ prompt: String, tier: LocalModel.Tier) -> String {
        guard let found = payload(prompt), let variants = found.variants else { return prompt }
        let chosen = tier == .small ? variants["small"] ?? variants["messages"] : variants["messages"]
        guard let chosen else { return prompt }
        return String(prompt[..<found.range.lowerBound]) + wrap(chosen) + String(prompt[found.range.upperBound...])
    }

    private static func wrap(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("[]".utf8)
        return open + String(decoding: data, as: UTF8.self) + close
    }
    // The block: its range (marks included), the one chat, or the chats by size.
    private static func payload(_ prompt: String) -> (range: Range<String.Index>, list: [[String: String]]?, variants: [String: [[String: String]]]?)? {
        guard let start = prompt.range(of: open), let end = prompt.range(of: close, range: start.upperBound..<prompt.endIndex),
              let value = try? JSONSerialization.jsonObject(with: Data(prompt[start.upperBound..<end.lowerBound].utf8)) else { return nil }
        let range = start.lowerBound..<end.upperBound
        if let list = value as? [[String: String]] { return (range, list, nil) }
        if let variants = value as? [String: [[String: String]]] { return (range, variants["messages"], variants) }
        return nil
    }

    // The messages a prompt stands for (`structured`: it was encoded); of a prompt with chats by size, the main one.
    static func messages(_ prompt: String) -> (messages: [[String: String]], structured: Bool) {
        guard let found = payload(prompt), let list = found.list, list.last?["role"] == "user" else { return ([["role": "user", "content": prompt]], false) }
        var messages = list
        let around = [String(prompt[..<found.range.lowerBound]), String(prompt[found.range.upperBound...])]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !around.isEmpty { messages[messages.count - 1]["content"] = around + "\n\n" + (messages.last?["content"] ?? "") }
        return (messages, true)
    }
    // One user message with everything, for a server whose template refuses the turns (a system role, say).
    static func flattened(_ messages: [[String: String]]) -> [[String: String]] {
        guard messages.count > 1 else { return messages }
        let text = messages.dropLast().map { m in
            m["role"] == "system" ? m["content"] ?? "" : (m["role"] == "assistant" ? "Assistant: " : "User: ") + (m["content"] ?? "")
        }.joined(separator: "\n\n")
        return [["role": "user", "content": text + "\n\nUser's latest message: " + (messages.last?["content"] ?? "")]]
    }
}
