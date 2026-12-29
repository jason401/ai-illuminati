import Foundation

struct UnreadRoomsDeps {
    let isHost: () -> Bool
    let file: () -> URL?
    let chat: (UUID) -> Conversation?
    let isTodo: (UUID) -> Bool
    let visibleRoom: () -> UUID?
    let editRequest: (UUID, (inout ChatTurn, Bool) -> Bool) -> Bool
    let willChange: () -> Void
}

// Answers that ended off screen stay listed on this Mac until opened.
final class UnreadRooms {
    private let deps: UnreadRoomsDeps
    var unreadRooms: [UUID: Date] = [:] { willSet { deps.willChange() } }

    init(_ deps: UnreadRoomsDeps) { self.deps = deps }

    func noteFinished(_ room: UUID, stopped: Bool) {
        guard deps.isHost(), !stopped, let chat = deps.chat(room), chat.meetingOf == nil, chat.hasContent,
              !deps.isTodo(room) else { return }
        if ChatInputRequest.pending(in: chat) != nil { markSeen(room); return }
        if room == deps.visibleRoom() { return }
        unreadRooms[room] = Date()
        writeUnread()
    }

    // Opening a chat is enough to count it as seen.
    func markSeen(_ room: UUID) {
        guard unreadRooms.removeValue(forKey: room) != nil else { return }
        writeUnread()
    }

    // Dismiss only the latest request. The answer and the chat's place in the list stay intact.
    func dismissInputRequest(_ room: UUID) -> Bool {
        let dismissed = deps.editRequest(room) { turn, pending in
            guard pending, let text = turn.inputRequest else { return false }
            ChatInputRequest.dismissed[room] = (turn.id, text)
            turn.inputRequest = nil
            return true
        }
        if dismissed { markSeen(room) }
        return dismissed
    }

    // Undo applies only while the same turn is still last.
    func restoreInputRequest(_ room: UUID) -> Bool {
        guard let saved = ChatInputRequest.dismissed.removeValue(forKey: room) else { return false }
        return deps.editRequest(room) { turn, _ in
            guard turn.id == saved.turn, turn.inputRequest == nil else { return false }
            turn.inputRequest = saved.text
            return true
        }
    }

    // Several at once, one write.
    func markSeen(_ rooms: [UUID]) {
        let before = unreadRooms.count
        for room in rooms { unreadRooms.removeValue(forKey: room) }
        if unreadRooms.count != before { writeUnread() }
    }

    func markAllSeen() {
        guard !unreadRooms.isEmpty else { return }
        unreadRooms = [:]
        writeUnread()
    }

    func seeOpenChat() {
        if let room = deps.visibleRoom() { markSeen(room) }
    }

    private func writeUnread() {
        guard deps.isHost(), let file = deps.file() else { return }
        var out: [String: Date] = [:]
        for (room, at) in unreadRooms { out[room.uuidString] = at }
        do {
            if out.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(out).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {}
    }

    // The list saved last time, without chats deleted since.
    func loadUnread(known: Set<UUID>) -> [UUID: Date] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = deps.file(), let data = try? Data(contentsOf: file),
              let saved = try? decoder.decode([String: Date].self, from: data) else { return [:] }
        var out: [UUID: Date] = [:]
        for (key, at) in saved { if let room = UUID(uuidString: key), known.contains(room) { out[room] = at } }
        return out
    }
}
