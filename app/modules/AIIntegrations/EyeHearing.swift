import Foundation
import AILocalization

// Eye of Providence's spoken-text corrector (W10): fixes common Korean/English speech-recognition confusions
// ("사파리 → 서/서파리", "메일 → 내일/매일", "크롬 → 크룸", "send → 샌드/센드") using installed app names,
// currently visible screen labels, and command words via Korean Jamo edit distance and an English transliteration map.
// Never modifies quoted text ("…라고 써") and never alters words that already match a known app or command.
public struct EyeHearingChange: Equatable, Sendable {
    public let from: String
    public let to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}

public enum EyeHearingResult: Equatable, Sendable {
    case unchanged(String)
    case corrected(text: String, changes: [EyeHearingChange])
    case ask(question: String, candidate: String)
}

public enum EyeHearing {
    // High-confidence spoken mishearings that SpeechAnalyzer (ko_KR) produces in command positions.
    // Context-guarded: e.g. "서" only becomes "사파리" before a browser/web verb or site, "내일" only before open/switch/quit.
    private static let appMishearings: [String: String] = [
        "서파리": "사파리", "사파라": "사파리", "사팔이": "사파리", "사파르": "사파리",
        "크룸": "크롬", "구름": "크롬", "크론": "크롬", "크롱": "크롬",
        "내일": "메일", "매일": "메일", "매밀": "메일", "매힐": "메일",
        "게산기": "계산기", "계산귀": "계산기", "계상기": "계산기",
        "화인더": "파인더", "파인도": "파인더", "빠인더": "파인더",
        "토미널": "터미널", "터미날": "터미널", "터미놀": "터미널",
        "스랙": "슬랙", "슬렉": "슬랙", "슬락": "슬랙",
        "노선": "노션", "노숀": "노션", "노샨": "노션",
        "켈린더": "캘린더", "칼린더": "캘린더", "캘린도": "캘린더",
        "메세지": "메시지", "매시지": "메시지", "메시쥐": "메시지",
        "설장": "설정", "설청": "설정", "설쩡": "설정",
        "프리부": "미리보기", "프리뷰": "미리보기", "미리보게": "미리보기",
        "네모": "메모", "매모": "메모",
        "카톡": "카카오톡", "가톡": "카카오톡", "카턱": "카카오톡",
        "브이에스코드": "VS Code", "비스코드": "VS Code",
        "엑스코드": "Xcode", "엑스코두": "Xcode",
        "옵시디언": "Obsidian", "옵시디안": "Obsidian",
    ]

    // Korean transliterations of common English UI labels & commands.
    private static let transliterations: [String: String] = [
        "샌드": "Send", "센드": "Send", "쎈드": "Send",
        "리프레시": "Refresh", "리프래시": "Refresh", "리플레시": "Refresh",
        "오픈": "open", "오푼": "open",
        "스크롤": "스크롤", "스클롤": "스크롤", "스크룰": "스크롤",
        "크릭": "클릭", "클리": "클릭",
        "텝": "탭", "탭": "탭",
        "서치": "검색", "써치": "검색",
        "유투브": "유튜브", "유튜부": "유튜브", "유트브": "유튜브",
        "구굴": "구글", "구글링": "구글",
        "에플": "애플", "애풀": "애플", "아플": "애플",
        "내이버": "네이버", "네이보": "네이버",
        "깃헙": "깃허브", "기허브": "깃허브",
        "세이브": "저장", "카피": "복사", "페이스트": "붙여넣기", "언두": "실행 취소",
        "캔슬": "취소", "딜리트": "삭제", "엔토": "엔터", "리톤": "리턴",
    ]

    private static let commandVerbs: Set<String> = [
        "열어", "열어줘", "열어봐", "열어주세요", "열고", "열어서", "켜", "켜줘", "켜고", "띄워", "띄워줘", "띄워봐", "띄우고",
        "실행해", "실행시켜", "실행", "시작해", "꺼", "종료해", "닫아", "들어가", "들어가줘", "가", "가줘", "전환해", "바꿔",
        "눌러", "눌러줘", "클릭해", "클릭해줘", "클릭", "선택해", "어디", "어디있어", "어딨어", "어디야", "보여줘", "검색해", "검색해줘",
        "내려", "내려줘", "올려", "올려줘", "열기",
    ]

    private static let appPositionVerbs: Set<String> = [
        "열어", "열어줘", "열어봐", "열어주세요", "열고", "열어서", "켜", "켜줘", "켜고", "띄워", "띄워줘", "띄워봐", "띄우고",
        "실행해", "실행시켜", "실행", "시작해", "꺼", "종료해", "전환해", "바꿔", "가", "가줘",
    ]

