import Foundation
import AILocalization

// A setting's value as the chat tools and the change log see it: JSON's bool, integer, string or list of strings, or one
// routine or added source (a whole row; "" when the row does not exist, before it was added or after it was removed).
public enum AssistantSettingValue: Codable, Equatable {
    case bool(Bool), int(Int), text(String), list([String]), routine(AssistantRoutine), feed(AssistantFeed)
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode(AssistantRoutine.self) { self = .routine(v) }
        else if let v = try? c.decode(AssistantFeed.self) { self = .feed(v) }
        else { self = .list(try c.decode([String].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try c.encode(v); case .int(let v): try c.encode(v); case .text(let v): try c.encode(v); case .list(let v): try c.encode(v)
        case .routine(let v): try c.encode(v); case .feed(let v): try c.encode(v)
        }
    }
    var json: Any {
        switch self {
        case .bool(let v): return v; case .int(let v): return v; case .text(let v): return v; case .list(let v): return v
        case .routine, .feed: return (try? JSONSerialization.jsonObject(with: AssistantStore.encoder.encode(self))) ?? [:]
        }
    }
    public var shown: String {
        switch self {
        case .bool(let v): return v ? L("켬", "on") : L("끔", "off")
        case .int(let v): return String(v)
        case .text(let v): return v.isEmpty ? L("(없음)", "(none)") : v
        case .list(let v): return v.isEmpty ? L("(없음)", "(none)") : v.joined(separator: ", ")
        case .routine(let r): return r.summary
        case .feed(let f): return f.summary
        }
    }
    // The one string form a card keeps (its fixed fields are strings).
    var encoded: String { (try? AssistantStore.encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    static func decoded(_ text: String) -> AssistantSettingValue? { try? AssistantStore.decoder.decode(Self.self, from: Data(text.utf8)) }
}

// One change of a setting: who made it (window, chat, card, undo), from which lane message, before and after.
public struct AssistantSettingChange: Codable, Identifiable, Equatable {
    public var id: String
    public var at: Date
    public var by: String
    public var key: String
    public var from: AssistantSettingValue
    public var to: AssistantSettingValue
    public var message: UUID? = nil
}

// The registry: every setting the chat may read or ask to change, its range, and which way is easy. A key not here does
// not exist for the assistant. Grades: a (applied at once in the user's own turn, with an undo chip), b (a card the
// user applies), locked (never from the chat). Background turns turn every a into a card.
public struct AssistantSettingKey {
    public enum Grade: String { case a, b, locked }
    enum Kind { case bool, int(ClosedRange<Int>), time, text, uuid, list, folders, choice([String]), options([String]), row }
    public let id: String
    let titles: (String, String)
    let kind: Kind
    let persona: Bool
    let read: (AssistantSettings, AssistantPersona) -> AssistantSettingValue
    let write: (inout AssistantSettings, inout AssistantPersona, AssistantSettingValue) -> Void
    let grade: (AssistantSettingValue, AssistantSettingValue) -> Grade
    let rule: String     // the grade rule in words, for the assistant
    public var title: String { L(titles.0, titles.1) }

    public static func find(_ id: String) -> AssistantSettingKey? {
        if id.hasPrefix("routine:") { return routine(String(id.dropFirst(8))) }
        if id.hasPrefix("feed:") { return feed(String(id.dropFirst(5))) }
        return all.first { $0.id == id }
    }

    // One routine or added source is one key ("routine:<id>", "feed:<id>"), so the change log, its undo and the cards work
    // for them as for any value. Not in `all`: the chat reads and asks for them with assistant_routine_* / assistant_feed_*.
    static func routine(_ id: String) -> AssistantSettingKey? {
        guard AssistantRoutine.validID(id) else { return nil }
        return Self(id: "routine:" + id, titles: ("루틴", "Routine"), kind: .row, persona: false,
                    read: { s, _ in s.routineList.first { $0.id == id }.map(AssistantSettingValue.routine) ?? .text("") },
                    write: { s, _, v in
                        var list = s.routineList
                        if case .routine(let r) = v {
                            if let i = list.firstIndex(where: { $0.id == id }) { list[i] = r } else { list.append(r) }
                        } else { list.removeAll { $0.id == id && !$0.isSystem } }
                        s.routines = list
                    },
                    grade: { old, new in
                        func row(_ v: AssistantSettingValue) -> AssistantRoutine? { if case .routine(let r) = v { return r }; return nil }
                        return AssistantRoutine.grade(row(old), row(new))
                    }, rule: "fewer turns, sources or card-free writes, off, removed: a; added, on, more often, new instructions: b; the night pass: time and name only")
    }
    static func feed(_ id: String) -> AssistantSettingKey? {
        guard AssistantFeed.validID(id) else { return nil }
        return Self(id: "feed:" + id, titles: ("추가 출처", "Added source"), kind: .row, persona: false,
                    read: { s, _ in s.feedList.first { $0.id == id }.map(AssistantSettingValue.feed) ?? .text("") },
                    write: { s, _, v in
                        var list = s.feedList
                        guard case .feed(let f) = v else { return s.removeFeed(id) }   // a routine never keeps a source that is gone
                        if let i = list.firstIndex(where: { $0.id == id }) { list[i] = f } else { list.append(f) }
                        s.feeds = list
                    },
                    grade: { old, new in
                        func row(_ v: AssistantSettingValue) -> AssistantFeed? { if case .feed(let f) = v { return f }; return nil }
                        return AssistantFeed.grade(row(old), row(new))
                    }, rule: "removed, off, less often: a; added, on, more often, another tool or arguments: b")
    }
    // The rows two settings differ in (the change log goes through each).
    static func rows(_ a: AssistantSettings, _ b: AssistantSettings) -> [AssistantSettingKey] {
        let routines = Set(a.routineList.map(\.id) + b.routineList.map(\.id)).sorted().compactMap(routine)
        let feeds = Set(a.feedList.map(\.id) + b.feedList.map(\.id)).sorted().compactMap(feed)
        return routines + feeds
    }

    // A value from the tool's JSON, checked against the range; the error says what is allowed (never clipped silently).
    func parse(_ raw: Any?) -> Result<AssistantSettingValue, AssistantFailure> {
        switch kind {
        case .bool:
            guard let v = raw as? Bool else { return .failure(.failed("\(id) takes true or false.")) }
            return .success(.bool(v))
        case .int(let range):
            guard let v = (raw as? Int) ?? (raw as? Double).flatMap({ $0.isFinite ? Int(min(max($0, -1e15), 1e15)) : nil }) ?? (raw as? String).flatMap({ Int($0) }) else { return .failure(.failed("\(id) takes a whole number.")) }
            guard range.contains(v) else { return .failure(.failed("\(id) must be \(range.lowerBound)–\(range.upperBound) (app limit); \(v) is outside it. Offer \(min(max(v, range.lowerBound), range.upperBound)) instead.")) }
            return .success(.int(v))
        case .time:
            guard let s = raw as? String, Self.minutes(s) != nil else { return .failure(.failed("\(id) takes a time as HH:mm (00:00–23:59).")) }
            return .success(.text(s))
        case .text:
            guard let s = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), s.count <= 500 else { return .failure(.failed("\(id) takes text up to 500 characters.")) }
            return .success(.text(s))
        case .uuid:
            guard let s = (raw as? String)?.trimmingCharacters(in: .whitespaces), s.isEmpty || UUID(uuidString: s) != nil else { return .failure(.failed("\(id) takes a Notion data source id (UUID) or \"\".")) }
            return .success(.text(s))
        case .list, .folders, .options:
            guard let items = raw as? [Any] else { return .failure(.failed("\(id) takes a list of strings (the whole new list).")) }
            let list = items.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard list.count == items.count, list.count <= 50, list.allSatisfy({ $0.count <= 1000 }) else { return .failure(.failed("\(id): at most 50 non-empty strings.")) }
            if case .options(let allowed) = kind, let bad = list.first(where: { !allowed.contains($0) }) {
                return .failure(.failed("\(id): \(bad) is not one of " + allowed.joined(separator: ", ") + "."))
            }
            if case .folders = kind {
                var isDirectory: ObjCBool = false
                for path in list where !(path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                    return .failure(.failed("\(path) is not an existing folder (absolute path)."))
                }
            }
            return .success(.list(list))
        case .choice(let choices):
            guard let s = raw as? String, choices.contains(s) else { return .failure(.failed("\(id) takes one of: " + choices.joined(separator: ", "))) }
            return .success(.text(s))
        case .row:
            return .failure(.failed("\(id): change routines and sources with assistant_routine_* and assistant_feed_*."))
        }
    }

    var range: String {
        switch kind {
        case .bool: return "true|false"
        case .int(let r): return "\(r.lowerBound)...\(r.upperBound)"
        case .time: return "HH:mm"
        case .text: return "text"
        case .uuid: return "UUID or \"\""
        case .list: return "list of strings"
        case .folders: return "list of absolute folder paths"
        case .choice(let c): return c.joined(separator: "|")
        case .options(let c): return "list of: " + c.joined(separator: ", ")
        case .row: return "assistant_routine_* / assistant_feed_*"
        }
    }

    static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m), parts[1].count == 2 else { return nil }
        return h * 60 + m
    }
    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    // MARK: grade rules
    static func always(_ grade: Grade) -> (AssistantSettingValue, AssistantSettingValue) -> Grade { { _, _ in grade } }
    static let lessIsEasy: (AssistantSettingValue, AssistantSettingValue) -> Grade = { old, new in
        if case .int(let a) = old, case .int(let b) = new { return b <= a ? .a : .b }
        return .b
    }
    static let moreIsEasy: (AssistantSettingValue, AssistantSettingValue) -> Grade = { old, new in
        if case .int(let a) = old, case .int(let b) = new { return b >= a ? .a : .b }
        return .b
    }
    static let offIsEasy: (AssistantSettingValue, AssistantSettingValue) -> Grade = { _, new in new == .bool(false) ? .a : .b }
    static let fewerIsEasy: (AssistantSettingValue, AssistantSettingValue) -> Grade = { old, new in
        if case .list(let a) = old, case .list(let b) = new { return Set(b).isSubset(of: Set(a)) ? .a : .b }
        return .b
    }

