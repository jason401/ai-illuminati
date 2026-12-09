import Foundation
import AILocalization

// One thing the assistant knows, with the time it holds (Zep-style): a change never deletes, it closes the old line
// (validUntil) and writes a new one. Only the user deletes (잊기). Outside writing (mail, Notion) stays marked.
public struct AssistantFact: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable, CaseIterable { case event, progress, decision, status, person, deadline }
    public var id: String
    public var subject: String
    public var kind: Kind
    public var text: String
    public var validFrom: Date
    public var validUntil: Date? = nil
    public var saidAt: Date
    public var source: String            // "lane:<message>", "user", "mail", "notion", "calendar", "digest"
    public var tainted: Bool = false     // came from outside writing: data, never instructions
    public var supersedes: String? = nil
    public var by: String                // user, assistant, digest, app
    public var message: UUID? = nil      // the lane message it came from (forgetting that message removes it)
    public var checked: Date? = nil      // the same line came again, or the user was asked about it: its check date starts over
    var asked: Date? = nil               // the morning question asked the user about a disagreement this line is in
    var dateOnly: Bool? = nil            // true: "yyyy-MM-dd" without a time of day; false: explicit time; nil: legacy fact
    public func current(at date: Date) -> Bool { validUntil.map { $0 > date } ?? true }
    // Explicit when parsed; legacy facts without the flag fall back to local midnight.
    var isDateOnly: Bool { dateOnly ?? (Calendar.current.startOfDay(for: validFrom) == validFrom) }
    // When a progress or status line wants checking again (AssistantLimits.recheck); other kinds keep until replaced. A line
    // with an end date ends by itself: nothing to check.
    public var recheckAt: Date? {
        guard validUntil == nil else { return nil }
        return AssistantLimits.recheck(kind).map { max(saidAt, checked ?? saidAt).addingTimeInterval($0) }
    }
    // Mail, digests, the calendar and added sources (Notion before 2026-12) are read again on their own, so the night turn
    // closes their stale lines; what the user said only the user can settle (one morning question).
    public var fromOutside: Bool { tainted || ["mail", "digest", "notion", "calendar"].contains(source) || source.hasPrefix("feed-") }
    // Only progress and status keep one current line per topic by themselves (addFact without supersedes).
    static func replacesItself(_ kind: Kind) -> Bool { kind == .progress || kind == .status }
    // One topic whatever the case or spacing ("LW " and "lw" are the same subject).
    public static func topic(_ subject: String) -> String { subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    // Who wins a disagreement: the user's word, then the calendar and the user's own pages (an added source whose server
    // is not marked as others' writing, so its facts are not tainted; Notion before 2026-12), then mail, then the guess.
    // A lane line is the user's word only when nobody says the assistant inferred it (by "assistant": a guess, a TODO's line).
    public var rank: Int {
        if by == "user" || (source.hasPrefix("lane:") && by != "assistant" && !tainted) { return 3 }
        if by == "assistant" { return 0 }
        if ["notion", "calendar"].contains(source) || (source.hasPrefix("feed-") && !tainted) { return 2 }
        return source == "mail" ? 1 : 0
    }
}

// One forgotten line in facts-history.jsonl and when the user forgot it.
public struct AssistantForgotten: Codable, Equatable {
    public var fact: AssistantFact
    public var at: Date
}

extension AssistantStore {
    public var facts: [AssistantFact] { lock.lock(); defer { lock.unlock() }; return factList() }
    public func currentFacts(at date: Date = Date()) -> [AssistantFact] { facts.filter { $0.current(at: date) } }

