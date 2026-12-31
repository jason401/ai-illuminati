import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
@testable import AIRuntime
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

// Stage 2: the ledger, the agent's report, the Git check and the chat connection (not used by any screen yet).

private func coordinatorFolder(_ name: String) -> URL {
    let url = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("coordinator-tests/\(name)-" + UUID().uuidString.prefix(8)).resolvingSymlinksInPath()
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func testLedgerStore() {
    let base = coordinatorFolder("ledger")
    let store = LedgerStore(project: "project-key", base: base)
    expect(store.folder.deletingLastPathComponent().standardizedFileURL.path == base.standardizedFileURL.path && store.folder.lastPathComponent.count == 16, "one folder per project, named by its key's hash")
    expect(store.load() == nil, "no ledger yet")
    do { try store.update { _ in }; expect(false, "an update needs a ledger to start from") } catch {}
    let room = UUID()
    var first = Ledger(project: "project-key", room: room, goal: "Sync the papers", doneWhen: ["refs.bib written"])
    first.steps = [LedgerStep(id: "S1", title: "Read the bib", brief: "Parse refs.bib", scope: ["app/Bib/"])]
    try! store.update(new: first) { _ in }
    let read = store.load()!
    expect(read.goal == "Sync the papers" && read.steps.map(\.id) == ["S1"] && read.room == room, "the ledger reads back")
    expect(read.nextStepID == "S2", "the app numbers the next step")
    let md = (try? String(contentsOf: store.markdownURL, encoding: .utf8)) ?? ""
    expect(md.contains("Sync the papers") && md.contains("| S1 | planned | Read the bib | app/Bib/ |"), "ledger.md is written beside it: \(md)")

    // Two writers at once lose nothing.
    let group = DispatchGroup()
    for writer in 0..<2 {
        group.enter()
        DispatchQueue.global().async {
            for n in 0..<200 { _ = try? store.update { $0.events.append(LedgerEvent(kind: .report, text: "w\(writer)-\(n)")) } }
            group.leave()
        }
    }
    expect(group.wait(timeout: .now() + 60) == .success, "the writers finish")
    let events = store.load()!.events.map(\.text)
    expect(events.count == 400 && Set(events).count == 400, "two threads × 200 updates keep every write: \(events.count)")

    // States change only along the allowed moves.
    let allowed: Set<String> = ["planned>running", "running>review", "running>failed", "running>planned", "review>done", "review>planned",
                                "failed>planned", "planned>dropped", "failed>dropped"]
    var wrong: [String] = []
    for from in StepState.allCases {
        for to in StepState.allCases {
            var ledger = first; ledger.steps[0].state = from; ledger.steps[0].stopping = true
            let ok = (try? ledger.move("S1", to: to)) != nil
            if ok != allowed.contains("\(from.rawValue)>\(to.rawValue)") { wrong.append("\(from)>\(to)") }
            if ok && to != .running && ledger.steps[0].stopping { wrong.append("stopping kept \(from)>\(to)") }
        }
    }
    expect(wrong.isEmpty, "only the allowed state moves pass: \(wrong)")
    do { var ledger = first; try ledger.move("S9", to: .running); expect(false, "an unknown step is refused") } catch {}
    do { try store.update { try $0.move("S1", to: .done) }; expect(false, "a refused move throws inside the save") } catch {}
    expect(store.load()!.steps[0].state == .planned, "a refused move saves nothing")

    // Over the limits the oldest go to the archive.
    try! store.update { l in
        for n in 0..<250 { l.decisions.append(LedgerDecision(by: "coordinator", what: "d\(n)", why: "test")) }
        for n in 0..<200 { l.events.append(LedgerEvent(kind: .dispatch, text: "e\(n)")) }
    }
    let trimmed = store.load()!
    expect(trimmed.decisions.count == Ledger.mostDecisions && trimmed.decisions.first?.what == "d50", "the newest 200 decisions stay")
    expect(trimmed.events.count == Ledger.mostEvents && trimmed.events.last?.text == "e199", "the newest 500 events stay")
    let archive = ((try? String(contentsOf: store.archiveURL, encoding: .utf8)) ?? "").split(separator: "\n")
    expect(archive.count == 50 + 100 && archive.first?.hasPrefix("{\"decision\":") == true && archive.contains { $0.contains("\"w0-0\"") || $0.contains("\"w1-0\"") },
           "the older ones are archived as JSON lines: \(archive.count)")

    // A ledger that does not read is kept aside, never written over.
    try! Data("{ broken".utf8).write(to: store.url)
    expect(store.load() == nil, "a broken ledger reads as none")
    let kept = (try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)) ?? []
    expect(!FileManager.default.fileExists(atPath: store.url.path) && kept.contains { $0.hasPrefix("ledger.broken-") },
           "the broken file is kept as ledger.broken-…: \(kept)")

    // A save stops before it could write over a file it cannot read, or a broken one it cannot move aside.
    let guarded = LedgerStore(project: "guarded-key", base: base)
    try! guarded.update(new: Ledger(project: "guarded-key", room: room, goal: "Kept")) { _ in }
    let keptBytes = try! Data(contentsOf: guarded.url)
    chmod(guarded.url.path, 0o000)
    do { try guarded.update(new: Ledger(project: "guarded-key", room: room, goal: "Over")) { _ in }; expect(false, "an unreadable ledger is not written over") } catch {}
    chmod(guarded.url.path, 0o644)
    expect((try? Data(contentsOf: guarded.url)) == keptBytes, "the unreadable ledger is kept as it was")
    try! Data("{ broken".utf8).write(to: guarded.url)
    chmod(guarded.folder.path, 0o555)
    do { try guarded.update(new: Ledger(project: "guarded-key", room: room, goal: "Over")) { _ in }; expect(false, "a broken ledger that cannot be moved aside is not written over") } catch {}
    chmod(guarded.folder.path, 0o755)
    expect((try? String(contentsOf: guarded.url, encoding: .utf8)) == "{ broken", "the broken ledger stays where it was")

    // A save that fails after archiving takes the archived lines back out, so a retry does not archive them twice.
    let retry = LedgerStore(project: "retry-key", base: base)
    var full = Ledger(project: "retry-key", room: room)
    full.events = (0..<Ledger.mostEvents).map { LedgerEvent(kind: .dispatch, text: "r\($0)") }
    try! retry.update(new: full) { _ in }
    try! retry.update { $0.events.append(LedgerEvent(kind: .dispatch, text: "first over")) }
    let archivedBefore = (try? Data(contentsOf: retry.archiveURL)) ?? Data()
    chmod(retry.folder.path, 0o555)
    do { try retry.update { $0.events.append(LedgerEvent(kind: .dispatch, text: "second over")) }; expect(false, "a save into a read-only folder fails") } catch {}
    chmod(retry.folder.path, 0o755)
    expect(((try? Data(contentsOf: retry.archiveURL)) ?? Data()) == archivedBefore, "a failed save leaves the archive as it was")
    try! retry.update { $0.events.append(LedgerEvent(kind: .dispatch, text: "second over")) }
    let lines = ((try? String(contentsOf: retry.archiveURL, encoding: .utf8)) ?? "").split(separator: "\n")
    expect(lines.count == 2 && Set(lines).count == 2, "each trimmed event is archived once: \(lines)")

    // A step's state cannot be set from outside the module: only `move` (checked by the compiler; `internal(set)`).

    // The center keeps one store per project and publishes each save on the main thread.
    let center = CoordinatorCenter(); center.base = base
    let shared = center.store(project: "other-key")
    expect(center.store(project: "other-key") === shared, "one store per project")
    DispatchQueue.global().async { _ = try? shared.update(new: Ledger(project: "other-key", room: room, goal: "Published")) { _ in } }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline && center.ledgers["other-key"] == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(center.ledgers["other-key"]?.goal == "Published", "a save from another thread reaches the published ledgers")
    // A late notice of an older save never replaces a newer one.
    var newer = center.ledgers["other-key"]!; newer.goal = "Newer"
    var older = newer; older.goal = "Older"
    shared.onChange?(newer, 50); shared.onChange?(older, 49)
    expect(center.ledgers["other-key"]?.goal == "Newer", "an older revision arriving late is ignored")
}