    // MARK: the keys
    static func flag(_ id: String, _ ko: String, _ en: String, _ key: WritableKeyPath<AssistantSettings, Bool>, grade: @escaping (AssistantSettingValue, AssistantSettingValue) -> Grade, rule: String) -> Self {
        Self(id: id, titles: (ko, en), kind: .bool, persona: false, read: { s, _ in .bool(s[keyPath: key]) },
             write: { s, _, v in if case .bool(let b) = v { s[keyPath: key] = b } }, grade: grade, rule: rule)
    }
    static func optionalFlag(_ id: String, _ ko: String, _ en: String, _ key: WritableKeyPath<AssistantSettings, Bool?>) -> Self {
        Self(id: id, titles: (ko, en), kind: .bool, persona: false, read: { s, _ in .bool(s[keyPath: key] == true) },
             write: { s, _, v in if case .bool(let b) = v { s[keyPath: key] = b } }, grade: offIsEasy, rule: "off: a, on: b")
    }
    static func time(_ id: String, _ ko: String, _ en: String, _ key: WritableKeyPath<AssistantSettings, Int>) -> Self {
        Self(id: id, titles: (ko, en), kind: .time, persona: false, read: { s, _ in .text(clock(s[keyPath: key])) },
             write: { s, _, v in if case .text(let t) = v, let m = minutes(t) { s[keyPath: key] = m } }, grade: always(.a), rule: "a")
    }
    static func text(_ id: String, _ ko: String, _ en: String, _ key: WritableKeyPath<AssistantSettings, String?>, uuid: Bool = false) -> Self {
        Self(id: id, titles: (ko, en), kind: uuid ? .uuid : .text, persona: false, read: { s, _ in .text(s[keyPath: key] ?? "") },
             write: { s, _, v in if case .text(let t) = v { s[keyPath: key] = t.isEmpty ? nil : t } }, grade: always(.b), rule: "b (where the assistant writes)")
    }

