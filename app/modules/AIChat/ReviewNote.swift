import Foundation
import AILocalization
import AIProjects

struct ReviewNote: Identifiable, Codable, Equatable {
    enum Side: String, Codable { case old, new }
    enum Target: String, Codable { case chat, order, coordinator, subRoom }

    var id = UUID()
    let diff: DiffTarget
    let path: String
    let side: Side
    let lines: ClosedRange<Int>
    let excerpt: String
    var body: String
    var createdAt = Date()
    var sentAt: Date?
    var target: Target
    var attached = false

    var location: String { "\(path) · \(side.rawValue) L\(lines.lowerBound)–L\(lines.upperBound)" }
    var pending: Bool { sentAt == nil && !attached }

    static func message(_ notes: [Self]) -> String {
        notes.sorted {
            ($0.path, $0.lines.lowerBound, $0.lines.upperBound, $0.createdAt) <
            ($1.path, $1.lines.lowerBound, $1.lines.upperBound, $1.createdAt)
        }.map { note in
            // Code may itself contain Markdown fences. Never trim indentation or empty lines.
            var run = 0, width = 3
            for byte in note.excerpt.utf8 {
                run = byte == 96 ? run + 1 : 0
                width = max(width, run + 1)
            }
            let fence = String(repeating: "\u{60}", count: width)
            return "\(note.location)\n\(fence)\n\(note.excerpt)\n\(fence)\n\(note.body)"
        }.joined(separator: "\n\n")
    }
}

extension Conversation {
    var attachedReviews: [ReviewNote] { (reviewNotes ?? []).filter { $0.attached && $0.sentAt == nil } }

    mutating func updateReviews(_ ids: Set<UUID>, _ edit: (inout ReviewNote) -> Void) {
        guard var notes = reviewNotes else { return }
        for i in notes.indices where ids.contains(notes[i].id) { edit(&notes[i]) }
        reviewNotes = notes
    }
}

// A label or a Git SHA can be shared by several orders, runs and turns.
extension DiffTarget {
    func matches(_ other: Self) -> Bool {
        root == other.root && source == other.source && turns == other.turns && order == other.order && sub == other.sub
    }

    func destination(state: RoomOrder.State?) -> ReviewNote.Target? {
        switch source {
        case .orderRun where order != nil, .subRoom where order != nil:
            guard let state else { return nil }
            return state.ended ? .coordinator : .order
        case .orderRun: return sub == nil ? nil : .subRoom
        case .subRoom: return sub == nil ? nil : .subRoom
        case .turn, .twoTurns, .commit, .range, .workingTree: return .chat
        }
    }
}

struct ReviewDelivery {
    let discussion: Discussion
    let room: UUID
    let diff: DiffTarget

    var destination: ReviewNote.Target? {
        guard discussion.currentID == room else { return nil }
        let chat = discussion.current
        if let order = diff.order {
            guard room == order.coordinator || chat.openRoom?.coordinator == order.coordinator,
                  let live = discussion.openRooms.store(coordinator: order.coordinator)?.book.order(order.id),
                  live.coordinator == order.coordinator, live.room == room || room == live.coordinator,
                  live.runs.contains(where: { $0.id == order.run && $0.root == diff.root }) else { return nil }
            return diff.destination(state: live.state)
        }
        if let sub = diff.sub {
            guard sub.room == room else { return nil }
        } else if chat.meetingOf != nil || room == Discussion.legacyHistoryRoom { return nil }
        return diff.destination(state: nil)
    }

    func send(path: String?) -> String? {
        let unavailable = L("보낼 대상을 찾을 수 없어요.", "Review recipient unavailable.")
        guard let target = destination else { return unavailable }
        let notes = (discussion.current.reviewNotes ?? []).filter {
            $0.pending && diff.matches($0.diff) && (path == nil || path == $0.path)
        }
        guard !notes.isEmpty else { return nil }
        let ids = Set(notes.map(\.id))
        if target == .chat {
            // Stamp the chip only when the composer accepts the message.
            discussion.change(room, save: true) { $0.updateReviews(ids) { $0.attached = true } }
            discussion.navigation.focusRequest += 1
            return nil
        }
        if let error = request(ReviewNote.message(notes)) { return error }
        let now = Date()
        discussion.change(room, save: true) { chat in
            chat.updateReviews(ids) { $0.sentAt = now; $0.target = target }
        }
        return nil
    }

    func request(_ message: String, rejectedCopy: Bool = false) -> String? {
        let unavailable = L("보낼 대상을 찾을 수 없어요.", "Review recipient unavailable.")
        guard let target = destination else { return unavailable }
        switch target {
        case .chat: return unavailable
        case .order:
            guard let order = diff.order else { return unavailable }
            do {
                _ = try discussion.openRooms.tell(order.id, message, coordinator: order.coordinator, byUser: true)
            } catch { return error.localizedDescription }
        case .coordinator:
            guard let order = diff.order else { return unavailable }
            if rejectedCopy {
                do {
                    if try discussion.openRooms.correctCopy(order, feedback: message) { break }
                } catch { return error.localizedDescription }
            }
            let text = L("지시 \(RoomOrder.tag(order.id)) 검토", "Review of order \(RoomOrder.tag(order.id))") + "\n\n" + message
            if discussion.runningRooms.contains(order.coordinator) {
                discussion.enqueue(.review(text), room: order.coordinator)
            } else if let error = discussion.startTurn(room: order.coordinator, question: text) { return error }
        case .subRoom:
            guard let link = diff.sub,
                  discussion.splits.messageSub(link, message, from: L("[사용자가 보냄] ", "[From the user] "), review: true) != nil
            else { return unavailable }
        }
        do { try CopyReviewRecord(discussion: discussion).record(.requested, for: diff) }
        catch { return L("전송했지만 카드 저장 실패", "Sent, but could not save the card") + " · " + error.localizedDescription }
        return nil
    }
}
