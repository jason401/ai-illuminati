import Foundation
import AILocalization

// A chat's sticky notes (docs: sticky-notes-plan): a short list the user and the AIs both write. Every change keeps who
// made it, when, and the note as it was before, so each one can be undone; an undo is a change too. The AIs write only
// through the app's note tools (ChatNoteTools), never as files: the notes live next to the chat folder, not in it.
struct ChatNote: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case active, done, archived }
    enum Tint: String, Codable, CaseIterable { case yellow, blue, green, pink, gray }
    // A line an AI wrote (its text, trimmed): who and when. A line the user retypes is theirs again.
    struct Mark: Codable, Equatable { var by: String; var at: Date }
    // The note as it was before a change: what undo puts back.
    struct Snapshot: Codable, Equatable {
        var title: String, text: String, status: Status, marks: [String: Mark]?
    }
    struct Change: Codable, Identifiable, Equatable {
        enum Kind: String, Codable { case create, append, update, edit, status, undo, plan }
        var id: Int               // unique in the chat's book
        var at: Date
        var by: String?           // nil: the user, else the AI's name
        var kind: Kind
        var summary: String       // one short line for the history list
        var before: Snapshot?     // nil: the note did not exist (undo puts it in the archive)
    }

    var id: Int
    var title: String
    var text: String
    var tint: Tint = .yellow
    var pinned = false
    var order = 0
    var status: Status = .active
    var plan: Bool?               // the coordinator's plan (plan_write writes it)
    var created: Date
    var createdBy: String?
    var updated: Date
    var updatedBy: String?
    var version = 1
    var marks: [String: Mark]?
    var history: [Change] = []

    var snapshot: Snapshot { Snapshot(title: title, text: text, status: status, marks: marks) }
    var isPlan: Bool { plan == true }
    func mark(_ line: String) -> Mark? {
        let key = line.trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : marks?[key]
    }
    // Lines the user wrote (not marked as an AI's), each as often as it appears.
    var userLines: [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && marks?[$0] == nil }
    }
    // One line for lists: the first line with words in it, without Markdown marks.
    var summary: String {
        let line = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t#-*•>")) }.first { !$0.isEmpty } ?? ""
        return line.count > 90 ? String(line.prefix(89)) + "…" : line
    }
}

// What an answer's note write showed under it in the chat (the app's card, never the AI's own words).
struct NoteWrite: Codable, Equatable {
    enum Kind: String, Codable { case created, appended, updated, plan, asNew }
    var note: Int
    var title: String
    var lines: Int
    var kind: Kind
    var change: Int
    var by: String
    var undone: Bool?
}

struct NoteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct NoteBook: Codable, Equatable {
    static let maxNotes = 20           // not counting the archive
    static let maxChars = 10_000
    static let maxHistory = 50
    static let userGroup: TimeInterval = 300   // typing within five minutes of one's own last change is one change

    var notes: [ChatNote] = []
    var next = 1
    var nextChange = 1
    var planMoved: Bool?               // the coordinator's old plan (rooms.json) was copied into this chat once

    var live: [ChatNote] { notes.filter { $0.status != .archived } }
    var archived: [ChatNote] { notes.filter { $0.status == .archived }.sorted { $0.updated > $1.updated } }
    // The list's order: pinned first, then the user's order, then the newest change; done ones after the rest.
    var ordered: [ChatNote] {
        live.sorted { a, b in
            if (a.status == .done) != (b.status == .done) { return b.status == .done }
            if a.pinned != b.pinned { return a.pinned }
            if a.order != b.order { return a.order < b.order }
            return a.updated > b.updated
        }
    }
    func note(_ id: Int) -> ChatNote? { notes.first { $0.id == id } }
    var plan: ChatNote? { notes.first { $0.isPlan } }

    private func index(_ id: Int) throws -> Int {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { throw NoteError("No note \(id). Use note_list.") }
        return i
    }
    private static func clean(_ text: String) -> String { text.replacingOccurrences(of: "\r\n", with: "\n") }
    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func short(_ text: String) -> String {
        let one = text.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return one.count > 40 ? String(one.prefix(39)) + "…" : one
    }
    private static func fits(_ text: String) throws {
        guard text.count <= maxChars else { throw NoteError("A note holds at most \(maxChars) characters (this would be \(text.count)). Start a new note or shorten it.") }
    }

