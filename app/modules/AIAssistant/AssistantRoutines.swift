import Foundation
import AILocalization

// A routine: when the assistant wakes by itself and what it does then. The user's own list (Settings → Routines, or by
// chat through a card); nothing personal is built in. The app keeps one row fixed, the night pass, since memory depends on
// it: it is shown so the user knows it runs, its time changes, it never turns off. Instructions are the user's words (a
// turn follows them); the new lines its sources bring are outside data, never instructions.
public struct AssistantRoutine: Codable, Equatable, Identifiable {
    public enum When: String, Codable, CaseIterable { case daily, every, change }
    public var id: String
    public var name: String
    public var on: Bool
    public var when: When
    public var time: Int                     // daily: minutes after midnight
    public var days: [Int]? = nil            // Calendar weekdays 1 (Sunday) … 7 it runs on; nil: every day
    public var every: Int? = nil             // every: minutes between runs
    public var from: Int? = nil              // every: the day's first run (minutes), 8:00 when nil
    public var to: Int? = nil                // every: no run after this, 22:00 when nil
    public var match: [String]? = nil        // change: senders or words that wake it whatever the digest says
    public var sources: [String]             // AssistantSource raw values whose new lines go into its turn
    public var instructions: String
    public var autoWrites: [String]? = nil   // calendar, meetingNotes, notionTodo: its turn's proposals of these start without a card
    public var tools: [String]? = nil        // tools (as the assistant calls them) its turns use without a card (AssistantPolicy.decide)
    public var skipQuiet: Bool? = nil        // nothing new in its sources since the last run: no turn at all (no quota)
    public var system: Bool? = nil           // the night pass
    public var template: String? = nil       // which template it came from

    public init(id: String = AssistantRoutine.newID(), name: String, on: Bool = true, when: When = .daily, time: Int = 8 * 60,
                days: [Int]? = nil, every: Int? = nil, from: Int? = nil, to: Int? = nil, match: [String]? = nil,
                sources: [String] = [], instructions: String, autoWrites: [String]? = nil, skipQuiet: Bool? = nil, template: String? = nil) {
        self.id = id; self.name = name; self.on = on; self.when = when; self.time = time; self.days = days; self.every = every
        self.from = from; self.to = to; self.match = match; self.sources = sources; self.instructions = instructions
        self.autoWrites = autoWrites; self.skipQuiet = skipQuiet; self.template = template
    }

