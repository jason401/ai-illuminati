import Foundation
import AILocalization

// Parallel copy orders tested together (test-flow plan 4b): the app puts copy orders into batches and, once every copy of a
// batch finished, merges them one after another into a temporary copy made from the latest main, runs the full test once
// and lands it (CopyAutoMerge.startBatch). The coordinator only says "parallel" or "after X"; the batches are the app's.
// Worked out again whenever an order ends and while a batch waits (ends move); a closed batch (testing, merged, failed)
// never changes. Saved beside the project's orders (MergePlanStore), so a restart keeps it.
struct PlanChange: Codable, Equatable { var time: Date; var text: String }

struct MergeBatch: Codable, Equatable, Identifiable {
    enum State: String, Codable { case open, testing, merged, failed }
    var id: Int
    var state = State.open
    // Order ids by copy: the first made the copy, each later one went on in it (OpenRooms.continuation).
    var chains: [[Int]] = []
    var ready: [Int] = []          // chains (by their first order) whose copy finished and waits for the others
    var etaEnd: Date?              // the end it promised: a join or a chain may move it by `slack`, no more
    var tempBranch: String?        // the temporary copy it is tested in
    var dropped: [Int]?            // a batch that landed without the chain of its culprit: that chain's orders
    var members: [Int] { chains.flatMap { $0 } }
}

struct MergePlan: Codable, Equatable {
    var version = 1
    var nextBatch = 1
    var batches: [MergeBatch] = []
    var revisions: [PlanChange] = []
    static let most = 4                          // copies in one batch
    static let slack: TimeInterval = 600         // how much later a batch may end for one more copy or a slow one
    static let overdueLeft: TimeInterval = 300   // an order past its estimate still looks this far from done
    static let keptBatches = 50, keptChanges = 200

    typealias Estimate = (RoomOrder, OrderBook) -> TimeInterval
    // How long an order runs; a test sets it.
    static var estimate: Estimate = history

    // The copy orders it plans: a new copy, or one going on in another's. The app's own (conflict fixes) merge alone.
    static func batched(_ o: RoomOrder) -> Bool { o.byApp != true && (o.place == .copy || o.continues != nil) }
    // The order whose copy `o` works in (or will, as OpenRooms.continuation decides when X ends): nil, its own copy.
    static func follows(_ o: RoomOrder, _ book: OrderBook) -> Int? {
        if let x = o.continues { return x }
        guard o.state == .waiting, o.place == .copy, o.byApp != true, o.round == 1, o.slots.count == 1, o.after.count == 1,
              let x = book.order(o.after[0]), x.place == .copy, x.slots.count == 1, x.state != .failed, x.state != .stopped,
              !book.orders.contains(where: { $0.id != o.id && $0.id != x.id && ($0.after.contains(x.id) || $0.continues == x.id || $0.place == .of(x.id)) }) else { return nil }
        return x.id
    }
    static func root(_ id: Int, _ book: OrderBook) -> Int {
        var id = id, seen: Set<Int> = []
        while let x = book.order(id)?.continues, seen.insert(id).inserted { id = x }
        return id
    }

    // The order's tier's median run time over its last 10 done copy orders (3 at least), else a default by tier.
    static func history(_ o: RoomOrder, _ book: OrderBook) -> TimeInterval {
        let tier = o.nextTier ?? o.tier
        let times = book.orders.filter { $0.state == .done && batched($0) && ($0.nextTier ?? $0.tier) == tier }.suffix(10).compactMap { done -> TimeInterval? in
            guard let ended = done.ended else { return nil }
            return ended.timeIntervalSince(([done.at] + done.after.compactMap { book.order($0)?.ended }).max() ?? done.at)
        }.sorted()
        if times.count >= 3 { return max(60, times[times.count / 2]) }
        switch tier { case .light: return 600; case .hard: return 1800; case .highest: return 2700; default: return 1200 }
    }

