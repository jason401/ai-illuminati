import Foundation
import AIChatRecords
import AILocalization

// One open order as the coordinator chat's dock shows it (OpenRoomDock). Codable: the iPhone gets the same rows as JSON.
struct OrderDockRow: Codable, Equatable, Identifiable {
    enum State: String, Codable { case running, waiting }
    var id: Int
    var tag: String           // "#13"; another day's "01/01 #13" (RoomOrder.displayTag)
    var room: String          // "R9" (another day's "20270101-R9") to find the room by; empty when the room was deleted
    var roomTag: String       // "R9"; another day's "R9 · 01/01"
    var roomTitle: String
    var title: String         // the room's title and the order's STEP marker, not the raw prompt
    var state: State
    var who: String           // the AIs working on it; empty while it waits
    var tool: String?         // what the first of them does now
    var minutes: Int?         // how long that one has worked
    var after: [Int]          // open orders it still waits for
    var afterTags: [String]
    var prompt: String
    var tierLabel: String?
    var chip: String?         // where the merge plan puts it: "묶음1", "#3 사본 이어서" (MergePlanRows.chip)
}

// A finished order from an active batch or not yet read by the coordinator, shown on its card as soon as it ends.
struct OrderDockResult: Equatable, Identifiable {
    var id: Int
    var tag: String
    var room: String          // "R9"; empty when the room was deleted
    var roomTag: String
    var roomTitle: String
    var title: String
    var state: RoomOrder.State
    var who: String
    var result: String        // short preview of the order's answer or error
    var prompt: String
    var tierLabel: String?
    var chip: String? = nil   // "묶음1 대기 · 2/3 끝": why it is not in main yet
}

// Made from the order book and the chats alone, so the Mac dock and the iPhone show the same rows.
enum OrderDockRows {
    struct Room: Equatable {
        var number: Int; var title: String; var dayKey: String? = nil
        var link: OpenRoomLink { OpenRoomLink(coordinator: Self.anyone, number: number, dayKey: dayKey) }   // for its name and tag
        private static let anyone = UUID()
    }
    struct Seat: Equatable { var activity: String?; var since: Date? }   // a seat's answer in progress

    // A coordinator chat's open orders, running ones first, then the waiting ones each after those it waits for.
    static func rows(coordinator: UUID, book: OrderBook?, conversations: [Conversation], plan: MergePlan? = nil, now: Date = Date()) -> [OrderDockRow] {
        var rooms: [UUID: Room] = [:], seats: [UUID: Seat] = [:]
        for c in conversations {
            if let link = c.openRoom, link.coordinator == coordinator { rooms[c.id] = Room(number: link.number, title: c.title, dayKey: link.dayKey) }
            if c.seatOf != nil, let turn = c.turns.last, turn.answeredAt == nil { seats[c.id] = Seat(activity: turn.activity, since: turn.askedAt) }
        }
        return rows((book?.orders ?? []).filter { $0.coordinator == coordinator }, rooms: rooms, seats: seats, plan: plan, now: now)
    }

