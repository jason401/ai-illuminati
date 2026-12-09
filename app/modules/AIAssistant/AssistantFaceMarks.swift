import Foundation
import AILocalization

// AI Face marks its tools for the assistant (docs/AI_FACE.md "Tool marks for the assistant"), so a new AI Face read needs
// no app update: which reads the assistant gets, whose writing they bring back, and which the app reads itself as a
// board source. The App hands AI Face's listed tools in (AssistantPolicy.faceMarks); nothing an AI wrote decides it.
public struct AssistantFaceSource: Codable, Equatable {
    public var id: String                // an AssistantSource as "face-<id>"
    public var tool: String
    public var ko: String, en: String
    public var arguments: String         // a JSON object, at most 1000 bytes
    public var minutes: Int
    public var personal: Bool            // private conversations: shown as off by default
    public var outside: Bool             // the tool's "writing" mark
    public var volatile: [String]        // left out of the item's id (an unread count is not news)
    public var title: String { L(ko, en) }
    public var source: AssistantSource { .face(id) }
    public var argumentObject: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
    }
    public static func validID(_ id: String) -> Bool {
        id.range(of: #"^[a-z][a-z0-9_]{0,23}$"#, options: .regularExpression) != nil
    }
}

public struct AssistantFaceMarks: Equatable {
    public var reads: [String: Bool] = [:]       // tool → its results are someone else's writing
    public var sources: [AssistantFaceSource] = []
    public init() {}
    static let key = "ai-illuminati/assistant"
    // The app reads these with its own code; a mark never replaces it.
    static let builtInIDs: Set<String> = ["calendar", "mail", "messages", "kakao", "todo", "notion"]

    /// The marks in one `tools/list` answer. Only a read (readOnlyHint, not destructive) counts; a write is never offered by a mark.
    public static func parse(_ tools: [[String: Any]]) -> AssistantFaceMarks {
        var out = AssistantFaceMarks()
        for tool in tools {
            guard let name = tool["name"] as? String, !name.isEmpty, name.count <= 64, !AssistantPolicy.appOwned(name),
                  let mark = (tool["_meta"] as? [String: Any])?[key] as? [String: Any] else { continue }
            let hints = tool["annotations"] as? [String: Any] ?? [:]
            guard hints["readOnlyHint"] as? Bool == true, hints["destructiveHint"] as? Bool != true else { continue }
            let outside = mark["writing"] as? String != "own"
            out.reads[name] = outside
            if let raw = mark["source"] as? [String: Any], let source = source(raw, tool: name, outside: outside),
               !out.sources.contains(where: { $0.id == source.id }) { out.sources.append(source) }
        }
        return out
    }

    static func source(_ raw: [String: Any], tool: String, outside: Bool) -> AssistantFaceSource? {
        guard let id = raw["id"] as? String, AssistantFaceSource.validID(id), !builtInIDs.contains(id) else { return nil }
        var ko = id, en = id
        if let both = raw["title"] as? [String: Any] {
            en = (both["en"] as? String) ?? (both["ko"] as? String) ?? id
            ko = (both["ko"] as? String) ?? en
        } else if let one = raw["title"] as? String { ko = one; en = one }
        func tidy(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }
        ko = tidy(ko).isEmpty ? id : tidy(ko); en = tidy(en).isEmpty ? id : tidy(en)
        var arguments = "{}"
        if let given = raw["arguments"] {
            guard let object = given as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                  data.count <= 1000, let text = String(data: data, encoding: .utf8) else { return nil }
            arguments = text
        }
        let minutes = min(max((raw["minutes"] as? Int) ?? 30, 5), 1440)
        let volatile = ((raw["volatile"] as? [Any]) ?? []).compactMap { $0 as? String }
            .filter { !$0.isEmpty && $0.count <= 120 && (try? NSRegularExpression(pattern: $0)) != nil }.prefix(5)
        return AssistantFaceSource(id: id, tool: tool, ko: ko, en: en, arguments: arguments, minutes: minutes,
                                   personal: raw["private"] as? Bool ?? false, outside: outside, volatile: Array(volatile))
    }
}

extension AssistantSources {
    // A marked AI Face source: one item per "- " line, AI Face's per-answer numbers (#e2, #m1) left out; the source's
    // volatile parts stay in the line but not in its id.
    public static func faceItems(_ text: String, source: AssistantFaceSource) -> [SourceItem] {
        let patterns = source.volatile.compactMap { try? NSRegularExpression(pattern: $0) }
        return text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.prefix(200).compactMap { raw in
            let line = String(String(raw.dropFirst(2)).replacingOccurrences(of: #"(^|\s)#[a-z]\d+(?=\s|$)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces).prefix(300))
            guard !line.isEmpty else { return nil }
            var key = line
            for p in patterns { key = p.stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: "") }
            return SourceItem(id: hash("x" + source.id + "|" + key), text: line)
        }
    }
}