    // When an order ends: ended as it did; running from its start (the orders before it ended) plus its estimate, or a little
    // after now once past it; waiting after the orders before it.
    final class Ends {
        let book: OrderBook, now: Date, estimate: Estimate
        private var memo: [Int: Date] = [:]
        init(_ book: OrderBook, now: Date, estimate: @escaping Estimate) { self.book = book; self.now = now; self.estimate = estimate }
        func end(_ id: Int, depth: Int = 0) -> Date {
            if let known = memo[id] { return known }
            guard let o = book.order(id), depth < 50 else { return now }
            let end: Date
            if o.state.ended { end = o.ended ?? now }
            else {
                let start = ([o.at] + o.after.map { self.end($0, depth: depth + 1) }).max() ?? o.at, takes = estimate(o, book)
                if o.state == .waiting { end = max(start, now).addingTimeInterval(takes) }
                else { let planned = start.addingTimeInterval(takes); end = planned > now ? planned : now.addingTimeInterval(MergePlan.overdueLeft) }
            }
            memo[id] = end
            return end
        }
        func chain(_ chain: [Int]) -> Date { chain.last.map { end($0) } ?? now }
        func batch(_ b: MergeBatch) -> Date? { b.chains.map(chain).max() }
    }

    func batch(_ id: Int) -> MergeBatch? { batches.first { $0.id == id } }
    // The closed batch being tested that holds order `x` (rule 4: a serial order after x cannot go on in x's copy).
    func testing(_ x: Int) -> MergeBatch? { batches.first { $0.state == .testing && $0.members.contains(x) } }
    // The open batch holding the chain that starts with `root`.
    func open(_ root: Int) -> Int? { batches.first { $0.state == .open && $0.chains.contains { $0.first == root } }?.id }
    static func label(_ chain: [Int]) -> String { chain.map { RoomOrder.tag($0) }.joined(separator: "→") }
    static func name(_ id: Int) -> String { L("묶음\(id)", "batch \(id)") }
    private static func minutes(_ t: TimeInterval) -> Int { max(0, Int((t / 60).rounded())) }
    private mutating func note(_ now: Date, _ text: String) { revisions.append(PlanChange(time: now, text: text)) }
    private func index(_ id: Int) -> Int? { batches.firstIndex { $0.id == id } }

    // MARK: Planning

    // Rules 2, 3 and 5 of the plan: chains checked against the orders as they stand, new copy orders placed (those not ended,
    // and `ending`, the one ending now), then any batch running late by more than `slack` loses its slowest chain.
    mutating func sync(_ book: OrderBook, now: Date, ending: Int? = nil, estimate: @escaping Estimate = MergePlan.estimate) {
        let ends = Ends(book, now: now, estimate: estimate)
        var loose: Set<Int> = []
        for b in batches.indices where batches[b].state == .open {
            batches[b].chains = batches[b].chains.compactMap { chain in
                var kept: [Int] = []
                for id in chain {
                    guard let o = book.order(id), kept.isEmpty || Self.follows(o, book) == kept.last else { break }
                    kept.append(id)
                }
                loose.formUnion(chain.dropFirst(kept.count).filter { book.order($0) != nil })
                return kept.isEmpty ? nil : kept
            }
            let firsts = Set(batches[b].chains.compactMap(\.first))
            batches[b].ready.removeAll { !firsts.contains($0) }
        }
        batches.removeAll { $0.state == .open && $0.chains.isEmpty }
        var known = Set(batches.flatMap(\.members))
        for o in book.orders where Self.batched(o) && !known.contains(o.id) && (!o.state.ended || o.id == ending && o.state == .done || loose.contains(o.id)) {
            place(o, book, ends, now)
            known.insert(o.id)
        }
        replan(ends, now)
    }

