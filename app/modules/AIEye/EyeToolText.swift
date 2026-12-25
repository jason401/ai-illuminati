import Foundation
import AILocalization

/// MacControl's results are written for chat AIs and name their tools ("take mac_screenshot again", "Look again with
/// mac_ui"). Eye runs the same hands but has no such tools: its panel and its model get the result without those hints.
/// The chat AI's text stays as it is; only EyeHands.perform passes its message through here. testEyeToolText.
enum EyeToolText {
    // The chat AIs' Mac tools only: an app or window named "mac_helper" stays.
    static let toolName = #"(?<![A-Za-z0-9_])mac_(?:screenshot|windows|ui|wait|click|drag|scroll|type|key|run|open)(?![A-Za-z0-9_])"#

    /// `text` with every sentence that names a mac_* tool left out; a few that only say what was wrong get Eye's words.
    static func forEye(_ text: String) -> String {
        guard text.range(of: toolName, options: .regularExpression) != nil else { return text }
        let lines = text.components(separatedBy: "\n").map { line -> String in
            sentences(line).compactMap(rewrite).joined(separator: " ")
        }.filter { !$0.isEmpty }
        let out = lines.joined(separator: "\n")
        return out.isEmpty ? L("이 동작을 하지 못했어요.", "This action could not be done.") : out
    }

    /// One sentence for Eye, nil to leave it out.
    static func rewrite(_ sentence: String) -> String? {
        guard sentence.range(of: toolName, options: .regularExpression) != nil else { return sentence }
        if sentence.contains("since the last mac_ui") || sentence.contains("지난 mac_ui 뒤로") {
            return sentence.replacingOccurrences(of: "since the last mac_ui", with: "since the last look")
                .replacingOccurrences(of: "지난 mac_ui 뒤로", with: "지난번 뒤로")
        }
        if sentence.contains("element") && (sentence.contains("#number") || sentence.contains("#번호")) {
            return L("누를 대상을 알 수 없어요.", "No target to act on.")
        }
        if let r = sentence.range(of: #"#\d+"#, options: .regularExpression),
           sentence.contains("mac_ui 목록") || sentence.contains("newest mac_ui list") {
            return L("\(sentence[r]) 대상이 이제 화면에 없어요.", "\(sentence[r]) is no longer on the screen.")
        }
        return nil   // "Take mac_screenshot again", "Look again with mac_ui", "Use mac_click": Eye looks again itself
    }

    /// The line cut after ". ", "! ", "? " (an address like apple.com stays whole), each piece keeping its mark.
    static func sentences(_ line: String) -> [String] {
        var out: [String] = [], rest = Substring(line)
        while let r = rest.range(of: #"[.!?]\s+"#, options: .regularExpression) {
            out.append(String(rest[..<rest.index(after: r.lowerBound)]))
            rest = rest[r.upperBound...]
        }
        out.append(String(rest))
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
