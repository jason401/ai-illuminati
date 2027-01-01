import Foundation
import AILocalization

// One open order as the coordinator chat's dock shows it (OpenRoomDock). Codable: the iPhone gets the same rows as JSON.
struct OrderDockRow: Codable, Equatable, Identifiable {
    enum State: String, Codable { case running, waiting }
    var id: Int
    var room: String          // "R9"; empty when the room was deleted
    var roomTitle: String
    var title: String         // the room's title and the order's STEP marker, not the raw prompt
    var state: State
    var who: String           // the AIs working on it; empty while it waits
    var tool: String?         // what the first of them does now
    var minutes: Int?         // how long that one has worked
    var after: [Int]          // open orders it still waits for
    var prompt: String
    var tierLabel: String?
}

// Made from the order book and the chats alone, so the Mac dock and the iPhone show the same rows.
enum OrderDockRows {
    struct Room: Equatable { var number: Int; var title: String }
    struct Seat: Equatable { var activity: String?; var since: Date? }   // a seat's answer in progress

    // A coordinator chat's open orders, running ones first, then the waiting ones each after those it waits for.
    static func rows(coordinator: UUID, book: OrderBook?, conversations: [Conversation], now: Date = Date()) -> [OrderDockRow] {
        var rooms: [UUID: Room] = [:], seats: [UUID: Seat] = [:]
        for c in conversations {
            if let link = c.openRoom, link.coordinator == coordinator { rooms[c.id] = Room(number: link.number, title: c.title) }
            if c.seatOf != nil, let turn = c.turns.last, turn.answeredAt == nil { seats[c.id] = Seat(activity: turn.activity, since: turn.askedAt) }
        }
        return rows((book?.orders ?? []).filter { $0.coordinator == coordinator }, rooms: rooms, seats: seats, now: now)
    }

    static func rows(_ orders: [RoomOrder], rooms: [UUID: Room], seats: [UUID: Seat], now: Date = Date()) -> [OrderDockRow] {
        let open = orders.filter { !$0.state.ended }
        let ids = Set(open.map(\.id))
        let made = open.map { order -> OrderDockRow in
            let room = rooms[order.room]
            let live = order.runs.filter { $0.state == .running }
            let seat = live.lazy.compactMap { $0.seat.flatMap { seats[$0] } }.first
            let waiting = order.state == .waiting
            return OrderDockRow(id: order.id, room: room.map { "R\($0.number)" } ?? "", roomTitle: room?.title ?? "",
                                title: title(order.text, room: room?.title), state: waiting ? .waiting : .running,
                                who: waiting ? "" : (live.isEmpty ? order.runs : live).map(\.name).filter { !$0.isEmpty }.joined(separator: ", "),
                                tool: waiting ? nil : seat?.activity.flatMap(tool),
                                minutes: waiting ? nil : seat?.since.map { max(0, Int(now.timeIntervalSince($0) / 60)) },
                                after: order.after.filter { ids.contains($0) }, prompt: order.text, tierLabel: order.tierLabel)
        }
        let running = made.filter { $0.state == .running }.sorted { $0.id < $1.id }
        var left = made.filter { $0.state == .waiting }.sorted { $0.id < $1.id }, waiting: [OrderDockRow] = []
        while !left.isEmpty {
            let pending = Set(left.map(\.id))
            // A loop in `after` (never made by the app): by number.
            let next = left.firstIndex { $0.after.allSatisfy { !pending.contains($0) } } ?? 0
            waiting.append(left.remove(at: next))
        }
        return running + waiting
    }

    // The room's title (the first line of the order once the room is gone), with "STEP P2" when the first line names one.
    static func title(_ prompt: String, room: String?) -> String {
        let base = room.flatMap { $0.isEmpty ? nil : $0 } ?? OpenRoomBrief.line(firstLine(prompt), 60)
        return step(prompt).map { base + " · " + $0 } ?? base
    }
    static func step(_ prompt: String) -> String? {
        let line = firstLine(prompt)
        guard let match = stepPattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let token = Range(match.range(at: 1), in: line) else { return nil }
        return "STEP " + line[token]
    }
    private static let stepPattern = try! NSRegularExpression(pattern: "\\bSTEP\\s+([A-Z]?[0-9]+[a-z]?|[A-Z])\\b", options: [.caseInsensitive])
    private static func firstLine(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: true).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    // "Working… (Bash)" from the CLI's activity line gives "Bash"; other lines lose their "…".
    static func tool(_ activity: String) -> String? {
        let text = activity.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(")"), let open = text.range(of: " (", options: .backwards) {
            let name = text[open.upperBound..<text.index(before: text.endIndex)]
            if !name.isEmpty { return String(name) }
        }
        let plain = text.trimmingCharacters(in: CharacterSet(charactersIn: "… ."))
        return plain.isEmpty ? nil : plain
    }

    // The folded dock's one line.
    static func summary(_ rows: [OrderDockRow]) -> String {
        let running = rows.filter { $0.state == .running }.count
        return L("지시 \(rows.count) · 실행 \(running) · 대기 \(rows.count - running)", "Orders \(rows.count) · running \(running) · waiting \(rows.count - running)")
    }
    // "#13 R9 <title>" running, "#17 waiting · after #14, #16" waiting.
    static func head(_ row: OrderDockRow) -> String {
        guard row.state == .waiting else { return "#\(row.id) " + (row.room.isEmpty ? "" : row.room + " ") + row.title }
        let list = row.after.map { "#\($0)" }.joined(separator: ", ")
        return list.isEmpty ? L("#\(row.id) 대기", "#\(row.id) waiting") : L("#\(row.id) 대기 · \(list) 끝나면", "#\(row.id) waiting · after \(list)")
    }
    // "ChatGPT (개인) · Bash · 128 min"; a waiting row: its room and title.
    static func detail(_ row: OrderDockRow) -> String {
        guard row.state == .running else { return ((row.room.isEmpty ? "" : row.room + " ") + row.title) }
        return [row.who.isEmpty ? nil : row.who, row.tool, row.minutes.map { L("\($0)분", "\($0) min") }].compactMap { $0 }.joined(separator: " · ")
    }
}