    public static let autoOptions = ["calendar", "meetingNotes", "notionTodo"]
    public static let toolsMax = 20
    public var toolList: [String] { tools ?? [] }
    public static let nightID = "night"
    public static func newID() -> String { "r" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(9)) }
    public static func validID(_ id: String) -> Bool { AssistantFeed.validID(id) }

    public var isSystem: Bool { system == true }
    public var dayList: [Int] { (days ?? Array(1...7)).filter { (1...7).contains($0) }.sorted() }
    public var interval: Int { every ?? 120 }
    public var start: Int { from ?? 8 * 60 }
    public var end: Int { to ?? 22 * 60 }
    public var words: [String] { (match ?? []).map { $0.lowercased() }.filter { $0.count >= 2 } }

    func runs(on date: Date) -> Bool { dayList.contains(Calendar.current.component(.weekday, from: date)) }
    static func minute(_ date: Date) -> Int { Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date) }
    // The day's run times (every): from `start`, each `step` minutes, up to `end`.
    public func slots(_ minEvery: Int) -> [Int] {
        let step = max(interval, minEvery, AssistantLimits.everyMinutes.lowerBound)
        guard start <= end else { return [] }
        return Array(stride(from: start, through: min(end, 1439), by: step))
    }

    /// The run due at `at`, as the key the budget keeps (a day, or a day and a time), nil when none. A daily run is due
    /// within 4 hours of its time (a Mac asleep at 8 still runs at 9, not at 15); a repeating one until its next time
    /// (4 hours at most) and no later than an hour after its end.
    public func slot(at date: Date, minEvery: Int) -> String? {
        guard on, when != .change, runs(on: date) else { return nil }
        let now = Self.minute(date), day = AssistantStore.day(date)
        switch when {
        case .daily:
            return now >= time && now < time + 240 ? day : nil
        case .every:
            let step = max(interval, minEvery)
            // Late (the Mac slept) it still runs, until its next time and at most an hour past the day's end.
            guard let last = slots(minEvery).last(where: { $0 <= now }), now < min(last + min(step, 240), end + 60) else { return nil }
            return day + " " + AssistantSettingKey.clock(last)
        case .change: return nil
        }
    }

    /// The next time it runs after `at` (nil: a change routine, off, or no day chosen).
    public func next(after date: Date, minEvery: Int) -> Date? {
        guard on, when != .change else { return nil }
        let calendar = Calendar.current, today = calendar.startOfDay(for: date)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today), runs(on: day) else { continue }
            let times = when == .daily ? [time] : slots(minEvery)
            if let hit = times.compactMap({ calendar.date(byAdding: .minute, value: $0, to: day) }).first(where: { $0 > date }) { return hit }
        }
        return nil
    }

    /// About how many turns a day it can take (a change routine: unknown, 0 here); before "skip when nothing new".
    public func perDay(minEvery: Int) -> Double {
        guard on else { return 0 }
        let share = Double(dayList.count) / 7
        switch when {
        case .daily: return share
        case .every: return Double(slots(minEvery).count) * share
        case .change: return 0
        }
    }

    public var dayText: String {
        let list = dayList
        if list.count == 7 { return L("매일", "Every day") }
        if list == [2, 3, 4, 5, 6] { return L("평일", "Weekdays") }
        if list == [1, 7] { return L("주말", "Weekends") }
        let names = AppLanguage.current == .korean ? ["일", "월", "화", "수", "목", "금", "토"] : ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return list.map { names[$0 - 1] }.joined(separator: "·")
    }
    public func whenText(minEvery: Int) -> String {
        switch when {
        case .daily: return dayText + " " + AssistantSettingKey.clock(time)
        case .every:
            let step = max(interval, minEvery)
            let gap = step % 60 == 0 ? L("\(step / 60)시간마다", "every \(step / 60) h") : L("\(step)분마다", "every \(step) min")
            return dayText + " " + AssistantSettingKey.clock(start) + "–" + AssistantSettingKey.clock(end) + ", " + gap
        case .change:
            return L("변화가 있을 때", "On a change") + (words.isEmpty ? "" : " · " + (match ?? []).joined(separator: ", "))
        }
    }
    // One line for the change log, a card and the chat tool.
    public var summary: String {
        var parts = [name, whenText(minEvery: 0), on ? L("켬", "on") : L("끔", "off")]
        if !sources.isEmpty { parts.append(L("출처 ", "sources ") + sources.joined(separator: ", ")) }
        if let auto = autoWrites, !auto.isEmpty { parts.append(L("카드 없이 ", "no card ") + auto.joined(separator: ", ")) }
        if !toolList.isEmpty { parts.append(L("도구 ", "tools ") + toolList.joined(separator: ", ")) }
        if skipQuiet == true { parts.append(L("새 게 없으면 건너뜀", "skips when nothing is new")) }
        if !instructions.isEmpty { parts.append("“" + String(instructions.prefix(120)) + (instructions.count > 120 ? "…" : "") + "”") }
        return parts.joined(separator: " · ")
    }

    // MARK: templates and the rows older settings become
    public static var nightName: String { L("밤 요약·기억 정리", "Night summary and memory tidy") }
    static func night(time: Int) -> AssistantRoutine {
        var night = AssistantRoutine(id: nightID, name: nightName, when: .daily, time: time, instructions: "", template: "night")
        night.system = true
        return night
    }
    // The night row is always there and on (only its time and name change).
    static func withNight(_ list: [AssistantRoutine]) -> [AssistantRoutine] {
        var list = list
        if let i = list.firstIndex(where: { $0.id == nightID }) {
            list[i].on = true; list[i].system = true; list[i].when = .daily; list[i].days = nil
        } else {
            list.append(night(time: 23 * 60 + 30))
        }
        return list
    }

    static var briefText: String {
        L("아침 브리프를 써 줘. 오늘 캘린더, 열린 약속(장부), 최근 메일 제목을 보고 오늘 미팅과 준비된 것, 내가 기다리는 사람과 나를 기다리는 사람, 내 규칙에 맞춘 하루 계획을 짧고 훑어보기 쉽게. 개인 캘린더가 설정돼 있으면 assistant_propose_routine으로 오전 30–60분 블록 하나, 오후 블록 하나까지만 제안해.",
          "Write the morning brief. From today's calendar, the open loops (ledger) and recent mail headers: today's meetings and what is ready for them, who I wait for and who waits for me, and a plan for the day following my rules. Short and scannable. If a personal calendar is configured, propose at most one 30–60 minute morning block and one afternoon block with assistant_propose_routine.")
    }
    static var eveningText: String {
        L("저녁 정리. 오늘 미팅과 있었던 일을 보고 정리할 것(미팅 노트, 확인할 것)을 짧은 목록으로 제안해. Notion 대상이 설정돼 있으면 assistant_propose_routine으로 Meeting Notes 페이지 하나와 구체적인 후속 일을 To Do 페이지로 제안해. 정리할 게 없으면 QUIET로 답해.",
          "Evening check. Look at today's meetings and what happened; propose what to file (meeting notes, things to check) as a short list. If the Notion targets are configured, propose a Meeting Notes page and concrete follow-ups as To Do pages with assistant_propose_routine. Answer QUIET if the day had nothing to file.")
    }
    static var watchText: String {
        L("바뀐 줄 중 지금 내가 알 만한 것만 짧게 알려 줘. 알릴 게 없으면 QUIET.", "Tell me briefly only the changes worth my attention now. Answer QUIET if none.")
    }

    /// The template gallery: a copy is added (a new id), the user edits it from there.
    public static var templates: [AssistantRoutine] {
        [AssistantRoutine(name: L("아침 브리프", "Morning brief"), when: .daily, time: 8 * 60, instructions: briefText, template: "brief"),
         AssistantRoutine(name: L("저녁 Notion 정리", "Evening Notion review"), when: .daily, time: 18 * 60, instructions: eveningText, template: "evening"),
         AssistantRoutine(name: L("2시간 점검", "Check every 2 hours"), when: .every, days: [2, 3, 4, 5, 6], every: 120, from: 8 * 60, to: 22 * 60,
                          sources: ["mail", "messages"],
                          instructions: L("새 연락에서 약속·마감을 찾아 내 캘린더 블록 후보로 만들어. 내가 답해야 할 것만 3줄 안으로 알려 줘. 광고·단체방 공지는 무시. 별일 없으면 QUIET.",
                                          "Find appointments and deadlines in new messages and turn them into calendar block proposals. Tell me in 3 lines at most only what I need to answer. Ignore ads and group notices. QUIET if nothing matters."),
                          skipQuiet: true, template: "check"),
         AssistantRoutine(name: L("주간 계획", "Weekly plan"), when: .daily, time: 9 * 60, days: [2], sources: [],
                          instructions: L("이번 주 계획을 짜 줘. 이번 주 캘린더와 열린 TODO를 보고 꼭 끝낼 것 3개와 요일별 큰 덩어리를 제안해.",
                                          "Plan this week. From this week's calendar and the open TODOs, propose the three things that must get done and the big blocks for each day."),
                          template: "weekly"),
         AssistantRoutine(name: L("중요 연락", "Important contact"), when: .change, match: [], sources: ["mail", "messages"],
                          instructions: L("중요한 연락이 왔어. 누가 무엇을 원하는지, 언제까지인지 한두 줄로 알려 줘. 답장이 필요하면 초안만 써.",
                                          "An important message came in. Tell me in a line or two who wants what, by when. If a reply is needed, write a draft only."),
                          template: "contact")]
    }

    // A new install: the morning brief on, the night pass; the rest is in the templates.
    static var starter: [AssistantRoutine] {
        var brief = templates[0]
        brief.id = "brief"
        return [brief, night(time: 23 * 60 + 30)]
    }

    // A settings.json from before the list: its switches become rows with the same ids the budget already keys by (brief,
    // evening, night), so today's runs are not repeated. The watches become "on a change" rows; the brief keeps the old
    // wording, the user's lunch and start rules included, so nothing changes until the user edits it.
    static func legacy(_ s: AssistantSettings) -> [AssistantRoutine] {
        let oldBrief = L("아침 브리프를 써 줘. 오늘 캘린더, 열린 약속(장부), 최근 메일 제목을 보고 오늘 미팅과 준비된 것, 내가 기다리는 사람과 나를 기다리는 사람, 내 규칙에 맞춘 하루 계획을 짧고 훑어보기 쉽게. 개인 캘린더가 설정돼 있으면 assistant_propose_routine으로 오전 30–60분 블록 하나, 오후 블록 하나까지만 제안해. 10시 이후에 시작하고 11–14시 사이 점심 한 시간은 비워.",
                         "Write the morning brief. From today's calendar, the open loops (ledger) and recent mail headers: today's meetings and what is ready for them, who I wait for and who waits for me, and a plan for the day following my rules. Short and scannable. If a personal calendar is configured, propose at most one 30–60 minute morning block and one afternoon block with assistant_propose_routine. Start after 10 and leave an hour between 11 and 14 for lunch.")
        var list = [AssistantRoutine(id: "brief", name: L("아침 브리프", "Morning brief"), on: s.briefOn, time: s.briefTime, instructions: oldBrief, template: "brief"),
                    AssistantRoutine(id: "evening", name: L("저녁 Notion 정리", "Evening Notion review"), on: s.eveningOn, time: s.eveningTime, instructions: eveningText, template: "evening"),
                    night(time: s.nightTime)]
        if s.mailWatch {
            // Mail watching covered Notion and iMessage changes too, but only those already read (iMessage is private).
            let others = [AssistantSource.notion, .messages].filter(s.synced.contains).map(\.rawValue)
            list.append(AssistantRoutine(id: "watch-mail", name: L("중요 메일·메시지", "Important mail and messages"), when: .change, match: [],
                                         sources: ["mail"] + others, instructions: watchText, template: "contact"))
        }
        if s.calendarWatch == true {
            list.append(AssistantRoutine(id: "watch-calendar", name: L("일정 변경 (오늘·내일)", "Calendar changes (today, tomorrow)"), when: .change, match: [],
                                         sources: ["calendar"], instructions: watchText, template: "calendar"))
        }
        return list
    }

    // MARK: which way is easy (AssistantSettingKey grades)
    /// Fewer turns, fewer sources, fewer writes without a card: a (at once, with an undo, in the user's own turn). More of any,
    /// new instructions or a new routine: b (a card). The night pass: only its time and name change, never off or removed.
    static func grade(_ old: AssistantRoutine?, _ new: AssistantRoutine?) -> AssistantSettingKey.Grade {
        guard let new else { return old?.isSystem == true ? .locked : .a }
        guard let old else { return new.id == nightID ? .locked : .b }
        if old.isSystem {
            var allowed = old
            allowed.time = new.time; allowed.name = new.name
            return allowed == new ? .a : .locked
        }
        var more = false
        if new.on && !old.on { more = true }
        if new.when != old.when || new.instructions != old.instructions { more = true }
        if !Set(new.sources).isSubset(of: Set(old.sources)) { more = true }
        if !Set(new.autoWrites ?? []).isSubset(of: Set(old.autoWrites ?? [])) { more = true }
        if !Set(new.toolList).isSubset(of: Set(old.toolList)) { more = true }
        if old.skipQuiet == true && new.skipQuiet != true { more = true }
        if !Set(new.dayList).isSubset(of: Set(old.dayList)) { more = true }
        if new.when == .every && (new.interval < old.interval || new.start < old.start || new.end > old.end) { more = true }
        if new.when == .change && (!Set(new.words).isSubset(of: Set(old.words)) || (new.words.isEmpty && !old.words.isEmpty)) { more = true }
        return more ? .b : .a
    }

    /// What is wrong with a routine before it is saved (nil: fine). minEvery: the user's shortest "every".
    public func problem(minEvery: Int, feeds: [AssistantFeed]) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L("이름이 비어 있어.", "The name is empty.") }
        if name.count > 80 { return L("이름은 80자까지야.", "The name is 80 characters at most.") }
        if !isSystem && instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L("지시문이 비어 있어.", "The instructions are empty.") }
        if instructions.count > 2000 { return L("지시문은 2000자까지야.", "Instructions are 2000 characters at most.") }
        if !(0..<1440).contains(time) { return L("시각이 잘못됐어.", "The time is invalid.") }
        if dayList.isEmpty { return L("요일을 하나 이상 골라 줘.", "Pick at least one day.") }
        if when == .every {
            if interval < minEvery { return L("주기는 \(minEvery)분 이상이어야 해 (제한에서 바꿀 수 있어).", "Every \(minEvery) minutes at least (changeable in Limits).") }
            if interval > 1440 { return L("주기는 하루(1440분)까지야.", "Every 1440 minutes at most.") }
            if !(0..<1440).contains(start) || !(0..<1440).contains(end) || start > end { return L("시작·끝 시각이 잘못됐어.", "The start and end times are invalid.") }
        }
        let known = Set(AssistantSource.builtIn.map(\.rawValue) + feeds.map(\.source.rawValue))
        if let bad = sources.first(where: { !known.contains($0) }) { return L("없는 출처야: ", "No such source: ") + bad }
        if when == .change && sources.isEmpty { return L("변화를 볼 출처를 하나 이상 골라 줘.", "Pick at least one source to watch.") }
        if let bad = (autoWrites ?? []).first(where: { !Self.autoOptions.contains($0) }) { return L("카드 없이 할 수 없는 일이야: ", "Not allowed without a card: ") + bad }
        if (match ?? []).count > 30 { return L("조건 단어는 30개까지야.", "30 words at most.") }
        if toolList.count > Self.toolsMax { return L("도구는 \(Self.toolsMax)개까지야.", "\(Self.toolsMax) tools at most.") }
        if let bad = toolList.first(where: { $0.isEmpty || $0.count > 120 || AssistantPolicy.ownTools.contains($0) }) { return L("이 도구는 넣을 수 없어: ", "This tool cannot be listed: ") + bad }
        return nil
    }
}

