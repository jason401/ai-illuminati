import Foundation
enum EyeKeymap {
    struct Entry: Decodable {
        let apps: String, key: String, names: [String]
        func supports(_ bundle: String) -> Bool {
            switch apps {
            case "browser": return EyeHands.browsers.contains(bundle)
            case "finder": return bundle == "com.apple.finder"
            case "editor": return ["com.apple.TextEdit", "com.apple.iWork.Pages"].contains(bundle)
            default: return false
            }
        }
    }
    static let entries: [Entry] = {
        let candidates: [URL] = [
            ProcessInfo.processInfo.environment["EYE_TEST_RESOURCES"].map { URL(fileURLWithPath: $0).appendingPathComponent("eye_keymap.json") },
            ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"].map { URL(fileURLWithPath: $0).appendingPathComponent("eye_keymap.json") },
            Bundle.main.resourceURL?.appendingPathComponent("eye_keymap.json"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/eye_keymap.json")
        ].compactMap { $0 }
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return rows.filter { EyeHands.allowedKey($0.key) && !MacControl.riskyKeys($0.key) }
    }()
    static func lookup(_ compact: String) -> Entry? {
        entries.first { $0.names.contains { EyeIntents.compact($0) == compact } }
    }
    static func supported(_ key: String, bundle: String) -> Bool {
        let matches = entries.filter { $0.key == key }
        return matches.isEmpty || matches.contains { $0.supports(bundle) }
    }

    /// Split only when both operands name installed apps. Never parse through quoted typing or negation.
    static func apps(_ text: String, isApp: (String) -> Bool) -> [String]? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: { "\"“”'‘’「」".contains($0) }) else { return nil }
        let lower = value.lowercased()
        if lower.hasPrefix("open ") {
            let pair = String(lower.dropFirst(5)).components(separatedBy: " and ")
            if pair.count == 2, pair.allSatisfy(isApp) { return pair }
        }
        for ending in [" 열어", " 켜", " 열어줘", " 켜줘"] where value.hasSuffix(ending) {
            let words = String(value.dropLast(ending.count))
            for join in ["이랑 ", "랑 ", "하고 ", "와 ", "과 "] {
                let pair = words.components(separatedBy: join)
                if pair.count == 2, pair.allSatisfy(isApp) { return pair }
            }
        }
        return nil
    }
    static func answer(_ text: String) -> String? {
        let c = EyeIntents.compact(text)
        if ["whattimeisit", "지금몇시야", "지금몇시", "현재시간"].contains(c) { return "time" }
        let pattern = #"^(-?[0-9]{1,8})(더하기|빼기|곱하기|[+*×-])(-?[0-9]{1,8})(은|는|얼마야)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)) else { return nil }
        func part(_ index: Int) -> String { (c as NSString).substring(with: m.range(at: index)) }
        guard let a = Int64(part(1)), let b = Int64(part(3)) else { return nil }
        switch part(2) {
        case "+", "더하기": return String(a + b)
        case "-", "빼기": return String(a - b)
        default: return String(a * b)
        }
    }
}
