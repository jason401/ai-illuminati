import Foundation
import Combine

// A project's coordinator (docs/COORDINATOR.md): one chat that keeps the project's plan (the ledger), hands one step at a
// time to an agent chat and re-plans from its report. Always on.
// This keeps which agent turn belongs to which coordinator run (so AIChat's RunPolicy knows an agent's turn), the
// ledgers by project, and tells the scheduler (stage 3) when an agent's turn ended.
public final class CoordinatorCenter: ObservableObject {
    public static let shared = CoordinatorCenter()

    // Always on: the old Settings switch is gone and a saved false is ignored. The key stays for the public API.
    public static let enabledKey = "coordinatorEnabled"
    public static var enabled: Bool { true }

    // Blank rooms (docs/OPEN_ROOM_PLAN.md): the coordinator gives orders in blank rooms (AIChat OpenRooms) instead of handing
    // out the ledger's steps. Always on: the Settings switch is gone and a saved openRoomsEnabled=false is ignored; the key
    // stays for the public API. Only tests set "openRoomsLedgerForTests" (no UI), so the ledger's path keeps its tests.
    public static let openRoomsKey = "openRoomsEnabled"
    public static var openRooms: Bool { enabled && !UserDefaults.app.bool(forKey: "openRoomsLedgerForTests") }

    public struct Running: Equatable {
        public var run: UUID
        public var room: UUID
        public var step: String
        public var project: String
        public init(run: UUID, room: UUID, step: String, project: String) { self.run = run; self.room = room; self.step = step; self.project = project }
    }

    public weak var chats: CoordinatorChats?
    // An agent's turn ended (main thread, after its chat left the answering places): the run and its room.
    public var onFinished: ((Running) -> Void)?
    // A ship ended (CoordinatorShip, any thread): the project's groupKey; its coordinator is woken to read the gate event.
    public var onGate: ((String) -> Void)?
    // The ledgers by project groupKey, for the plan panel; updated on the main thread after every save.
    @Published public private(set) var ledgers: [String: Ledger] = [:]
    @Published public private(set) var saveFailures: Set<String> = []
    private var published: [String: Int] = [:]       // main thread: the newest revision shown per project

    private let lock = NSLock()
    private var running: [UUID: Running] = [:]       // by agent room
    private var stores: [String: LedgerStore] = [:]
    var base: URL?                                    // tests: another folder for the ledgers

    init() {}

    // false: the room already does a run (its end must still come), so nothing changes.
    @discardableResult
    public func register(run: UUID, room: UUID, step: String, project: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard running[room] == nil else { return false }
        running[room] = Running(run: run, room: room, step: step, project: project)
        return true
    }
    // The coordinator run a chat's turn does now (RunFacts.coordinatorRun), nil for every other chat.
    public func run(room: UUID) -> UUID? { lock.lock(); defer { lock.unlock() }; return running[room]?.run }
    public func registered(room: UUID) -> Running? { lock.lock(); defer { lock.unlock() }; return running[room] }
    // A dispatch that did not start: nothing is left registered and no finish comes.
    public func cancel(room: UUID, run: UUID) {
        lock.lock(); if running[room]?.run == run { running[room] = nil }; lock.unlock()
    }
    // The agent's turn ended (RunScheduler.runFinished, once, for the run that was registered).
    public func finished(room: UUID, run: UUID) {
        lock.lock()
        guard let ended = running[room], ended.run == run else { lock.unlock(); return }
        running[room] = nil
        lock.unlock()
        onFinished?(ended)
    }

    // Coordinator chats whose turn changed the plan (plan_update, dispatch, agent_stop) since the scheduler last asked: a
    // woken turn that changed nothing counts toward the stall (CoordinatorScheduler).
    private var acted: Set<UUID> = []
    public func noteActed(room: UUID) { lock.lock(); acted.insert(room); lock.unlock() }
    public func takeActed(room: UUID) -> Bool { lock.lock(); defer { lock.unlock() }; return acted.remove(room) != nil }

    // What a coordinator turn's AI was offered and what it called (CoordinatorLink), put on the turn's record when it ends
    // (CoordinatorScheduler.afterRun), so a turn that never planned shows whether its tools were there.
    private var traces: [UUID: [String]] = [:]
    func trace(room: UUID, _ line: String) {
        lock.lock(); defer { lock.unlock() }
        var lines = traces[room] ?? []
        guard lines.last != line, lines.count < 60 else { return }
        lines.append(line); traces[room] = lines
    }
    public func takeTrace(room: UUID) -> [String] { lock.lock(); defer { lock.unlock() }; return traces.removeValue(forKey: room) ?? [] }