// A source the user added: one read tool of an outside MCP server (Settings → MCP), called with fixed arguments on the
// app's own clock. Only read tools qualify (the App checks the table's read mark); the assistant can only ask for one by
// card. Its lines are outside writing.
public struct AssistantFeed: Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var server: String
    public var tool: String
    public var arguments: String             // a JSON object, fixed when the user added it
    public var minutes: Int
    public var on: Bool
    public var ignore: [String]? = nil       // regular expressions taken out of each line first (a time, an unread count)
    public init(id: String = AssistantFeed.newID(), title: String, server: String, tool: String, arguments: String = "{}", minutes: Int = 30, on: Bool = true, ignore: [String]? = nil) {
        self.id = id; self.title = title; self.server = server; self.tool = tool; self.arguments = arguments; self.minutes = minutes; self.on = on; self.ignore = ignore
    }
    public var source: AssistantSource { .feed(id) }
    public static func newID() -> String { "f" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(9)) }
    public static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 24 && id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
    public var argumentObject: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any]
    }
    public var every: Int { min(max(minutes, AssistantLimits.feedMinutes.lowerBound), AssistantLimits.feedMinutes.upperBound) }
    public var summary: String {
        [title, server + " · " + tool, arguments == "{}" ? nil : arguments, L("\(minutes)분마다", "every \(minutes) min"), on ? L("켬", "on") : L("끔", "off")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// Adding or reading more often: a card; removing, turning off or reading less often: at once.
    static func grade(_ old: AssistantFeed?, _ new: AssistantFeed?) -> AssistantSettingKey.Grade {
        guard let new else { return .a }
        guard let old else { return .b }
        var reads = old
        reads.title = new.title; reads.on = new.on; reads.minutes = new.minutes
        if reads != new { return .b }
        return (new.on && !old.on) || new.minutes < old.minutes ? .b : .a
    }

    public func problem(existing: [AssistantFeed]) -> String? {
        if !Self.validID(id) { return "bad id" }
        if title.trimmingCharacters(in: .whitespaces).isEmpty || title.count > 60 { return L("이름은 1–60자야.", "The name is 1–60 characters.") }
        if server.isEmpty || tool.isEmpty { return L("서버와 도구를 골라 줘.", "Pick a server and a tool.") }
        if argumentObject == nil { return L("인자는 JSON 객체여야 해 ({} 가능).", "Arguments must be a JSON object ({} is fine).") }
        if arguments.utf8.count > 4000 { return L("인자가 너무 길어.", "The arguments are too long.") }
        if !AssistantLimits.feedMinutes.contains(minutes) { return L("주기는 \(AssistantLimits.feedMinutes.lowerBound)–\(AssistantLimits.feedMinutes.upperBound)분이야.", "Every \(AssistantLimits.feedMinutes.lowerBound)–\(AssistantLimits.feedMinutes.upperBound) minutes.") }
        for pattern in ignore ?? [] where (try? NSRegularExpression(pattern: pattern)) == nil { return L("뺄 패턴이 잘못됐어: ", "Bad pattern: ") + pattern }
        if existing.contains(where: { $0.id != id && $0.server == server && $0.tool == tool && $0.arguments == arguments }) { return L("같은 출처가 이미 있어.", "The same source is already there.") }
        if existing.count >= AssistantLimits.feeds && !existing.contains(where: { $0.id == id }) { return L("출처는 \(AssistantLimits.feeds)개까지야.", "\(AssistantLimits.feeds) sources at most.") }
        return nil
    }
}

extension AssistantSettings {
    // A source goes, and no routine keeps it; a change routine left with no source is turned off (each row's change is in
    // the history, so undoing those brings the link back).
    public mutating func removeFeed(_ id: String) {
        feeds = feedList.filter { $0.id != id }
        guard var list = routines else { return }
        for i in list.indices where list[i].sources.contains("feed-" + id) {
            list[i].sources.removeAll { $0 == "feed-" + id }
            if list[i].when == .change && list[i].sources.isEmpty { list[i].on = false }
        }
        routines = list
    }
}

extension AssistantSources {
    /// An added source's answer, one item per line: a JSON list of objects becomes one line each (its short fields), plain
    /// text its non-empty lines. `ignore` comes out of each line first, so a value that changes on every read (a time, an
    /// unread count) does not make every line new.
    public static func feedItems(_ text: String, feed: String, ignore: [String] = []) -> [SourceItem] {
        let body = text.components(separatedBy: "\n").filter { !$0.hasPrefix("[Result from") }.joined(separator: "\n")
        let patterns = ignore.compactMap { try? NSRegularExpression(pattern: $0) }
        func clean(_ line: String) -> String {
            var out = line
            for p in patterns { out = p.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "") }
            return String(out.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300))
        }
        var lines: [String]
        if let rows = jsonRows(body) {
            lines = rows.map { row in
                row.keys.sorted().compactMap { key -> String? in
                    switch row[key] {
                    case let s as String where !s.isEmpty: return "\(key): \(s.prefix(160))"
                    case let n as NSNumber: return "\(key): \(n)"
                    default: return nil
                    }
                }.prefix(8).joined(separator: " · ")
            }
        } else {
            lines = body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { line in line.contains(where: { $0.isLetter || $0.isNumber }) && !line.hasPrefix("```") }
        }
        lines = lines.map(clean).filter { !$0.isEmpty }
        return lines.prefix(200).map { SourceItem(id: hash("f" + feed + $0), text: $0) }
    }
    // The first list of objects in the answer (the whole text, or its first {…} / […] block).
    static func jsonRows(_ text: String) -> [[String: Any]]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))
        if json == nil, let open = trimmed.firstIndex(where: { $0 == "{" || $0 == "[" }), let close = trimmed.lastIndex(where: { $0 == "}" || $0 == "]" }), open < close {
            json = try? JSONSerialization.jsonObject(with: Data(trimmed[open...close].utf8))
        }
        func find(_ value: Any) -> [[String: Any]]? {
            if let list = value as? [[String: Any]], !list.isEmpty { return list }
            if let object = value as? [String: Any] { for key in object.keys.sorted() { if let hit = find(object[key] as Any) { return hit } } }
            if let list = value as? [Any] { for item in list { if let hit = find(item) { return hit } } }
            return nil
        }
        return json.flatMap(find)
    }
}