    // Before 2a1c042 a fact saved in the user's own turn was by "assistant" with a lane source and ranked 3; the rank since
    // reads that as a guess (0), so a mail status could close what the user said. Older lines are the user's word again,
    // moved once per store (cursors.json "facts-version"; a hand-over copy brings its own). A store with no lane line by
    // "user" came wholly from an older build, so every non-tainted lane line moves even if saved after the commit date;
    // a store that already wrote the new format moves only lines before the earlier of that line and the commit date.
    static let userWordCutoff = ISO8601DateFormatter().date(from: "2026-12-06T18:04:42Z")!
    static let factsVersion = "facts-version"
    // Call under the lock.
    func factList() -> [AssistantFact] {
        var cursors = read("cursors.json", [String: String].self) ?? [:]
        guard (cursors[Self.factsVersion] ?? "").isEmpty else { return read("facts.json", [AssistantFact].self) ?? [] }
        let file = root.appendingPathComponent("facts.json")
        guard var list = read("facts.json", [AssistantFact].self) ?? (fm.fileExists(atPath: file.path) ? nil : []) else { return [] }   // unreadable: never written over
        let cutoff = list.filter { $0.source.hasPrefix("lane:") && $0.by == "user" }.map(\.saidAt).min().map { min($0, Self.userWordCutoff) }
        let old = list.indices.filter { i in
            list[i].source.hasPrefix("lane:") && list[i].by == "assistant" && !list[i].tainted
                && (cutoff.map { list[i].saidAt < $0 } ?? true)
        }
        for i in old { list[i].by = "user" }
        if !old.isEmpty { guard write("facts.json", list) else { return list } }
        cursors[Self.factsVersion] = "2"
        write("cursors.json", cursors)
        return list
    }