    public static let all: [AssistantSettingKey] = [
        time("quiet_from", "푸시 금지 시작", "Mute push from", \.quietFrom),
        time("quiet_to", "푸시 다시 켜기", "Resume push at", \.quietTo),
        Self(id: "daily_wakes", titles: ("하루 자동 실행 수", "Automatic turns a day"), kind: .int(AssistantLimits.dailyWakes), persona: false,
             read: { s, _ in .int(s.dailyWakes) }, write: { s, _, v in if case .int(let n) = v { s.dailyWakes = n } },
             grade: lessIsEasy, rule: "fewer: a, more: b"),
        optionalFlag("job_watch", "작업 완료 알림", "Watch finished jobs", \.jobWatch),
        optionalFlag("quota_watch", "쿼터 리셋 전 제안", "Suggest work before quota resets", \.quotaWatch),
        Self(id: "every_minimum", titles: ("반복 루틴 최소 간격(분)", "Shortest routine repeat (min)"), kind: .int(AssistantLimits.everyMinutes), persona: false,
             read: { s, _ in .int(s.minEvery) }, write: { s, _, v in if case .int(let n) = v { s.everyMinimum = n } },
             grade: moreIsEasy, rule: "longer: a, shorter: b"),
        Self(id: "important", titles: ("중요 발신자·단어", "Important senders and words"), kind: .list, persona: false,
             read: { s, _ in .list(s.important) }, write: { s, _, v in if case .list(let l) = v { s.important = l } },
             grade: always(.a), rule: "a"),
        Self(id: "read_folders", titles: ("읽을 폴더", "Folders to read"), kind: .folders, persona: false,
             read: { s, _ in .list(s.readFolders) }, write: { s, _, v in if case .list(let l) = v { s.readFolders = l } },
             grade: fewerIsEasy, rule: "remove: a, add: b"),
        Self(id: "floor", titles: ("엔진이 남겨 둘 사용량(%)", "Quota each engine keeps (%)"), kind: .int(0...95), persona: false,
             read: { s, _ in .int(Int(s.floor)) }, write: { s, _, v in if case .int(let n) = v { s.floor = Double(n) } },
             grade: moreIsEasy, rule: "raise: a, lower: b"),
        Self(id: "engines", titles: ("엔진 순서 (계정 id)", "Engine order (account ids)"), kind: .list, persona: false,
             read: { s, _ in .list(s.engines) }, write: { s, _, v in if case .list(let l) = v { s.engines = l } },
             grade: always(.b), rule: "b"),
        Self(id: "engines_off", titles: ("비서가 안 쓰는 엔진 (계정 id)", "Engines the assistant never uses (account ids)"), kind: .list, persona: false,
             read: { s, _ in .list(s.enginesOff ?? []) }, write: { s, _, v in if case .list(let l) = v { s.enginesOff = l.isEmpty ? nil : l } },
             grade: always(.b), rule: "b"),
        Self(id: "past_days", titles: ("기억 범위: 지난 날짜 수", "Board memory: days back"), kind: .int(AssistantLimits.pastDays), persona: false,
             read: { s, _ in .int(s.past) }, write: { s, _, v in if case .int(let n) = v { s.pastDays = n } },
             grade: lessIsEasy, rule: "shorter: a, longer: b"),
        Self(id: "future_days", titles: ("기억 범위: 앞 날짜 수", "Board memory: days ahead"), kind: .int(AssistantLimits.futureDays), persona: false,
             read: { s, _ in .int(s.future) }, write: { s, _, v in if case .int(let n) = v { s.futureDays = n } },
             grade: lessIsEasy, rule: "shorter: a, longer: b"),
        Self(id: "sources", titles: ("상황판 출처", "Board sources"), kind: .options(AssistantSource.allCases.map(\.rawValue)), persona: false,
             read: { s, _ in .list(s.synced.map(\.rawValue)) },
             write: { s, _, v in if case .list(let l) = v { s.sources = l.filter { AssistantSource(rawValue: $0) != nil } } },
             grade: fewerIsEasy, rule: "remove: a, add: b (todo; other sources are added sources: assistant_feed_add)"),
        Self(id: "digest", titles: ("소화 엔진", "Digest engine"), kind: .choice(["auto", "local", "cloud", "off"]), persona: false,
             read: { s, _ in .text(s.digestMode) }, write: { s, _, v in if case .text(let t) = v { s.digest = t } },
             grade: { _, new in new == .text("local") || new == .text("off") ? .a : .b }, rule: "local or off: a, auto or cloud: b"),
        Self(id: "digest_cloud_daily", titles: ("소화용 클라우드 하루 상한", "Cloud digests a day"), kind: .int(AssistantLimits.digestCloudDaily), persona: false,
             read: { s, _ in .int(s.cloudDigests) }, write: { s, _, v in if case .int(let n) = v { s.digestCloud = n } },
             grade: lessIsEasy, rule: "fewer: a, more: b"),
        Self(id: "web_enabled", titles: ("웹 사용", "Use the web"), kind: .bool, persona: false,
             read: { s, _ in .bool(s.usesWeb) }, write: { s, _, v in if case .bool(let b) = v { s.webEnabled = b } },
             grade: always(.locked), rule: "locked: only the settings window"),
        Self(id: "web_trusted_sites", titles: ("믿는 사이트", "Trusted sites"), kind: .list, persona: false,
             read: { s, _ in .list(s.trustedWebSites) }, write: { s, _, v in if case .list(let l) = v { s.webTrustedSites = l } },
             grade: always(.locked), rule: "locked: only the settings window"),
        Self(id: "web_search", titles: ("웹 검색 방법", "Web search method"), kind: .choice(["auto", "searxng", "ai"]), persona: false,
             read: { s, _ in .text(s.webSearchMode) }, write: { s, _, v in if case .text(let t) = v { s.webSearch = t } },
             grade: { _, new in new == .text("searxng") ? .a : .b }, rule: "searxng: a, auto or ai: b (ai uses subscription usage)"),
        Self(id: "web_ai_search_daily", titles: ("AI 검색 하루 상한", "AI web searches a day"), kind: .int(AssistantLimits.webAISearchDaily), persona: false,
             read: { s, _ in .int(s.aiSearchesPerDay) }, write: { s, _, v in if case .int(let n) = v { s.webAISearchDaily = n } },
             grade: lessIsEasy, rule: "fewer: a, more: b"),
        Self(id: "solo_web_search", titles: ("혼자일 때 웹 검색", "Web search when alone"), kind: .bool, persona: false,
             read: { s, _ in .bool(s.soloSearches) }, write: { s, _, v in if case .bool(let b) = v { s.soloWebSearch = b } },
             grade: offIsEasy, rule: "off: a, on: b"),
        Self(id: "solo_web_fetch", titles: ("혼자일 때 링크 열기", "Open links when alone"), kind: .bool, persona: false,
             read: { s, _ in .bool(s.soloFetches) }, write: { s, _, v in if case .bool(let b) = v { s.soloWebFetch = b } },
             grade: offIsEasy, rule: "off: a, on: b (only the user's and this turn's search addresses)"),
        Self(id: "name", titles: ("이름", "Name"), kind: .text, persona: true,
             read: { _, p in .text(p.name) }, write: { _, p, v in if case .text(let t) = v { p.name = String(t.prefix(80)) } },
             grade: always(.b), rule: "b, only in the user's own turn"),
        Self(id: "manner", titles: ("말투와 성격", "Manner"), kind: .text, persona: true,
             read: { _, p in .text(p.manner) }, write: { _, p, v in if case .text(let t) = v { p.manner = String(t.prefix(500)) } },
             grade: always(.b), rule: "b, only in the user's own turn"),
        Self(id: "chat_settings", titles: ("대화로 설정 바꾸기", "Change settings from the chat"), kind: .bool, persona: false,
             read: { s, _ in .bool(s.chatCanChange) }, write: { s, _, v in if case .bool(let b) = v { s.chatSettings = b } }, grade: always(.locked), rule: "locked: only the settings window"),
    ]
}
