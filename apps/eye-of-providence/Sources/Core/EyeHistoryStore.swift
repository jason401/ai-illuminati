import Foundation

// Independent local execution log for Eye of Providence (~/Library/Application Support/Eye of Providence/history.jsonl).
// Replaces AI Illuminati's Discussion.recordEye so The Eye never writes to AI Illuminati's chat database.
@MainActor final class EyeHistoryStore: ObservableObject {
    struct Entry: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        let at: Date
        var goal: String
        var lines: [String]
        var model: String?
    }

    static let shared = EyeHistoryStore()
    @Published private(set) var entries: [Entry] = []

    private let fileURLProvider: () -> URL
    private let maxEntries: Int
    private let maxBytes: Int64 = 2 * 1024 * 1024

    init(fileURL: @escaping () -> URL = { URL(fileURLWithPath: EyeStore.supportDir).appendingPathComponent("history.jsonl") },
         maxEntries: Int = 200) {
        self.fileURLProvider = fileURL
        self.maxEntries = maxEntries
        reload()
    }

    func reload() {
        let url = fileURLProvider()
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            entries = []
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var byID: [UUID: Entry] = [:]
        var order: [UUID] = []
        for raw in text.split(separator: "\n") where !raw.isEmpty {
            guard let lineData = raw.data(using: .utf8),
                  let entry = try? dec.decode(Entry.self, from: lineData) else { continue }
            if byID[entry.id] == nil { order.append(entry.id) }
            byID[entry.id] = entry
        }
        let ordered = order.compactMap { byID[$0] }
        entries = Array(ordered.suffix(maxEntries))
    }

    @discardableResult
    func record(turnID: UUID, goal: String?, line: String, model: String? = nil, now: Date = Date()) -> UUID {
        let cleanLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = entries.firstIndex(where: { $0.id == turnID }) {
            if let goal, !goal.isEmpty, entries[idx].goal.isEmpty { entries[idx].goal = goal }
            if !cleanLine.isEmpty { entries[idx].lines.append(cleanLine) }
            if let model, !model.isEmpty { entries[idx].model = model }
            persist(entries[idx])
        } else {
            let entry = Entry(id: turnID, at: now, goal: goal ?? "", lines: cleanLine.isEmpty ? [] : [cleanLine], model: model)
            entries.append(entry)
            if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
            persist(entry)
        }
        return turnID
    }

    func clear() {
        entries = []
        try? FileManager.default.removeItem(at: fileURLProvider())
    }

    private func persist(_ entry: Entry) {
        let url = fileURLProvider()
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let encoded = try? enc.encode(entry) else { return }
        if ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) >= Int(maxBytes) {
            let prev = dir.appendingPathComponent("history.previous.jsonl")
            try? fm.removeItem(at: prev)
            try? fm.moveItem(at: url, to: prev)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: encoded + Data([0x0A]))
    }
}
