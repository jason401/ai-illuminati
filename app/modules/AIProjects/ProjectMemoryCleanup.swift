import Foundation
import AIAccounts
import AILocalization

// The meeting cleanup of project memory, the saving half (the meeting itself: AIChat). The meeting changes no file:
// it hands back a list of edits, and the app keeps only those that rest on evidence it actually sent (a chat id or a
// commit hash), that the meeting agreed on (the rest wait for the next cleanup), that touch notes still active and
// bring back no text the user deleted for good; at most `maxEdits` at once. Then the app's own rule folds old work
// logs into one line per week. Everything is one batch (the meeting id) in memory-history.jsonl, undone as a whole
// with ProjectMemoryStore.undo(batch:), and each cleanup is recorded in projects/<id>/memory-cleanups.json.
// The meeting may change a note's kind only from progress to log (finished work): any other kind change (a decision
// becoming a log drops out of the instructions after 14 days) is kept in the record as `held`, for the user's Apply or
// Reject in the Inbox (ProjectMemoryKindChange; AIChat shows it), and applied then under the meeting's batch.
public struct ProjectMemoryEdit: Codable, Equatable {
    public enum Kind: String, Codable, CaseIterable {
        case merge      // several notes into one new note (`text`), the others archived
        case fix, shorten   // one note replaced by `text` (a fix may change its kind: finished progress becomes a log;
                            // other kind changes wait for the user)
        case archive    // the notes in `ids` to the archive
        case add        // a new note (`text`, `noteKind`)
        case verify     // checked (`verified` true) or a guess again
        case resolve    // a contradiction: `keep` stays, the other notes in `ids` are archived
    }
    public var kind: Kind
    public var ids: [String]        // full ids or their first 8 characters, as the meeting saw them
    public var keep: String?
    public var text: String?
    public var noteKind: ProjectMemoryNote.Kind?
    public var verified: Bool?
    public var evidence: [String]   // chat ids or commit hashes from the meeting's material
    public var agreed: Bool

    public init(kind: Kind, ids: [String] = [], keep: String? = nil, text: String? = nil, noteKind: ProjectMemoryNote.Kind? = nil,
                verified: Bool? = nil, evidence: [String], agreed: Bool) {
        self.kind = kind; self.ids = ids; self.keep = keep; self.text = text; self.noteKind = noteKind
        self.verified = verified; self.evidence = evidence; self.agreed = agreed
    }
}

// One cleanup, as the info tab shows it: when, who met, what changed, what waits for the next one.
public struct ProjectMemoryCleanupRecord: Codable, Equatable, Identifiable {
    public struct Dropped: Codable, Equatable { public var edit: ProjectMemoryEdit; public var reason: String }
    public var id: UUID             // the meeting id, also the history batch
    public var at: Date
    public var attendees: [String]
    public var merged = 0, fixed = 0, archived = 0, added = 0
    public var deferred: [ProjectMemoryEdit] = []   // not agreed, or over the limit: for the next cleanup
    public var dropped: [Dropped] = []
    public var manual = false
    public var held: [ProjectMemoryKindChange]?     // kind changes waiting for the user (nil in records before them)
}

// A cleanup's agreed merge or fix that would change a note's kind other than progress → log: the notes as the meeting
// saw them and the note that would take their place. Apply saves it only while those notes are still so and the
// cleanup is not undone.
public struct ProjectMemoryKindChange: Codable, Equatable, Identifiable {
    public var project: String          // the project key (SidebarProjects.key)
    public var meeting: UUID            // the cleanup, also the history batch it is saved under
    public var at: Date
    public var merge: Bool
    public var before: [ProjectMemoryNote]
    public var note: ProjectMemoryNote  // its id stays, so a second Apply finds the first
    public var evidence: [String]
    public var decidedAt: Date?
    public var applied: Bool?
    public var id: UUID { note.id }
}

public enum ProjectMemoryCleanup {
    public static let maxEdits = 30
    public static let logDays = 14          // committed work logs older than this become one line per ISO week
    public static let weekDays = 30         // weekly lines older than this go to the archive
    public static let interval: TimeInterval = 86_400
    public static let minAnswers = 5
    public static let fullShare = 0.8       // of ProjectMemoryStore.budget