func testAgentReport() {
    let normal = AgentReport.parse("""
    I changed the parser.
    [report]
    status: done
    commit: abc1234
    changed: a.swift, b/c.swift
    tests: test-quick pass, zsh tools/tests/run_mode2.sh --affected a.swift fail
    unsure: whether the old format still matters
    outside: docs/MODULES.md needs a line
    [/report]
    """)
    expect(normal.status == .done && normal.commit == "abc1234" && normal.changed == ["a.swift", "b/c.swift"], "a full report reads: \(normal)")
    expect(normal.tests == [AgentReport.Test(command: "test-quick", passed: true), AgentReport.Test(command: "zsh tools/tests/run_mode2.sh --affected a.swift", passed: false)],
           "tests read with pass and fail: \(normal.tests)")
    expect(normal.unsure == "whether the old format still matters" && normal.outside == "docs/MODULES.md needs a line", "unsure and outside read")
    let none = AgentReport.parse("Done, all good.")
    expect(none.status == .unknown && none.commit == nil && none.raw == "Done, all good.", "no block: unknown, the text kept")
    let two = AgentReport.parse("[report]\nstatus: failed\ncommit: none\n[/report]\nretried\n[REPORT]\nStatus: Blocked\ncommit: def5678\n[/report]")
    expect(two.status == .blocked && two.commit == "def5678", "only the last block counts: \(two)")
    let missing = AgentReport.parse("[report]\ncommit: none\nchanged: none\ntests: none\noutside: none\n[/report]")
    expect(missing.status == .unknown && missing.commit == nil && missing.changed.isEmpty && missing.tests.isEmpty && missing.outside == nil,
           "missing fields and none read as nothing: \(missing)")
    let open = AgentReport.parse("[report]\nstatus: done\ncommit: abc")
    expect(open.status == .unknown && open.commit == nil, "a block that never closes is broken: unknown")
    let junk = AgentReport.parse("[/report] status: done [report] ::: \u{0}\n:\nstatus: maybe\n[/report]")
    expect(junk.status == .unknown, "junk reads as unknown without crashing")
    let long = String(repeating: "x", count: 9000) + "\n[report]\nstatus: done\n[/report]"
    let cut = AgentReport.parse(long)
    expect(cut.raw.count == AgentReport.rawLimit && cut.raw.hasSuffix("[/report]") && cut.status == .done, "only the last 8000 characters are kept")
    let coded = try! JSONDecoder().decode(AgentReport.self, from: JSONEncoder().encode(normal))
    expect(coded == normal, "a report saves with the ledger")
}

