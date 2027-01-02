import Foundation
import AIAccounts
import AILocalization
import AIWorkspace
import AIProjects

// What the coordinator (or the user) ordered in blank rooms (docs/OPEN_ROOM_PLAN.md): one form instead of the app's ways of
// answering. An opinion, a meeting, work or a check is only a different `text`; the app never sorts or refuses by it.
struct RoomOrder: Codable, Equatable, Identifiable {
    // waiting: for the orders in `after`. done also when only some of its agents answered (the posts say who failed).
    enum State: String, Codable { case waiting, running, done, failed, stopped; var ended: Bool { self != .waiting && self != .running } }
    // Where its agents work: the project's main folder, a new copy each (work tree), the copy that agent already has here,
    // or the folder another order's agent worked in.
    enum Place: Codable, Equatable { case main, copy, own, of(Int) }
    // How much of the room its agents get: all posts, only the order, or these posts.
    enum See: Codable, Equatable { case all, order, posts([Int]) }
    struct Related: Codable, Equatable { var at: Date?; var text: String }
    struct Slot: Codable, Equatable { var account: String?; var model: String? }   // account nil: picked by usage when it starts
    // One agent's work on it, in the current round.
    struct Run: Codable, Equatable, Identifiable {
        var id = UUID()
        var seat: UUID?
        var account: String?, model: String?
        var effort: String?, actual: String?, tier: OrderTier?
        var reason: String?, retried: Bool?, pushAttempted: Bool?, rejection: String?
        var modelRetried: Bool?, unavailableModel: String?
        var name = ""
        var state = State.running
        var base: String?         // the folder's HEAD when it started (room_diff)
        var root: String?, branch: String?   // the folder it worked in; the copy's branch
        var post: Int?            // its answer in the room
        var error: String?
        var review: CopyDecision?
        var begun: Bool?          // its turn was started
        var held: CopyHold?       // why the app did not merge its copy by itself (CopyAutoMerge): only a user hold waits on its card
        var sentBack: Bool?       // its copy went back to its AI (conflicts, a failed test)
        var fixes: Int?           // how often (CopyAutoMerge.fixLimit); nil with sentBack: once, from before the count
        var inLine: Date?         // the app's auto merge took it in line and has not ended: a restart finds it (OpenRooms.recover)
        var restarted: Bool?      // that merge was cut by an app restart and went in line again at launch
        var fixCount: Int { fixes ?? (sentBack == true ? 1 : 0) }
    }
    var id: Int
    var room: UUID
    var coordinator: UUID
    var byUser = false
    var byApp: Bool?              // given by the app itself (CopyAutoMerge: conflicts back to the copy's AI)
    var text: String
    var related: [Related]?       // the user's own words to the coordinator since its previous order (reference only; nil: none)
    var slots: [Slot]
    var except: [String] = []     // accounts an automatic pick leaves out
    var effort: String?
    enum Kind: String, Codable, CaseIterable { case work, research, review, merge, ship, push, risk, correction }
    var tier: OrderTier?, floor: OrderTier?, nextTier: OrderTier?
    var kind: Kind?, sourceOrder: Int?, cancelled: Bool?
    var tierReason: String?       // why the coordinator asked for T3 or T4 (shown on the card)
    var place = Place.main
    var see = See.all
    var rounds = 1, round = 1
    var after: [Int] = []
    var continues: Int?           // a copy order that goes on in the copy of the one it waited for (OpenRooms.continuation)
    var urgent: Bool?             // the coordinator's flag: after an order in a batch being tested, start at once on that batch's temporary copy
    var urgentOn: Int?            // the batch whose temporary copy it started on (CopyAutoMerge.jobs holds it unless that batch landed whole)
    var urgentBase: String?       // the branch its new copy was reset to
    var state = State.waiting
    var runs: [Run] = []
    var originRefs: [UUID]?
    var replyTo: AnswerReply?
    var batch: UUID?              // the coordinator's answer that sent it (groups its card and tracks origin questions)
    var told = false              // the coordinator read its result (or need not)
    var at = Date()
    var ended: Date?

    // Daily numbers: an order made on a day gets YYYYMMDD * 10_000 + that day's count, so `#1` comes back each day (after an
    // idle reset, OpenRooms.tryDailyResetIfIdle) while the id stays unique. Ids below 100_000_000 are older plain numbers.
    static let legacyLimit = 100_000_000
    static var now: () -> Date = Date.init      // day keys read it; tests move it
    static func encodeOrderID(day: String, seq: Int) -> Int { (Int(day) ?? 0) * 10_000 + seq }
    static func orderDayKey(_ id: Int) -> String? { id >= legacyLimit ? String(id / 10_000) : nil }
    static func orderDaySeq(_ id: Int) -> Int { id >= legacyLimit ? id % 10_000 : id }
    var orderDayKey: String? { Self.orderDayKey(id) }
    var orderDaySeq: Int { Self.orderDaySeq(id) }
    // "#1" today and before daily numbers, "01/01 #1" on another day, "26/12/31 #1" in another year.
    func displayTag(today: String = RoomOrder.today()) -> String { Self.tag(id, today: today) }
    static func tag(_ id: Int, today: String = RoomOrder.today()) -> String {
        guard let day = orderDayKey(id), day != today else { return "#\(orderDaySeq(id))" }
        return shortDay(day, today: today) + " #\(orderDaySeq(id))"
    }
    // What the coordinator reads: another day's order also by its full id, the number its tools take for it.
    static func briefTag(_ id: Int, today: String = RoomOrder.today()) -> String {
        orderDayKey(id).map { $0 == today ? tag(id, today: today) : tag(id, today: today) + " (id \(id))" } ?? "#\(id)"
    }
    // The number the coordinator's tools take for it: today's count, else the full id (resolveOrderID).
    static func toolNumber(_ id: Int, today: String = RoomOrder.today()) -> Int { orderDayKey(id) == today ? orderDaySeq(id) : id }
    static func shortDay(_ day: String, today: String) -> String {
        let d = Array(day)
        guard d.count == 8 else { return day }
        let md = String(d[4...5]) + "/" + String(d[6...7])
        return day.prefix(4) == today.prefix(4) ? md : String(d[2...3]) + "/" + md
    }
    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    static func today() -> String { dayKey(now()) }
}

