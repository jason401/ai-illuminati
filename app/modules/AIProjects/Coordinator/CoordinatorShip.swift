import Foundation
import AILocalization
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

    // Reply.output only holds the first 60,000 characters. Both pipes call onLine concurrently.
    private final class TestLog {
        private let lock = NSLock()
        private let temporary: URL
        private var file: FileHandle?
        private var failures: [String] = []
        private var tail = ""
        private let limit = 1500

        init(folder: URL) {
            temporary = folder.appendingPathComponent(".ship-\(UUID().uuidString).tmp")
            if FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
                file = try? FileHandle(forWritingTo: temporary)
            }
        }

        deinit {
            try? file?.close()
            try? FileManager.default.removeItem(at: temporary)
        }

        func append(_ line: String) {
            lock.lock(); defer { lock.unlock() }
            do { try file?.write(contentsOf: Data((line + "\n").utf8)) }
            catch { try? file?.close(); file = nil }

            if let marker = line.range(of: "FAIL") ?? line.range(of: "error:") {
                guard failures.count < 20 else { return }
                // Keep the diagnostic even after a long shard or compiler prefix.
                let start = line.count <= 200 ? line.startIndex : line.index(marker.lowerBound, offsetBy: -80, limitedBy: line.startIndex) ?? line.startIndex
                failures.append(String(line[start...].prefix(200)))
            } else {
                tail += line + "\n"
                if tail.utf8.count > 4 * limit { tail = String(tail.suffix(limit)) }
            }
        }

        func failure(item: String, status: Int32) -> String {
            let summary = failures.map { $0 + "\n" }.joined().prefix(limit)
            let excerpt = summary + tail.suffix(limit - summary.count)
            let location: String
            do {
                guard let file else { throw CocoaError(.fileWriteUnknown) }
                try file.close()
                self.file = nil
                let folder = temporary.deletingLastPathComponent()
                let stamp = Int64(Date().timeIntervalSince1970 * 1000)
                let name = item.replacingOccurrences(of: "/", with: "_")
                let log = folder.appendingPathComponent("ship-\(name)-\(stamp).log")
                try FileManager.default.moveItem(at: temporary, to: log)
                location = L("전체 로그", "Full log") + ": " + log.path
                prune(in: folder)
            } catch {
                location = L("전체 로그 저장 실패", "Could not save the full log") + ": " + error.localizedDescription
            }
            return "The full test failed (exit \(status))\n\(location)\n\(excerpt)"
        }

        // Keep the five newest logs across work items, using the time in each filename.
        private func prune(in folder: URL) {
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
            let logs = files.compactMap { url -> (URL, Int64)? in
                let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", omittingEmptySubsequences: false)
                guard url.pathExtension == "log", parts.count == 3, parts[0] == "ship", parts[1].first == "W",
                      Int(parts[1].dropFirst()) != nil, let time = Int64(parts[2]),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
                return (url, time)
            }
            for (old, _) in logs.sorted(by: { $0.1 > $1.1 }).dropFirst(5) { try? FileManager.default.removeItem(at: old) }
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
            let log = TestLog(folder: store.folder)
            let reply = try ProjectCommands.run(prepared, token: token, deadline: Date().addingTimeInterval(testDeadline),
                                                guarded: fullAuto, onLine: log.append)
            guard reply.status == 0 else { throw ProjectError.make(log.failure(item: item, status: reply.status)) }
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
