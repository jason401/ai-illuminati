import Foundation
import AIRuntime
import AIWorkspace

// The coordinator's push gate (docs/COORDINATOR.md, stage 4): agents only commit; the coordinator's `ship` pushes, and only
// a SHA that passed the project's full test. Every check in order; any one that fails pushes nothing and says why:
// all steps of this item done or dropped, the repository lock, a pushable branch with no half-done merge and a clean tree, HEAD
// recorded, the registered `test` command (approved unless the coordinator chat is in full auto) exits 0, HEAD and the tree
// unchanged, then exactly that SHA is pushed and found on the remote. The result is a gate event; the coordinator is woken.
public enum CoordinatorShip {
    public enum Result: Equatable { case pushed(String), refused(String) }
    static let testDeadline: TimeInterval = 2700
    private static let lock = NSLock()
    private static var shipping: [String: DebateCancellation] = [:]

    // A new work tree can branch from HEAD while this app holds main for a ship. Retain
    // that exact lease until creation finishes, even if the gate ends in the meantime.
    private final class MainLease {
        let held: [String]
        init(_ workspace: WorkspaceBinding) throws { held = try ProjectWork.acquire(workspace) }
        deinit { ProjectWork.release(held) }
    }
    private static var leases: [String: MainLease] = [:]

