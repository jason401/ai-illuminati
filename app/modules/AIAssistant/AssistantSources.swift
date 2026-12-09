import Foundation
import CryptoKit
import AILocalization

// What the app read from one source, one line per item: the id is the line's content hash (AI Face numbers its lines
// per answer, #e1 #m1, so those are not ids), `at` the item's own time when the line has one.
public struct SourceItem: Codable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var at: Date? = nil
    public var seen: Date? = nil         // when a read first had it (nil: it was there at the first read); a routine's new lines
    public init(id: String, text: String, at: Date? = nil) { self.id = id; self.text = text; self.at = at }
}

public struct SourceSnapshot: Codable, Equatable {
    public var source: AssistantSource
    public var items: [SourceItem] = []
    public var synced: Date? = nil       // the last good read
    public var tried: Date? = nil
    public var failedSince: Date? = nil
    public var error: String? = nil
    public var ever: Bool? = nil         // read well at least once (a source never connected is not "failing")
}

// One changed line, waiting for the digest.
public struct SourceChange: Codable, Equatable {
    public var source: AssistantSource
    public var change: String            // "+" new, "-" gone
    public var text: String
    public var at: Date
    public init(source: AssistantSource, change: String, text: String, at: Date) { self.source = source; self.change = change; self.text = text; self.at = at }
}