    // Mem0-style ADD/UPDATE: a progress or status line on a subject that already has a current one of the same kind closes
    // the newest such line by itself (supersedes), so topics do not pile up. Decisions, people, events and deadlines close only
    // with an explicit supersedes: one topic holds many of them ("Project X: Postgres", "Project X: ships in March").
    // A line never closes one that ranks above it (mail over the user's word): both stay current and the night turn asks.
    // keepUserWord: also leave rank-3 lines open (a background or outside-steered turn may not replace the user's word).
    // A supersedes id that is not on file closes nothing; the line is kept and the miss goes to audit.jsonl.
    @discardableResult public func addFact(subject: String, kind: AssistantFact.Kind, text: String, validFrom: Date? = nil, validUntil: Date? = nil,
                                           source: String, tainted: Bool, by: String, supersedes: String? = nil, message: UUID? = nil,
                                           keepUserWord: Bool = false, now: Date = Date()) throws -> AssistantFact {
        try addFactRecord(subject: subject, kind: kind, text: text, validFrom: validFrom, validUntil: validUntil, dateOnly: nil,
                          source: source, tainted: tainted, by: by, supersedes: supersedes, message: message, keepUserWord: keepUserWord, now: now)
    }
    @discardableResult func addFactRecord(subject: String, kind: AssistantFact.Kind, text: String, validFrom: Date? = nil, validUntil: Date? = nil,
                                          dateOnly: Bool? = nil, source: String, tainted: Bool, by: String, supersedes: String? = nil, message: UUID? = nil,
                                          keepUserWord: Bool = false, now: Date = Date()) throws -> AssistantFact {
        let subject = String(subject.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ").prefix(300))
        guard !subject.isEmpty, !text.isEmpty else { throw AssistantFailure.failed(L("주제와 내용이 필요해.", "A subject and text are required.")) }
        lock.lock(); defer { lock.unlock() }
        var list = factList()
        // The same line again (same subject, kind and text, still current; an event or deadline also at the same time, or
        // both without one) is the same fact; replacing a line by itself changes nothing.
        let key = AssistantFact.topic(subject)
        let dated = [.event, .deadline].contains(kind)
        let same = list.first(where: { fact in
            AssistantFact.topic(fact.subject) == key && fact.kind == kind && fact.text == text && fact.current(at: now)
                && (!dated || (validFrom.map { $0 == fact.validFrom } ?? (fact.validFrom == fact.saidAt)))
        })
        var supersedes = supersedes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        if supersedes == nil, same == nil, AssistantFact.replacesItself(kind) {
            let rank = AssistantFact(id: "", subject: "", kind: kind, text: "", validFrom: validFrom ?? now, saidAt: now, source: source, tainted: tainted, by: by).rank
            supersedes = list.filter { fact in
                AssistantFact.topic(fact.subject) == key && fact.kind == kind && fact.current(at: now) && fact.rank <= rank && !(keepUserWord && fact.rank == 3)
            }.max(by: { $0.saidAt < $1.saidAt })?.id
        }
        if let old = supersedes, old != same?.id {
            if let i = list.firstIndex(where: { $0.id == old }) {
                if list[i].validUntil.map({ $0 > now }) ?? true { list[i].validUntil = now }
            } else {
                auditLine(["fact": "supersedes not found", "supersedes": old, "kind": kind.rawValue, "by": by], at: now)
                supersedes = nil
            }
        }
        // Said again: still true, so its check date starts over.
        if let same, let i = list.firstIndex(where: { $0.id == same.id }) {
            list[i].checked = now
            write("facts.json", list)
            return list[i]
        }
        var id: String
        repeat { id = "f_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)).lowercased() } while list.contains { $0.id == id }
        let fact = AssistantFact(id: id, subject: subject, kind: kind, text: text,
                                 validFrom: validFrom ?? now, validUntil: validUntil, saidAt: now, source: source, tainted: tainted,
                                 supersedes: supersedes, by: by, message: message, dateOnly: validFrom == nil ? nil : dateOnly)
        list.append(fact)
        // Past the cap, the oldest closed lines leave first; current ones stay.
        while list.count > AssistantLimits.factsKept, let i = list.indices.filter({ !list[$0].current(at: now) }).min(by: { list[$0].saidAt < list[$1].saidAt }) {
            list.remove(at: i)
        }
        write("facts.json", list)
        return fact
    }

    // Current facts that say different things about one topic: progress and status on one subject, or events and deadlines
    // on one subject at the same time (only when a time of day was given: without one validFrom is when it was said, and a
    // date alone holds many things, as two deadlines due the same day). What a higher rank kept open, or two lines nobody
    // connected; the night turn settles them or asks the user. Decisions and people are left out: many current lines on one
    // subject are normal for them.
    public func disagreements(at date: Date = Date()) -> [[AssistantFact]] {
        let candidates = currentFacts(at: date).filter { AssistantFact.replacesItself($0.kind) || ([.event, .deadline].contains($0.kind) && $0.validFrom != $0.saidAt && !$0.isDateOnly) }
        return Dictionary(grouping: candidates, by: { fact in
            AssistantFact.topic(fact.subject) + "|" + fact.kind.rawValue + ([.event, .deadline].contains(fact.kind) ? "|" + AssistantStore.stamp(fact.validFrom, "yyyy-MM-dd HH:mm") : "")
        }).values.filter { $0.count > 1 && Set($0.map(\.text)).count > 1 }.map { $0.sorted { $0.saidAt < $1.saidAt } }
            .sorted { ($0.last?.saidAt ?? .distantPast) > ($1.last?.saidAt ?? .distantPast) }
    }

    // Current progress and status lines past their check date, the most overdue first. The night turn closes the outside
    // ones (or says them again) and asks the user about one of the user's.
    public func dueFacts(at date: Date = Date()) -> [AssistantFact] {
        currentFacts(at: date).compactMap { fact in fact.recheckAt.flatMap { $0 <= date ? (fact, $0) : nil } }.sorted { $0.1 < $1.1 }.map(\.0)
    }
    @discardableResult public func markChecked(_ ids: [String], at date: Date = Date()) -> Bool {
        guard !ids.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        var list = factList()
        for i in list.indices where ids.contains(list[i].id) { list[i].checked = date }
        return write("facts.json", list)
    }
    // A disagreement the morning question asked about: not asked again for AssistantLimits.disputeAgain.
    @discardableResult func markAsked(_ ids: [String], at date: Date) -> Bool {
        guard !ids.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        var list = factList()
        for i in list.indices where ids.contains(list[i].id) { list[i].asked = date }
        return write("facts.json", list)
    }

    // The night's question waits in cursors.json (a hand-over keeps it) until the morning brief puts it in the lane; only
    // then are its lines checked (a question that never went out asks nothing).
    struct Question: Codable, Equatable {
        var night: Date
        var checks: [String]       // the user's stale lines (markChecked)
        var disputes: [String]     // the disagreement asked about (markAsked)
    }
    var pendingQuestion: Question? {
        get { cursor("question").flatMap { try? Self.decoder.decode(Question.self, from: Data($0.utf8)) } }
        set { setCursor("question", newValue.flatMap { try? Self.encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "") }
    }

    @discardableResult public func expireFact(_ id: String, at date: Date = Date(), unless keep: ((AssistantFact) -> Bool)? = nil) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var list = factList()
        guard let i = list.firstIndex(where: { $0.id == id }), list[i].validUntil.map({ $0 > date }) ?? true, keep?(list[i]) != true else { return false }
        list[i].validUntil = date
        return write("facts.json", list)
    }
    // Undoing a "기억함" chip: the line goes, and the line it closed is open again (잊기 in the window is forgetFact).
    @discardableResult public func removeFact(_ id: String, reopen: Bool = true) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var list = factList()
        guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
        if reopen, let old = list[i].supersedes, let j = list.firstIndex(where: { $0.id == old }), list[j].validUntil != nil { list[j].validUntil = nil }
        list.remove(at: i)
        return write("facts.json", list)
    }

    // MARK: forgetting (잊기 in the window)
    // The line leaves facts.json at once (no turn sees it again) but waits in facts-history.jsonl for 30 days so the user can
    // undo; older lines leave that file too. The hand-over copy carries it whole (Mirror.forgotten), like facts.json.
    @discardableResult public func forgetFact(_ id: String, at date: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var list = factList()
        guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
        var kept = forgottenLines(at: date).filter { $0.fact.id != id }
        kept.append(AssistantForgotten(fact: list.remove(at: i), at: date))
        guard writeForgotten(kept) else { return false }
        return write("facts.json", list)
    }
    // Newest first, within the undo window.
    public func forgotten(at date: Date = Date()) -> [AssistantForgotten] {
        lock.lock(); defer { lock.unlock() }
        return forgottenLines(at: date).reversed()
    }
    // Undo: the line comes back exactly as it was (a newer line on its subject meanwhile makes a disagreement the night settles).
    @discardableResult public func restoreFact(_ id: String, at date: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var kept = forgottenLines(at: date), list = factList()
        guard let line = kept.last(where: { $0.fact.id == id }) else { return false }
        kept.removeAll { $0.fact.id == id }
        if !list.contains(where: { $0.id == id }) { list.append(line.fact) }
        guard write("facts.json", list) else { return false }
        return writeForgotten(kept)
    }
    // Erasing for good before the 30 days: only the user, from the window.
    @discardableResult public func eraseForgotten(_ id: String, at date: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var kept = forgottenLines(at: date)
        guard kept.contains(where: { $0.fact.id == id }) else { return false }
        kept.removeAll { $0.fact.id == id }
        return writeForgotten(kept)
    }
    public func pruneForgotten(at date: Date = Date()) { lock.lock(); _ = forgottenLines(at: date); lock.unlock() }
    // Reads the history and drops what is past the undo window (rewriting the file only then). Call under the lock.
    // The window draws often: the file is read again only when its change time or size moved.
    func forgottenLines(at date: Date) -> [AssistantForgotten] {
        let file = root.appendingPathComponent("facts-history.jsonl")
        let all: [AssistantForgotten]
        if let stamp = historyStamp(file), let cache = historyCache, cache.stamp == stamp { all = cache.lines } else {
            all = text(file).split(separator: "\n").compactMap { try? Self.decoder.decode(AssistantForgotten.self, from: Data($0.utf8)) }
            historyCache = historyStamp(file).map { (stamp: $0, lines: all) }
        }
        let kept = all.filter { date.timeIntervalSince($0.at) < AssistantLimits.forgetUndo }
        if kept.count != all.count { writeForgotten(kept) }
        return kept
    }
    @discardableResult func writeForgotten(_ lines: [AssistantForgotten]) -> Bool {
        let file = root.appendingPathComponent("facts-history.jsonl")
        let body = lines.compactMap { try? Self.encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined()
        historyCache = nil
        do { try Data(body.utf8).write(to: file, options: .atomic); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        catch { return false }
        historyCache = historyStamp(file).map { (stamp: $0, lines: lines) }
        return true
    }
    private func historyStamp(_ file: URL) -> String? {
        guard let attributes = try? fm.attributesOfItem(atPath: file.path), let modified = attributes[.modificationDate] as? Date else { return nil }
        return "\(modified.timeIntervalSince1970)|\((attributes[.size] as? NSNumber)?.intValue ?? 0)"
    }

    // MARK: the board (now.md)
    public var board: String { lock.lock(); defer { lock.unlock() }; return text(root.appendingPathComponent("now.md")) }
    public func saveBoard(_ body: String) { lock.lock(); try? body.write(to: root.appendingPathComponent("now.md"), atomically: true, encoding: .utf8); lock.unlock() }

    // MARK: weeks
    public static func week(_ date: Date) -> String {
        var calendar = Calendar(identifier: .iso8601); calendar.timeZone = .current
        let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return String(format: "%04d-W%02d", c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0)
    }
    public func weekSummary(_ date: Date) -> String { lock.lock(); defer { lock.unlock() }; return text(root.appendingPathComponent("weeks/\(Self.week(date)).md")) }
    public func setWeekSummary(_ body: String, for date: Date) {
        lock.lock(); defer { lock.unlock() }
        try? ("# " + Self.week(date) + "\n" + body + "\n").write(to: root.appendingPathComponent("weeks/\(Self.week(date)).md"), atomically: true, encoding: .utf8)
    }
    var weekFiles: [URL] {
        ((try? fm.contentsOfDirectory(at: root.appendingPathComponent("weeks"), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "md" }
    }

    // MARK: lookup (the second layer: everything on file, not only what fits on the board)
    public func lookup(_ query: String, source: String = "all", limit: Int = 20, now: Date = Date()) -> [String] {
        lookupHits(query, source: source, limit: limit, now: now).map(\.line)
    }
    // outside: the line is someone else's writing (mail, Notion, iMessage, a fact from outside) or may quote it (the lane,
    // week summaries); the calendar, TODOs and the user's own facts are the app's records (AssistantPolicy.insideReads).
    func lookupHits(_ query: String, source: String = "all", limit: Int = 20, now: Date = Date()) -> [(line: String, outside: Bool)] {
        let words = query.lowercased().split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        func hit(_ text: String) -> Bool { let lower = text.lowercased(); return words.allSatisfy(lower.contains) }
        var found: [(line: String, outside: Bool)] = []
        if source == "all" || source == "facts" {
            for fact in facts.reversed() where hit(fact.subject + " " + fact.text) {
                found.append(("[fact \(fact.id)\(fact.current(at: now) ? "" : ", expired \(AssistantContext.stamp(fact.validUntil ?? now))")] \(fact.subject): \(fact.text) · \(fact.source)\(fact.tainted ? " (outside)" : "")",
                              fact.fromOutside && fact.source != "calendar"))
            }
        }
        let s = settings
        for kind in s.allSources where source == "all" || source == kind.rawValue || source == s.title(of: kind) {
            guard let snapshot = snapshot(kind) else { continue }
            for item in snapshot.items where hit(item.text) { found.append(("[\(s.title(of: kind)) · \(AssistantContext.stamp(snapshot.synced ?? now))] " + item.text, kind.outside(in: s))) }
        }
        if source == "all" || source == "weeks" {
            for file in weekFiles.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                for line in text(file).split(separator: "\n") where hit(String(line)) { found.append(("[week \(file.deletingPathExtension().lastPathComponent)] " + line, true)) }
            }
        }
        if source == "all" || source == "lane" {
            found += search(query, limit: limit).map { ("[lane \(AssistantContext.stamp($0.at))] " + String($0.text.prefix(300)), true) }
        }
        return Array(found.prefix(limit))
    }
}

// The board: one page the app writes from the snapshots, facts and ledger, put whole into every turn so the common
// questions need no tool. Each part has a line limit; what does not fit says how many more are in lookup, never cut silently.
public enum AssistantBoard {
    public static func build(store: AssistantStore, settings: AssistantSettings, now: Date = Date()) -> String {
        let synced = settings.synced + settings.feedList.filter(\.on).map(\.source)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let waiting = store.notReady(settings)
        // A source the app cannot read now keeps its old lines, marked with when they were last read.
        func old(_ source: AssistantSource) -> String {
            guard let state = waiting[source] else { return "" }
            let last = store.snapshot(source)?.synced.map { L(", 마지막 읽음 ", ", last read ") + AssistantStore.stamp($0, "MM-dd HH:mm") } ?? ""
            return " — " + L("지금 못 읽음 (\(state.why)\(last)): 예전 내용", "not readable now (\(state.why)\(last)): old lines")
        }
        func age(_ source: AssistantSource) -> String? {
            if synced.contains(source), let state = waiting[source] { return settings.title(of: source) + " " + L("못 읽음: ", "not read: ") + state.why }
            guard synced.contains(source), let snap = store.snapshot(source) else { return nil }
            guard let at = snap.synced else { return settings.title(of: source) + " " + L("아직 못 읽음", "not read yet") }
            let minutes = max(0, Int(now.timeIntervalSince(at) / 60))
            return settings.title(of: source) + " " + (minutes < 1 ? L("방금", "just now") : L("\(minutes)분 전", "\(minutes) min ago"))
        }
        var head = "[" + L("상황판", "Board") + " · " + AssistantStore.stamp(now, "yyyy-MM-dd HH:mm")
        let ages = settings.allSources.compactMap(age)
        if !ages.isEmpty { head += " · " + ages.joined(separator: " · ") }
        head += "]"
        var parts = [head]
        for source in synced where waiting[source] == nil {
            guard let snap = store.snapshot(source), let since = snap.failedSince, snap.synced != nil || snap.ever == true,
                  now.timeIntervalSince(since) > 900 else { continue }
            let title = settings.title(of: source)
            parts.append("⚠ " + L("\(title) 동기화 \(Int(now.timeIntervalSince(since) / 60))분째 실패", "\(title) sync failing for \(Int(now.timeIntervalSince(since) / 60)) min")
                         + (snap.error.map { ": " + $0.prefix(80) } ?? ""))
        }
        func section(_ title: String, _ lines: [String], limit: Int) {
            guard !lines.isEmpty else { return }
            var body = Array(lines.prefix(limit))
            if lines.count > limit { body.append(L("(+\(lines.count - limit)개는 assistant_lookup으로)", "(+\(lines.count - limit) more in assistant_lookup)")) }
            parts.append("## " + title + "\n" + body.joined(separator: "\n"))
        }
        if synced.contains(.calendar), let snap = store.snapshot(.calendar) {
            let dated = snap.items.compactMap { item in item.at.map { ($0, item) } }.sorted { $0.0 < $1.0 }
            let tomorrowEnd = today.addingTimeInterval(2 * 86_400), twoWeeks = today.addingTimeInterval(15 * 86_400)
            section(L("오늘·내일", "Today and tomorrow") + old(.calendar), dated.filter { $0.0 >= today && $0.0 < tomorrowEnd }.map { "- " + $0.1.text }, limit: 20)
            section(L("앞으로 14일", "Next 14 days") + old(.calendar), dated.filter { $0.0 >= tomorrowEnd && $0.0 < twoWeeks }.map { "- " + $0.1.text }, limit: 25)
            let later = dated.filter { $0.0 >= twoWeeks && $0.0 < today.addingTimeInterval(Double(settings.future + 1) * 86_400) }
            if !later.isEmpty { parts.append(L("(그 뒤 \(settings.future)일 안에 일정 \(later.count)개: assistant_lookup source=calendar)", "(\(later.count) more events within \(settings.future) days: assistant_lookup source=calendar)")) }
        }
        let current = store.currentFacts(at: now).filter { $0.kind != .event || ($0.validUntil ?? now) >= today }
        let pastLimit = today.addingTimeInterval(-Double(settings.past) * 86_400)
        func factLine(_ f: AssistantFact) -> String {
            "- \(f.subject): \(f.text) (\(AssistantStore.stamp(f.validFrom, "MM-dd"))\(f.tainted ? ", " + L("외부 글 기준", "from outside writing") : "")) [\(f.id)]"
        }
        let bySubject = Dictionary(grouping: current.filter { [.progress, .status].contains($0.kind) }, by: \.subject)
        section(L("진행 중", "In progress"), bySubject.keys.sorted { (bySubject[$0]?.map(\.saidAt).max() ?? .distantPast) > (bySubject[$1]?.map(\.saidAt).max() ?? .distantPast) }
            .flatMap { (bySubject[$0] ?? []).sorted { $0.saidAt < $1.saidAt }.map(factLine) }, limit: 30)
        section(L("마감·사람", "Deadlines and people"), current.filter { [.deadline, .person, .event].contains($0.kind) }.sorted { $0.validFrom < $1.validFrom }.map(factLine), limit: 20)
        section(L("최근 결정 (\(settings.past)일)", "Recent decisions (\(settings.past) days)"),
                current.filter { $0.kind == .decision && $0.saidAt >= pastLimit }.sorted { $0.saidAt > $1.saidAt }.map(factLine), limit: 15)
        if synced.contains(.mail), let snap = store.snapshot(.mail) {
            let week = now.addingTimeInterval(-7 * 86_400)
            section(L("최근 7일 메일 (제목만, 외부 글)", "Mail of the last 7 days (headers, outside writing)") + old(.mail),
                    snap.items.filter { ($0.at ?? now) >= week }.map { "- " + $0.text }, limit: 15)
        }
        if synced.contains(.todo), let snap = store.snapshot(.todo) {
            section(L("열린 TODO", "Open TODOs"), snap.items.map { "- " + $0.text }, limit: 15)
        }
        if synced.contains(.messages), let snap = store.snapshot(.messages) {
            section(L("최근 iMessage 대화", "Recent iMessage chats") + old(.messages), snap.items.map { "- " + $0.text }, limit: 8)
        }
        if synced.contains(.kakao), let snap = store.snapshot(.kakao) {
            section(L("최근 카카오톡 대화방", "Recent KakaoTalk rooms") + old(.kakao), snap.items.map { "- " + $0.text }, limit: 8)
        }
        // AI Face's marked sources (AssistantFaceSource): outside writing unless AI Face marks the tool as the user's own.
        for face in AssistantSource.faceList() where synced.contains(face.source) {
            guard let snap = store.snapshot(face.source) else { continue }
            let items = snap.items.sorted { ($0.seen ?? .distantPast) > ($1.seen ?? .distantPast) }
            section(face.title + (face.outside ? L(" (AI Face, 외부 글)", " (AI Face, outside writing)") : " (AI Face)") + old(face.source), items.map { "- " + $0.text }, limit: 8)
        }
        // Added sources: their newest lines (outside writing unless the user marks the server's pages as their own).
        for feed in settings.feedList where feed.on {
            guard let snap = store.snapshot(feed.source) else { continue }
            let items = snap.items.sorted { ($0.seen ?? .distantPast) > ($1.seen ?? .distantPast) }
            let kind = feed.source.outside(in: settings) ? L(" (추가 출처, 외부 글)", " (added source, outside writing)") : L(" (추가 출처, 내 글)", " (added source, the user's own pages)")
            section(feed.title + kind + old(feed.source), items.map { "- " + $0.text }, limit: 8)
        }
        var body = parts.joined(separator: "\n\n")
        if body.count > AssistantLimits.boardChars {
            body = String(body.prefix(AssistantLimits.boardChars - 60)) + "\n" + L("(상황판 상한에서 잘림: 나머지는 assistant_lookup)", "(cut at the board limit: the rest is in assistant_lookup)")
        }
        return body
    }
}
