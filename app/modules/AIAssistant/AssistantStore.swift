import Foundation
import AIAccounts
import AILocalization

// The assistant's files on its Mac (AccountStore.supportDir/assistant, a throwaway home in tests):
//   lane/YYYY-MM.jsonl  the lane, one message a line, only appended (forgetting blanks one line in place)
//   persona.json        name, role, manner;  self.md  the assistant's own notes (it writes, the user reads)
//   rules.md            the user's rules;    settings.json  times, engines, limits
//   ledger.json  wakes.json  plans/<id>.json  budget.json  cursors.json
//   days/YYYY-MM-DD.md  one line per turn, and the night's summary;  audit.jsonl  tool calls and decisions
//   facts.json  snapshots/<source>.json  digest.json  now.md (the board)  settings_log.jsonl  weeks/YYYY-Www.md
//   pictures/<id>.png   the user's pictures (AssistantPictures.swift)
//   work/               the only folder a turn may write
// Thread safe: turns run on workers, the screens on the main thread.
public final class AssistantStore {
    public let root: URL
    let lock = NSLock()
    let fm = FileManager.default
    var historyCache: (stamp: String, lines: [AssistantForgotten])?   // facts-history.jsonl as last read (under the lock)
    static let maxLedger = AssistantLimits.openLedger, maxWakes = AssistantLimits.openWakes, maxSelf = 6000, maxRules = 8000

    /// Whether a source can be read now (the App's AI Face and server checks); the sync, the board and the turns ask it.
    public var sourceState: (AssistantSource, AssistantSettings) -> AssistantSourceState = { _, _ in .ready }
    public func notReady(_ s: AssistantSettings) -> [AssistantSource: AssistantSourceState] {
        var out: [AssistantSource: AssistantSourceState] = [:]
        for source in s.allSources { let state = sourceState(source, s); if !state.isReady { out[source] = state } }
        return out
    }
    public init(root: URL) {
        self.root = root
        for dir in ["lane", "days", "plans", "work", "snapshots", "weeks", "pictures"] {
            try? fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }
    public static var standard: URL { URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("assistant") }
    public var workFolder: URL { root.appendingPathComponent("work") }
    public var selfFile: URL { root.appendingPathComponent("self.md") }
    public var rulesFile: URL { root.appendingPathComponent("rules.md") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            if let milliseconds = try? value.decode(Double.self) { return Date(timeIntervalSince1970: milliseconds / 1000) }
            let text = try value.decode(String.self)
            if let date = ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid assistant date.")
        }
        return d
    }()
    static func month(_ date: Date) -> String { stamp(date, "yyyy-MM") }
    public static func day(_ date: Date) -> String { stamp(date, "yyyy-MM-dd") }
    static func stamp(_ date: Date, _ format: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = format; return f.string(from: date)
    }

