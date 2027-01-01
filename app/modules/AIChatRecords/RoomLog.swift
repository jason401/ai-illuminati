import Foundation

// One post in a blank room (docs/OPEN_ROOM_PLAN.md): the user, the coordinator and any number of agents write in the same room.
public struct RoomPost: Codable, Equatable, Identifiable {
    // order: what an agent was told to do; tell: said to an agent while it works; answer: an agent's answer; note: the app's
    // line or an agent's post during its work.
    public enum Kind: String, Codable { case user, order, tell, answer, note }
    public var id: Int            // its number in the room, 1 first
    public var at: Date
    public var kind: Kind
    public var by: String         // the writer's name as shown
    public var account: String?   // the writing AI's account
    public var text: String
    public var order: Int?        // the order it gives or answers
    public var to: String?        // who an order or a word goes to
    public var seat: UUID?        // the hidden chat with the work behind an answer
    public var replyTo: Int?     // earlier answer in this append-only log
    public var excerpt: String?
    public var failed: Bool?
    public init(id: Int = 0, at: Date = Date(), kind: Kind, by: String, account: String? = nil, text: String, order: Int? = nil,
                to: String? = nil, seat: UUID? = nil, failed: Bool? = nil) {
        self.id = id; self.at = at; self.kind = kind; self.by = by; self.account = account; self.text = text
        self.order = order; self.to = to; self.seat = seat; self.failed = failed
    }
}

// A blank room's record: one JSON line per post in `room.jsonl`, only ever added to, so agents answering at the same time
// never lose each other's posts and a crash costs at most the line being written. One object per file in the app (`at`).
public final class RoomLog {
    public let url: URL
    private let lock = NSLock()
    private var saved: [RoomPost]?
    private var last = 0

    private static let openLock = NSLock()
    private static var open: [String: RoomLog] = [:]
    public static func at(_ folder: URL) -> RoomLog {
        openLock.lock(); defer { openLock.unlock() }
        let url = folder.appendingPathComponent("room.jsonl")
        if let log = open[url.path] { return log }
        let log = RoomLog(url: url)
        open[url.path] = log
        return log
    }
    init(url: URL) { self.url = url }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    public var posts: [RoomPost] {
        lock.lock(); defer { lock.unlock() }
        return (try? read()) ?? []
    }

    // A line that does not read (cut off by a crash, or a newer app's kind) is skipped and stays in the file; its number is not used again.
    private func read() throws -> [RoomPost] {
        if let saved { return saved }
        guard FileManager.default.fileExists(atPath: url.path) else { saved = []; return [] }
        let lines = try Data(contentsOf: url).split(separator: 0x0A)
        let posts = lines.compactMap { try? Self.decoder.decode(RoomPost.self, from: Data($0)) }
        last = max(posts.map(\.id).max() ?? 0, lines.count)
        saved = posts
        return posts
    }

    // Adds a post and gives it its number. Throws when it could not be saved (then nothing changed for the readers).
    @discardableResult
    public func add(_ post: RoomPost) throws -> RoomPost {
        lock.lock(); defer { lock.unlock() }
        var post = post
        let before = try read()
        post.id = last + 1
        var line = try Self.encoder.encode(post)
        line.append(0x0A)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        // A line cut off by a crash ends here, so this post starts on its own line.
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { line.insert(0x0A, at: 0) }
            try handle.seekToEnd()
        }
        do { try handle.write(contentsOf: line) } catch { try? handle.truncate(atOffset: end); throw error }
        last = post.id
        saved = before + [post]
        return post
    }
}
