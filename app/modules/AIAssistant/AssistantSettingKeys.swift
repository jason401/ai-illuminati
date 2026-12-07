import Foundation
import AILocalization

// A setting's value as the chat tools and the change log see it: JSON's bool, integer, string or list of strings.
public enum AssistantSettingValue: Codable, Equatable {
    case bool(Bool), int(Int), text(String), list([String])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else { self = .list(try c.decode([String].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .bool(let v): try c.encode(v); case .int(let v): try c.encode(v); case .text(let v): try c.encode(v); case .list(let v): try c.encode(v) }
    }
    var json: Any { switch self { case .bool(let v): return v; case .int(let v): return v; case .text(let v): return v; case .list(let v): return v } }
    public var shown: String {
        switch self {
        case .bool(let v): return v ? L("켬", "on") : L("끔", "off")
        case .int(let v): return String(v)
        case .text(let v): return v.isEmpty ? L("(없음)", "(none)") : v
        case .list(let v): return v.isEmpty ? L("(없음)", "(none)") : v.joined(separator: ", ")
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
    enum Kind { case bool, int(ClosedRange<Int>), time, text, uuid, list, folders, choice([String]), options([String]) }
    public let id: String
    let titles: (String, String)
    let kind: Kind
    let persona: Bool
    let read: (AssistantSettings, AssistantPersona) -> AssistantSettingValue
    let write: (inout AssistantSettings, inout AssistantPersona, AssistantSettingValue) -> Void
    let grade: (AssistantSettingValue, AssistantSettingValue) -> Grade
    let rule: String     // the grade rule in words, for the assistant
    public var title: String { L(titles.0, titles.1) }

    public static func find(_ id: String) -> AssistantSettingKey? { all.first { $0.id == id } }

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
        flag("brief_on", "아침 브리프", "Morning brief", \.briefOn, grade: always(.a), rule: "a"),
        time("brief_time", "아침 브리프 시각", "Morning brief time", \.briefTime),
        flag("evening_on", "저녁 정리", "Evening check", \.eveningOn, grade: always(.a), rule: "a"),
        time("evening_time", "저녁 정리 시각", "Evening check time", \.eveningTime),
        flag("night_on", "밤 요약", "Night summary", \.nightOn, grade: always(.a), rule: "a"),
        time("night_time", "밤 요약 시각", "Night summary time", \.nightTime),
        Self(id: "daily_wakes", titles: ("하루 자동 실행 수", "Automatic turns a day"), kind: .int(AssistantLimits.dailyWakes), persona: false,
             read: { s, _ in .int(s.dailyWakes) }, write: { s, _, v in if case .int(let n) = v { s.dailyWakes = n } },
             grade: lessIsEasy, rule: "fewer: a, more: b"),
        flag("mail_watch", "중요 메일 감시", "Watch important mail", \.mailWatch, grade: offIsEasy, rule: "off: a, on: b"),
        optionalFlag("calendar_watch", "일정 변경 감시", "Watch calendar changes", \.calendarWatch),
        optionalFlag("job_watch", "작업 완료 알림", "Watch finished jobs", \.jobWatch),
        optionalFlag("quota_watch", "쿼터 리셋 전 제안", "Suggest work before quota resets", \.quotaWatch),
        Self(id: "mail_minutes", titles: ("메일 확인 주기(분)", "Mail check every (min)"), kind: .int(AssistantLimits.mailMinutes), persona: false,
             read: { s, _ in .int(s.mailMinutes) }, write: { s, _, v in if case .int(let n) = v { s.mailMinutes = n } },
             grade: moreIsEasy, rule: "less often: a, more often: b"),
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
        text("calendar_name", "블록을 넣을 내 캘린더", "Personal calendar for blocks", \.calendarName),
        text("meeting_notes_source", "Notion Meeting Notes 데이터 소스", "Notion Meeting Notes data source", \.meetingNotesSource, uuid: true),
        text("meeting_notes_title", "Meeting Notes 제목 필드", "Meeting Notes title property", \.meetingNotesTitle),
        text("todo_source", "Notion To Do 데이터 소스", "Notion To Do data source", \.todoSource, uuid: true),
        text("todo_title", "To Do 제목 필드", "To Do title property", \.todoTitle),
        Self(id: "past_days", titles: ("기억 범위: 지난 날짜 수", "Board memory: days back"), kind: .int(AssistantLimits.pastDays), persona: false,
             read: { s, _ in .int(s.past) }, write: { s, _, v in if case .int(let n) = v { s.pastDays = n } },
             grade: lessIsEasy, rule: "shorter: a, longer: b"),
        Self(id: "future_days", titles: ("기억 범위: 앞 날짜 수", "Board memory: days ahead"), kind: .int(AssistantLimits.futureDays), persona: false,
             read: { s, _ in .int(s.future) }, write: { s, _, v in if case .int(let n) = v { s.futureDays = n } },
             grade: lessIsEasy, rule: "shorter: a, longer: b"),
        Self(id: "sources", titles: ("상황판 출처", "Board sources"), kind: .options(AssistantSource.allCases.map(\.rawValue)), persona: false,
             read: { s, _ in .list(s.synced.map(\.rawValue)) },
             write: { s, _, v in if case .list(let l) = v { s.sources = l.filter { AssistantSource(rawValue: $0) != nil } } },
             grade: fewerIsEasy, rule: "remove: a, add: b (calendar, mail, notion, todo, messages)"),
        Self(id: "notion_minutes", titles: ("Notion 동기화 주기(분)", "Notion sync every (min)"), kind: .int(AssistantLimits.notionMinutes), persona: false,
             read: { s, _ in .int(s.notionEvery) }, write: { s, _, v in if case .int(let n) = v { s.notionMinutes = n } },
             grade: moreIsEasy, rule: "less often: a, more often: b"),
        Self(id: "digest", titles: ("소화 엔진", "Digest engine"), kind: .choice(["auto", "local", "cloud", "off"]), persona: false,
             read: { s, _ in .text(s.digestMode) }, write: { s, _, v in if case .text(let t) = v { s.digest = t } },
             grade: { _, new in new == .text("local") || new == .text("off") ? .a : .b }, rule: "local or off: a, auto or cloud: b"),
        Self(id: "digest_cloud_daily", titles: ("소화용 클라우드 하루 상한", "Cloud digests a day"), kind: .int(AssistantLimits.digestCloudDaily), persona: false,
             read: { s, _ in .int(s.cloudDigests) }, write: { s, _, v in if case .int(let n) = v { s.digestCloud = n } },
             grade: lessIsEasy, rule: "fewer: a, more: b"),
        Self(id: "auto_routines", titles: ("카드 없이 하는 루틴", "Routines without a card"), kind: .options(["calendar", "meetingNotes", "notionTodo"]), persona: false,
             read: { s, _ in .list(s.automatic) },
             write: { s, _, v in if case .list(let l) = v { s.autoRoutines = l.filter { ["calendar", "meetingNotes", "notionTodo"].contains($0) } } },
             grade: fewerIsEasy, rule: "remove: a, add: b (calendar, meetingNotes, notionTodo)"),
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
