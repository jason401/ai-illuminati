import Foundation
import AIChatRecords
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

// A finished order from an active batch or not yet read by the coordinator, shown on its card as soon as it ends.
struct OrderDockResult: Equatable, Identifiable {
    var id: Int
    var room: String          // "R9"; empty when the room was deleted
    var roomTitle: String
    var title: String
    var state: RoomOrder.State
    var who: String
    var result: String        // short preview of the order's answer or error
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

    // Finished orders that belong to an active batch or have not been read by the coordinator yet, so each order's
    // result appears on its card as soon as it ends without waiting for slower sibling orders.
    static func ended(coordinator: UUID, book: OrderBook?, conversations: [Conversation]) -> [OrderDockResult] {
        var rooms: [UUID: Room] = [:]
        for c in conversations {
            if let link = c.openRoom, link.coordinator == coordinator { rooms[c.id] = Room(number: link.number, title: c.title) }
        }
        return ended((book?.orders ?? []).filter { $0.coordinator == coordinator }, rooms: rooms)
    }

    static func ended(_ orders: [RoomOrder], rooms: [UUID: Room],
                      preview: (RoomOrder) -> String = { resultPreview($0) }) -> [OrderDockResult] {
        let activeBatches = Set(orders.filter { !$0.state.ended }.compactMap(\.batch))
        return orders.filter { order in
            order.state.ended && order.byApp != true && ((order.batch.map(activeBatches.contains) == true) || (!order.told && order.batch != nil))
        }.sorted { $0.id < $1.id }.map { order in
            let room = rooms[order.room]
            return OrderDockResult(id: order.id, room: room.map { "R\($0.number)" } ?? "", roomTitle: room?.title ?? "",
                                   title: title(order.text, room: room?.title), state: order.state,
                                   who: order.runs.map(\.name).filter { !$0.isEmpty }.joined(separator: ", "),
                                   result: (continuedBy(order, in: orders).map { continuing($0) + " · " } ?? "") + preview(order), prompt: order.text, tierLabel: order.tierLabel)
        }
    }

    // The open order that goes on in this ended order's copy (OpenRooms.continuation): the copy waits for it, not stuck.
    static func continuedBy(_ order: RoomOrder, in orders: [RoomOrder]) -> Int? {
        orders.first { !$0.state.ended && $0.continues == order.id && $0.coordinator == order.coordinator }?.id
    }
    static func continuing(_ id: Int) -> String { L("#\(id)가 이어서 작업 중", "#\(id) continues in this copy") }

    static func resultPreview(_ order: RoomOrder, posts: [RoomPost]? = nil) -> String {
        let all = posts ?? OpenRooms.log(order.room).posts
        let texts = order.runs.compactMap { run -> String? in
            if let postID = run.post, let text = all.first(where: { $0.id == postID })?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return OpenRoomBrief.line(text, 200)
            }
            if let error = run.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
                return OpenRoomBrief.line(error, 200)
            }
            return nil
        }
        if !texts.isEmpty { return texts.joined(separator: " · ") }
        if let last = all.last(where: { $0.order == order.id && ($0.kind == .answer || $0.kind == .note) }) {
            let trimmed = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return OpenRoomBrief.line(trimmed, 200) }
        }
        return resultStatus(order.state)
    }

    static func resultStatus(_ state: RoomOrder.State) -> String {
        switch state {
        case .done: return L("완료", "done")
        case .failed: return L("실패", "failed")
        case .stopped: return L("중단", "stopped")
        default: return ""
        }
    }

    static func resultHead(_ item: OrderDockResult) -> String {
        "#\(item.id) " + (item.room.isEmpty ? "" : item.room + " ") + item.title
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
    static func summary(_ rows: [OrderDockRow], ended: [OrderDockResult] = []) -> String {
        if rows.isEmpty && !ended.isEmpty {
            return L("결과 도착 \(ended.count)", "\(ended.count) result\(ended.count == 1 ? "" : "s") in")
        }
        let running = rows.filter { $0.state == .running }.count
        var base = L("지시 \(rows.count) · 실행 \(running) · 대기 \(rows.count - running)", "Orders \(rows.count) · running \(running) · waiting \(rows.count - running)")
        guard !ended.isEmpty else { return base }
        let done = ended.filter { $0.state == .done }.count
        let failed = ended.filter { $0.state == .failed }.count
        let stopped = ended.count - done - failed
        if done > 0 { base += L(" · 완료 \(done)", " · done \(done)") }
        if failed > 0 { base += L(" · 실패 \(failed)", " · failed \(failed)") }
        if stopped > 0 { base += L(" · 중단 \(stopped)", " · stopped \(stopped)") }
        return base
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