    private mutating func place(_ o: RoomOrder, _ book: OrderBook, _ ends: Ends, _ now: Date) {
        let at = min(o.at, now)
        // Serial: on the end of X's chain in an open batch. More than `slack` later: X's chain goes to the next batch.
        if let x = Self.follows(o, book), let b = batches.firstIndex(where: { $0.state == .open && $0.chains.contains { $0.last == x } }),
           let c = batches[b].chains.firstIndex(where: { $0.last == x }) {
            let before = max(batches[b].etaEnd ?? now, ends.batch(batches[b]) ?? now)
            let first = batches[b].chains[c][0]
            batches[b].chains[c].append(o.id)
            batches[b].ready.removeAll { $0 == first }
            let after = ends.batch(batches[b]) ?? now
            note(at, L("\(RoomOrder.tag(o.id)) \(RoomOrder.tag(x)) 사본에서 이어서 · \(Self.name(batches[b].id)) (+\(Self.minutes(after.timeIntervalSince(before)))분)",
                       "\(RoomOrder.tag(o.id)) goes on in \(RoomOrder.tag(x))'s copy · \(Self.name(batches[b].id)) (+\(Self.minutes(after.timeIntervalSince(before))) min)"))
            if after.timeIntervalSince(before) > Self.slack, batches[b].chains.count > 1 { move(b, c, ends, at, late: after.timeIntervalSince(before)) }
            else { batches[b].etaEnd = max(before, after) }
            return
        }
        // Parallel: the first open batch with room that it would not make end more than `slack` later; else a new one.
        let end = ends.end(o.id)
        var late: (batch: Int, by: TimeInterval)?
        for b in batches.indices where batches[b].state == .open && batches[b].chains.count < Self.most {
            let before = max(batches[b].etaEnd ?? now, ends.batch(batches[b]) ?? now), by = end.timeIntervalSince(before)
            if by <= Self.slack {
                batches[b].chains.append([o.id]); batches[b].etaEnd = max(before, end)
                return note(at, L("\(RoomOrder.tag(o.id)) \(Self.name(batches[b].id))에 합류 (+\(Self.minutes(by))분)", "\(RoomOrder.tag(o.id)) joined \(Self.name(batches[b].id)) (+\(Self.minutes(by)) min)"))
            }
            late = late ?? (batches[b].id, by)
        }
        let id = nextBatch; nextBatch += 1
        batches.append(MergeBatch(id: id, chains: [[o.id]], etaEnd: end))
        if let late {
            note(at, L("\(Self.name(id)) 새로 엶: \(RoomOrder.tag(o.id)) (\(Self.name(late.batch))이 \(Self.minutes(late.by))분 늦어져서)",
                       "\(Self.name(id)) opened: \(RoomOrder.tag(o.id)) (\(Self.name(late.batch)) would end \(Self.minutes(late.by)) min later)"))
        } else { note(at, L("\(Self.name(id)) 새로 엶: \(RoomOrder.tag(o.id))", "\(Self.name(id)) opened: \(RoomOrder.tag(o.id))")) }
    }

    // Chain c of batch b into the next open batch with room (or a new one); the rest of b is tested first.
    private mutating func move(_ b: Int, _ c: Int, _ ends: Ends, _ now: Date, late: TimeInterval) {
        let chain = batches[b].chains.remove(at: c), from = batches[b].id
        batches[b].ready.removeAll { $0 == chain[0] }
        batches[b].etaEnd = ends.batch(batches[b])
        let end = ends.chain(chain)
        let to: Int
        if let t = batches.indices.first(where: { $0 > b && batches[$0].state == .open && batches[$0].chains.count < Self.most }) {
            batches[t].chains.append(chain); batches[t].etaEnd = max(batches[t].etaEnd ?? end, end); to = batches[t].id
        } else {
            to = nextBatch; nextBatch += 1
            batches.append(MergeBatch(id: to, chains: [chain], etaEnd: end))
        }
        note(now, L("\(Self.label(chain)) \(Self.name(to))로 분리 · \(Self.name(from))이 \(Self.minutes(late))분 늦어져서 나머지 먼저 테스트",
                    "\(Self.label(chain)) moved to \(Self.name(to)): \(Self.name(from)) would end \(Self.minutes(late)) min later, the rest is tested first"))
    }

    // Rule 5: an open batch now ending more than `slack` after its promise loses its slowest chain still working (one that
    // ended late is merged with the rest: that costs no test).
    private mutating func replan(_ ends: Ends, _ now: Date) {
        var b = 0
        while b < batches.count {
            defer { b += 1 }
            guard batches[b].state == .open else { continue }
            while batches[b].chains.count > 1, let promised = batches[b].etaEnd, let end = ends.batch(batches[b]), end.timeIntervalSince(promised) > Self.slack,
                  let c = batches[b].chains.indices.filter({ !batches[b].ready.contains(batches[b].chains[$0][0]) && ends.book.order(batches[b].chains[$0].last ?? 0)?.state.ended != true }).max(by: { ends.chain(batches[b].chains[$0]) < ends.chain(batches[b].chains[$1]) }),
                  ends.chain(batches[b].chains[c]) == end {
                move(b, c, ends, now, late: end.timeIntervalSince(promised))
            }
        }
    }

    // MARK: Finished copies and the test