    public enum Settled: Equatable { case ignored, review, failed(gaveUp: Bool), waitUsage, waitBusy, stopped }

    // An agent's turn ended: its step moves by how it ended and by what Git shows, never by the agent's word alone. Out of
    // usage, a busy project or a stop is not the agent's failure: back to planned, attempts kept. Anything else that is not
    // a done report with a commit is a failure; the second one leaves the step failed for good (no dispatch).
    public static func settle(_ ledger: inout Ledger, ended: Running, end: CoordinatorTurnEnd, check: AgentCheck?) throws -> Settled {
        let id = ended.step
        guard let i = ledger.steps.firstIndex(where: { $0.id == id }), ledger.steps[i].state == .running, ledger.steps[i].run == ended.run else { return .ignored }
        func event(_ kind: LedgerEvent.Kind, _ text: String) { ledger.events.append(LedgerEvent(kind: kind, step: id, run: ended.run, text: text)) }
        func fail(_ why: String) throws -> Settled {
            try ledger.move(id, to: .failed)
            ledger.steps[i].attempts += 1
            let attempts = ledger.steps[i].attempts
            ledger.steps[i].lastFailure = String(why.prefix(2000))
            event(.report, "failed (\(attempts)/\(Ledger.mostAttempts)): " + String(why.prefix(600)))
            return .failed(gaveUp: attempts >= Ledger.mostAttempts)
        }
        switch end {
        case .usageLimit:
            try ledger.move(id, to: .planned); event(.wait, "out of usage: not counted, handed out again after the reset"); return .waitUsage
        case .busy:
            try ledger.move(id, to: .planned); event(.wait, "another chat was changing the project: not counted, handed out again when it ends"); return .waitBusy
        case .stopped(let byUser):
            try ledger.move(id, to: .planned); event(.stop, byUser ? "stopped by the user" : "stopped"); return .stopped
        case .none: return try fail("the agent chat has no answer")
        case .error(let error): return try fail("error: " + error)
        case .text(let final):
            let report = AgentReport.parse(final)
            ledger.steps[i].report = report
            guard let check else { return try fail("the app could not check the step with Git") }
            let found = "Git: \(check.commits.count) commit(s), changed \(check.changed.prefix(20).joined(separator: ", "))"
                + (check.outside.isEmpty ? "" : "; OUTSIDE the scope: " + check.outside.prefix(20).joined(separator: ", "))
                + (check.dirty ? "; uncommitted changes left" : "")
            if report.status == .done && !check.commits.isEmpty {
                ledger.steps[i].commit = check.commits.last
                try ledger.move(id, to: .review)
                event(.report, "done, waits for your review. " + found + (report.unsure.map { "; unsure: " + $0 } ?? "") + (report.outside.map { "; outside: " + $0 } ?? ""))
                return .review
            }
            let said = report.status == .unknown ? "no report block" : "reported " + report.status.rawValue
            let detail = report.status == .done ? " but Git shows no commit after its base" : ""
            return try fail(said + detail + ". " + found + (report.unsure.map { "; unsure: " + $0 } ?? "") + ". Answer's end: " + String(report.raw.suffix(500)))
        }
    }

    // After a restart nothing shows the step ended (no answer after it was handed out): failed, not counted (the app stopped).
    public static func lose(_ ledger: inout Ledger, step id: String) throws {
        try ledger.move(id, to: .failed)
        if let i = ledger.steps.firstIndex(where: { $0.id == id }) { ledger.steps[i].lastFailure = "lost: the app stopped while it ran (not counted)" }
        ledger.events.append(LedgerEvent(kind: .lost, step: id, text: "lost when the app stopped; not counted as a failure"))
    }

    // Only explicit recovery clears the warning. A later unrelated write cannot restore a lost report.
    public func retry(project: String) -> Bool {
        let store = store(project: project)
        guard (try? store.update { _ in }) != nil else { return false }
        saveFailures.remove(project)
        return true
    }