func testAgentCheckAndScope() {
    // The scope rule is the sub-rooms' owned-file rule (SubWork.owns), checked on the same table.
    let table: [(String, String, Bool)] = [
        ("app/Bib/", "app/Bib/Parser.swift", true), ("app/Bib/", "app/Bib/deep/x.swift", true), ("app/Bib/", "app/Bibx/y.swift", false),
        ("app/Bib", "app/Bib/Parser.swift", true), ("app/Bib", "app/Bibliography.swift", false),
        ("README.md", "README.md", true), ("./README.md", "README.md", true), ("README.md", "docs/README.md", false),
        ("app/*.swift", "app/a.swift", true), ("app/*.swift", "app/x/b.swift", true),   // fnmatch without FNM_PATHNAME: * crosses /
        ("app/**/b.swift", "app/x/y/b.swift", true), ("*.md", "docs/a.md", true), ("", "anything", false), ("docs/", "doc/x", false),
    ]
    var differ: [String] = []
    for (pattern, path, want) in table {
        if Scope.matches(path, [pattern]) != want || SubWork.owns(pattern, path) != want { differ.append("\(pattern) ~ \(path)") }
    }
    expect(differ.isEmpty, "the scope table matches SubWork.owns: \(differ)")
    expect(!Scope.matches("a.swift", []), "an empty scope owns nothing")

    let root = coordinatorFolder("check")
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    func write(_ name: String) {
        let url = root.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! name.write(to: url, atomically: true, encoding: .utf8)
    }
    _ = git(["init", "-q", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    write("README.md"); _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Initial"])
    let base = git(["rev-parse", "HEAD"])
    let clean = try! AgentCheck.compute(root: root.path, base: base, scope: ["app/"])
    expect(clean == AgentCheck(commits: [], changed: [], outside: [], dirty: false), "nothing after the base: \(clean)")
    write("app/Bib/Parser.swift"); _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Parser"])
    let first = git(["rev-parse", "HEAD"])
    write("docs/notes.md"); _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Notes"])
    let second = git(["rev-parse", "HEAD"])
    write("app/Bib/Left.swift")
    let check = try! AgentCheck.compute(root: root.path, base: base, scope: ["app/Bib/"])
    expect(check.commits == [first, second], "the commits after the base, oldest first: \(check.commits)")
    expect(Set(check.changed) == ["app/Bib/Parser.swift", "docs/notes.md"] && check.outside == ["docs/notes.md"], "changed and outside come from Git: \(check)")
    expect(check.dirty, "an uncommitted file shows as dirty")
    do { _ = try AgentCheck.compute(root: root.path, base: "0000000000000000000000000000000000000000", scope: []); expect(false, "an unknown base throws") } catch {}
}

// The chat side: an agent chat folded under the coordinator, its turn started as the coordinator's run (commit only,
// no push tool, no goal), the end told once after its place is free, a refused start leaving nothing registered.
func testCoordinatorChatsApp() {
    let base = coordinatorFolder("chats")
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? root).path) }
    _ = git(["init", "-q", "--bare", origin.path], at: base); _ = git(["init", "-q", "-b", "main", root.path], at: base)
    _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", origin.path])
    try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Initial"]); _ = git(["push", "-q", "-u", "origin", "main"])
    let initialHead = git(["rev-parse", "HEAD"])
    let project = try! ProjectProcess.inspect(root.path)

    let model = AppModel()
    model.accounts = [Account(id: "co-lead", provider: .claude, name: "Lead"), Account(id: "co-reviewer", provider: .codex, name: "Reviewer")]
    for account in model.accounts {
        var usage = AIUsage(name: account.name)
        usage.fiveHour = UsageWindow(usedPercent: 10, resetsAt: nil)
        usage.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
        model.latestUsage[account.id] = usage
    }
    let chat = Discussion(model: model)
    expect(CoordinatorCenter.shared.chats is CoordinatorChatsApp, "the loaded chat list links the coordinator's chats")
    let app = CoordinatorChatsApp(host: chat)
    let savedFinished = CoordinatorCenter.shared.onFinished
    var finished: [CoordinatorCenter.Running] = [], placeFreeAtEnd = false
    CoordinatorCenter.shared.onFinished = { ended in
        finished.append(ended)
        placeFreeAtEnd = !chat.runningRooms.contains(ended.room)
    }
    defer { CoordinatorCenter.shared.onFinished = savedFinished }

    // Two places stay for the user's chats.
    let fill = chat.runningRooms
    chat.runningRooms = Set((0..<(chat.maxAnswering - 2)).map { _ in UUID() })
    expect(app.freeAgentSlots == 0, "two places left: none for an agent")
    chat.runningRooms = Set((0..<(chat.maxAnswering - 3)).map { _ in UUID() })
    expect(app.freeAgentSlots == 1, "three places left: one for an agent")
    chat.runningRooms = fill

    let coordinator = chat.addProjectChat(project, title: "Coordinator", open: false)
    let agent = app.agentRoom(project: project, title: "S1 Read the bib", coordinator: coordinator, step: "S1", lock: nil)
    expect(chat.conversation(agent).sidebarParent == coordinator && chat.conversation(agent).coordinatorAgent?.step == "S1",
           "the agent chat folds under the coordinator chat")
    expect(!Discussion.canRequestInput(chat.conversation(agent), room: agent), "an agent chat never asks the user itself")
    expect(chat.conversation(agent).meetingOf?.room == coordinator && chat.meetings(of: coordinator).map(\.id) == [agent],
           "it is attached to the coordinator chat like a sub-room (listed under it, deleted with it)")

    let run = UUID()
    var sawPrompt = false, sawRun = false, sawTools = Set<String>(), sawGoal = true, sawDefer = true, sawPolicy = false
    chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        if prompt.hasPrefix("[REVIEW]") { return .success("No issues") }
        let context = ToolContext(room: agent, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
        guard let projectRun = ProjectWork.run(for: context) else { return .failure(.failed("no project run")) }
        sawPrompt = prompt.contains("[Coordinator's agent]") && prompt.contains("Parse refs.bib inside app/Bib/")
        sawRun = projectRun.coordinatorRun == run
        sawDefer = projectRun.deferPush
        sawGoal = GoalLink.shared.goal(run: projectRun.id) != nil || !GoalLink.shared.tools(context: context).isEmpty
        sawTools = Set(GitLink.shared.tools(context: context).compactMap { $0["name"] as? String })
        sawPolicy = CoordinatorCenter.shared.run(room: agent) == run
        try! "bib\n".write(to: root.appendingPathComponent("S1.txt"), atomically: true, encoding: .utf8)
        let commit = GitLink.shared.call("git_commit", ["paths": ["S1.txt"], "message": "S1"], context: context)
        let push = GitLink.shared.call("git_push", [:], context: context)
        expect(commit["isError"] as? Bool == false && push["isError"] as? Bool == true, "the agent commits and cannot push")
        let sha = (try? ProjectProcess.git(["rev-parse", "HEAD"], root: root.path)) ?? ""
        return .success("Parsed.\n[report]\nstatus: done\ncommit: \(sha)\nchanged: S1.txt\ntests: test-quick pass\nunsure: none\noutside: none\n[/report]")
    }

    // A refused start (the chat still answers) leaves nothing registered and no end comes.
    chat.runningRooms.insert(agent)
    expect(app.dispatch(room: agent, run: UUID(), brief: "Refused", review: false) != nil, "a refused start says why")
    expect(CoordinatorCenter.shared.run(room: agent) == nil, "a refused start leaves nothing registered")
    chat.runningRooms.remove(agent)

    expect(app.dispatch(room: agent, run: run, brief: "Parse refs.bib inside app/Bib/", review: false) == nil, "the agent's turn starts")
    expect(app.isAnswering(room: agent), "the agent chat is answering")
    // Handing the same chat another step while it answers is refused and keeps the first run's registration.
    expect(app.dispatch(room: agent, run: UUID(), brief: "Twice", review: false) != nil, "a second dispatch to an answering agent is refused")
    expect(CoordinatorCenter.shared.run(room: agent) == run, "the first run stays registered")
    expect(!CoordinatorCenter.shared.register(run: UUID(), room: agent, step: "S1", project: project.groupKey), "a room with a run cannot be registered again")
    let deadline = Date().addingTimeInterval(90)
    while Date() < deadline && (finished.isEmpty || chat.runningRooms.contains(agent)) { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(finished.count == 1 && finished.first?.run == run && finished.first?.step == "S1" && finished.first?.project == project.groupKey,
           "the end is told once, for the registered run: \(finished)")
    expect(placeFreeAtEnd, "the end is told after the agent's place is free")
    expect(sawPrompt && sawRun && sawPolicy, "the agent's turn gets the brief and the coordinator's note, as the coordinator's run")
    expect(!sawTools.contains("git_push") && sawTools.contains("git_commit") && !sawDefer && !sawGoal,
           "the agent's run has no push, no turn-end push and no goal: \(sawTools)")
    expect(CoordinatorCenter.shared.run(room: agent) == nil, "nothing stays registered after the end")
    CoordinatorCenter.shared.finished(room: agent, run: run)
    expect(finished.count == 1, "a second end for the same run is ignored")

    guard case .text(let final) = app.ended(room: agent) else { return expect(false, "the agent's answer ended with text: \(app.ended(room: agent))") }
    let report = AgentReport.parse(final)
    let head = git(["rev-parse", "HEAD"])
    expect(report.status == .done && report.commit == head && report.changed == ["S1.txt"], "the report reads from the final answer: \(report)")
    let check = try! AgentCheck.compute(root: root.path, base: initialHead, scope: ["S1.txt"])
    expect(check.commits == [head] && check.outside.isEmpty && !check.dirty, "Git agrees with the report: \(check)")
    expect(git(["rev-parse", "refs/heads/main"], at: origin) == initialHead, "nothing was pushed")
    expect(chat.conversation(agent).goal == nil && chat.conversation(agent).turns.last?.inputRequest == nil, "no goal and no needs-you in the agent chat")
}