// A project's orders, in `rooms.json` beside the coordinator's ledger. Written whole on each change, before anything it
// says is started, so a restart never gives an order twice. Main thread only.
struct OrderBook: Codable, Equatable {
    var version = 1
    var project: String
    var nextOrder = 1, nextRoom = 1   // the next count of `resetDay` (plain numbers before daily numbers)
    var resetDay: String?             // "YYYYMMDD": the day the counts last went back to 1 (nil: never)
    var plan = ""                 // the coordinator's own notes for large work (plan_write)
    var orders: [RoomOrder] = []
    static let kept = 300
    func order(_ id: Int) -> RoomOrder? { orders.first { $0.id == id } }
    mutating func trim() {
        let extra = orders.count - Self.kept
        if extra > 0 { let old = Set(orders.filter { $0.state.ended && $0.told }.prefix(extra).map(\.id)); orders.removeAll { old.contains($0.id) } }
    }
}

final class OrderStore {
    let project: String, folder: URL
    var url: URL { folder.appendingPathComponent("rooms.json") }
    // What went wrong with coordinators here, one line each (mistake_note); read at the start of every coordinator turn.
    var mistakesURL: URL { folder.appendingPathComponent("mistakes.md") }
    private var saved: OrderBook?
    var onChange: ((OrderBook) -> Void)?
    init(project: String, folder: URL) { self.project = project; self.folder = folder }

    var book: OrderBook {
        if let saved { return saved }
        var book = OrderBook(project: project)
        if let data = try? Data(contentsOf: url) {
            if let read = try? JSONDecoder().decode(OrderBook.self, from: data), read.version == 1, read.project == project { book = read }
            else {
                // Kept for a person, never written over.
                let stamp = Int(Date().timeIntervalSince1970)
                try? FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("rooms.broken-\(stamp).json"))
            }
        }
        saved = book
        return book
    }

    // Not saved: nothing changed, for the app too.
    func update(_ edit: (inout OrderBook) throws -> Void) throws {
        precondition(Thread.isMainThread)
        var next = book
        try edit(&next)
        guard next != saved else { return }
        next.trim()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(next).write(to: url, options: .atomic)
        saved = next
        onChange?(next)
    }

    var mistakes: [String] { ((try? String(contentsOf: mistakesURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0.hasPrefix("- ") } }
    func noteMistake(_ text: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = ISO8601DateFormatter().string(from: Date()).prefix(10)
        let before = (try? String(contentsOf: mistakesURL, encoding: .utf8)) ?? "# Coordinator mistakes\n"
        try (before + "- \(day): \(text.replacingOccurrences(of: "\n", with: " "))\n").write(to: mistakesURL, atomically: true, encoding: .utf8)
    }
}

// Which seats (an agent's hidden chat) work now, read from any thread: the run rules, the tools, the answering places.
final class SeatRuns {
    struct Run: Equatable {
        var id: UUID, order: Int, room: UUID, coordinator: UUID
        var files: URL { ChatFolders.folder(coordinator) }
        var allowed: Set<String>      // who may do it: the one named, or everyone an automatic pick may take
        var copy: Bool
        var see: RoomOrder.See
        var upTo: Int                 // the room's newest post when it started (`see` posts and later ones it may not read)
        var named = false             // the coordinator named the account: a hand-over tries its provider first

        // A shared destination only for the live order. Never follow a redirected .work or files folder.
        func deliverableRoot() throws -> WorkspaceRoot {
            let folder = files
            for url in [folder.deletingLastPathComponent(), folder] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                    throw MaterialReader.error(L("코디네이터 대화 폴더가 심볼릭 링크예요.", "The coordinator chat folder is a symbolic link."))
                }
            }
            return WorkspaceRoot(path: folder.path, directory: true, writable: true)
        }
    }
    static let shared = SeatRuns()
    private let lock = NSLock()
    private var runs: [UUID: Run] = [:]
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return runs.isEmpty }
    func run(seat: UUID) -> Run? { lock.lock(); defer { lock.unlock() }; return runs[seat] }
    typealias Pick = (Account) -> OrderChoice?
    private var picks: [UUID: Pick] = [:]
    func begin(_ run: Run, seat: UUID, pick: Pick? = nil) {
        lock.lock(); runs[seat] = run; picks[run.id] = pick; lock.unlock()
    }
    func picker(_ id: UUID) -> Pick? { lock.lock(); defer { lock.unlock() }; return picks[id] }
    func end(seat: UUID, run: UUID) { lock.lock(); if runs[seat]?.id == run { runs[seat] = nil; picks[run] = nil }; lock.unlock() }
}