    private mutating func record(_ i: Int, kind: ChatNote.Change.Kind, by: String?, at: Date, summary: String, before: ChatNote.Snapshot?) -> Int {
        let id = nextChange; nextChange += 1
        notes[i].history.append(ChatNote.Change(id: id, at: at, by: by, kind: kind, summary: summary, before: before))
        if notes[i].history.count > Self.maxHistory { notes[i].history.removeFirst(notes[i].history.count - Self.maxHistory) }
        notes[i].updated = at; notes[i].updatedBy = by; notes[i].version += 1
        return id
    }
    // Marks follow the text: lines an AI added get its mark, lines no longer there lose theirs.
    private mutating func remark(_ i: Int, added: [String], by: String?, at: Date) {
        var marks = notes[i].marks ?? [:]
        if let by { for line in added { marks[line] = ChatNote.Mark(by: by, at: at) } }
        let present = Set(Self.lines(notes[i].text))
        marks = marks.filter { present.contains($0.key) }
        notes[i].marks = marks.isEmpty ? nil : marks
    }

    @discardableResult
    mutating func create(title: String, text: String, tint: ChatNote.Tint? = nil, by: String?, at: Date = Date()) throws -> (note: Int, change: Int) {
        guard live.count < Self.maxNotes else { throw NoteError("This chat has \(Self.maxNotes) notes already (the most). Append to one, or ask the user to archive some.") }
        let text = Self.clean(text); try Self.fits(text)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = next; next += 1
        notes.append(ChatNote(id: id, title: title.isEmpty ? L("새 노트", "New note") : String(title.prefix(80)), text: text,
                              tint: tint ?? .yellow, order: (notes.map(\.order).max() ?? 0) + 1, created: at, createdBy: by, updated: at, updatedBy: by, version: 0))
        let i = notes.count - 1
        remark(i, added: Self.lines(text), by: by, at: at)
        let change = record(i, kind: .create, by: by, at: at, summary: L("노트 만들기", "Created the note"), before: nil)
        return (id, change)
    }