// Reading (the App's closures, AI Face and Notion) happens outside; here the lines become items and diffs. The queries
// are the app's own, fixed ones: nothing an AI wrote decides what is read.
public enum AssistantSources {
    static func hash(_ text: String) -> String { String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16)) }

    // "MM-dd" on a line, with the year that puts it nearest to now (AI Face leaves the year out).
    static func date(in line: String, now: Date) -> Date? {
        guard let match = line.range(of: #"\b(\d{2})-(\d{2})\b(?:\s+\w{3})?(?:\s+(\d{1,2}):(\d{2}))?"#, options: .regularExpression) else { return nil }
        let parts = line[match].split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).map(String.init)
        guard parts.count >= 2, let month = Int(parts[0]), let day = Int(parts[1]), (1...12).contains(month), (1...31).contains(day) else { return nil }
        let numbers = parts.dropFirst(2).compactMap { Int($0) }
        let calendar = Calendar.current
        let year = calendar.component(.year, from: now)
        let options = [year - 1, year, year + 1].compactMap { y in
            calendar.date(from: DateComponents(year: y, month: month, day: day, hour: numbers.count == 2 ? numbers[0] : 0, minute: numbers.count == 2 ? numbers[1] : 0))
        }
        return options.min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
    }

    // calendar_events: "- 12-05 Sat 15:00–15:30 Title [Calendar] #e2"
    public static func calendarItems(_ text: String, now: Date = Date()) -> [SourceItem] {
        text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.map { raw in
            let line = String(raw.dropFirst(2)).replacingOccurrences(of: #"\s+#e\d+\s*$"#, with: "", options: .regularExpression)
            return SourceItem(id: hash("c" + line), text: line, at: date(in: line, now: now))
        }
    }
    // mail_messages: "- #m1 12-05 Sat 12:35 [unread] Sender <a@b>: Subject [Account]" (reading a mail is not a change)
    public static func mailItems(_ text: String, now: Date = Date()) -> [SourceItem] {
        text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.map { raw in
            let line = String(raw.dropFirst(2)).replacingOccurrences(of: #"^#m\d+\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "[unread] ", with: "")
            return SourceItem(id: hash("m" + line), text: line, at: date(in: line, now: now))
        }
    }
    // kakao_chats: "- Mom · 1:1 · 오후 3:12 [unread 2] (open) : 밥 먹었어?" between AI Face's data marks. The unread count
    // and the open window are left out of the id: reading the room on the phone is not a new message.
    public static func kakaoItems(_ text: String) -> [SourceItem] {
        text.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.map { raw in
            let line = String(raw.dropFirst(2))
            var key = line   // the marks sit just before the preview's ": "; the name and the message keep theirs
            if let marks = key.range(of: #"(\[unread \d+\] (\(open\) )?|\(open\) ): "#, options: .regularExpression) { key.replaceSubrange(marks, with: ": ") }
            return SourceItem(id: hash("k" + key), text: line)
        }
    }
    // Lines the App already made ("- …"): TODOs, Notion pages, iMessage chats. `id|text` keeps a stable id.
    public static func lineItems(_ lines: [String], prefix: String) -> [SourceItem] {
        lines.map { line in
            if let cut = line.range(of: "|") , !line[..<cut.lowerBound].contains(" ") {
                return SourceItem(id: prefix + String(line[..<cut.lowerBound]), text: String(line[cut.upperBound...]))
            }
            return SourceItem(id: hash(prefix + line), text: line)
        }
    }
}

extension AssistantStore {
    public func snapshot(_ source: AssistantSource) -> SourceSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return read("snapshots/\(source.rawValue).json", SourceSnapshot.self)
    }

    // A read's result. Items: what came back (nil: the read failed, the old items stay). The first good read only learns
    // what is there; later ones return what changed and queue it for the digest.
    @discardableResult public func applySync(_ source: AssistantSource, items: [SourceItem]?, error: String? = nil, now: Date = Date()) -> [SourceChange] {
        lock.lock(); defer { lock.unlock() }
        var snap = read("snapshots/\(source.rawValue).json", SourceSnapshot.self) ?? SourceSnapshot(source: source)
        snap.tried = now
        guard let items else {
            if snap.failedSince == nil { snap.failedSince = now }
            snap.error = error.map { String($0.prefix(200)) }
            write("snapshots/\(source.rawValue).json", snap)
            return []
        }
        var unique: [SourceItem] = [], seen = Set<String>()
        for item in items where seen.insert(item.id).inserted { unique.append(item) }
        let before = Dictionary(snap.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A read that suddenly comes back empty is a glitch far more often than a wiped calendar: keep the old items.
        if unique.isEmpty && before.count > 20 {
            if snap.failedSince == nil { snap.failedSince = now }
            snap.error = L("빈 결과", "empty result")
            write("snapshots/\(source.rawValue).json", snap)
            return []
        }
        let learning = snap.synced == nil
        for i in unique.indices {
            if learning { unique[i].seen = nil } else if let old = before[unique[i].id] { unique[i].seen = old.seen } else { unique[i].seen = now }
        }
        snap.items = unique; snap.synced = now; snap.failedSince = nil; snap.error = nil; snap.ever = true
        write("snapshots/\(source.rawValue).json", snap)
        guard !learning else { return [] }
        let after = Set(unique.map(\.id))
        var changes = unique.filter { before[$0.id] == nil }.map { SourceChange(source: source, change: "+", text: $0.text, at: now) }
        changes += before.values.filter { !after.contains($0.id) }
            .map { SourceChange(source: source, change: "-", text: $0.text, at: now) }
        guard !changes.isEmpty else { return [] }
        var queue = read("digest.json", [SourceChange].self) ?? []
        queue += changes
        write("digest.json", Array(queue.suffix(300)))
        return changes
    }
    // Lines a routine has not seen: new in its sources since `since`, newest last, as "[title] text".
    func newLines(_ sources: [AssistantSource], since: Date, titles: (AssistantSource) -> String, limit: Int = 40) -> [(source: AssistantSource, line: String)] {
        var found: [(Date, AssistantSource, String)] = []
        for source in sources {
            guard let snap = snapshot(source) else { continue }
            for item in snap.items { if let seen = item.seen, seen > since { found.append((seen, source, "[\(titles(source))] " + item.text)) } }
        }
        return found.sorted { $0.0 < $1.0 }.suffix(limit).map { ($0.1, $0.2) }
    }
    public var pendingChanges: [SourceChange] { lock.lock(); defer { lock.unlock() }; return read("digest.json", [SourceChange].self) ?? [] }
    // The digest took these; the rest (also lines that came while it ran) stay for the next. By value, not by count:
    // the 300-line cap may have cut the front of the queue meanwhile.
    public func takeChanges(_ taken: [SourceChange]) {
        lock.lock(); defer { lock.unlock() }
        var queue = read("digest.json", [SourceChange].self) ?? []
        for change in taken { if let i = queue.firstIndex(of: change) { queue.remove(at: i) } }
        write("digest.json", queue)
    }
}