// Stage 3: the coordinator chat (read-only turns, its tools, its scheduler) with fake AIs.

private func coordinatorText(_ reply: [String: Any]) -> String { ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
private func coordinatorFailed(_ reply: [String: Any]) -> Bool { reply["isError"] as? Bool == true }
@discardableResult private func coordinatorSpin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

// A repository with a remote, two signed-in accounts, the chats, the switch on and a coordinator chat with an empty plan.
private struct CoordinatorFixture {
    let root: URL, origin: URL, project: ProjectBinding, chat: Discussion, room: UUID
    var store: LedgerStore { CoordinatorCenter.shared.store(project: project.groupKey) }
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? root).path) }
    // The coordinator chat's tools as its open turn sees them.
    func context(turn: UUID? = nil) -> ToolContext {
        let open = turn ?? (Thread.isMainThread ? chat.conversation(room).turns.last?.id : DispatchQueue.main.sync { chat.conversation(room).turns.last?.id })
        return ToolContext(room: room, roots: [WorkspaceRoot(path: root.path, directory: true)], turn: open)
    }
    func call(_ name: String, _ arguments: [String: Any] = [:], turn: UUID? = nil) -> [String: Any] {
        CoordinatorLink.shared.call(name, arguments, context: context(turn: turn))
    }
    // An open turn in the coordinator chat without running an answer (the tools' scope reads it).
    func openTurn(_ question: String) -> UUID {
        let turn = ChatTurn(question: question, askedAt: Date())
        chat.change(room, save: true) { $0.turns.append(turn) }
        return turn.id
    }
    func closeTurn() { if let i = chat.conversation(room).turns.indices.last { chat.changeTurn(room, i, save: true) { $0.answeredAt = Date(); $0.final = "ok" } } }

    init(_ name: String) {
        UserDefaults.app.set(true, forKey: CoordinatorCenter.enabledKey)
        let base = coordinatorFolder(name)
        root = base.appendingPathComponent("repo"); origin = base.appendingPathComponent("origin.git")
        _ = try! ProjectProcess.git(["init", "-q", "--bare", origin.path], root: base.path)
        _ = try! ProjectProcess.git(["init", "-q", "-b", "main", root.path], root: base.path)
        for args in [["config", "user.name", "Fixture"], ["config", "user.email", "fixture@example.invalid"], ["remote", "add", "origin", origin.path]] {
            _ = try! ProjectProcess.git(args, root: root.path)
        }
        try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        for args in [["add", "."], ["commit", "-q", "-m", "Initial"], ["push", "-q", "-u", "origin", "main"]] { _ = try! ProjectProcess.git(args, root: root.path) }
        project = try! ProjectProcess.inspect(root.path)
        let model = AppModel()
        model.accounts = [Account(id: "co-lead", provider: .claude, name: "Lead"), Account(id: "co-reviewer", provider: .codex, name: "Reviewer")]
        for account in model.accounts {
            var usage = AIUsage(name: account.name)
            usage.fiveHour = UsageWindow(usedPercent: 10, resetsAt: nil); usage.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
            model.latestUsage[account.id] = usage
        }
        chat = Discussion(model: model)
        room = chat.openCoordinator(project: project, open: false)
    }
    func done() { UserDefaults.app.removeObject(forKey: CoordinatorCenter.enabledKey) }
}

