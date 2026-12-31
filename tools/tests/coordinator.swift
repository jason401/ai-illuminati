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
