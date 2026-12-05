import Foundation

// What the iPhone's notifications follow (docs/IPHONE_PUSH_PLAN.md): items that came into the inbox since the last look,
// with the page's own row (RemoteChats.inbox: name, one line, the chat it opens). Items there at the start are known,
// not new. The App decides whether and where to send them; this only tells.
public final class InboxWatch {
    public static let shared = InboxWatch()
    public struct Item: Equatable {
        public let id: String
        public let title: String
        public let body: String
        public let open: String     // the page's fragment: the chat (#c=<id>) or the inbox (#inbox)
    }
    // New items and how many the inbox has now; on the main queue.
    public var appeared: (([Item], Int) -> Void)?
    private weak var discussion: Discussion?
    private var known: Set<String>?
    private var timer: Timer?

    // Looks every few seconds while on (the phone page polls its list as often).
    public func start(_ discussion: Discussion, every seconds: TimeInterval = 4) {
        self.discussion = discussion
        guard timer == nil else { return }
        known = nil
        look()
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    public func stop() { timer?.invalidate(); timer = nil; known = nil }

    // The inbox's ids now (an item that left within the App's short wait is not sent).
    public var ids: Set<String> { Set(rows().map(\.id)) }

    func look() {
        let rows = rows(), now = Set(rows.map(\.id))
        defer { known = now }
        guard let known else { return }
        let fresh = rows.filter { !known.contains($0.id) }
        if !fresh.isEmpty { appeared?(fresh, rows.count) }
    }

    private func rows() -> [Item] {
        guard let discussion, discussion.host == nil else { return [] }
        return RemoteChats.inbox(discussion).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let room = row["room"] as? String
            return Item(id: id, title: row["name"] as? String ?? "AI Illuminati", body: row["line"] as? String ?? "",
                        open: room.map { "#c=" + $0 } ?? "#inbox")
        }
    }
}