// The coordinator's tools enforce the plan's rules: why, the goal only from the user's turn, one step at a time, two
// failures, done only with a commit inside the scope; off, there are none and the chat answers as any project chat.
func testCoordinatorGuards() {
    let f = CoordinatorFixture("guards")
    defer { f.done() }
    expect(f.chat.conversation(f.room).coordinatorOf == f.project.groupKey && f.chat.conversation(f.room).workspace?.fullAuto == true, "the coordinator chat is made in full auto for its project")
    expect(f.chat.openCoordinator(project: f.project, open: false) == f.room, "one coordinator chat per project")
    expect(f.store.load()?.room == f.room, "its empty plan is saved")
    expect(CoordinatorLink.shared.tools(context: f.context()).isEmpty, "no tools while it does not answer")

    let userTurn = f.openTurn("Sync the papers")
    let names = Set(CoordinatorLink.shared.tools(context: f.context()).compactMap { $0["name"] as? String })
    expect(names == CoordinatorLink.names, "the coordinator's tools while it answers: \(names)")
    let policy = RunPolicy.make(RunFacts.collect(chat: f.chat.conversation(f.room), room: f.room, question: "x"))
    expect(policy.origin == .coordinator, "the coordinator chat's turn is the coordinator's")
    expect(GitLink.shared.tools(context: f.context()).isEmpty, "no Git tools without a project run (its turn reads only)")
    expect(CoordinatorLink.shared.tools(context: ToolContext(room: f.room, roots: [], turn: UUID())).isEmpty, "an earlier answer's session gets nothing")
    var side = f.context(); side.origin = .side
    expect(CoordinatorLink.shared.tools(context: side).isEmpty, "a side answer gets nothing")

    expect(coordinatorFailed(f.call("plan_update", ["add": [["title": "A", "brief": "B", "scope": ["a/"]]]])), "plan_update without a why is refused")
    let set = f.call("plan_update", ["goal": "Sync the papers", "done_when": ["refs.bib written"], "why": "the user asked",
                                     "add": [["title": "Parse", "brief": "Parse refs.bib", "scope": ["app/Bib/"]], ["title": "Write", "brief": "Write refs.bib", "scope": ["refs.bib"]]]])
    expect(!coordinatorFailed(set), "the user's turn sets the goal and adds steps: \(coordinatorText(set))")
    var ledger = f.store.load()!
    expect(ledger.goal == "Sync the papers" && ledger.steps.map(\.id) == ["S1", "S2"] && ledger.decisions.contains { $0.by == "user" }, "the goal is the user's decision: \(ledger.decisions)")
    f.closeTurn()
    _ = userTurn

    _ = f.openTurn(CoordinatorBrief.wakeMark + " report S1")
    let wakeGoal = f.call("plan_update", ["goal": "Something else", "why": "I think so"])
    expect(coordinatorFailed(wakeGoal) && f.store.load()!.goal == "Sync the papers", "a woken turn cannot change the goal: \(coordinatorText(wakeGoal))")
    expect(coordinatorFailed(f.call("plan_update", ["edit": [["id": "S1", "state": "done"]], "why": "x"])), "a planned step cannot be marked done")
    try! f.store.update { try $0.move("S1", to: .running) }
    let second = f.call("dispatch", ["step": "S2"])
    expect(coordinatorFailed(second) && coordinatorText(second).contains("S1"), "one step at a time: \(coordinatorText(second))")
    expect(coordinatorFailed(f.call("plan_update", ["edit": [["id": "S1", "title": "New"]], "why": "x"])), "a running step's text does not change")
    try! f.store.update { l in try l.move("S1", to: .failed); l.steps[0].attempts = Ledger.mostAttempts }
    let third = f.call("dispatch", ["step": "S1"])
    expect(coordinatorFailed(third) && coordinatorText(third).contains("not handed out again"), "a step failed twice is refused: \(coordinatorText(third))")
    expect(!coordinatorFailed(f.call("plan_update", ["drop": ["S1"], "why": "replaced"])), "a failed step can be dropped")
    expect(coordinatorFailed(f.call("step_diff", ["range": "HEAD; rm -rf /"])) && CoordinatorLink.validRange("abcd1234..HEAD") && !CoordinatorLink.validRange("--output=x"),
           "step_diff takes only a sha range")
    expect(coordinatorFailed(f.call("step_diff", ["range": f.git(["rev-parse", "HEAD"]), "paths": ["../x"]])), "step_diff paths stay inside the project")
    let start = f.git(["rev-parse", "HEAD"])
    for name in ["one.txt", "two.txt"] {
        try! name.write(to: f.root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        _ = f.git(["add", name]); _ = f.git(["commit", "-q", "-m", name])
    }
    let stat = coordinatorText(f.call("step_diff", ["range": start + "..HEAD", "mode": "stat"]))
    expect(stat.contains("one.txt") && stat.contains("two.txt"), "step_diff stat covers every commit of the range: \(stat)")
    ledger = f.store.load()!
    expect(ledger.steps.first { $0.id == "S1" }?.state == .dropped, "dropped: \(ledger.steps)")
    f.closeTurn()

    // The coordinator chat stays first in its project in the sidebar.
    let plain = f.chat.addProjectChat(f.project, title: "Newer chat", open: false)
    f.chat.change(plain, save: true) { $0.turns = [ChatTurn(question: "newer")]; $0.updatedAt = Date().addingTimeInterval(60) }
    let grouped = SidebarProjects.group(f.chat.conversations, todo: TodoData(), pinned: [])
    expect(grouped.projects.first { $0.id == SidebarProjects.key(f.project) }?.chats.first?.id == f.room, "the coordinator chat is first in its project")

    // Off: no tools, no wakes, and the chat answers like any project chat.
    _ = f.openTurn("hello")
    UserDefaults.app.removeObject(forKey: CoordinatorCenter.enabledKey)
    let turnsOff = f.chat.conversation(f.room).turns.count
    f.closeTurn()
    f.chat.coordinators.wake(f.room)
    coordinatorSpin(CoordinatorScheduler.gatherDelay + 0.5) { false }
    expect(f.chat.conversation(f.room).turns.count == turnsOff && f.chat.runningRooms.isEmpty, "off: the coordinator is not woken")
    _ = f.openTurn("hello again")
    expect(CoordinatorLink.shared.tools(context: f.context()).isEmpty && coordinatorFailed(f.call("ledger_read")), "off: no coordinator tools")
    expect(RunPolicy.make(RunFacts.collect(chat: f.chat.conversation(f.room), room: f.room, question: "x")).origin == .user, "off: the coordinator chat is a plain chat")
    UserDefaults.app.set(true, forKey: CoordinatorCenter.enabledKey)
    f.closeTurn()
}

// One round with fake AIs: plan, dispatch, the agent commits and reports, the coordinator wakes, marks it done, hands out
// the next step, which fails twice: no third dispatch, and a needs-you line. The coordinator's turns read only.
func testCoordinatorRound() {
    let f = CoordinatorFixture("round")
    defer { f.done() }
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    let initial = f.git(["rev-parse", "HEAD"])
    let lock = NSLock()
    var coordinatorTurns: [String] = [], agentPrompts: [String] = [], notes: [String] = []
    var readOnly = true, coordinatorTools = Set<String>(), agentTools = Set<String>()
    func note(_ text: String) { lock.lock(); notes.append(text); lock.unlock() }
    f.chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        if prompt.hasPrefix("[REVIEW]") { return .success("No issues") }
        if prompt.contains("[Coordinator's agent]") {
            lock.lock(); agentPrompts.append(prompt); lock.unlock()
            let agent = DispatchQueue.main.sync { f.chat.conversations.first { $0.coordinatorAgent != nil && prompt.contains("Step \($0.coordinatorAgent!.step):") }?.id }
            let context = ToolContext(room: agent ?? UUID(), roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
            agentTools = Set(GitLink.shared.tools(context: context).compactMap { $0["name"] as? String })
            if prompt.contains("Step S1:") {
                try! FileManager.default.createDirectory(at: f.root.appendingPathComponent("app/Bib"), withIntermediateDirectories: true)
                try! "parser\n".write(to: f.root.appendingPathComponent("app/Bib/Parser.swift"), atomically: true, encoding: .utf8)
                let commit = GitLink.shared.call("git_commit", ["paths": ["app/Bib/Parser.swift"], "message": "S1"], context: context)
                if coordinatorFailed(commit) { note("S1 commit failed: \(coordinatorText(commit))") }
                return .success("Parsed.\n[report]\nstatus: done\ncommit: \(f.git(["rev-parse", "HEAD"]))\nchanged: app/Bib/Parser.swift\ntests: test-quick pass\nunsure: none\noutside: none\n[/report]")
            }
            return .success("Could not.\n[report]\nstatus: failed\ncommit: none\nunsure: the bib file is missing\n[/report]")
        }
        guard prompt.contains("[Project coordinator]") else { return .success("ok") }
        // The coordinator: read only, its brief in the prompt, its tools on its open turn.
        if binding.project != nil || binding.projectRunID != nil || binding.level != .view { readOnly = false }
        let context = f.context()
        coordinatorTools.formUnion(CoordinatorLink.shared.tools(context: context).compactMap { $0["name"] as? String })
        if !GitLink.shared.tools(context: context).isEmpty { readOnly = false }
        let question = DispatchQueue.main.sync { f.chat.conversation(f.room).turns.last?.question ?? "" }
        lock.lock(); coordinatorTurns.append(question); lock.unlock()
        let ledger = f.store.load()!
        func call(_ name: String, _ args: [String: Any]) -> [String: Any] { CoordinatorLink.shared.call(name, args, context: context) }
        if !CoordinatorBrief.isWake(question) {
            _ = call("plan_update", ["goal": "Sync the papers", "why": "the user asked",
                                     "add": [["title": "Parse", "brief": "Parse refs.bib", "scope": ["app/Bib/"]], ["title": "Write", "brief": "Write refs.bib", "scope": ["refs.bib"]]]])
            let sent = call("dispatch", ["step": "S1"])
            if coordinatorFailed(sent) { note("dispatch S1: \(coordinatorText(sent))") }
            return .success("Planned S1, S2; S1 handed out.")
        }
        if ledger.step("S1")?.state == .review {
            let report = call("read_report", ["step": "S1"])
            if !coordinatorText(report).contains("1 commit") { note("read_report: \(coordinatorText(report))") }
            let done = call("plan_update", ["edit": [["id": "S1", "state": "done"]], "why": "commit inside the scope"])
            if coordinatorFailed(done) { note("done S1: \(coordinatorText(done))") }
            _ = call("dispatch", ["step": "S2"])
            return .success("S1 done, S2 handed out.")
        }
        if ledger.step("S2")?.state == .failed {
            let again = call("dispatch", ["step": "S2"])
            if ledger.step("S2")!.attempts >= Ledger.mostAttempts {
                if !coordinatorFailed(again) { note("a third dispatch passed") }
                if !coordinatorFailed(call("plan_update", ["goal": "Other", "why": "x"])) { note("a woken turn changed the goal") }
                _ = call("plan_update", ["drop": ["S2"], "why": "failed twice; the user looks at it"])
            }
            return .success("Handled S2.")
        }
        return .success("Nothing to do.")
    }
    expect(f.chat.startTurn(room: f.room, question: "Sync the papers: parse and write refs.bib") == nil, "the user's message starts the coordinator")
    let finished = coordinatorSpin(180) {
        guard let s2 = f.store.load()?.step("S2") else { return false }
        return s2.state == .dropped && f.chat.runningRooms.isEmpty
    }
    let ledger = f.store.load()!
    expect(finished, "the round ends with S2 dropped: \(ledger.steps.map { "\($0.id) \($0.state) \($0.attempts)" }) turns \(coordinatorTurns) notes \(notes)")
    expect(notes.isEmpty, "every tool did what was asked: \(notes)")
    expect(readOnly, "the coordinator's turns read only: no project run, no Git tools")
    expect(coordinatorTools == CoordinatorLink.names, "the coordinator's turn has its tools: \(coordinatorTools)")
    expect(coordinatorTurns.count >= 4 && coordinatorTurns.dropFirst().allSatisfy(CoordinatorBrief.isWake), "the coordinator was woken after each agent: \(coordinatorTurns)")
    expect(agentPrompts.first?.contains("Scope (change only these): app/Bib/") == true && agentPrompts.count == 3, "each agent got its step and scope: \(agentPrompts.count)")
    expect(!agentTools.contains("git_push") && agentTools.contains("git_commit"), "agents commit and have no push: \(agentTools)")
    let s1 = ledger.step("S1"), s2 = ledger.step("S2")
    expect(s1?.state == .done && s1?.commit == f.git(["rev-parse", "HEAD"]), "S1 is done with its commit: \(String(describing: s1))")
    expect(s2?.attempts == Ledger.mostAttempts && s2?.lastFailure?.contains("the bib file is missing") == true, "S2 failed twice with the agent's reason: \(String(describing: s2))")
    expect(ledger.events.contains { $0.kind == .report && $0.step == "S1" } && ledger.events.allSatisfy(\.seen), "reports are recorded and shown")
    let requests = f.chat.conversation(f.room).turns.compactMap(\.inputRequest)
    expect(requests.contains { $0.contains("S2") && $0.contains("Write") }, "the second failure asks the user: \(requests)")
    expect(f.git(["rev-parse", "refs/heads/main"], at: f.origin) == initial, "nothing was pushed")
    expect(ledger.goal == "Sync the papers", "the goal stays the user's")
}

// While the coordinator answers, two agents' ends become one woken turn after it.
func testCoordinatorWakeMerge() {
    let f = CoordinatorFixture("merge")
    defer { f.done() }
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    var woken = 0
    f.chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in
        if prompt.contains("[Project coordinator]") && prompt.contains(CoordinatorBrief.wakeMark) { woken += 1 }
        return .success("ok")
    }
    try! f.store.update { l in l.events.append(LedgerEvent(kind: .report, step: "S1", text: "one")) }
    f.chat.runningRooms.insert(f.room)   // the coordinator answers
    f.chat.coordinators.wake(f.room)
    try! f.store.update { l in l.events.append(LedgerEvent(kind: .report, step: "S2", text: "two")) }
    f.chat.coordinators.wake(f.room)
    coordinatorSpin(0.5) { false }
    expect(woken == 0 && f.chat.conversation(f.room).turns.isEmpty, "no turn while it answers")
    f.chat.runningRooms.remove(f.room)
    f.chat.coordinators.afterRun(f.room)
    coordinatorSpin(30) { woken > 0 && f.chat.runningRooms.isEmpty }
    coordinatorSpin(0.5) { false }
    let turns = f.chat.conversation(f.room).turns
    expect(woken == 1 && turns.count == 1, "one woken turn for both ends: \(woken), \(turns.count)")
    expect(turns.first.map { $0.question.contains("one") && $0.question.contains("two") } == true, "it names both events: \(turns.first?.question ?? "")")
}