    // Lines at the end; the user's text stays as it is.
    @discardableResult
    mutating func append(_ id: Int, text: String, by: String?, at: Date = Date()) throws -> (change: Int, lines: Int) {
        let i = try index(id), add = Self.clean(text).trimmingCharacters(in: .newlines)
        guard !add.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteError("Nothing to append.") }
        let old = notes[i].text, joined = old.isEmpty ? add : (old.hasSuffix("\n") ? old : old + "\n") + add
        try Self.fits(joined)
        let before = notes[i].snapshot
        notes[i].text = joined
        if notes[i].status == .archived { notes[i].status = .active }
        let added = Self.lines(add)
        remark(i, added: added, by: by, at: at)
        let change = record(i, kind: .append, by: by, at: at, summary: L("줄 추가: ", "Added: ") + "'\(Self.short(add))'", before: before)
        return (change, added.count)
    }

    // Lines of the user's the new text would drop or change (what needs the user's yes when an AI writes it).
    func userLinesLost(_ id: Int, text: String) -> [String] {
        guard let note = note(id) else { return [] }
        var left = Self.lines(Self.clean(text))
        var lost: [String] = []
        for line in note.userLines {
            if let k = left.firstIndex(of: line) { left.remove(at: k) } else { lost.append(line) }
        }
        return lost
    }

    @discardableResult
    mutating func update(_ id: Int, text: String?, title: String? = nil, by: String?, at: Date = Date(), kind: ChatNote.Change.Kind = .update) throws -> (change: Int, lines: Int) {
        let i = try index(id)
        let before = notes[i].snapshot
        let newText = text.map(Self.clean) ?? notes[i].text
        try Self.fits(newText)
        let newTitle = title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) } ?? notes[i].title
        guard newText != notes[i].text || newTitle != notes[i].title else { return (notes[i].history.last?.id ?? 0, 0) }
        var old = Self.lines(notes[i].text), added: [String] = []
        for line in Self.lines(newText) { if let k = old.firstIndex(of: line) { old.remove(at: k) } else { added.append(line) } }
        notes[i].text = newText; notes[i].title = newTitle
        if notes[i].status == .archived, by != nil { notes[i].status = .active }
        remark(i, added: added, by: by, at: at)
        let summary = newText == before.text ? L("제목: ", "Title: ") + "'\(newTitle)'"
            : added.isEmpty ? L("줄 지움 \(old.count)개", "Removed \(old.count) lines")
            : L("줄 수정: ", "Changed: ") + "'\(Self.short(added.joined(separator: "\n")))'"
        // The user's own typing, saved every half second, stays one change while they keep at it.
        if by == nil, kind == .edit, let last = notes[i].history.last, last.by == nil, last.kind == .edit, at.timeIntervalSince(last.at) < Self.userGroup {
            let n = notes[i].history.count - 1
            notes[i].history[n].at = at; notes[i].history[n].summary = summary
            notes[i].updated = at; notes[i].updatedBy = nil; notes[i].version += 1
            return (last.id, added.count)
        }
        return (record(i, kind: kind, by: by, at: at, summary: summary, before: before), added.count)
    }

    @discardableResult
    mutating func setStatus(_ id: Int, _ status: ChatNote.Status, by: String?, at: Date = Date()) throws -> Int {
        let i = try index(id)
        guard notes[i].status != status else { return notes[i].history.last?.id ?? 0 }
        if status != .archived, notes[i].status == .archived, live.count >= Self.maxNotes { throw NoteError(L("노트는 \(Self.maxNotes)개까지예요. 하나를 보관한 뒤 꺼내 주세요.", "At most \(Self.maxNotes) notes. Archive one first.")) }
        let before = notes[i].snapshot
        notes[i].status = status
        let summary: String
        switch status {
        case .done: summary = L("완료로 표시", "Marked done")
        case .archived: summary = L("보관함으로", "Archived")
        case .active: summary = before.status == .archived ? L("보관함에서 꺼냄", "Restored") : L("완료 해제", "Not done")
        }
        return record(i, kind: .status, by: by, at: at, summary: summary, before: before)
    }

    // Pin, color and order are the user's arrangement: no history line, no version step the AI would trip over.
    mutating func arrange(_ id: Int, pinned: Bool? = nil, tint: ChatNote.Tint? = nil) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        if let pinned { notes[i].pinned = pinned }
        if let tint { notes[i].tint = tint }
    }
    // One step up or down in the list as shown.
    mutating func move(_ id: Int, by step: Int) {
        var list = ordered.filter { $0.status != .done }
        guard let from = list.firstIndex(where: { $0.id == id }) else { return }
        let to = from + step
        guard list.indices.contains(to), list[to].pinned == list[from].pinned else { return }
        list.swapAt(from, to)
        for (k, note) in list.enumerated() { if let i = notes.firstIndex(where: { $0.id == note.id }) { notes[i].order = k + 1 } }
    }

    // The user's permanent delete (the panel only; ChatNoteTools has no way here): the note, its text and its history are gone,
    // and so is the copy for people, when the book is saved.
    @discardableResult
    mutating func delete(_ id: Int) throws -> ChatNote {
        let i = try index(id)
        return notes.remove(at: i)
    }
    @discardableResult
    mutating func emptyArchive() -> Int {
        let n = archived.count
        notes.removeAll { $0.status == .archived }
        return n
    }

    // Puts back the note as it was before that change (a new note goes to the archive); the undo is a change too.
    @discardableResult
    mutating func undo(_ change: Int, by: String?, at: Date = Date()) throws -> (note: Int, change: Int) {
        guard let i = notes.firstIndex(where: { $0.history.contains { $0.id == change } }),
              let entry = notes[i].history.first(where: { $0.id == change }) else { throw NoteError(L("그 기록을 찾지 못했어요.", "That change is no longer in the history.")) }
        let now = notes[i].snapshot
        if let before = entry.before {
            if before.status != .archived, notes[i].status == .archived, live.count >= Self.maxNotes {
                throw NoteError(L("노트는 \(Self.maxNotes)개까지예요. 하나를 보관한 뒤 되돌려 주세요.", "At most \(Self.maxNotes) notes. Archive one first."))
            }
            notes[i].title = before.title; notes[i].text = before.text; notes[i].status = before.status; notes[i].marks = before.marks
        } else {
            notes[i].status = .archived
        }
        let id = record(i, kind: .undo, by: by, at: at, summary: L("되돌림: ", "Undid: ") + entry.summary, before: now)
        return (notes[i].id, id)
    }

    // The coordinator's plan_write: the whole plan, replaced, in the pinned blue 계획 note (made the first time).
    @discardableResult
    mutating func writePlan(_ text: String, by: String?, at: Date = Date()) throws -> (note: Int, change: Int, lines: Int, created: Bool) {
        if let i = notes.firstIndex(where: { $0.isPlan }) {
            if notes[i].status == .archived {
                if live.count >= Self.maxNotes { throw NoteError("The chat has \(Self.maxNotes) notes; the plan note is archived. Ask the user to archive one.") }
                notes[i].status = .active
            }
            let id = notes[i].id
            let (change, lines) = try update(id, text: text, by: by, at: at, kind: .plan)
            return (id, change, lines, false)
        }
        let made = try create(title: L("계획", "Plan"), text: text, tint: .blue, by: by, at: at)
        if let i = notes.firstIndex(where: { $0.id == made.note }) { notes[i].plan = true; notes[i].pinned = true }
        return (made.note, made.change, Self.lines(text).count, true)
    }
}

