import Foundation
import Combine

// A project's coordinator (docs/COORDINATOR.md): one chat that keeps the project's plan (the ledger), hands one step at a
// time to an agent chat and re-plans from its report. Off by default; off, the app works as before.
// This keeps which agent turn belongs to which coordinator run (so AIChat's RunPolicy knows an agent's turn), the
// ledgers by project, and tells the scheduler (stage 3) when an agent's turn ended.
public final class CoordinatorCenter: ObservableObject {
    public static let shared = CoordinatorCenter()

    // Settings ▸ Collaboration ▸ "Coordinator (experimental)" (Settings.swift writes the key).
    public static let enabledKey = "coordinatorEnabled"
    public static var enabled: Bool { UserDefaults.app.bool(forKey: enabledKey) }

    public struct Running: Equatable {
        public var run: UUID
        public var room: UUID
        public var step: String
        public var project: String
    }

    public weak var chats: CoordinatorChats?
    // An agent's turn ended (main thread, after its chat left the answering places): the run and its room.
    public var onFinished: ((Running) -> Void)?
    // The ledgers by project groupKey, for the plan panel; updated on the main thread after every save.
    @Published public private(set) var ledgers: [String: Ledger] = [:]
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

    public func store(project: String) -> LedgerStore {
        lock.lock(); defer { lock.unlock() }
        if let store = stores[project] { return store }
        let store = base.map { LedgerStore(project: project, base: $0) } ?? LedgerStore(project: project)
        // Saves from several threads reach the main thread in any order: an older revision never replaces a newer one.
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