// After a restart: a step still answering is registered again, one that ended meanwhile is read from its answer, one with
// no trace is lost (failed, not counted).
func testCoordinatorRestart() {
    let f = CoordinatorFixture("restart")
    defer { f.done() }
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("ok") }
    let app = CoordinatorCenter.shared.chats!
    let base = f.git(["rev-parse", "HEAD"])
    let rooms = (1...3).map { app.agentRoom(project: f.project, title: "S\($0)", coordinator: f.room, step: "S\($0)", lock: nil) }
    let runs = (0..<3).map { _ in UUID() }
    let handed = Date().addingTimeInterval(-60)
    try! f.store.update { l in
        for n in 0..<3 {
            var step = LedgerStep(id: "S\(n + 1)", title: "Step \(n + 1)", brief: "b", scope: ["s\(n + 1).txt"])
            step.run = runs[n]; step.room = rooms[n]; step.base = base; step.dispatchedAt = handed
            l.steps.append(step)
            try l.move(step.id, to: .running)
        }
    }
    try! "two\n".write(to: f.root.appendingPathComponent("s2.txt"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "s2.txt"]); _ = f.git(["commit", "-q", "-m", "S2"])
    let done = ChatTurn(question: "S2", final: "Done.\n[report]\nstatus: done\ncommit: x\n[/report]", askedAt: Date().addingTimeInterval(-30), answeredAt: Date())
    f.chat.change(rooms[1], save: true) { $0.turns.append(done) }
    f.chat.runningRooms.insert(rooms[0])   // still answering
    f.chat.coordinators.recover()
    var ledger = f.store.load()!
    expect(ledger.step("S1")?.state == .running && CoordinatorCenter.shared.run(room: rooms[0]) == runs[0], "a step still answering is registered again")
    expect(ledger.step("S2")?.state == .review && ledger.step("S2")?.commit == f.git(["rev-parse", "HEAD"]), "a step that ended meanwhile is read from its answer: \(String(describing: ledger.step("S2")))")
    expect(ledger.step("S3")?.state == .failed && ledger.step("S3")?.attempts == 0 && ledger.events.contains { $0.kind == .lost && $0.step == "S3" },
           "a step with no trace is lost, not counted: \(String(describing: ledger.step("S3")))")
    f.chat.runningRooms.remove(rooms[0])
    CoordinatorCenter.shared.cancel(room: rooms[0], run: runs[0])
    coordinatorSpin(30) { !f.chat.conversation(f.room).turns.isEmpty && f.chat.runningRooms.isEmpty }
    expect(f.chat.conversation(f.room).turns.first.map { CoordinatorBrief.isWake($0.question) } == true, "the coordinator is woken once after the recovery")
    ledger = f.store.load()!
    expect(ledger.steps.filter { $0.state == .running }.map(\.id) == ["S1"], "nothing else changed: \(ledger.steps.map { "\($0.id) \($0.state)" })")
}