// The notes on disk: <chat>.work/notes/notes.json is the record (texts, marks, history), one <id>.md beside it per note is a
// copy for people. An unreadable notes.json is never saved over (nil: nothing is written until it is readable again).
// The old single notes.md becomes a note 메모 once, and stays as notes.md.bak.
enum NoteStore {
    private static let lock = NSLock()
    static var encoder: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }
    static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    static func work(_ room: UUID) -> URL { URL(fileURLWithPath: ChatStore.dir).appendingPathComponent("\(room.uuidString).work") }
    static func folder(_ room: UUID) -> URL { work(room).appendingPathComponent("notes") }
    static func file(_ room: UUID) -> URL { folder(room).appendingPathComponent("notes.json") }
    static func legacy(_ room: UUID) -> URL { work(room).appendingPathComponent("notes.md") }

    static func load(_ room: UUID) -> NoteBook? {
        lock.lock(); defer { lock.unlock() }
        return read(room)
    }

    // One change, read and written under the lock; nothing is written when it throws or the book is unreadable.
    @discardableResult
    static func modify<T>(_ room: UUID, _ edit: (inout NoteBook) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard var book = read(room) else { throw NoteError(L("노트 파일을 읽을 수 없어 저장하지 않았어요.", "The notes file could not be read, so nothing was saved.")) }
        let before = book
        let result = try edit(&book)
        if book != before { try write(book, room: room) }
        return result
    }

    private static func read(_ room: UUID) -> NoteBook? {
        let fm = FileManager.default, url = file(room)
        if fm.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url), let book = try? decoder.decode(NoteBook.self, from: data) else {
                let broken = url.appendingPathExtension("broken")
                if !fm.fileExists(atPath: broken.path) { try? fm.copyItem(at: url, to: broken) }
                return nil
            }
            return book
        }
        var book = NoteBook()
        let old = legacy(room)
        if let text = try? String(contentsOf: old, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let at = (try? fm.attributesOfItem(atPath: old.path)[.modificationDate] as? Date) ?? Date()
                // The user wrote every line of it: no marks, and the one change says where it came from.
                _ = try? book.create(title: L("메모", "Memo"), text: text, by: nil, at: at)
                if !book.notes.isEmpty { book.notes[0].pinned = true; book.notes[0].history[0].summary = L("이전 메모에서 옮김", "Moved from the old notes") }
                guard (try? write(book, room: room)) != nil else { return book }
            }
            let bak = old.appendingPathExtension("bak")
            if fm.fileExists(atPath: bak.path) { try? fm.removeItem(at: bak) }
            try? fm.moveItem(at: old, to: bak)
        }
        return book
    }

    private static func write(_ book: NoteBook, room: UUID) throws {
        let fm = FileManager.default, dir = folder(room)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try encoder.encode(book)
        try data.write(to: file(room), options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(room).path)
        // The copies for people: one per note, the rest removed.
        let names = Set(book.notes.map { "\($0.id).md" })
        for note in book.notes {
            let url = dir.appendingPathComponent("\(note.id).md")
            try? ("# " + note.title + "\n\n" + note.text).write(to: url, atomically: true, encoding: .utf8)
        }
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".md") && !names.contains(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}