    static func createTree(_ project: ProjectBinding, split: String, n: Int) throws -> SubWork.Tree {
        if let lease = lock.withLock({ leases[project.root] }) {
            return try withExtendedLifetime(lease) { try SubWork.create(project, split: split, n: n) }
        }
        let main = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], level: .execute, project: project)
        let held = try ProjectWork.acquire(main)
        defer { ProjectWork.release(held, notify: false) }
        return try SubWork.create(project, split: split, n: n)
    }

    public static func running(_ project: String) -> Bool { lock.withLock { shipping[project] != nil } }
    public static var busy: Bool { lock.withLock { !shipping.isEmpty } }
    public static func cancel(_ project: String? = nil) {
        let tokens = lock.withLock { shipping.compactMap { project == nil || project == $0.key ? $0.value : nil } }
        for token in tokens { token.cancel() }
    }

    private static func reserve(_ key: String, _ token: DebateCancellation) throws {
        lock.lock(); defer { lock.unlock() }
        guard shipping[key] == nil else { throw ProjectError.make("A ship is already running for this project.") }
        shipping[key] = token
    }

    // Reserve before returning from the tool. Stop can now reach the gate even before the queue starts.
    static func start(item: String, room: CoordinatorRoom, coordinator: UUID, store: LedgerStore) throws {
        let key = room.project.groupKey, token = DebateCancellation()
        try reserve(key, token)
        do {
            try store.update {
                guard $0.room == coordinator, $0.pendingOperation == nil, $0.paused == nil else {
                    throw ProjectError.make("Check the pending plan before shipping.")
                }
                try allDone(item, in: $0)
                guard let i = $0.items.firstIndex(where: { $0.id == item && $0.state == .active }) else {
                    throw ProjectError.make("No active item \(item).")
                }
                $0.items[i].state = .shipping
                $0.pendingOperation = "ship " + item
                $0.events.append(LedgerEvent(kind: .gate, text: "ship started for " + item, seen: true))
            }
        } catch {
            lock.withLock { shipping[key] = nil }
            throw error
        }
        DispatchQueue.global(qos: .utility).async {
            _ = perform(item: item, project: room.project, store: store, room: coordinator, fullAuto: room.fullAuto, token: token) {
                DispatchQueue.main.sync {
                    guard CoordinatorCenter.enabled, !CoordinatorCenter.shared.saveFailures.contains(key),
                          let now = CoordinatorCenter.shared.chats?.coordinator(room: coordinator) else { return false }
                    return now.project == room.project && now.fullAuto == room.fullAuto && now.lock == room.lock
                }
            }
        }
    }

    // Synchronous fixture entry. Production callers must use start, which checks the live chat.
    static func ship(item: String, project: ProjectBinding, store: LedgerStore, room: UUID, fullAuto: Bool, token: DebateCancellation? = nil) -> Result {
        let token = token ?? DebateCancellation()
        do { try reserve(project.groupKey, token) } catch { return .refused(error.localizedDescription) }
        return perform(item: item, project: project, store: store, room: room, fullAuto: fullAuto, token: token, authorized: { true })
    }

    private static func perform(item: String, project: ProjectBinding, store: LedgerStore, room: UUID, fullAuto: Bool, token: DebateCancellation,
                                authorized: () -> Bool) -> Result {
        let result: Result
        var reused = false
        do {
            let pushed = try gate(item: item, project: project, store: store, room: room, fullAuto: fullAuto, token: token, authorized: authorized)
            result = .pushed(pushed.sha); reused = pushed.reused
        } catch { result = .refused(error.localizedDescription) }
        // Pushed: the merged and the dropped steps' work trees go (SubWork.remove keeps any whose work is not in the pushed
        // main, so a dropped step's unmerged commits stay findable on its branch).
        var removed = Set<String>()
        if case .pushed = result, let ledger = store.load() {
            for step in ledger.steps where step.item == item && ((step.state == .done && step.merged != nil) || step.state == .dropped) {
                guard let tree = step.tree, FileManager.default.fileExists(atPath: tree.path) else { continue }
                if (try? SubWork.remove(project, tree, token: token)) != nil { removed.insert(step.id) }
            }
        }
        _ = try? store.update { l in
            if case .refused = result, l.pendingOperation?.hasPrefix("push ") == true {
                l.paused = "Push result unknown. Check the remote."
            } else { l.pendingOperation = nil }
            if token.isCancelled { l.paused = "Ship cancelled" }
            switch result {
            case .pushed(let sha):
                l.archive(item: item, sha: sha, removedTrees: removed)
                l.events.append(LedgerEvent(kind: .gate, text: "shipped \(item): the full test passed" + (reused ? " (an earlier run on this same SHA, not run again)" : "")
                                            + " and \(sha) was pushed" + (removed.isEmpty ? "" : "; \(removed.count) work tree(s) removed")))
            case .refused(let why): l.events.append(LedgerEvent(kind: .gate, text: "not shipped \(item): " + why))
            }
        }
        lock.withLock { shipping[project.groupKey] = nil }
        CoordinatorCenter.shared.onGate?(project.groupKey)
        return result
    }

    private static func allDone(_ item: String, in ledger: Ledger) throws {
        guard ledger.items.contains(where: { $0.id == item && ($0.state == .active || $0.state == .shipping) }) else {
            throw ProjectError.make("Give an active item id to ship.")
        }
        if let open = ledger.steps.first(where: { $0.item == item && $0.state != .done && $0.state != .dropped }) {
            throw ProjectError.make("\(open.id) is \(open.state.rawValue): every step of \(item) must be done or dropped before shipping.")
        }
        // An agent working directly on HEAD may already have committed an unreviewed change there.
        if let other = ledger.steps.first(where: { $0.onMain && ($0.state == .running || $0.state == .review) }) {
            throw ProjectError.make("Check \(other.item) \(other.id) on main before shipping shared HEAD.")
        }
    }

    private static func gate(item: String, project: ProjectBinding, store: LedgerStore, room: UUID, fullAuto: Bool, token: DebateCancellation, authorized: () -> Bool) throws -> (sha: String, reused: Bool) {
        func check() throws {
            guard !token.isCancelled, authorized(), let ledger = store.load(), ledger.room == room, ledger.paused == nil else {
                throw ProjectError.make("Ship stopped or coordinator permission changed.")
            }
            try allDone(item, in: ledger)
        }
        try check()
        guard !project.isDocuments, !project.isFolderless, !project.remote.isEmpty else { throw ProjectError.make("Ship needs a Git project with a remote.") }
        let workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], level: .execute, project: project)
        let lease = try MainLease(workspace)
        lock.withLock { leases[project.root] = lease }
        defer {
            // Release outside the mutex (projectReleased observers may query ship status).
            lock.withLock { leases[project.root] = nil }
            withExtendedLifetime(lease) {}
        }
        func git(_ argv: [String]) throws -> String { try ProjectWork.git(argv, root: project.root, token: token) }
        let branch = try git(["branch", "--show-current"])
        guard GitLink.pushable(branch) else { throw ProjectError.make("\(branch.isEmpty ? "No branch" : branch) is checked out: ship pushes main or a feature/fix/codex branch.") }
        guard !SubWork.halfMerged(project) else { throw ProjectError.make("A merge is half done in the project.") }
        guard try git(["status", "--porcelain"]).isEmpty else { throw ProjectError.make("The work tree has uncommitted changes.") }
        let sha = try git(["rev-parse", "HEAD"])
        let prepared: ProjectCommands.Prepared
        do { prepared = try ProjectCommands.prepare("test", root: project.root) }
        catch { throw ProjectError.make("No usable test command: register \"test\" in .ai-illuminati.json (absolute executable, args array). " + error.localizedDescription) }
        // The same test with the same config already passed on exactly this clean SHA (a main step's agent ran it after its
        // commit): pushed without running it again. Only in full auto, where the test itself would ask nothing either.
        let reused = fullAuto && ProjectCommands.passed(prepared, sha: sha)
        if !fullAuto {
            var asked = ProjectApproval(room: room, run: UUID(), title: "Coordinator ship: full test / 전체 테스트",
                                        detail: "Runs outside the AI sandbox as your user, then pushes \(sha) if it passes.\n" + project.root + "\n" + prepared.line)
            asked.command = "test: " + prepared.line; asked.same = prepared.identity; asked.autoApprove = true
            guard ProjectCenter.shared.approve(asked, token: token, deadline: Date().addingTimeInterval(900)) else {
                throw ProjectError.make("The full test was not approved.")
            }
        }
        try check()
        if !reused {
            let reply = try ProjectCommands.run(prepared, token: token, deadline: Date().addingTimeInterval(testDeadline), guarded: fullAuto)
            guard reply.status == 0 else { throw ProjectError.make("The full test failed (exit \(reply.status)): " + String(reply.output.suffix(1500))) }
        }
        guard try git(["rev-parse", "HEAD"]) == sha else { throw ProjectError.make("HEAD moved while the test ran; the tested \(sha.prefix(9)) is no longer HEAD.") }
        guard try git(["status", "--porcelain"]).isEmpty else { throw ProjectError.make("The test left uncommitted changes.") }
        guard try git(["branch", "--show-current"]) == branch else { throw ProjectError.make("The checked-out branch changed.") }
        try check()
        guard try git(["remote", "get-url", "--push", "--all", project.remote]) == project.remoteURL else {
            throw ProjectError.make("Check the project's push destination before continuing.")
        }
        try store.update { plan in
            guard plan.room == room, plan.paused == nil, plan.pendingOperation == "ship " + item || plan.pendingOperation == nil else {
                throw ProjectError.make("The project plan changed.")
            }
            try allDone(item, in: plan)
            plan.pendingOperation = "push " + branch + " " + sha + " " + item
        }
        try check()
        _ = try GitLink.pushVerified(project, sha: sha, branch: branch, token: token)
        return (sha, reused)
    }
}