// Three woken turns that change nothing pause the coordinator and ask the user; the user's message lets it go on.
func testCoordinatorStall() {
    let f = CoordinatorFixture("stall")
    defer { f.done() }
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("Nothing to do.") }
    for n in 1...CoordinatorScheduler.stallTurns {
        f.chat.coordinators.wake(f.room)
        coordinatorSpin(30) { f.chat.conversation(f.room).turns.count == n && f.chat.runningRooms.isEmpty }
        coordinatorSpin(0.2) { false }
    }
    let turns = f.chat.conversation(f.room).turns
    expect(turns.count == CoordinatorScheduler.stallTurns, "one turn per wake: \(turns.count)")
    expect(f.store.load()?.paused == "no progress" && turns.last?.inputRequest != nil, "three idle wakes pause it and ask the user: \(String(describing: turns.last?.inputRequest))")
    f.chat.coordinators.wake(f.room)
    coordinatorSpin(0.5) { false }
    expect(f.chat.conversation(f.room).turns.count == CoordinatorScheduler.stallTurns, "a paused coordinator is not woken")
    expect(f.chat.startTurn(room: f.room, question: "go on with S1") == nil, "the user writes")
    coordinatorSpin(30) { f.chat.runningRooms.isEmpty && f.chat.conversation(f.room).turns.count == CoordinatorScheduler.stallTurns + 1 }
    let ledger = f.store.load()!
    expect(ledger.paused == nil && ledger.events.contains { $0.kind == .user }, "the user's message lets it go on")
}