    func read<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? Self.decoder.decode(type, from: data)
    }
    @discardableResult func write<T: Encodable>(_ name: String, _ value: T) -> Bool {
        do {
            let data = try Self.encoder.encode(value)
            try data.write(to: root.appendingPathComponent(name), options: .atomic)
            return true
        } catch { return false }
    }
    func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    // MARK: lane
    private var laneFiles: [URL] {
        let dir = root.appendingPathComponent("lane")
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    private func messages(in file: URL) -> [LaneMessage] {
        text(file).split(separator: "\n").compactMap { try? Self.decoder.decode(LaneMessage.self, from: Data($0.utf8)) }
    }

    public func append(_ message: LaneMessage) {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Self.encoder.encode(message) else { return }
        let file = root.appendingPathComponent("lane/\(Self.month(message.at)).jsonl")
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        // The throwing calls: the old seekToEndOfFile/write(_:) raise an exception on a full disk.
        guard (try? handle.seekToEnd()) != nil else { return }
        try? handle.write(contentsOf: data + Data([10]))
    }

    // The newest messages, oldest first.
    public func recent(_ count: Int) -> [LaneMessage] {
        lock.lock(); defer { lock.unlock() }
        var result: [LaneMessage] = []
        for file in laneFiles.reversed() where result.count < count {
            result = messages(in: file) + result
        }
        return Array(result.suffix(count))
    }

    public func search(_ query: String, limit: Int = 20) -> [LaneMessage] {
        let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        lock.lock(); defer { lock.unlock() }
        var found: [LaneMessage] = []
        for file in laneFiles.reversed() {
            for message in messages(in: file).reversed() where !message.isForgotten {
                let text = message.contextText(limit: .max).lowercased()
                if words.allSatisfy(text.contains) { found.append(message); if found.count >= limit { return found } }
            }
        }
        return found
    }

    // 잊기: the message keeps its place with no text, and what was made from it goes too (its ledger items, its day
    // line, a plan card's fields). What already went to an AI company cannot be called back; this is the local copy.
    @discardableResult public func forget(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var gone: LaneMessage?
        for file in laneFiles {
            var list = messages(in: file)
            guard let i = list.firstIndex(where: { $0.id == id }) else { continue }
            gone = list[i]
            list[i].text = ""; list[i].chips = nil; list[i].pictures = nil; list[i].handoff = nil; list[i].forgotten = true
            list[i].web = nil
            let body = list.compactMap { try? Self.encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
            do { try body.write(to: file, atomically: true, encoding: .utf8) } catch { return false }
            break
        }
        guard let gone else { return false }
        removePictures(gone.pictures ?? [])
        var ledger = read("ledger.json", [LedgerItem].self) ?? []
        ledger.removeAll { $0.fromMessage == id }
        write("ledger.json", ledger)
        var facts = factList()
        if facts.contains(where: { $0.message == id }) { facts.removeAll { $0.message == id }; write("facts.json", facts) }
        let forgotten = forgottenLines(at: Date())     // a line the window forgot goes with its message too (no Undo)
        if forgotten.contains(where: { $0.fact.message == id }) { writeForgotten(forgotten.filter { $0.fact.message != id }) }
        // Settings stay (they are state, not words); the log only loses its link to the message.
        let log = root.appendingPathComponent("settings_log.jsonl")
        let changes = text(log).split(separator: "\n").compactMap { try? Self.decoder.decode(AssistantSettingChange.self, from: Data($0.utf8)) }
        if changes.contains(where: { $0.message == id }) {
            let kept = changes.map { change -> AssistantSettingChange in var c = change; if c.message == id { c.message = nil }; return c }
            try? (kept.compactMap { try? Self.encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n")
                .write(to: log, atomically: true, encoding: .utf8)
        }
        if let plan = gone.plan, var saved = read("plans/\(plan.uuidString).json", AssistantPlan.self) {
            saved.goal = ""; saved.done = ""; saved.why = ""; saved.result = nil
            saved.action = saved.action.map { $0.mapValues { _ in "" } }   // a routine's content (a Notion page body) goes too
            if saved.state == .proposed { saved.state = .rejected }
            write("plans/\(plan.uuidString).json", saved)
        }
        let dayFile = root.appendingPathComponent("days/\(Self.day(gone.at)).md")
        let marker = "<!-- \(id.uuidString) -->"
        let lines = text(dayFile).components(separatedBy: "\n").filter { !$0.contains(marker) }
        if fm.fileExists(atPath: dayFile.path) { try? lines.joined(separator: "\n").write(to: dayFile, atomically: true, encoding: .utf8) }
        return true
    }

    // MARK: self, rules, settings
    public var persona: AssistantPersona {
        get { lock.lock(); defer { lock.unlock() }; return read("persona.json", AssistantPersona.self) ?? AssistantPersona() }
        set { lock.lock(); write("persona.json", newValue); lock.unlock() }
    }
    public var settings: AssistantSettings {
        get { lock.lock(); defer { lock.unlock() }; return read("settings.json", AssistantSettings.self) ?? AssistantSettings() }
        set { lock.lock(); write("settings.json", newValue); lock.unlock() }
    }
    public var rules: String {
        get { lock.lock(); defer { lock.unlock() }; return text(rulesFile) }
        set { lock.lock(); try? String(newValue.prefix(Self.maxRules)).write(to: rulesFile, atomically: true, encoding: .utf8); lock.unlock() }
    }
    public var selfNotes: String { lock.lock(); defer { lock.unlock() }; return text(selfFile) }

    // The assistant's own notebook keeps the newest part when it grows past its size (older lines first out).
    public func addSelfNote(_ note: String, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var body = text(selfFile) + "- \(Self.day(date)) \(note.replacingOccurrences(of: "\n", with: " "))\n"
        while body.count > Self.maxSelf, let cut = body.firstIndex(of: "\n") { body = String(body[body.index(after: cut)...]) }
        try? body.write(to: selfFile, atomically: true, encoding: .utf8)
    }
    public func setSelfNotes(_ body: String) {
        lock.lock(); try? String(body.suffix(Self.maxSelf)).write(to: selfFile, atomically: true, encoding: .utf8); lock.unlock()
    }

    // MARK: ledger
    public var ledger: [LedgerItem] { lock.lock(); defer { lock.unlock() }; return read("ledger.json", [LedgerItem].self) ?? [] }
    public var openLedger: [LedgerItem] { ledger.filter { $0.state == .open } }

    public func addLedger(kind: LedgerItem.Kind, who: String, what: String, due: Date?, source: String?, tainted: Bool,
                          note: String? = nil, fromMessage: UUID? = nil, now: Date = Date()) throws -> LedgerItem {
        lock.lock(); defer { lock.unlock() }
        var list = read("ledger.json", [LedgerItem].self) ?? []
        guard list.filter({ $0.state == .open }).count < Self.maxLedger else {
            throw AssistantFailure.failed(L("열린 장부 항목이 50개라 더 넣지 못해. 끝난 것부터 닫아 줘.", "The ledger has 50 open items; close finished ones first."))
        }
        let item = LedgerItem(id: String(UUID().uuidString.prefix(8)).lowercased(), kind: kind, who: who, what: what, due: due, source: source,
                              tainted: tainted, note: note, created: now, updated: now, fromMessage: fromMessage)
        list.append(item)
        write("ledger.json", list)
        return item
    }

    @discardableResult public func changeLedger(_ id: String, now: Date = Date(), _ change: (inout LedgerItem) -> Void) -> LedgerItem? {
        lock.lock(); defer { lock.unlock() }
        var list = read("ledger.json", [LedgerItem].self) ?? []
        guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        change(&list[i]); list[i].updated = now
        // Closed items older than 30 days leave the file; the day notes keep their story.
        list.removeAll { $0.state != .open && now.timeIntervalSince($0.updated) > 30 * 86400 }
        write("ledger.json", list)
        return list.first { $0.id == id }
    }

    // MARK: wakes
    public var wakes: [AssistantWake] { lock.lock(); defer { lock.unlock() }; return read("wakes.json", [AssistantWake].self) ?? [] }

    // The assistant's own wake: a reason is required, at least 10 minutes ahead (the app's shortest gap), at most 7 days,
    // 20 open at most. The same reason within 10 minutes is one wake.
    public func scheduleWake(at: Date, reason: String, kind: AssistantWake.Kind = .wake, payload: String? = nil, tainted: Bool = false,
                             now: Date = Date()) throws -> AssistantWake {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw AssistantFailure.failed(L("깨울 이유를 적어 줘.", "Give a reason for the wake.")) }
        if kind == .wake {
            guard at.timeIntervalSince(now) >= AssistantLimits.wakeAhead.lowerBound - 1 else { throw AssistantFailure.failed(L("10분 뒤부터 예약할 수 있어.", "A wake must be at least 10 minutes ahead.")) }
            guard at.timeIntervalSince(now) <= AssistantLimits.wakeAhead.upperBound else { throw AssistantFailure.failed(L("7일 안으로만 예약할 수 있어.", "A wake must be within 7 days.")) }
        }
        // Whole seconds: the saved milliseconds then read back as the same time (no sub-millisecond drift past `now`).
        let at = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.up))
        lock.lock(); defer { lock.unlock() }
        var list = read("wakes.json", [AssistantWake].self) ?? []
        if let same = list.first(where: { $0.reason == reason && abs($0.at.timeIntervalSince(at)) < 600 }) { return same }
        guard list.count < Self.maxWakes else { throw AssistantFailure.failed(L("예약이 20개라 더 못 넣어. 필요 없는 걸 지워 줘.", "20 wakes are open; cancel one first.")) }
        let wake = AssistantWake(id: String(UUID().uuidString.prefix(8)).lowercased(), at: at, kind: kind, reason: String(reason.prefix(300)),
                                 payload: payload.map { String($0.prefix(4000)) }, tainted: tainted)
        list.append(wake); list.sort { $0.at < $1.at }
        write("wakes.json", list)
        return wake
    }

    @discardableResult public func cancelWake(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var list = read("wakes.json", [AssistantWake].self) ?? []
        let before = list.count
        list.removeAll { $0.id == id }
        write("wakes.json", list)
        return list.count < before
    }

    // Takes the wakes that are due out of the file.
    public func takeDueWakes(now: Date = Date()) -> [AssistantWake] {
        lock.lock(); defer { lock.unlock() }
        let list = read("wakes.json", [AssistantWake].self) ?? []
        let due = list.filter { $0.at <= now }
        if !due.isEmpty { write("wakes.json", list.filter { $0.at > now }) }
        return due
    }

    // MARK: plans
    @discardableResult public func savePlan(_ plan: AssistantPlan) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return write("plans/\(plan.id.uuidString).json", plan)
    }
    public func plan(_ id: UUID) -> AssistantPlan? { lock.lock(); defer { lock.unlock() }; return read("plans/\(id.uuidString).json", AssistantPlan.self) }
    public var plans: [AssistantPlan] {
        lock.lock(); defer { lock.unlock() }
        let dir = root.appendingPathComponent("plans")
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? Self.decoder.decode(AssistantPlan.self, from: Data(contentsOf: $0)) }.sorted { $0.created < $1.created }
    }

    // MARK: budget, cursors
    public struct Budget: Codable, Equatable {
        public var day = ""
        public var wakes = 0            // background turns today
        public var lastBackground: Date?
        public var ran: [String: String] = [:]   // slot (brief, evening, night) → the day it last ran
        public var seen: Date?          // the user last looked at the lane
        public var digests: Int? = nil  // cloud digests today (a budget of their own)
        public var aiSearches: Int? = nil   // isolated AI web searches today (비서 웹 4/8)
    }
    public func budget(now: Date = Date()) -> Budget {
        lock.lock(); defer { lock.unlock() }
        return today(now)
    }
    // Under the lock: today's budget, the counts started again on a new day.
    private func today(_ now: Date) -> Budget {
        var b = read("budget.json", Budget.self) ?? Budget()
        if b.day != Self.day(now) { b.day = Self.day(now); b.wakes = 0; b.digests = 0; b.aiSearches = 0 }
        return b
    }
    /// One isolated AI web search out of today's `limit`, read and counted in one step (a turn's searches may come at
    /// once). false: today's are used up, or the count could not be saved; then no search may start.
    public func takeAISearch(limit: Int, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var b = today(now)
        guard (b.aiSearches ?? 0) < limit else { return false }
        b.aiSearches = (b.aiSearches ?? 0) + 1
        return write("budget.json", b)
    }
    // Read, changed and written in one step, so a change never writes over another's count.
    public func changeBudget(now: Date = Date(), _ change: (inout Budget) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var b = today(now)
        change(&b)
        write("budget.json", b)
    }
    public func cursor(_ name: String) -> String? { lock.lock(); defer { lock.unlock() }; return (read("cursors.json", [String: String].self) ?? [:])[name] }
    public func setCursor(_ name: String, _ value: String) {
        lock.lock(); defer { lock.unlock() }
        var all = read("cursors.json", [String: String].self) ?? [:]
        all[name] = value
        write("cursors.json", all)
    }

    // MARK: days, audit
    public func dayLine(_ line: String, message: UUID? = nil, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let file = root.appendingPathComponent("days/\(Self.day(date)).md")
        var body = text(file)
        if body.isEmpty { body = "# \(Self.day(date))\n" }
        let marker = message.map { " <!-- \($0.uuidString) -->" } ?? ""
        let entry = "- \(Self.stamp(date, "HH:mm")) \(line.replacingOccurrences(of: "\n", with: " "))\(marker)\n"
        // Lines go above the summary (setDaySummary), so the summary section holds only what the night wrote (its "Question:").
        if let cut = body.range(of: "\n\n## ") { body.insert(contentsOf: entry, at: body.index(after: cut.lowerBound)) } else { body += entry }
        try? body.write(to: file, atomically: true, encoding: .utf8)
    }
    public func day(_ date: Date) -> String { lock.lock(); defer { lock.unlock() }; return text(root.appendingPathComponent("days/\(Self.day(date)).md")) }
    public func setDaySummary(_ summary: String, for date: Date) {
        lock.lock(); defer { lock.unlock() }
        let file = root.appendingPathComponent("days/\(Self.day(date)).md")
        let body = text(file).components(separatedBy: "\n## ").first ?? ""
        try? (body.trimmingCharacters(in: .newlines) + "\n\n## " + L("요약", "Summary") + "\n" + summary + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: settings log
    // One line per change. A run of window edits to one key within two minutes is one change (a typed name is not ten).
    public func logSetting(_ change: AssistantSettingChange) {
        lock.lock(); defer { lock.unlock() }
        let file = root.appendingPathComponent("settings_log.jsonl")
        var lines = text(file).split(separator: "\n").map(String.init)
        if change.by == "window", let last = lines.last, let previous = try? Self.decoder.decode(AssistantSettingChange.self, from: Data(last.utf8)),
           previous.by == "window", previous.key == change.key, change.at.timeIntervalSince(previous.at) < 120 {
            var merged = change; merged.id = previous.id; merged.from = previous.from
            lines.removeLast()
            if merged.from != merged.to, let data = try? Self.encoder.encode(merged) { lines.append(String(decoding: data, as: UTF8.self)) }
        } else if let data = try? Self.encoder.encode(change) {
            lines.append(String(decoding: data, as: UTF8.self))
        }
        try? (lines.suffix(2000).joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
    public func settingChanges(limit: Int = 200) -> [AssistantSettingChange] {
        lock.lock(); defer { lock.unlock() }
        let lines = text(root.appendingPathComponent("settings_log.jsonl")).split(separator: "\n").suffix(limit)
        return lines.compactMap { try? Self.decoder.decode(AssistantSettingChange.self, from: Data($0.utf8)) }
    }

    public func audit(_ entry: [String: Any], at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        auditLine(entry, at: date)
    }
    // Call under the lock.
    func auditLine(_ entry: [String: Any], at date: Date) {
        var entry = entry
        entry["at"] = ISO8601DateFormatter().string(from: date)
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        let file = root.appendingPathComponent("audit.jsonl")
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        guard (try? handle.seekToEnd()) != nil else { return }
        try? handle.write(contentsOf: data + Data([10]))
    }

    // MARK: copy for the other Macs
    // What another Mac shows (read only) and what a Mac that takes over starts from: the self, rules, settings, ledger,
    // plans, the whole lane, the facts and the forgotten facts' Undo (facts-history.jsonl). Audit and day notes stay on the
    // Mac that wrote them.
    public struct Mirror: Codable {
        public var device: String
        public var written: Date
        public var persona: AssistantPersona
        public var settings: AssistantSettings
        public var rules: String
        public var selfNotes: String
        public var ledger: [LedgerItem]
        public var plans: [AssistantPlan]
        public var messages: [LaneMessage]
        public var wakes: [AssistantWake]? = nil
        public var cursors: [String: String]? = nil
        public var budget: Budget? = nil
        public var facts: [AssistantFact]? = nil
        public var board: String? = nil
        public var forgotten: [AssistantForgotten]? = nil
    }
    public func mirror(device: String, now: Date = Date()) -> Mirror {
        lock.lock()
        let cursors = read("cursors.json", [String: String].self)
        let forgotten = forgottenLines(at: now)
        lock.unlock()
        return Mirror(device: device, written: now, persona: persona, settings: settings, rules: rules, selfNotes: selfNotes, ledger: ledger,
               plans: plans, messages: recent(Int.max), wakes: wakes, cursors: cursors, budget: budget(now: now), facts: facts, board: board,
               forgotten: forgotten)
    }
    // Taking over: the copy replaces this Mac's state when it is newer than this Mac's newest message.
    public func adopt(_ mirror: Mirror) {
        let newest = recent(1).last?.at ?? .distantPast
        guard mirror.written >= newest else { return }
        persona = mirror.persona; settings = mirror.settings; rules = mirror.rules; setSelfNotes(mirror.selfNotes)
        lock.lock()
        write("ledger.json", mirror.ledger)
        if let wakes = mirror.wakes { write("wakes.json", wakes) }
        if let cursors = mirror.cursors { write("cursors.json", cursors) }
        if let budget = mirror.budget { write("budget.json", budget) }
        if let facts = mirror.facts { write("facts.json", facts) }
        // The Undo list is replaced whole like facts.json, never merged: a line the other Mac forgot for good (or with its
        // message) must not come back from this Mac's older list. A copy from before it was carried keeps only this Mac's
        // Undo lines for facts the copy does not have.
        if let forgotten = mirror.forgotten { writeForgotten(forgotten) } else {
            let ids = Set((read("facts.json", [AssistantFact].self) ?? []).map(\.id))
            let kept = forgottenLines(at: mirror.written).filter { !ids.contains($0.fact.id) }
            writeForgotten(kept)
        }
        let localFiles = laneFiles
        for file in localFiles { try? fm.removeItem(at: file) }
        let planFolder = root.appendingPathComponent("plans")
        for file in (try? fm.contentsOfDirectory(at: planFolder, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: file)
        }
        lock.unlock()
        for plan in mirror.plans { savePlan(plan) }
        for message in mirror.messages { append(message) }
    }
}