    static func rows(_ orders: [RoomOrder], rooms: [UUID: Room], seats: [UUID: Seat], plan: MergePlan? = nil, now: Date = Date(),
                     today: String = RoomOrder.today()) -> [OrderDockRow] {
        let open = orders.filter { !$0.state.ended }
        let ids = Set(open.map(\.id))
        let made = open.map { order -> OrderDockRow in
            let room = rooms[order.room]
            let live = order.runs.filter { $0.state == .running }
            let seat = live.lazy.compactMap { $0.seat.flatMap { seats[$0] } }.first
            let waiting = order.state == .waiting
            let after = order.after.filter { ids.contains($0) }
            return OrderDockRow(id: order.id, tag: order.displayTag(today: today), room: room?.link.name(today: today) ?? "",
                                roomTag: room?.link.tag(today: today) ?? "", roomTitle: room?.title ?? "",
                                title: title(order.text, room: room?.title), state: waiting ? .waiting : .running,
                                who: waiting ? "" : (live.isEmpty ? order.runs : live).map(\.name).filter { !$0.isEmpty }.joined(separator: ", "),
                                tool: waiting ? nil : seat?.activity.flatMap(tool),
                                minutes: waiting ? nil : seat?.since.map { max(0, Int(now.timeIntervalSince($0) / 60)) },
                                after: after, afterTags: after.map { RoomOrder.tag($0, today: today) }, prompt: order.text, tierLabel: order.tierLabel,
                                chip: plan.flatMap { MergePlanRows.chip(order, $0) })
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
    static func ended(coordinator: UUID, book: OrderBook?, conversations: [Conversation], plan: MergePlan? = nil) -> [OrderDockResult] {
        var rooms: [UUID: Room] = [:]
        for c in conversations {
            if let link = c.openRoom, link.coordinator == coordinator { rooms[c.id] = Room(number: link.number, title: c.title, dayKey: link.dayKey) }
        }
        return ended((book?.orders ?? []).filter { $0.coordinator == coordinator }, rooms: rooms, plan: plan)
    }

    static func ended(_ orders: [RoomOrder], rooms: [UUID: Room], plan: MergePlan? = nil, today: String = RoomOrder.today(),
                      preview: (RoomOrder) -> String = { resultPreview($0) }) -> [OrderDockResult] {
        let activeBatches = Set(orders.filter { !$0.state.ended }.compactMap(\.batch))
        return orders.filter { order in
            order.state.ended && order.byApp != true && ((order.batch.map(activeBatches.contains) == true) || (!order.told && order.batch != nil))
        }.sorted { $0.id < $1.id }.map { order in
            let room = rooms[order.room]
            return OrderDockResult(id: order.id, tag: order.displayTag(today: today), room: room?.link.name(today: today) ?? "",
                                   roomTag: room?.link.tag(today: today) ?? "", roomTitle: room?.title ?? "",
                                   title: title(order.text, room: room?.title), state: order.state,
                                   who: order.runs.map(\.name).filter { !$0.isEmpty }.joined(separator: ", "),
                                   result: (continuedBy(order, in: orders).map { continuing($0) + " · " } ?? "") + preview(order), prompt: order.text, tierLabel: order.tierLabel,
                                   chip: plan.flatMap { MergePlanRows.chip(order, $0) })
        }
    }

    // The open order that goes on in this ended order's copy (OpenRooms.continuation): the copy waits for it, not stuck.
    static func continuedBy(_ order: RoomOrder, in orders: [RoomOrder]) -> Int? {
        orders.first { !$0.state.ended && $0.continues == order.id && $0.coordinator == order.coordinator }?.id
    }
    static func continuing(_ id: Int) -> String { L("\(RoomOrder.tag(id))가 이어서 작업 중", "\(RoomOrder.tag(id)) continues in this copy") }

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

    // The card's first line is the title; "#1 · R1" goes on the line under it.
    static func resultHead(_ item: OrderDockResult) -> String { item.title }
    static func resultMeta(_ item: OrderDockResult) -> String { ([item.tag, item.roomTag] + (item.who.isEmpty ? [] : [item.who]) + [resultStatus(item.state)]).filter { !$0.isEmpty }.joined(separator: " · ") }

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
    // The card's first line: the title alone.
    static func head(_ row: OrderDockRow) -> String { row.title }
    // The line under it: "#13 · R9 · ChatGPT (개인) · Bash · 128 min" running, "#17 · R14 · waiting · after #16, #14" waiting.
    static func detail(_ row: OrderDockRow) -> String {
        let place = [row.tag, row.roomTag].filter { !$0.isEmpty }
        guard row.state == .running else {
            let list = row.afterTags.joined(separator: ", ")
            return (place + [list.isEmpty ? L("대기", "waiting") : L("대기 · \(list) 끝나면", "waiting · after \(list)")]).joined(separator: " · ")
        }
        return (place + [row.who.isEmpty ? nil : row.who, row.tool, row.minutes.map { L("\($0)분", "\($0) min") }].compactMap { $0 }).joined(separator: " · ")
    }
}

// One batch of the merge plan as the dock and the phone show it (test-flow plan, part 4). Made from the plan and the running
// tests alone (MergePlanRows.rows), so the Mac card and the phone lines say the same.
struct MergePlanRow: Equatable, Identifiable {
    struct Test: Equatable { var stage: String?, n: Int?, total: Int?, fraction: Double?, remaining: TimeInterval?, overdue = false }
    var id: Int
    var state: MergeBatch.State
    var chains: [[Int]]          // serial orders share a copy: one joined run of cells
    var ready: Set<Int>          // the first order of each chain whose copy finished
    var end: Date?               // when its full test ends: promised end + one test while open, the forecast while testing
    var test: Test?
    var lines: [String] = []     // the failure and culprit-hunt lines
}

enum MergePlanRows {
    static var testTime: TimeInterval = 600   // the plan's "전체 테스트 ~10분", when no past run says otherwise
    static let changeShown: TimeInterval = 600, closedShown: TimeInterval = 1800, historyShown = 30

    static func time(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date)
    }

    // A project's plan as the screens read it: nil while the app does not merge by itself or nothing is planned.
    static func current(_ rooms: OpenRooms, coordinator: UUID) -> MergePlan? {
        guard let store = rooms.store(coordinator: coordinator) else { return nil }
        let plan = rooms.merges.plan(store).plan
        return plan.batches.isEmpty ? nil : plan
    }

    // Open and testing batches, and the newest closed one while its last change is recent (its failure lines matter).
    static func rows(_ plan: MergePlan, jobs: [MergeProgress], now: Date = Date()) -> [MergePlanRow] {
        let last = plan.revisions.last?.time
        let closed = plan.batches.last { $0.state == .merged || $0.state == .failed }
        let shown = plan.batches.filter { b in
            b.state == .open || b.state == .testing || (b.id == closed?.id && last.map { now.timeIntervalSince($0) < closedShown } == true)
        }
        return shown.map { b in
            var row = MergePlanRow(id: b.id, state: b.state, chains: b.chains, ready: Set(b.ready))
            let job = b.state == .testing ? jobs.first { job in if case .order(_, let id, _) = job.source { return b.members.contains(id) }; return false } : nil
            switch b.state {
            case .open: row.end = b.etaEnd.map { max($0, now).addingTimeInterval(testTime) }
            case .testing:
                let forecast = job?.forecast(now: now)
                row.test = MergePlanRow.Test(stage: job?.stage?.name, n: job?.stage?.n, total: job?.stage?.total, fraction: forecast?.fraction,
                                             remaining: forecast?.remaining, overdue: forecast?.overdue ?? false)
                row.end = forecast.map { now.addingTimeInterval($0.remaining) }
            default: break
            }
            if b.state != .open { row.lines = huntLines(plan, b, latest: b.id == (plan.batches.last { $0.state != .open }?.id)) }
            return row
        }
    }

    // Each step of a failure (CopyAutoMerge writes them with add(_:now:) and settle): after the batch closed, the lines that say
    // a test failed, was rerun, who broke it, or how it landed. Lines naming another batch are not its own.
    static func huntLines(_ plan: MergePlan, _ b: MergeBatch, latest: Bool) -> [String] {
        let name = MergePlan.name(b.id)
        guard let closedAt = plan.revisions.firstIndex(where: { $0.text.contains(name) && ($0.text.contains("닫힘") || $0.text.contains("closed")) }) else { return [] }
        let words = ["실패", "범인", "빼고", "재실행", "카드", "들어감", "충돌", "failed", "culprit", "without", "rerun", "landed", "conflicted", "keeps its card", "cut"]
        let lines = plan.revisions[(closedAt + 1)...].map(\.text).filter { text in
            words.contains { text.contains($0) } && (text.contains(name) || !plan.batches.contains { $0.id != b.id && text.contains(MergePlan.name($0.id)) })
        }
        return Array((latest ? lines : lines.filter { $0.contains(name) }).suffix(4))
    }

    // Active batches are those not yet closed for good; each needs one full test.
    static func header(_ rows: [MergePlanRow]) -> String? {
        guard !rows.isEmpty else { return nil }
        let active = rows.filter { $0.state == .open || $0.state == .testing }
        guard !active.isEmpty else { return L("Merge 계획: 묶음 \(rows.count) · 모두 끝", "Merge plan: \(rows.count) batch\(rows.count == 1 ? "" : "es") · all done") }
        let end = active.compactMap(\.end).max().map { L(" · 끝 ~\(time($0))", " · ends ~\(time($0))") } ?? ""
        return L("Merge 계획: 묶음 \(active.count) · 전체 테스트 \(active.count)회 예정", "Merge plan: \(active.count) batch\(active.count == 1 ? "" : "es") · \(active.count) full test\(active.count == 1 ? "" : "s") planned") + end
    }

    static func stateLabel(_ state: MergeBatch.State) -> String {
        switch state {
        case .open: return L("모으는 중", "collecting")
        case .testing: return L("테스트 중", "testing")
        case .merged: return L("들어감", "merged")
        case .failed: return L("실패", "failed")
        }
    }

    // "계획 바뀜 12:15 · E가 묶음1에 합류 (+5분)" for ten minutes after the newest change.
    static func change(_ plan: MergePlan, now: Date = Date()) -> String? {
        guard let last = plan.revisions.last, now.timeIntervalSince(last.time) < changeShown else { return nil }
        return L("계획 바뀜 ", "Plan changed ") + time(last.time) + " · " + last.text
    }
    static func history(_ plan: MergePlan) -> [String] { plan.revisions.suffix(historyShown).reversed().map { time($0.time) + " · " + $0.text } }

    // The order's place in the plan: its batch, the copy it goes on in, or (finished) why it is not in main yet.
    static func chip(_ order: RoomOrder, _ plan: MergePlan) -> String? {
        guard let b = plan.batches.last(where: { ($0.state == .open || $0.state == .testing) && $0.members.contains(order.id) }),
              let chain = b.chains.first(where: { $0.contains(order.id) }), let at = chain.firstIndex(of: order.id) else { return nil }
        let name = MergePlan.name(b.id)
        if !order.state.ended { return at > 0 ? L("\(RoomOrder.tag(chain[at - 1])) 사본 이어서", "continues \(RoomOrder.tag(chain[at - 1]))'s copy") : name }
        if b.state == .testing { return name + L(" 테스트 중", " testing") }
        guard at == chain.count - 1 else { return nil }   // the order that goes on in its copy says so itself
        return name + L(" 대기 · \(b.ready.count)/\(b.chains.count) 끝", " waiting · \(b.ready.count)/\(b.chains.count) done")
    }

    // The phone's lines: "묶음1 · 테스트 중 4/9 · ~3분", one per batch (open: how many copies finished, and the end).
    static func phoneLine(_ row: MergePlanRow, now: Date = Date()) -> String {
        var parts = [MergePlan.name(row.id)]
        switch row.state {
        case .testing:
            var text = stateLabel(.testing)
            if let n = row.test?.n, let total = row.test?.total { text += " \(n)/\(total)" }
            parts.append(text)
            if let left = row.test?.remaining { parts.append(L("~\(max(1, Int((left / 60).rounded(.up))))분", "~\(max(1, Int((left / 60).rounded(.up)))) min")) }
        case .open:
            parts.append(stateLabel(.open) + " " + L("\(row.ready.count)/\(row.chains.count) 끝", "\(row.ready.count)/\(row.chains.count) done"))
            if let end = row.end { parts.append("~" + time(end)) }
        default: parts.append(stateLabel(row.state))
        }
        return parts.joined(separator: " · ")
    }
    // What the phone page reads: lines, the header, the newest change line.
    static func remote(_ plan: MergePlan?, jobs: [MergeProgress], now: Date = Date()) -> [String: Any]? {
        guard let plan else { return nil }
        let rows = rows(plan, jobs: jobs, now: now)
        guard let header = header(rows) else { return nil }
        var result: [String: Any] = ["header": header, "lines": rows.map { phoneLine($0, now: now) }]
        if let change = change(plan, now: now) { result["change"] = change }
        return result
    }
}