    mutating func ready(_ root: Int) {
        guard let b = batches.firstIndex(where: { $0.state == .open && $0.chains.contains { $0.first == root } }), !batches[b].ready.contains(root) else { return }
        batches[b].ready.append(root)
    }
    mutating func unready(_ root: Int) { for b in batches.indices where batches[b].state == .open { batches[b].ready.removeAll { $0 == root } } }
    // A chain that ended with nothing to merge (failed, no commits, its card waits for the user) leaves its batch.
    mutating func leave(_ root: Int, now: Date) {
        guard let b = batches.firstIndex(where: { $0.state == .open && $0.chains.contains { $0.first == root } }),
              let c = batches[b].chains.firstIndex(where: { $0.first == root }) else { return }
        let chain = batches[b].chains.remove(at: c)
        batches[b].ready.removeAll { $0 == root }
        note(now, L("\(Self.label(chain)) \(Self.name(batches[b].id))에서 빠짐 (합칠 것이 없거나 카드로 남음)", "\(Self.label(chain)) left \(Self.name(batches[b].id)) (nothing to merge, or its card waits)"))
        if batches[b].chains.isEmpty { batches.remove(at: b) }
    }
    // Every chain finished: the batch closes for its one full test and never changes after.
    func closable(_ b: MergeBatch) -> Bool { b.state == .open && !b.chains.isEmpty && b.chains.allSatisfy { b.ready.contains($0[0]) } }
    mutating func close(_ id: Int, branch: String?, now: Date) {
        guard let b = index(id), batches[b].state == .open else { return }
        batches[b].state = .testing; batches[b].tempBranch = branch
        let labels = batches[b].chains.map(Self.label).joined(separator: ", ")
        note(now, L("\(Self.name(id)) 닫힘 · 전체 테스트 1회: \(labels)", "\(Self.name(id)) closed · one full test: \(labels)"))
    }
    mutating func settle(_ id: Int, merged: Bool, now: Date, dropped: [Int]? = nil, _ text: String) {
        guard let b = index(id), batches[b].state == .testing else { return }
        batches[b].state = merged ? .merged : .failed
        batches[b].dropped = dropped
        note(now, text)
    }
    // A step of a failed batch's culprit hunt (CopyAutoMerge.batchSteps), one line each.
    mutating func add(_ text: String, now: Date) { note(now, text) }
    mutating func noteConflict(_ id: Int, _ chain: [Int], now: Date) {
        note(now, L("\(Self.label(chain)) \(Self.name(id))에서 충돌 · 혼자 다시 합침", "\(Self.label(chain)) conflicted in \(Self.name(id)) · merged alone"))
    }
    // After a restart: a test that was running was cut, so its batch failed; its copies stay for the tidy and the cards.
    mutating func restarted(now: Date) {
        for b in batches.indices where batches[b].state == .testing {
            batches[b].state = .failed
            note(now, L("앱이 다시 시작돼 \(Self.name(batches[b].id)) 테스트가 끊겼어요", "The app restarted; \(Self.name(batches[b].id))'s test was cut"))
        }
    }
    mutating func trim() {
        let closed = batches.filter { $0.state == .merged || $0.state == .failed }
        if closed.count > Self.keptBatches { let old = Set(closed.prefix(closed.count - Self.keptBatches).map(\.id)); batches.removeAll { old.contains($0.id) } }
        if revisions.count > Self.keptChanges { revisions.removeFirst(revisions.count - Self.keptChanges) }
    }
}

// A project's merge plan, in `merge-plan.json` beside its orders (OrderStore's folder). Main thread only.
final class MergePlanStore {
    let url: URL
    private(set) var plan = MergePlan()
    init(folder: URL) {
        url = folder.appendingPathComponent("merge-plan.json")
        guard let data = try? Data(contentsOf: url) else { return }
        if let read = try? JSONDecoder().decode(MergePlan.self, from: data), read.version == 1 { plan = read }
        else { try? FileManager.default.moveItem(at: url, to: folder.appendingPathComponent("merge-plan.broken-\(Int(Date().timeIntervalSince1970)).json")) }
    }
    func update(_ edit: (inout MergePlan) -> Void) {
        precondition(Thread.isMainThread)
        var next = plan
        edit(&next)
        guard next != plan else { return }
        next.trim()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try? encoder.encode(next).write(to: url, options: .atomic)
        plan = next
    }
}