// Stage 4: the push gate pushes only a SHA that passed the full test, from a clean tree, with every step done or dropped.
func testCoordinatorShip() {
    let base = coordinatorFolder("ship")
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git"), mode = base.appendingPathComponent("mode.sh")
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? root).path) }
    _ = git(["init", "-q", "--bare", origin.path], at: base); _ = git(["init", "-q", "-b", "main", root.path], at: base)
    _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"]); _ = git(["remote", "add", "origin", origin.path])
    try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Initial"]); _ = git(["push", "-q", "-u", "origin", "main"])
    let project = try! ProjectProcess.inspect(root.path)
    let store = LedgerStore(project: project.groupKey, base: coordinatorFolder("ship-ledger"))
    var ledger = Ledger(project: project.groupKey, room: UUID(), goal: "Ship it")
    ledger.steps = [LedgerStep(id: "S1", title: "Done", brief: "b", scope: ["a"]), LedgerStep(id: "S2", title: "Dropped", brief: "b", scope: ["b"])]
    try! ledger.move("S1", to: .running); try! ledger.move("S1", to: .review); try! ledger.move("S1", to: .done); try! ledger.move("S2", to: .dropped)
    try! store.update(new: ledger) { _ in }
    let savedGate = CoordinatorCenter.shared.onGate
    var gates = 0
    CoordinatorCenter.shared.onGate = { if $0 == project.groupKey { gates += 1 } }
    defer { CoordinatorCenter.shared.onGate = savedGate }
    func remote() -> String { git(["rev-parse", "refs/heads/main"], at: origin) }
    func ship(fullAuto: Bool = true) -> CoordinatorShip.Result { CoordinatorShip.ship(project: project, store: store, room: ledger.room, fullAuto: fullAuto) }
    func refused(_ result: CoordinatorShip.Result, _ words: String) -> Bool { if case .refused(let why) = result { return why.contains(words) }; return false }
    func setMode(_ script: String) { try! script.write(to: mode, atomically: true, encoding: .utf8) }
    let pushedBefore = remote()

    // No test command registered.
    _ = git(["commit", "-q", "--allow-empty", "-m", "Work"])
    let none = ship()
    expect(refused(none, "register \"test\""), "no test command: refused and told to register one: \(none)")
    let config = #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["\#(mode.path)"]}}}"#
    try! config.write(to: root.appendingPathComponent(".ai-illuminati.json"), atomically: true, encoding: .utf8)
    _ = git(["add", ".ai-illuminati.json"]); _ = git(["commit", "-q", "-m", "Test command"])

    // A dirty tree.
    setMode("exit 0\n")
    try! "x".write(to: root.appendingPathComponent("left.txt"), atomically: true, encoding: .utf8)
    expect(refused(ship(), "uncommitted"), "a dirty tree is refused")
    try! FileManager.default.removeItem(at: root.appendingPathComponent("left.txt"))

    // The test fails.
    setMode("echo broken; exit 1\n")
    let failed = ship()
    expect(refused(failed, "failed (exit 1)") && remote() == pushedBefore, "a failing test pushes nothing: \(failed)")

    // A commit made while the test runs: the tested SHA is no longer HEAD.
    setMode("/usr/bin/git -C '\(root.path)' -c user.name=x -c user.email=x@example.invalid commit -q --allow-empty -m during\nexit 0\n")
    let moved = ship()
    expect(refused(moved, "HEAD moved") && remote() == pushedBefore, "a SHA that changed during the test is not pushed: \(moved)")

    // A step not done yet (planned), then one left in review.
    setMode("exit 0\n")
    try! store.update { l in l.steps.append(LedgerStep(id: "S3", title: "Review", brief: "b", scope: ["c"])) }
    expect(refused(ship(), "S3 is planned"), "a planned step is work not done: refused")
    try! store.update { l in try l.move("S3", to: .running); try l.move("S3", to: .review) }
    expect(refused(ship(), "S3 is review"), "a step in review is refused")
    try! store.update { try $0.move("S3", to: .done) }

    // Without full auto the full test asks first; a refused card pushes nothing.
    var asked: Result<CoordinatorShip.Result, Never>?
    DispatchQueue.global().async { let r = ship(fullAuto: false); DispatchQueue.main.async { asked = .success(r) } }
    coordinatorSpin(20) { !ProjectCenter.shared.requests.isEmpty }
    if let card = ProjectCenter.shared.requests.first { ProjectCenter.shared.decide(card.id, allow: false) }
    coordinatorSpin(20) { asked != nil }
    if case .success(let r) = asked { expect(refused(r, "not approved") && remote() == pushedBefore, "a refused card pushes nothing: \(r)") } else { expect(false, "the card was answered") }

    // Everything passes: exactly the tested SHA reaches the remote.
    let head = git(["rev-parse", "HEAD"])
    let ok = ship()
    expect(ok == .pushed(head) && remote() == head, "a passing test pushes the tested SHA: \(ok)")
    let events = store.load()!.events.filter { $0.kind == .gate }
    expect(events.count == 8 && events.last?.text.contains(head) == true && events.dropLast().allSatisfy { $0.text.hasPrefix("not shipped") },
           "every gate result is recorded: \(events.map(\.text))")
    expect(gates == 8, "the coordinator is woken after every gate: \(gates)")
}
