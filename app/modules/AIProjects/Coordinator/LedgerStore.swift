import Foundation
import CryptoKit
import AIAccounts

// Where a project's ledger lives: `<support>/coordinator/<first 16 hex of SHA-256 of the groupKey>/` (a test home in tests),
// outside the repository so no commit or pull touches it. `ledger.json` is written whole (atomic) on every change, with
// `ledger.md` beside it for a person; older decisions and events go to `ledger-archive.jsonl`. A file that does not read is
// kept as `ledger.broken-<time>.json` and never written over.
public final class LedgerStore {
    public let project: String
    public let folder: URL
    private let lock = NSLock()
    private var revision = 0
    var onFailure: (() -> Void)?
    var onChange: ((Ledger, Int) -> Void)?   // after each save, with its revision (counted in save order)

    public init(project: String, base: URL = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("coordinator")) {
        self.project = project
        let hash = SHA256.hash(data: Data(project.utf8)).map { String(format: "%02x", $0) }.joined()
        folder = base.appendingPathComponent(String(hash.prefix(16)))
    }

    public var url: URL { folder.appendingPathComponent("ledger.json") }
    public var markdownURL: URL { folder.appendingPathComponent("ledger.md") }
    public var archiveURL: URL { folder.appendingPathComponent("ledger-archive.jsonl") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e
    }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    // nil: no ledger yet, it did not read (then it was moved aside) or the file could not be read.
    public func load() -> Ledger? {
        lock.lock(); defer { lock.unlock() }
        do { return try read() }
        catch { onFailure?(); return nil }
    }

    // Only an absent file returns nil. Even successful quarantine aborts this write.
    private func read() throws -> Ledger? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        // Leave a newer app's file in place. Only malformed data goes to quarantine.
        struct Header: Decodable { let version: Int }
        if let header = try? Self.decoder.decode(Header.self, from: data), ![1, 2].contains(header.version) {
            throw ProjectError.make("Unexpected plan version.")
        }
        if let ledger = try? Self.decoder.decode(Ledger.self, from: data) {
            guard ledger.project == project, ledger.version == 2 else { throw ProjectError.make("Unexpected plan identity or version.") }
            return ledger
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var aside = folder.appendingPathComponent("ledger.broken-\(stamp).json"), n = 1
        while FileManager.default.fileExists(atPath: aside.path) { n += 1; aside = folder.appendingPathComponent("ledger.broken-\(stamp)-\(n).json") }
        try FileManager.default.moveItem(at: url, to: aside)
        throw ProjectError.make("The unreadable plan was kept for recovery.")
    }

    // Read, change and write in one step (two callers never lose a change). `new`: the ledger to start from when there is none.
    @discardableResult
    public func update(new: Ledger? = nil, _ edit: (inout Ledger) throws -> Void) throws -> Ledger {
        lock.lock()
        let saved: Ledger, number: Int
        do {
            defer { lock.unlock() }
            var recording = true
            var savedOK = false
            defer { if recording && !savedOK { onFailure?() } }
            guard var ledger = try read() ?? new else { throw ProjectError.make("This project has no coordinator plan yet.") }
            // Preserve notes made between goals in JSONL when the next plan starts.
            let priorNotes = ledger.hasPlan ? 0 : ledger.decisions.prefix { $0.what == "note" }.count
            recording = false
            try edit(&ledger)
            try ledger.validate()
            recording = true
            guard ledger.project == project else { throw ProjectError.make("Wrong project for this plan.") }
            ledger.updated = Date()
            let old = ledger.trim(priorNotes: priorNotes)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The archive gets the trimmed lines first; if the ledger then fails to save, they are taken back out, so a retry
            // does not archive them twice.
            let archived = (try? FileManager.default.attributesOfItem(atPath: archiveURL.path)[.size] as? UInt64) ?? nil
            let trimming = !old.decisions.isEmpty || !old.events.isEmpty || !old.history.isEmpty
            if trimming && archived == nil && FileManager.default.fileExists(atPath: archiveURL.path) {
                throw ProjectError.make("Cannot establish archive size.")
            }
            do {
                if trimming { try archive(old.decisions, old.events, old.history) }
                try Self.encoder.encode(ledger).write(to: url, options: .atomic)
            }
            catch {
                if trimming { truncateArchive(to: archived ?? 0) }
                throw error
            }
            try? Data(ledger.markdown.utf8).write(to: markdownURL, options: .atomic)
            savedOK = true
            revision += 1
            saved = ledger; number = revision
        }
        onChange?(saved, number)   // outside the lock (a listener may read the ledger); the revision says which save is newer
        return saved
    }

    private func truncateArchive(to size: UInt64) {
        guard let handle = try? FileHandle(forWritingTo: archiveURL) else { return }
        try? handle.truncate(atOffset: size)
        try? handle.close()
    }

    private func archive(_ decisions: [LedgerDecision], _ events: [LedgerEvent], _ history: [LedgerArchive]) throws {
        let line = JSONEncoder(); line.dateEncodingStrategy = .iso8601; line.outputFormatting = .sortedKeys
        var text = ""
        for d in decisions { text += "{\"decision\":" + String(decoding: try line.encode(d), as: UTF8.self) + "}\n" }
        for e in events { text += "{\"event\":" + String(decoding: try line.encode(e), as: UTF8.self) + "}\n" }
        for item in history { text += "{\"history\":" + String(decoding: try line.encode(item), as: UTF8.self) + "}\n" }
        if !FileManager.default.fileExists(atPath: archiveURL.path) { FileManager.default.createFile(atPath: archiveURL.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: archiveURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }
}
