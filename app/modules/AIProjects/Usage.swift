import Foundation
import AILocalization

// When skills, project notes and the user's facts were really used, for the cleanup meetings and the screens' "not used
// for a long time": a skill read with skill_read, a note or fact found by project_memory_search / memory_search. Being in
// an instruction is not counted (everything is, every time). One usage.json per store, next to it and apart from its
// history and contentHash, so a read never adds a history line: <support>/skills/, <support>/projects/<id>/,
// <support>/memory/. Never synced to iCloud (each Mac keeps its own). Ids only, never texts (Enterprise ones too).
// Here rather than in a "Common" module, like SkillDirectory: AIChat's SkillStore and MemoryStore use it too.
public struct UsageEntry: Codable, Equatable {
    public var count: Int
    public var lastUsed: Date
    public var recentChats: [UUID]   // newest first, at most UsageLog.recentLimit

    public init(count: Int = 0, lastUsed: Date, recentChats: [UUID] = []) {
        self.count = count
        self.lastUsed = lastUsed
        self.recentChats = recentChats
    }

    // The cleanup meetings' tag after a skill, note or fact: "(used 3×, last 2026-12-01)", or "(never used)" (also
    // anything older than the log, so it is only one sign among others).
    public static func tag(_ entry: UsageEntry?) -> String {
        guard let entry, entry.count > 0 else { return "(never used)" }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.calendar = Calendar(identifier: .gregorian); day.dateFormat = "yyyy-MM-dd"
        return "(used \(entry.count)×, last \(day.string(from: entry.lastUsed)))"
    }

    // The screens' line: "마지막 사용 3일 전 · 5번", or "아직 안 쓰임". Days count calendar days, so last night is 1.
    public static func line(_ entry: UsageEntry?, now: Date = Date()) -> String {
        guard let entry, entry.count > 0 else { return L("아직 안 쓰임", "Not used yet") }
        let calendar = Calendar.current
        let days = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: entry.lastUsed), to: calendar.startOfDay(for: now)).day ?? 0)
        let when = days == 0 ? L("오늘", "today") : L("\(days)일 전", days == 1 ? "1 day ago" : "\(days) days ago")
        return L("마지막 사용 \(when) · \(entry.count)번", "Last used \(when) · \(entry.count) " + (entry.count == 1 ? "time" : "times"))
    }
}

public final class UsageLog {
    public static let shared = UsageLog()
    static let recentLimit = 3
    static let delay: TimeInterval = 60    // uses are saved together once a minute; the app saves the rest when it quits
    static let countLimit = 1 << 40        // a larger (or negative) count is damage; far below Int.max, so += 1 never traps

    private let lock = NSLock()
    private var files: [String: [String: UsageEntry]] = [:]   // by path, as read or recorded since
    private var dirty: Set<String> = []
    private var kept: Set<String> = []   // a usage.json there but not readable nor copied aside: never written over
    private var scheduled = false

    public init() {}

    // Counts one use of each id (once per call even if listed twice). The pieces of one split TODO count as one chat.
    public func record(_ ids: [UUID], chat: UUID?, in file: URL, now: Date = Date()) {
        guard !ids.isEmpty else { return }
        let todos = TodoStore.shared.current
        lock.lock()
        var entries = load(file)
        for id in Set(ids) {
            var entry = entries[id.uuidString] ?? UsageEntry(lastUsed: now)
            entry.count += 1
            entry.lastUsed = max(entry.lastUsed, now)
            if let chat { entry.recentChats = Array(Self.places([chat] + entry.recentChats, todos).prefix(Self.recentLimit)) }
            entries[id.uuidString] = entry
        }
        files[file.path] = entries
        dirty.insert(file.path)
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.delay) { [weak self] in self?.flush() } }
    }

    // Every id's use in this file, saved or still waiting to be saved; keys are UUID strings.
    // Chats saved before a split TODO's pieces counted as one are read as one too.
    public func entries(_ file: URL) -> [String: UsageEntry] {
        let todos = TodoStore.shared.current
        lock.lock()
        let entries = load(file)
        lock.unlock()
        return entries.mapValues { entry in
            var entry = entry
            entry.recentChats = Self.places(entry.recentChats, todos)
            return entry
        }
    }

    // Each chat as the place it counts for (TodoData.usePlace), newest first, each place once.
    static func places(_ chats: [UUID], _ todos: TodoData) -> [UUID] {
        var seen = Set<UUID>()
        return chats.map { todos.usePlace(room: $0) }.filter { seen.insert($0).inserted }
    }

    // Saves what is waiting (the minute's timer, and the app when it quits). A file that cannot be written stays waiting
    // for the next use.
    public func flush() {
        lock.lock(); defer { lock.unlock() }
        scheduled = false
        for path in dirty.sorted() {
            let file = URL(fileURLWithPath: path)
            var folder: ObjCBool = false
            // Only next to its store: a folder deleted meanwhile (a project or memory removed, a test cleaning up) is not
            // made again for it, and its uses are dropped, from memory too, so a folder made again later starts empty.
            guard FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path, isDirectory: &folder), folder.boolValue else {
                dirty.remove(path); files[path] = nil; continue
            }
            if kept.contains(path) { dirty.remove(path); continue }   // its uses stay in memory until the app quits
            if Self.write(files[path] ?? [:], to: file) { dirty.remove(path) }
        }
    }

    // Read again from disk on the next use (tests); what is waiting is dropped.
    func forget() { lock.lock(); files = [:]; dirty = []; kept = []; lock.unlock() }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    // A usage.json there that cannot be read (no permission, damaged, an impossible count) is never written over: like
    // accounts.json it is copied aside first (usage.unreadable-<time>.json) and the log starts again empty; one that cannot
    // be copied either stays as it is. Only a missing file is a plain start. It is extra information, so it never stops a use.
    private func load(_ file: URL) -> [String: UsageEntry] {
        if let known = files[file.path] { return known }
        var entries: [String: UsageEntry] = [:]
        do {
            let data = try Data(contentsOf: file)
            if let decoded = try? Self.decoder.decode([String: UsageEntry].self, from: data),
               decoded.values.allSatisfy({ (0...Self.countLimit).contains($0.count) }) {
                entries = decoded
            } else if !Self.recover(file, data: data) { kept.insert(file.path) }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // None yet: a plain start.
        } catch {
            if !Self.recover(file, data: nil) { kept.insert(file.path) }
        }
        files[file.path] = entries
        return entries
    }

    // Use the damaged file's date so a failed reset can reuse the saved bytes at the next launch.
    private static func recover(_ file: URL, data: Data?) -> Bool {
        let fm = FileManager.default
        guard let attributes = try? fm.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return false }
        let date = attributes[.modificationDate] as? Date ?? Date()
        let base = "usage.unreadable-\(Int(date.timeIntervalSince1970))"
        for n in 0..<10 {
            let copy = file.deletingLastPathComponent().appendingPathComponent(base + (n == 0 ? "" : "-\(n)") + ".json")
            do {
                try fm.copyItem(at: file, to: copy)
            } catch {
                let error = error as NSError
                guard error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteFileExists.rawValue else { return false }
                guard let data, (try? Data(contentsOf: copy)) == data else { continue }
            }
            guard (try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)) != nil else { return false }
            return write([:], to: file)
        }
        return false
    }

    private static func write(_ entries: [String: UsageEntry], to file: URL) -> Bool {
        do {
            try encoder.encode(entries).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch { return false }
    }
}