    public enum Outcome: Equatable { case applied(ProjectMemoryCleanupRecord), refused(String) }

    static func file(_ project: String) -> URL { ProjectMemoryStore.folder(project).appendingPathComponent("memory-cleanups.json") }
    private static func attemptFile(_ project: String) -> URL {
        ProjectMemoryStore.folder(project).appendingPathComponent("memory-cleanup-attempt.json")
    }
    private static let lock = NSLock()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .prettyPrinted]; return e
    }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    // Every cleanup of the project, oldest first.
    public static func records(_ project: String) -> [ProjectMemoryCleanupRecord] {
        lock.lock(); defer { lock.unlock() }
        return read(project)
    }
    public static func last(_ project: String) -> ProjectMemoryCleanupRecord? { records(project).last }

    // Save before calling any AI. An interrupted or failed meeting still counts as an attempt.
    public static func recordAttempt(_ project: String, at: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        do {
            let file = attemptFile(project)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try encoder.encode(at).write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    public static func pending(_ project: String) -> [ProjectMemoryEdit] {
        let edits = last(project)?.deferred ?? []
        let history = ProjectMemoryStore.shared.history(project)
        let marks = ProjectMemoryStore.deleted(history)
        return edits.filter { edit in
            edit.text.map { $0.count <= ProjectMemoryStore.textLimit && !containsDeletedText($0, marks: marks) } ?? true
        }
    }

    private static func read(_ project: String) -> [ProjectMemoryCleanupRecord] {
        guard let records = (try? Data(contentsOf: file(project))).flatMap({ try? decoder.decode([ProjectMemoryCleanupRecord].self, from: $0) }),
              !records.isEmpty else { return [] }
        return removingDeleted(from: records, project: project)
    }

    // Repair records left behind by older versions, even when the file cannot yet be rewritten.
    private static func removingDeleted(from records: [ProjectMemoryCleanupRecord], project: String) -> [ProjectMemoryCleanupRecord] {
        let history = ProjectMemoryStore.shared.history(project)
        let marks = ProjectMemoryStore.deleted(history)
        let ids = Set(history.flatMap(\.notes).filter { $0.state == .deleted }.map(\.id))
        let clean = redacted(records, ids: ids, marks: marks)
        if clean != records { try? write(clean, project) }
        return clean
    }

    // Match the lock order of apply and decideKind so a deletion cannot race a cleanup record write.
    static func deleting(_ body: () -> ProjectMemoryStore.Outcome) -> ProjectMemoryStore.Outcome {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    static func purge(_ project: String, ids: Set<UUID>, marks: Set<String>) throws {
        let data: Data
        do { data = try Data(contentsOf: file(project)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return }
        let records = try decoder.decode([ProjectMemoryCleanupRecord].self, from: data)
        let clean = redacted(records, ids: ids, marks: marks)
        if clean != records { try write(clean, project) }
    }

    private static func redacted(_ records: [ProjectMemoryCleanupRecord], ids: Set<UUID>,
                                 marks: Set<String>) -> [ProjectMemoryCleanupRecord] {
        guard !ids.isEmpty || !marks.isEmpty else { return records }
        func deleted(_ note: ProjectMemoryNote) -> Bool {
            ids.contains(note.id) || containsDeletedText(note.text, marks: marks)
        }
        func mentionsDeleted(_ edit: ProjectMemoryEdit) -> Bool {
            (edit.ids + [edit.keep].compactMap { $0 }).contains { id in
                let key = id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                return key.count >= 8 && ids.contains { $0.uuidString.hasPrefix(key) }
            } || edit.text.map { containsDeletedText($0, marks: marks) } == true
        }
        return records.map { record in
            var clean = record
            clean.held?.removeAll { deleted($0.note) || $0.before.contains(where: deleted) }
            clean.deferred.removeAll(where: mentionsDeleted)
            for i in clean.dropped.indices where mentionsDeleted(clean.dropped[i].edit) { clean.dropped[i].edit.text = nil }
            return clean
        }
    }
    private static func write(_ records: [ProjectMemoryCleanupRecord], _ project: String) throws {
        try FileManager.default.createDirectory(at: ProjectMemoryStore.folder(project), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try encoder.encode(records).write(to: file(project), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(project).path)
    }

    // Time for a cleanup: asked for by hand; or a day since the last one (or never one) with at least `minAnswers`
    // project answers since; or the active notes over 80% of what an instruction carries. `answers`: the project
    // chats' answers since `last(project)?.at` (the chat counts them); `size`: one note's line as the AIs get it.
    public static func due(_ project: String, answers: Int, manual: Bool = false, now: Date = Date(),
                           size: (ProjectMemoryNote) -> Int = { $0.text.count + 40 }) -> Bool {
        if manual { return true }
        lock.lock()
        let last = read(project).last?.at
        let attempt = (try? Data(contentsOf: attemptFile(project))).flatMap { try? decoder.decode(Date.self, from: $0) }
        lock.unlock()
        if let last, now.timeIntervalSince(last) < interval { return false }
        if let attempt, last.map({ attempt > $0 }) ?? true, now.timeIntervalSince(attempt) < 3_600 { return false }
        if answers >= minAnswers { return true }
        let used = ProjectMemoryStore.shared.notes(project).filter { $0.state == .active }.reduce(0) { $0 + size($1) + 1 }
        return Double(used) > Double(ProjectMemoryStore.budget) * fullShare
    }

    // Applies a meeting's edits. `chats`, `commits`: the evidence the meeting was given; `meeting`: its id, the batch.
    public static func apply(_ edits: [ProjectMemoryEdit], meeting: UUID, attendees: [String], chats: Set<UUID>, commits: [String],
                             project: String, manual: Bool = false, now: Date = Date()) -> Outcome {
        lock.lock(); defer { lock.unlock() }
        var records = read(project)
        if records.contains(where: { $0.id == meeting }) { return .refused("This cleanup was already applied.") }
        var record = ProjectMemoryCleanupRecord(id: meeting, at: now, attendees: attendees, manual: manual)
        let hashes = commits.map { $0.lowercased() }
        func found(_ evidence: String) -> String? {
            let e = evidence.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let id = UUID(uuidString: e), chats.contains(id) { return id.uuidString }
            guard e.count >= 7, e.allSatisfy(\.isHexDigit) else { return nil }
            return hashes.first { $0.hasPrefix(e) }
        }
        let prior = records.flatMap { $0.held ?? [] }.filter { $0.decidedAt == nil || $0.applied == false }
        var repeated = false
        let failure = ProjectMemoryStore.shared.batch(project) { notes, history in
            if history.contains(where: { $0.batch == meeting }) { repeated = true; return [] }
            let marks = ProjectMemoryStore.deleted(history)
            var lines: [ProjectMemoryChange] = [], applied = 0
            func line(_ action: String, _ note: ProjectMemoryNote, others: [ProjectMemoryNote]? = nil, evidence: [String]? = nil) {
                lines.append(ProjectMemoryChange(at: now, action: action, note: note, by: ProjectMemoryChange.byMeeting, batch: meeting,
                                                 others: others?.isEmpty == true ? nil : others, evidence: evidence))
            }
            func index(_ id: String) -> Int? {
                let s = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let full = UUID(uuidString: s) { return notes.firstIndex { $0.id == full && $0.state != .deleted } }
                guard s.count >= 8 else { return nil }
                let hits = notes.indices.filter { notes[$0].state != .deleted && notes[$0].id.uuidString.lowercased().hasPrefix(s) }
                return hits.count == 1 ? hits[0] : nil
            }
            func archive(_ i: Int, by replacement: UUID?) -> ProjectMemoryNote {
                notes[i].state = .archived; notes[i].archivedAt = now; notes[i].replacedBy = replacement
                return notes[i]
            }
            let addedKinds = Dictionary(grouping: edits.filter {
                $0.kind == .add && $0.ids.isEmpty && $0.agreed && $0.evidence.contains { found($0) != nil }
            }.compactMap { edit -> (String, ProjectMemoryNote.Kind)? in
                guard let text = edit.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                      text.count <= ProjectMemoryStore.textLimit, !containsDeletedText(text, marks: marks) else { return nil }
                return (ProjectMemoryStore.mark(text), edit.noteKind ?? .decision)
            }, by: { $0.0 })
            for edit in edits {
                func drop(_ reason: String) { record.dropped.append(.init(edit: edit, reason: reason)) }
                let evidence = Array(Set(edit.evidence.compactMap(found))).sorted()
                guard !evidence.isEmpty else { drop("no evidence from the material"); continue }
                let picked = edit.ids.map(index)
                guard !picked.contains(nil) else { drop("no such note"); continue }
                var targets: [Int] = []
                for i in picked.compactMap({ $0 }) where !targets.contains(i) { targets.append(i) }
                guard targets.allSatisfy({ notes[$0].state == .active }) else { drop("note already archived"); continue }
                var text = edit.text?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if [.merge, .fix, .shorten, .add].contains(edit.kind) {
                    guard let t = text, !t.isEmpty, t.count <= ProjectMemoryStore.textLimit else { drop("no text, or over the limit"); continue }
                    if containsDeletedText(t, marks: marks) {
                        var redacted = edit; redacted.text = nil
                        record.dropped.append(.init(edit: redacted, reason: "brings back a deleted text"))
                        continue
                    }
                    text = t
                }
                if !edit.agreed || applied >= maxEdits {
                    var deferred = edit; deferred.evidence = evidence
                    if !record.deferred.contains(deferred) { record.deferred.append(deferred) }
                    continue
                }
                func fresh(_ kind: ProjectMemoryNote.Kind, verified: Bool, pinned: Bool, replaces: UUID?) -> ProjectMemoryNote {
                    var n = ProjectMemoryNote(kind: kind, text: text ?? "", by: ProjectMemoryChange.byMeeting, verified: verified,
                                              pinned: pinned, createdAt: now)
                    n.replaces = replaces
                    return n
                }
                // Not saved now when it changes a kind other than progress → log: the user decides (the Inbox).
                func hold(_ note: ProjectMemoryNote, _ old: [ProjectMemoryNote]) -> Bool {
                    guard old.contains(where: { !allowedKind(from: $0.kind, to: note.kind) }) else { return false }
                    let change = ProjectMemoryKindChange(project: project, meeting: meeting, at: now, merge: edit.kind == .merge,
                                                         before: old, note: note, evidence: evidence)
                    if !prior.contains(where: { sameProposal($0, change) }),
                       record.held?.contains(where: { sameProposal($0, change) }) != true {
                        record.held = (record.held ?? []) + [change]
                    }
                    return true
                }
                switch edit.kind {
                case .merge:
                    guard targets.count >= 2 else { drop("merge needs two notes or more"); continue }
                    let old = targets.map { notes[$0] }
                    let note = fresh(edit.noteKind ?? old[0].kind, verified: edit.verified ?? old.allSatisfy(\.verified),
                                     pinned: old.contains(where: \.pinned), replaces: old[0].id)
                    if hold(note, old) { continue }
                    lines.append(replace(targets, by: note, merge: true, in: &notes, now: now, meeting: meeting, evidence: evidence)); record.merged += 1
                case .fix, .shorten:
                    guard targets.count == 1, let i = targets.first else { drop("needs one note"); continue }
                    if edit.kind == .shorten, (text ?? "").count >= notes[i].text.count { drop("not shorter"); continue }
                    let note = fresh(edit.kind == .fix ? edit.noteKind ?? notes[i].kind : notes[i].kind, verified: edit.verified ?? notes[i].verified, pinned: notes[i].pinned, replaces: notes[i].id)
                    if hold(note, [notes[i]]) { continue }
                    lines.append(replace(targets, by: note, merge: false, in: &notes, now: now, meeting: meeting, evidence: evidence))
                    record.fixed += 1
                case .archive:
                    guard !targets.isEmpty else { drop("no note"); continue }
                    let safe = targets.filter { i in
                        let n = notes[i]
                        return addedKinds[ProjectMemoryStore.mark(n.text)]?.contains { !allowedKind(from: n.kind, to: $0.1) } != true
                    }
                    if safe.count != targets.count { drop(L("종류 변경은 수정이나 병합으로 제안해야 해요.", "Propose kind changes as a fix or merge.")) }
                    let gone = safe.map { archive($0, by: nil) }
                    guard let last = gone.last else { continue }
                    line("archive", last, others: Array(gone.dropLast()), evidence: evidence); record.archived += gone.count
                case .add:
                    guard targets.isEmpty else { drop("an add names no note"); continue }
                    let kind = edit.noteKind ?? .decision
                    let mark = ProjectMemoryStore.mark(text!)
                    if notes.contains(where: { $0.state != .deleted && !allowedKind(from: $0.kind, to: kind)
                        && ProjectMemoryStore.mark($0.text) == mark }) {
                        drop(L("종류 변경은 수정이나 병합으로 제안해야 해요.", "Propose kind changes as a fix or merge.")); continue
                    }
                    if notes.contains(where: { $0.state == .active && $0.kind == kind && $0.text.lowercased() == text!.lowercased() }) {
                        drop("already in memory"); continue
                    }
                    guard notes.filter({ $0.state == .active && !($0.kind == .log && $0.commits != nil) }).count < ProjectMemoryStore.maxActive
                    else { drop("memory is full"); continue }
                    let note = fresh(kind, verified: edit.verified ?? false, pinned: false, replaces: nil)
                    notes.append(note); line("add", note, evidence: evidence); record.added += 1
                case .verify:
                    guard targets.count == 1, let i = targets.first else { drop("needs one note"); continue }
                    let next = edit.verified ?? !notes[i].verified
                    guard next != notes[i].verified else { drop("no change"); continue }
                    notes[i].verified = next
                    line("verify", notes[i], evidence: evidence); record.fixed += 1
                case .resolve:
                    guard let keep = edit.keep.flatMap(index), notes[keep].state == .active, targets.contains(keep), targets.count >= 2
                    else { drop("resolve keeps one of its notes"); continue }
                    let gone = targets.filter { $0 != keep }.map { archive($0, by: notes[keep].id) }
                    line("resolve", notes[keep], others: gone, evidence: evidence); record.archived += gone.count
                }
                applied += 1
            }
            fold(&notes, now: now, marks: marks, record: &record, line: { action, note, others in line(action, note, others: others) })
            return lines
        }
        if let failure { return .refused(failure) }
        if repeated { return .refused("This cleanup was already applied.") }
        records.append(record)
        do { try write(records, project) } catch { return .refused("The cleanup was saved in the history, but its record could not be written.") }
        return .applied(record)
    }

    // The one kind change a meeting makes by itself: finished progress becomes a log.
    static func allowedKind(from old: ProjectMemoryNote.Kind, to new: ProjectMemoryNote.Kind) -> Bool {
        old == new || (old == .progress && new == .log)
    }

    // A merge or a fix: `note` takes the place of the notes at `targets` (archived, linked to it).
    private static func replace(_ targets: [Int], by note: ProjectMemoryNote, merge: Bool, in notes: inout [ProjectMemoryNote],
                                now: Date, meeting: UUID, evidence: [String]) -> ProjectMemoryChange {
        let gone = targets.map { i -> ProjectMemoryNote in
            notes[i].state = .archived; notes[i].archivedAt = now; notes[i].replacedBy = note.id; return notes[i]
        }
        notes.append(note)
        return merge ? ProjectMemoryChange(at: now, action: "merge", note: note, by: ProjectMemoryChange.byMeeting, batch: meeting,
                                           others: gone, evidence: evidence)
            : ProjectMemoryChange(at: now, action: "replace", note: note, old: gone[0].id, archived: gone[0],
                                  by: ProjectMemoryChange.byMeeting, batch: meeting, evidence: evidence)
    }

    // Every held kind change no one decided yet, in every project, newest first (the Inbox; read on each reload).
    public static func waitingKinds() -> [ProjectMemoryKindChange] {
        let top = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("projects", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: top, includingPropertiesForKeys: nil)) ?? []
        lock.lock(); defer { lock.unlock() }
        return folders.flatMap { folder -> [ProjectMemoryKindChange] in
            let data = try? Data(contentsOf: folder.appendingPathComponent("memory-cleanups.json"))
            let records = data.flatMap { try? decoder.decode([ProjectMemoryCleanupRecord].self, from: $0) } ?? []
            // Only a record in its own project's folder: a copied folder must not answer for another project.
            guard let project = records.lazy.compactMap({ $0.held }).joined().first(where: {
                ProjectMemoryStore.id($0.project) == folder.lastPathComponent
            })?.project else { return [] }
            return removingDeleted(from: records, project: project).flatMap { $0.held ?? [] }
                .filter { $0.decidedAt == nil && $0.project == project }
        }.sorted { $0.at != $1.at ? $0.at > $1.at : $0.id.uuidString < $1.id.uuidString }
    }

    public enum KindDecision: Equatable { case applied, rejected, changed, failed(String) }
    // Still active and as the meeting saw it (memory-cleanups.json keeps dates to the second, so not by ==).
    private static func unchanged(_ now: ProjectMemoryNote, since seen: ProjectMemoryNote) -> Bool {
        now.state == .active && now.text == seen.text && now.kind == seen.kind && now.pinned == seen.pinned
            && now.verified == seen.verified && now.replacedBy == seen.replacedBy
    }

    private static func sameProposal(_ a: ProjectMemoryKindChange, _ b: ProjectMemoryKindChange) -> Bool {
        a.merge == b.merge && a.note.kind == b.note.kind && a.note.pinned == b.note.pinned && a.note.verified == b.note.verified
            && ProjectMemoryStore.mark(a.note.text) == ProjectMemoryStore.mark(b.note.text) && a.before.count == b.before.count
            && a.before.allSatisfy { old in b.before.contains { $0.id == old.id && unchanged($0, since: old) } }
    }

    // The user's Apply or Reject of a held kind change. `.changed`: a note is no longer as the meeting saw it, or the
    // cleanup was undone, so nothing is saved and the item closes; `.failed`: nothing changed, the item stays.
    public static func decideKind(_ id: UUID, project: String, apply: Bool, now: Date = Date()) -> KindDecision {
        lock.lock(); defer { lock.unlock() }
        var records = read(project)
        guard let i = records.indices.first(where: { records[$0].held?.contains { $0.id == id && $0.decidedAt == nil } == true }),
              let j = records[i].held?.firstIndex(where: { $0.id == id }), var change = records[i].held?[j]
        else { return .failed(L("이미 처리된 항목이에요.", "This was already decided.")) }
        var result = KindDecision.rejected
        if apply {
            var why: String?
            result = .applied
            why = ProjectMemoryStore.shared.batch(project) { notes, history in
                // Saved by an Apply whose record was not written: done.
                if history.contains(where: { $0.notes.contains { $0.id == change.note.id } }) { return [] }
                let undone = ProjectMemoryStore.undone(history)
                let targets = change.before.map { old in notes.firstIndex { $0.id == old.id } }
                guard !history.indices.contains(where: { history[$0].batch == change.meeting && undone.contains($0) }),
                      !containsDeletedText(change.note.text, marks: ProjectMemoryStore.deleted(history)),
                      targets.allSatisfy({ $0 != nil }),
                      zip(targets.compactMap { $0 }, change.before).allSatisfy({ unchanged(notes[$0.0], since: $0.1) })
                else { result = .changed; return [] }
                var note = change.note; note.createdAt = now
                change.note = note
                return [replace(targets.compactMap { $0 }, by: note, merge: change.merge, in: &notes, now: now, meeting: change.meeting,
                                evidence: change.evidence)]
            }
            if let why { return .failed(why) }
            if result == .applied { if change.merge { records[i].merged += 1 } else { records[i].fixed += 1 } }
        }
        change.decidedAt = now; change.applied = result == .changed ? nil : result == .applied
        records[i].held?[j] = change
        do { try write(records, project) } catch {
            return .failed(L("정리 기록을 저장하지 못했어요.", "The cleanup record could not be saved."))
        }
        return result
    }

    // The app's rule: committed work logs older than `logDays` become one line per ISO week (a week's line made
    // before joins them), and weekly lines older than `weekDays` (a week whose newest work is) go to the archive.
    private static func containsDeletedText(_ text: String, marks: Set<String>) -> Bool {
        guard !marks.isEmpty else { return false }
        let words = text.split(whereSeparator: \.isWhitespace)
        for start in words.indices {
            for end in start..<words.count {
                let passage = text[words[start].startIndex..<words[end].endIndex]
                if marks.contains(ProjectMemoryStore.mark(String(passage))) { return true }
            }
        }
        return false
    }

    static func fold(_ notes: inout [ProjectMemoryNote], now: Date, marks: Set<String>, record: inout ProjectMemoryCleanupRecord,
                     line: (String, ProjectMemoryNote, [ProjectMemoryNote]) -> Void) {
        var calendar = Calendar(identifier: .iso8601); calendar.timeZone = .current
        func week(_ date: Date) -> String {
            let c = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            return String(format: "%04d-W%02d", c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0)
        }
        let logCutoff = now.addingTimeInterval(-Double(logDays) * 86_400), weekCutoff = now.addingTimeInterval(-Double(weekDays) * 86_400)
        let old = notes.indices.filter { notes[$0].state == .active && notes[$0].kind == .log && notes[$0].commits != nil && notes[$0].createdAt < logCutoff }
        let groups = Dictionary(grouping: old) { week(notes[$0].createdAt) }
        for key in groups.keys.sorted() {
            let members = groups[key]!.sorted { notes[$0].createdAt < notes[$1].createdAt }
            let newest = notes[members.last!].createdAt
            if newest < weekCutoff {
                let gone = members.map { i -> ProjectMemoryNote in notes[i].state = .archived; notes[i].archivedAt = now; return notes[i] }
                line("archive", gone.last!, Array(gone.dropLast())); record.archived += gone.count
                continue
            }
            guard members.count > 1 || weekly(notes[members[0]].text) == nil else { continue }
            let prefix = key + " · work log · "
            let joined = members.map { work(notes[$0].text) }.filter { !$0.isEmpty }.joined(separator: "; ")
            let room = ProjectMemoryStore.textLimit - prefix.count
            let text = prefix + (joined.count > room ? String(joined.prefix(room - 1)) + "…" : joined)
            guard !containsDeletedText(text, marks: marks) else { continue }
            var note = ProjectMemoryNote(kind: .log, text: text,
                                         verified: members.allSatisfy { notes[$0].verified }, pinned: members.contains { notes[$0].pinned },
                                         createdAt: newest)
            var seen = Set<String>()
            note.commits = members.flatMap { notes[$0].commits ?? [] }.filter { seen.insert($0).inserted }
            note.replaces = notes[members[0]].id
            let gone = members.map { i -> ProjectMemoryNote in
                notes[i].state = .archived; notes[i].archivedAt = now; notes[i].replacedBy = note.id; return notes[i]
            }
            notes.append(note)
            line("merge", note, gone); record.merged += 1
        }
    }

    // "2026-W45" when the text is a weekly line.
    static func weekly(_ text: String) -> String? {
        let head = String(text.prefix(8))
        return head.range(of: #"^\d{4}-W\d{2}$"#, options: .regularExpression) != nil && text.dropFirst(8).hasPrefix(" · ") ? head : nil
    }

    // The work in a log line: "date · AI · work · chat:id" or a weekly line "week · work log · work".
    static func work(_ text: String) -> String {
        var parts = text.components(separatedBy: " · ")
        if weekly(text) != nil, parts.count >= 3 { parts.removeFirst(2) }
        else if parts.count >= 4, parts.last?.hasPrefix("chat:") == true { parts = Array(parts[2..<(parts.count - 1)]) }
        return parts.joined(separator: " · ")
    }
}