    /// Corrects spoken mishearings using installed apps and visible UI labels, returning `.unchanged`, `.corrected`, or `.ask`.
    public static func correct(_ text: String, apps: [EyeAppInfo], visibleLabels: [String] = []) -> EyeHearingResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unchanged(trimmed) }

        // Never alter typing commands or quoted text.
        if trimmed.contains("\"") || trimmed.contains("'") || trimmed.contains("“") || trimmed.contains("‘")
            || trimmed.contains("라고 써") || trimmed.contains("라고 입력") || trimmed.contains("이라고 써") || trimmed.contains("이라고 입력")
            || trimmed.lowercased().hasPrefix("type ") {
            return .unchanged(trimmed)
        }

        let words = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !words.isEmpty else { return .unchanged(trimmed) }

        let exactAppNames: Set<String> = Set(apps.flatMap { [$0.name] + $0.names }.map { $0.lowercased() })
        let hasApp: (String) -> Bool = {
            if case .one = EyeApps.match($0, in: apps) { return true }
            return false
        }

        var out = words
        var changes: [EyeHearingChange] = []
        var ambiguousAsk: (question: String, candidate: String)?

        // Special single-syllable SpeechAnalyzer drop: "서 애플 닷컴 들어가" → "사파리 열고 애플 닷컴 들어가"
        if out.count >= 2 && out[0] == "서" && (out[1].contains("닷컴") || out[1].contains(".") || out.dropFirst().contains { $0.contains("닷컴") || $0.contains("들어가") || $0.contains("열어") }) {
            if hasApp("사파리") {
                out[0] = "사파리 열고"
                changes.append(EyeHearingChange(from: "서", to: "사파리"))
            }
        }

        for i in out.indices {
            let raw = out[i]
            let (stem, particle) = splitParticle(raw)
            guard !stem.isEmpty else { continue }
            let nextWord = i + 1 < out.count ? out[i + 1] : ""
            let nextIsAppVerb = appPositionVerbs.contains { nextWord.hasPrefix($0) }
                || (i + 2 < out.count && ["좀", "한번", "앱"].contains(nextWord) && appPositionVerbs.contains { out[i + 2].hasPrefix($0) })
            let nextIsClickVerb = ["버튼", "눌러", "클릭", "선택", "어디", "보여"].contains { nextWord.hasPrefix($0) }
                || (i + 2 < out.count && nextWord == "버튼")

            // Skip words that are already exact command verbs or exact installed apps or exact visible labels.
            if commandVerbs.contains(raw) || commandVerbs.contains(stem) { continue }
            if exactAppNames.contains(stem.lowercased()) { continue }
            if visibleLabels.contains(where: { $0.lowercased() == stem.lowercased() }) { continue }

            // 1. Direct transliteration table for sites, commands, and English UI labels.
            if let mapped = transliterations[stem] {
                // Only replace UI English labels ("Send", "Refresh") when matching a visible label or button context.
                let isUILabel = ["Send", "Refresh"].contains(mapped)
                if !isUILabel || nextIsClickVerb || visibleLabels.contains(where: { $0.lowercased().contains(mapped.lowercased()) }) {
                    if mapped != stem {
                        out[i] = mapped + particle
                        changes.append(EyeHearingChange(from: stem, to: mapped))
                    }
                    continue
                }
            }

            // 2. Known app mishearing table (strictly when in app-command position or unambiguous mishearing).
            if let targetApp = appMishearings[stem] {
                let contextSafe = !["내일", "매일", "구름", "네모", "노선"].contains(stem) || nextIsAppVerb
                if contextSafe, case .one(let info) = EyeApps.match(targetApp, in: apps) {
                    let replacement = targetApp == "카카오톡" ? "카카오톡" : targetApp
                    if replacement != stem {
                        out[i] = replacement + particle
                        changes.append(EyeHearingChange(from: stem, to: info.name))
                    }
                    continue
                }
            }

            // 3. Visible screen label match (Jamo distance <= 1, unique, non-risky, in click/locate context).
            if nextIsClickVerb, !visibleLabels.isEmpty, EyeApps.decompose(stem).count >= 3 {
                let hits = visibleLabels.filter { lbl in
                    let d = EyeApps.jamoDistance(stem, lbl)
                    return d > 0 && d <= 1 && MacControl.risky(lbl) == nil
                }
                if hits.count == 1 {
                    out[i] = hits[0] + particle
                    changes.append(EyeHearingChange(from: stem, to: hits[0]))
                    continue
                }
            }

            // 4. Fuzzy app match in app-command position (Jamo distance <= 2, unique → auto-correct; distance == 2 or tie → ask).
            if nextIsAppVerb, EyeApps.decompose(stem).count >= 4 {
                switch EyeApps.match(stem, in: apps) {
                case .one(let info):
                    let bestDist = ([info.name] + info.names).map { EyeApps.jamoDistance(stem, $0) }.min() ?? 99
                    if bestDist == 1 {
                        out[i] = info.name + particle
                        changes.append(EyeHearingChange(from: stem, to: info.name))
                    } else if bestDist == 2 {
                        var cand = out
                        cand[i] = info.name + particle
                        ambiguousAsk = (L("\(info.name) 말이야?", "Did you mean \(info.name)?"), cand.joined(separator: " "))
                    }
                case .ambiguous(let list):
                    if let first = list.first {
                        var cand = out
                        cand[i] = first.name + particle
                        ambiguousAsk = (EyeApps.askChoices(list), cand.joined(separator: " "))
                    }
                case .none:
                    break
                }
            }
        }

        if let ask = ambiguousAsk, changes.isEmpty {
            return .ask(question: ask.question, candidate: ask.candidate)
        }
        guard !changes.isEmpty else { return .unchanged(trimmed) }
        return .corrected(text: out.joined(separator: " "), changes: changes)
    }

    private static func splitParticle(_ word: String) -> (String, String) {
        let particles = ["으로", "에서", "까지", "부터", "를", "을", "은", "는", "이", "가", "로", "도"]
        for p in particles where word.hasSuffix(p) && word.count > p.count {
            return (String(word.dropLast(p.count)), p)
        }
        return (word, "")
    }
}