    // `root`: the project's main folder, when the caller knows it. Every load with it (the plan panel, the sidebar, the iPhone
    // page, which polls) also reconciles the plan with Git, when a step waits in review and at most once per reconcileGap.
    public func refresh(project: String, root: String? = nil) {
        if ledgers[project] == nil, let ledger = store(project: project).load() { ledgers[project] = ledger }
        guard let root, ledgers[project]?.steps.contains(where: { $0.state == .review && !$0.onMain }) == true else { return }
        let now = Date()
        lock.lock()
        let due = lastReconciled[project].map { now.timeIntervalSince($0) >= reconcileGap } ?? true
        if due { lastReconciled[project] = now }
        lock.unlock()
        if due { reconcile(project: project, root: root) }
    }

    // A step merged into main outside the app (plain git) stays in review, since only `merge` or plan_update moves it. At load
    // and on each coordinator turn: a step in review whose commit (or, with none recorded, its branch's tip) is on the main
    // folder's HEAD is done, as `merge` would have left it. Only review steps with their own branch, one Git call each; a Git
    // error changes nothing.
    // Off the main thread, one run at a time per project.
    var reconcileGap: TimeInterval = 10
    private var lastReconciled: [String: Date] = [:]
    private var reconciling: Set<String> = []
    public func reconcile(project: String, root: String) {
        lock.lock(); let start = reconciling.insert(project).inserted; lock.unlock()
        guard start else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.reconciling.remove(project); self.lock.unlock() }
            self.reconcileNow(project: project, root: root)
        }
    }

    // The steps it moved to done.
    @discardableResult
    func reconcileNow(project: String, root: String) -> [String] {
        let store = store(project: project)
        guard let ledger = store.load(), ledger.pendingOperation == nil else { return [] }   // a merge or ship of the app's own is open
        // A main step's commit is on main from the start: only `merge` (its review) makes it done.
        let review = ledger.steps.filter { $0.state == .review && !$0.onMain }
        guard !review.isEmpty, let head = try? ProjectProcess.git(["rev-parse", "--verify", "HEAD"], root: root) else { return [] }
        var onMain: [String: String] = [:]
        for step in review {
            let tip = step.commit ?? step.tree.flatMap { try? ProjectProcess.git(["rev-parse", "--verify", "refs/heads/" + $0.branch], root: root) }
            // A branch still at its base has no work of its own: being on main says nothing about it.
            guard let sha = tip, !sha.isEmpty, sha != step.base, sha != step.tree?.base,
                  (try? ProjectProcess.git(["merge-base", "--is-ancestor", sha, head], root: root)) != nil else { continue }
            onMain[step.id] = sha
        }
        guard !onMain.isEmpty else { return [] }
        var moved: [String] = []
        let saved = try? store.update { l in
            moved = []
            guard l.pendingOperation == nil else { return }
            for (id, sha) in onMain.sorted(by: { $0.key < $1.key }) {
                guard let i = l.steps.firstIndex(where: { $0.id == id }), l.steps[i].state == .review, !l.steps[i].onMain,
                      (l.steps[i].commit ?? sha) == sha else { continue }
                try l.move(id, to: .done)
                l.steps[i].commit = sha; l.steps[i].merged = head; l.steps[i].conflicts = nil
                l.record(LedgerDecision(item: l.steps[i].item, by: "app", what: "\(id) done: merged into main outside the app", why: "its commit \(sha.prefix(9)) is on main \(head.prefix(9))"))
                l.events.append(LedgerEvent(kind: .gate, step: id, text: "merged into main outside the app: \(sha.prefix(9)) is on \(head.prefix(9))", seen: true))
                moved.append(id)
            }
        }
        return saved == nil ? [] : moved
    }

    public func store(project: String) -> LedgerStore {
        lock.lock(); defer { lock.unlock() }
        if let store = stores[project] { return store }
        let store = base.map { LedgerStore(project: project, base: $0) } ?? LedgerStore(project: project)
        // Saves from several threads reach the main thread in any order: an older revision never replaces a newer one.
        store.onFailure = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.saveFailures.contains(project) else { return }
                self.saveFailures.insert(project)
            }
        }
        store.onChange = { [weak self] ledger, revision in
            let publish: () -> Void = {
                guard let self, revision > self.published[ledger.project] ?? -1 else { return }
                self.published[ledger.project] = revision
                self.ledgers[ledger.project] = ledger
            }
            if Thread.isMainThread { publish() } else { DispatchQueue.main.async(execute: publish) }
        }
        stores[project] = store
        return store
    }
}
