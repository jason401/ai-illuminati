import Foundation
import AIRuntime
import AIWorkspace

// The coordinator's push gate (docs/COORDINATOR.md, stage 4): agents only commit; the coordinator's `ship` pushes, and only
// a SHA that passed the project's full test. Every check in order; any one that fails pushes nothing and says why:
// no step running or in review, the repository lock, a pushable branch with no half-done merge and a clean tree, HEAD
// recorded, the registered `test` command (approved unless the coordinator chat is in full auto) exits 0, HEAD and the tree
// unchanged, then exactly that SHA is pushed and found on the remote. The result is a gate event; the coordinator is woken.
public enum CoordinatorShip {
    public enum Result: Equatable { case pushed(String), refused(String) }
    static let testDeadline: TimeInterval = 2700
    private static let lock = NSLock()
    private static var shipping: Set<String> = []   // projects whose gate runs now

    public static func running(_ project: String) -> Bool { lock.lock(); defer { lock.unlock() }; return shipping.contains(project) }

    // Call off the main thread: the full test takes minutes, and an approval waits for the card.
    public static func ship(project: ProjectBinding, store: LedgerStore, room: UUID, fullAuto: Bool, token: DebateCancellation? = nil) -> Result {
        lock.lock()
        guard shipping.insert(project.groupKey).inserted else { lock.unlock(); return .refused("A ship is already running for this project.") }
        lock.unlock()
        defer { lock.lock(); shipping.remove(project.groupKey); lock.unlock() }
        let result: Result
        do { result = .pushed(try gate(project: project, store: store, room: room, fullAuto: fullAuto, token: token)) }
        catch { result = .refused(error.localizedDescription) }
        // Pushed: the merged and the dropped steps' work trees go (SubWork.remove keeps any whose work is not in the pushed
        // main, so a dropped step's unmerged commits stay findable on its branch).
        var removed = 0
        if case .pushed = result, let ledger = store.load() {
            for step in ledger.steps where (step.state == .done && step.merged != nil) || step.state == .dropped {
                guard let tree = step.tree, FileManager.default.fileExists(atPath: tree.path) else { continue }
                if (try? SubWork.remove(project, tree, token: token)) != nil { removed += 1 }
            }
        }
        _ = try? store.update { l in
            switch result {
            case .pushed(let sha): l.events.append(LedgerEvent(kind: .gate, text: "shipped: the full test passed and \(sha) was pushed" + (removed > 0 ? "; \(removed) merged work tree(s) removed" : "")))
            case .refused(let why): l.events.append(LedgerEvent(kind: .gate, text: "not shipped: " + why))
            }
        }
        CoordinatorCenter.shared.onGate?(project.groupKey)
        return result
    }

    // Every step done or dropped (a planned or failed one is work not done yet).
    static func allDone(_ store: LedgerStore) throws {
        guard let ledger = store.load() else { throw ProjectError.make("This project has no coordinator plan.") }
        if let open = ledger.steps.first(where: { $0.state != .done && $0.state != .dropped }) {
            throw ProjectError.make("\(open.id) is \(open.state.rawValue): every step must be done or dropped before shipping.")
        }
    }

    private static func gate(project: ProjectBinding, store: LedgerStore, room: UUID, fullAuto: Bool, token: DebateCancellation?) throws -> String {
        guard !project.isDocuments, !project.isFolderless, !project.remote.isEmpty else { throw ProjectError.make("Ship needs a Git project with a remote.") }
        try allDone(store)
        let workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], level: .execute, project: project)
        let held = try ProjectWork.acquire(workspace)
        defer { ProjectWork.release(held) }
        func git(_ argv: [String]) throws -> String { try ProjectWork.git(argv, root: project.root, token: token) }
        let branch = try git(["branch", "--show-current"])
        guard GitLink.pushable(branch) else { throw ProjectError.make("\(branch.isEmpty ? "No branch" : branch) is checked out: ship pushes main or a feature/fix/codex branch.") }
        guard !SubWork.halfMerged(project) else { throw ProjectError.make("A merge is half done in the project.") }
        guard try git(["status", "--porcelain"]).isEmpty else { throw ProjectError.make("The work tree has uncommitted changes.") }
        let sha = try git(["rev-parse", "HEAD"])
        let prepared: ProjectCommands.Prepared
        do { prepared = try ProjectCommands.prepare("test", root: project.root) }
        catch { throw ProjectError.make("No usable test command: register \"test\" in .ai-illuminati.json (absolute executable, args array). " + error.localizedDescription) }
        if !fullAuto {
            var asked = ProjectApproval(room: room, run: UUID(), title: "Coordinator ship: full test / 전체 테스트",
                                        detail: "Runs outside the AI sandbox as your user, then pushes \(sha) if it passes.\n" + project.root + "\n" + prepared.line)
            asked.command = "test: " + prepared.line; asked.same = prepared.identity; asked.autoApprove = true
            guard ProjectCenter.shared.approve(asked, token: token ?? DebateCancellation(), deadline: Date().addingTimeInterval(900)) else {
                throw ProjectError.make("The full test was not approved.")
            }
        }
        let reply = try ProjectCommands.run(prepared, token: token, deadline: Date().addingTimeInterval(testDeadline), guarded: fullAuto)
        guard reply.status == 0 else { throw ProjectError.make("The full test failed (exit \(reply.status)): " + String(reply.output.suffix(1500))) }
        guard try git(["rev-parse", "HEAD"]) == sha else { throw ProjectError.make("HEAD moved while the test ran; the tested \(sha.prefix(9)) is no longer HEAD.") }
        guard try git(["status", "--porcelain"]).isEmpty else { throw ProjectError.make("The test left uncommitted changes.") }
        try allDone(store)   // the plan may have changed while the test ran
        _ = try GitLink.pushVerified(project, sha: sha, branch: branch, token: token)
        return sha
    }
}
