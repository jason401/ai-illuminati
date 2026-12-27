import Foundation

// Independent localization for Eye of Providence (zero dependency on AI Illuminati).
enum AppLanguage: String, CaseIterable {
    case english = "en"
    case korean = "ko"

    static var current = resolve(Locale.preferredLanguages)

    static func resolve(_ preferred: [String]) -> AppLanguage {
        for id in preferred {
            if id.hasPrefix("ko") { return .korean }
            if id.hasPrefix("en") { return .english }
        }
        return .english
    }

    var locale: Locale { Locale(identifier: self == .korean ? "ko_KR" : "en_US") }
}

func L(_ korean: String, _ english: String) -> String {
    AppLanguage.current == .korean ? korean : english
}
