import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
@testable import AIProjects
@testable import AIChat

// The project coordinator (docs/COORDINATOR.md). Stage 1: every turn's run rules come from one RunPolicy, the same as the
// rules written inline before it (ae701603), and a coordinator's agent commits only.

// The rules as they were written at ae701603, copied word for word with the facts as inputs:
// Discussion.startTurn (todoRun), ProjectSoloRun (deferPush, sub, the split note, goalOn, the TODO goal, the review base)
// and Discussion.canRequestInput.
private func legacyPolicy(_ f: RunFacts) -> RunPolicy {
    let todoRun = f.todoRunning
    let deferPush = !f.isDocuments && !f.isFolderless && !f.noPush
    let note: RunPolicy.Note = f.part ? .sub : (!f.sub && !f.isTodoPiece && deferPush && f.delegateEnabled && f.delegateHost ? .delegate : .none)
    let goalOn = !f.sub && !f.pickedLocal
    let todoLookup = goalOn ? f.todoRunning : false
    let reviewBase = !(f.reviewersEmpty || f.noPush)
    let offersRequest = !f.meeting && !f.sub && !f.todoAny
    return RunPolicy(origin: .user, appWork: todoRun, deferPush: deferPush, registerSub: f.sub, goalOn: goalOn,
                     todoLookup: todoLookup, reviewBase: reviewBase, offersRequest: offersRequest, note: note)
}

func testRunPolicyMatchesLegacy() {
    let setters: [WritableKeyPath<RunFacts, Bool>] = [\.isDocuments, \.isFolderless, \.noPush, \.isTodoPiece, \.todoRunning, \.sub, \.part,
                                                      \.delegateEnabled, \.delegateHost, \.pickedLocal, \.reviewersEmpty, \.goalResume, \.meeting, \.todoAny]
    var differ = 0, first = ""
    for mask in 0..<(1 << setters.count) {
        var f = RunFacts()
        for (bit, key) in setters.enumerated() { f[keyPath: key] = mask & (1 << bit) != 0 }
        var made = RunPolicy.make(f), old = legacyPolicy(f)
        let origin = made.origin
        made.origin = .user; old.origin = .user
        if made != old { differ += 1; if first.isEmpty { first = "\(f) → \(made) vs \(old)" } }
        // The kind of turn, in its order: a sub-room, a TODO's run, the goal going on, the user.
        let kind: TurnOrigin = f.sub ? .sub : f.todoRunning ? .todo : f.goalResume ? .goalResume : .user
        if origin != kind { differ += 1; if first.isEmpty { first = "origin \(f) → \(origin)" } }
    }
    expect(differ == 0, "RunPolicy gives the old rules for all \(1 << setters.count) fact combinations (\(differ) differ; first: \(first))")
}

func testRunPolicyCoordinatorAgent() {
    let run = UUID()
    for reviewersEmpty in [true, false] {
        for todoRunning in [true, false] {
            var f = RunFacts(); f.coordinatorRun = run; f.reviewersEmpty = reviewersEmpty; f.todoRunning = todoRunning
            f.delegateEnabled = true; f.delegateHost = true
            let p = RunPolicy.make(f)
            expect(p.origin == .coordinatorAgent(run: run), "a coordinator's run is its agent's turn")
            expect(p.appWork && !p.deferPush && !p.registerSub && !p.goalOn && !p.todoLookup && !p.offersRequest && p.note == .coordinatorAgent,
                   "a coordinator's agent: app work, no push, no sub-rooms, no goal, no TODO goal, no needs-you: \(p)")
            expect(p.reviewBase == !reviewersEmpty, "a coordinator's agent is reviewed when the coordinator asks for a reviewer")
        }
    }
    var chat = RunFacts(); chat.coordinatorChat = true; chat.coordinatorRun = run
    expect(RunPolicy.make(chat).origin == .coordinator, "the coordinator chat itself comes first")
    expect(!CoordinatorCenter.enabled, "the coordinator is off by default")
}

// A coordinator's agent commits only: the remote Git tools are left out of its list and refused when called by name.
func testCoordinatorAgentGitTools() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("coordinator-git-" + UUID().uuidString.prefix(8)).resolvingSymlinksInPath()
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    func git(_ args: [String], at folder: URL) -> String { try! ProjectProcess.git(args, root: folder.path) }
    _ = git(["init", "-q", "--bare", origin.path], at: base); _ = git(["init", "-q", "-b", "main", root.path], at: base)
    _ = git(["config", "user.name", "Fixture"], at: root); _ = git(["config", "user.email", "fixture@example.invalid"], at: root)
    _ = git(["remote", "add", "origin", origin.path], at: root)
    try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "."], at: root); _ = git(["commit", "-q", "-m", "Initial"], at: root); _ = git(["push", "-q", "-u", "origin", "main"], at: root)
    let selected = try! ProjectProcess.inspect(root.path)
    let binding = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true, writable: true)], project: selected)
    let run = ProjectRun(room: UUID(), binding: selected, token: DebateCancellation())
    run.coordinatorRun = UUID()
    ProjectWork.register(run); run.nextAttempt()
    defer { ProjectWork.finish(run) }
    let context = ToolContext(room: run.room, roots: binding.roots, projectRun: run.id, projectGeneration: run.generation)
    let names = Set(GitLink.shared.tools(context: context).compactMap { $0["name"] as? String })
    let remote: Set<String> = ["git_push", "git_pull", "git_branch", "git_switch", "git_publish_stable"]
    expect(names.isDisjoint(with: remote), "a coordinator's agent lists no remote Git tools: \(names)")
    expect(names.isSuperset(of: ["git_status", "git_diff", "git_log", "git_commit", "project_run"]), "it keeps the local Git tools and project_run: \(names)")
    for name in remote {
        let reply = GitLink.shared.call(name, [:], context: context)
        let text = ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        expect(reply["isError"] as? Bool == true && text.contains("coordinator"), "\(name) called by name is refused for a coordinator's agent: \(text)")
    }
    expect(git(["rev-parse", "HEAD"], at: root) == git(["rev-parse", "main"], at: origin), "nothing reached the remote")
    // Not a coordinator's run: the same project keeps its push.
    let plain = ProjectRun(room: UUID(), binding: selected, token: DebateCancellation())
    ProjectWork.register(plain); plain.nextAttempt()
    defer { ProjectWork.finish(plain) }
    let plainNames = GitLink.shared.tools(context: ToolContext(room: plain.room, roots: binding.roots, projectRun: plain.id, projectGeneration: plain.generation)).compactMap { $0["name"] as? String }
    expect(plainNames.contains("git_push"), "a plain chat's run still has git_push")
}
