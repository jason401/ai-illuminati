import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
@testable import AIRuntime
@testable import AIWorkspace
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
    var chat = RunFacts(); chat.coordinatorChat = true; chat.coordinatorRun = run; chat.delegateEnabled = true; chat.delegateHost = true; chat.reviewersEmpty = false
    let coordPolicy = RunPolicy.make(chat)
    expect(coordPolicy.origin == .coordinator && !coordPolicy.appWork && !coordPolicy.deferPush && !coordPolicy.registerSub
           && !coordPolicy.goalOn && !coordPolicy.todoLookup && !coordPolicy.reviewBase && coordPolicy.offersRequest && coordPolicy.note == .none,
           "the coordinator chat itself comes first with no auto-push, goal, sub-rooms or automatic review: \(coordPolicy)")
    UserDefaults.app.set(false, forKey: CoordinatorCenter.enabledKey)
    expect(CoordinatorCenter.enabled, "the coordinator is on even with the old switch saved off")
    UserDefaults.app.removeObject(forKey: CoordinatorCenter.enabledKey)
    // Blank rooms are the default with no switch: a saved openRoomsEnabled=false is ignored; only the tests-only key turns them off.
    expect(CoordinatorCenter.openRooms, "blank rooms are on by default")
    UserDefaults.app.set(false, forKey: CoordinatorCenter.openRoomsKey)
    expect(CoordinatorCenter.openRooms, "blank rooms stay on with the old switch saved off")
    UserDefaults.app.removeObject(forKey: CoordinatorCenter.openRoomsKey)
    coordinatorLedger(true)
    expect(!CoordinatorCenter.openRooms, "the tests-only key brings back the ledger's steps")
    coordinatorLedger(false)
}

// A coordinator's agent commits only: the remote Git tools are left out of its list and refused when called by name.
func testCoordinatorAgentGitTools() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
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

func coordinatorFolder(_ name: String) -> URL {
    let url = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("coordinator-tests/\(name)-" + UUID().uuidString.prefix(8)).resolvingSymlinksInPath()
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func testLedgerStore() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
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
    var legacy = try! JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as! [String: Any]
    legacy["version"] = 1
    legacy["goal"] = "Sync the papers"
    legacy["doneWhen"] = ["refs.bib written"]
    legacy.removeValue(forKey: "items")
    legacy.removeValue(forKey: "history")
    var oldSteps = legacy["steps"] as! [[String: Any]]
    oldSteps[0].removeValue(forKey: "item")
    legacy["steps"] = oldSteps
    try! JSONSerialization.data(withJSONObject: legacy).write(to: store.url)
    let migrated = store.load()!
    expect(migrated.version == 2 && migrated.items.map(\.id) == ["W1"] && migrated.items.first?.goal == "Sync the papers"
           && migrated.items.first?.doneWhen == ["refs.bib written"] && migrated.steps == read.steps && migrated.history.isEmpty,
           "version 1 without history becomes one item, preserving its steps")
    var past = legacy
    past["history"] = [["goal": "Older", "doneWhen": [], "steps": [["id": "S9", "title": "Past", "state": "done"]],
                        "shipped": "abc", "date": legacy["updated"]!, "decisions": []]] as [[String: Any]]
    past["decisions"] = [["at": legacy["updated"]!, "by": "user", "what": "goal", "why": "asked"]]
    let withHistory = try! LedgerStore.decoder.decode(Ledger.self, from: JSONSerialization.data(withJSONObject: past))
    expect(withHistory.anyStep("S9") == .done && withHistory.nextStepID == "S10" && withHistory.decisions.first?.item == "W1",
           "old history stays searchable and active decisions belong to W1")
    past["goal"] = ""; past["doneWhen"] = []; past["steps"] = []; past["decisions"] = []
    let idle = try! LedgerStore.decoder.decode(Ledger.self, from: JSONSerialization.data(withJSONObject: past))
    expect(idle.items.isEmpty && idle.history == withHistory.history, "an idle v1 ledger gains no empty work")
    try! store.update { _ in }
    let saved = try! JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as! [String: Any]
    expect(saved["version"] as? Int == 2 && saved["goal"] == nil && saved["doneWhen"] == nil && saved["items"] != nil,
           "the first save persists only the v2 item layout")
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

    // A run of goals without steps can evict the last numbered step.
    try! store.update { l in
        try l.move("S1", to: .dropped)
        l.archive(item: "W1", sha: "first")
        for n in 1...Ledger.mostHistory { let id = l.addItem(goal: "goal \(n)"); l.archive(item: id, sha: "sha\(n)") }
    }
    let capped = store.load()!
    expect(capped.history.count == Ledger.mostHistory && capped.history.first?.goal == "goal 1" && capped.nextStepID == "S2",
           "history keeps the newest goals without reusing an evicted step number")
    let archiveText = try! String(contentsOf: store.archiveURL, encoding: .utf8)
    expect(archiveText.split(separator: "\n").last?.contains("\"history\":") == true && archiveText.contains("\"shipped\":\"first\""),
           "older goals go to JSON lines")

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
    var newer = center.ledgers["other-key"]!; newer.items[0].goal = "Newer"
    var older = newer; older.items[0].goal = "Older"
    shared.onChange?(newer, 50); shared.onChange?(older, 49)
    expect(center.ledgers["other-key"]?.goal == "Newer", "an older revision arriving late is ignored")
}

func testAgentReport() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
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
    coordinatorLedger(true); defer { coordinatorLedger(false) }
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

// A step merged into main by hand (plain git, no `merge` tool) is done at the next load or wake; one whose commit is not on
// main stays in review, and so does everything when Git cannot answer.
func testLedgerReconcile() {
    let root = coordinatorFolder("reconcile")
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    func commit(_ name: String) -> String {
        try! name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        _ = git(["add", "."]); _ = git(["commit", "-q", "-m", name]); return git(["rev-parse", "HEAD"])
    }
    _ = git(["init", "-q", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    let base = commit("README.md")
    _ = git(["switch", "-q", "-c", "sub/a/1"]); let merged = commit("a.txt")
    _ = git(["switch", "-q", "-c", "sub/c/1", "main"]); _ = commit("c.txt")   // no commit recorded: its branch tip counts
    _ = git(["switch", "-q", "-c", "sub/b/1", "main"]); let open = commit("b.txt")
    _ = git(["switch", "-q", "main"])
    _ = git(["merge", "-q", "--no-ff", "-m", "By hand", "sub/a/1"]); _ = git(["merge", "-q", "--no-ff", "-m", "By hand", "sub/c/1"])
    let head = git(["rev-parse", "HEAD"]), tip = git(["rev-parse", "sub/c/1"])

    let center = CoordinatorCenter()
    center.base = coordinatorFolder("reconcile-ledgers")
    var ledger = Ledger(project: "reconcile-key", room: UUID(), goal: "Reconcile")
    func step(_ id: String, commit: String?, branch: String, review: Bool = true) -> LedgerStep {
        var s = LedgerStep(id: id, title: id, brief: id, scope: [id + "/"])
        s.base = base; s.commit = commit; s.tree = SubWork.Tree(path: root.path + "-" + id, branch: branch, base: base)
        return s
    }
    ledger.steps = [step("S1", commit: merged, branch: "sub/a/1"), step("S2", commit: open, branch: "sub/b/1"),
                    step("S3", commit: nil, branch: "sub/c/1"), step("S4", commit: merged, branch: "sub/a/1"),
                    step("S5", commit: nil, branch: "sub/none/1")]
    var onMain = LedgerStep(id: "S6", title: "S6", brief: "S6", scope: [], main: true)
    onMain.base = base; onMain.commit = merged
    ledger.steps.append(onMain)
    for id in ["S1", "S2", "S3", "S5", "S6"] { try! ledger.move(id, to: .running); try! ledger.move(id, to: .review) }
    let store = center.store(project: "reconcile-key")
    try! store.update(new: ledger) { _ in }

    expect(center.reconcileNow(project: "reconcile-key", root: root.path + "-missing").isEmpty, "a Git error changes nothing")
    expect(store.load()!.steps.filter { $0.state == .review }.count == 5, "still in review after the Git error")
    let moved = center.reconcileNow(project: "reconcile-key", root: root.path)
    let after = store.load()!
    expect(moved == ["S1", "S3"], "the review steps on main are moved: \(moved)")
    expect(after.step("S1")?.state == .done && after.step("S1")?.commit == merged && after.step("S1")?.merged == head, "a commit merged by hand is done on main's HEAD")
    expect(after.step("S3")?.state == .done && after.step("S3")?.commit == tip, "a step without a commit gets its branch tip")
    expect(after.step("S2")?.state == .review && after.step("S2")?.merged == nil, "a commit not on main stays in review")
    expect(after.step("S4")?.state == .planned, "only review steps are looked at")
    expect(after.step("S5")?.state == .review && after.step("S5")?.commit == nil, "a missing branch changes nothing")
    expect(after.step("S6")?.state == .review, "a main step's commit is on main from the start: only merge (its review) makes it done")
    expect(after.events.contains { $0.step == "S1" && $0.kind == .gate } && after.decisions.contains { $0.what.hasPrefix("S3 done") }, "the plan says why")
    expect(center.reconcileNow(project: "reconcile-key", root: root.path).isEmpty, "a second run finds nothing to do")

    // A load reconciles too (the iPhone page may be the first to read the plan), off the main thread and not every poll.
    func wait(_ seconds: TimeInterval = 5, until done: () -> Bool = { false }) { let end = Date().addingTimeInterval(seconds); while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
    var loaded = Ledger(project: "reconcile-load", room: UUID(), goal: "Load")
    loaded.steps = [step("S1", commit: merged, branch: "sub/a/1"), step("S2", commit: open, branch: "sub/b/1")]
    for id in ["S1", "S2"] { try! loaded.move(id, to: .running); try! loaded.move(id, to: .review) }
    let loadStore = center.store(project: "reconcile-load")
    try! loadStore.update(new: loaded) { _ in }
    center.refresh(project: "reconcile-load")
    wait(0.3)
    expect(loadStore.load()!.step("S1")?.state == .review, "a load without the main folder changes nothing")
    center.refresh(project: "reconcile-load", root: root.path)
    wait { center.ledgers["reconcile-load"]?.step("S1")?.state == .done }
    expect(center.ledgers["reconcile-load"]?.step("S1")?.state == .done && center.ledgers["reconcile-load"]?.step("S2")?.state == .review,
           "a load with the main folder marks the merged step done and publishes it")
    _ = git(["switch", "-q", "main"]); _ = git(["merge", "-q", "--no-ff", "-m", "By hand", "sub/b/1"])
    center.refresh(project: "reconcile-load", root: root.path)
    wait(0.3)
    expect(loadStore.load()!.step("S2")?.state == .review, "a load within reconcileGap does not run Git again")
    center.reconcileGap = 0
    center.refresh(project: "reconcile-load", root: root.path)
    wait { center.ledgers["reconcile-load"]?.step("S2")?.state == .done }
    expect(center.ledgers["reconcile-load"]?.step("S2")?.state == .done, "after reconcileGap the next load reconciles again")
}

// The chat side: an agent chat folded under the coordinator, its turn started as the coordinator's run (commit only,
// no push tool, no goal), the end told once after its place is free, a refused start leaving nothing registered.
func testCoordinatorChatsApp() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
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

func coordinatorText(_ reply: [String: Any]) -> String { ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
func coordinatorFailed(_ reply: [String: Any]) -> Bool { reply["isError"] as? Bool == true }
@discardableResult func coordinatorSpin(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

// Blank rooms are always on (CoordinatorCenter.openRooms); these tests bring back the ledger's steps with the tests-only key.
// Only the top-level tests set it, so a nested one does not turn it off in the middle.
func coordinatorLedger(_ on: Bool) {
    if on { UserDefaults.app.set(true, forKey: "openRoomsLedgerForTests") } else { UserDefaults.app.removeObject(forKey: "openRoomsLedgerForTests") }
}

// A repository with a remote, two signed-in accounts, the chats and a coordinator chat with an empty plan.
struct CoordinatorFixture {
    let root: URL, origin: URL, project: ProjectBinding, model: AppModel, chat: Discussion, room: UUID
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
        model = AppModel()
        model.accounts = [Account(id: "co-lead", provider: .claude, name: "Lead"), Account(id: "co-reviewer", provider: .codex, name: "Reviewer")]
        for account in model.accounts {
            var usage = AIUsage(name: account.name)
            usage.fiveHour = UsageWindow(usedPercent: 10, resetsAt: nil); usage.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
            model.latestUsage[account.id] = usage
        }
        chat = Discussion(model: model)
        room = chat.openCoordinator(project: project, open: false)
    }
}

private func testCoordinatorTitles() {
    let language = AppLanguage.current
    defer { AppLanguage.current = language }
    AppLanguage.current = .korean
    let f = CoordinatorFixture("titles")
    let chat = f.chat, room = f.room
    expect(chat.conversation(room).title == "코디네이터", "the coordinator is created in the app language")
    let plain = chat.addProjectChat(f.project, title: "Coordinator", open: false)
    // The help path saves a real first turn without running a model.
    let question = "/draw help " + String(repeating: "가", count: 45)
    let prefix = String(question.prefix(40))
    for id in [room, plain] {
        expect(chat.startDirectPicture(room: id, question: question, typed: "help") == nil
               && chat.conversation(id).turns.first?.question == question, "the first turn is saved")
    }
    expect(chat.conversation(room).title == "코디네이터", "the first question never replaces the coordinator title")
    expect(chat.conversation(plain).title == prefix, "an ordinary project's chat still takes the first 40 characters")
    expect(chat.rename(plain, to: "  Notes  ") && chat.conversation(plain).displayTitle(projectName: "Lab") == "Notes",
           "an ordinary chat can be renamed and keeps its own title")

    chat.change(room, save: true) { $0.title = prefix }
    AppLanguage.current = .english
    let reopened = Discussion(model: f.model)
    reopened.open(room)
    expect(reopened.current.title == "Coordinator" && reopened.current.displayTitle(projectName: "Lab") == "Coordinator · Lab",
           "an old coordinator displays in the current language inside and outside its project")
    expect(!reopened.rename(room, to: "Other") && reopened.conversation(room).title == prefix
           && ChatStore.loadAll().first(where: { $0.id == room })?.title == prefix,
           "opening and trying to rename a coordinator leave its legacy title untouched")

    // The sidebar: "Coordinator" in its folder, "Coordinator · <project>" in Pinned, Working, Unread and the inbox;
    // no count chip on it (its step chats only pile up), while an ordinary chat keeps its name and chip.
    var lead = reopened.conversation(room), note = reopened.conversation(plain)
    let names = [SidebarProjects.key(f.project): "Lab"]
    expect(SidebarChatName.of(lead, inFolder: true, todo: TodoData(), names: names) == "Coordinator"
           && SidebarChatName.of(lead, inFolder: false, todo: TodoData(), names: names) == "Coordinator · Lab"
           && SidebarChatName.of(note, inFolder: false, todo: TodoData(), names: names) == "Notes",
           "a coordinator names its project only outside the project's folder")
    let steps = ChatChildren(working: 1, steps: 14)
    expect(!ChatChildren.chip(lead, steps) && ChatChildren.chip(note, steps) && !ChatChildren.chip(note, ChatChildren()),
           "the coordinator row has no count chip; other chats keep theirs")
    lead.turns[lead.turns.count - 1].error = "boom"; note.turns[note.turns.count - 1].error = "boom"
    let failed = Inbox.make(requests: [], todos: TodoData(), conversations: [lead, note], running: [],
                            unread: [room: Date(), plain: Date()], names: names).check.compactMap { check -> String? in
        if case .failed(_, let name, _, _) = check { return name } else { return nil }
    }
    expect(Set(failed) == ["Coordinator · Lab", "Notes"], "the inbox names a coordinator with its project")

    // Sidebar search: a coordinator's row shows its fixed name and is found by it and by its saved title.
    // One short turn each, so only the titles can match (a help answer's letters would match loosely).
    var bareLead = lead, bareNote = note
    bareLead.turns = [ChatTurn(question: "x")]; bareNote.turns = [ChatTurn(question: "x")]
    let both = [bareLead, bareNote]
    func found(_ query: String) -> Set<UUID> { Set(ChatSearch.newest(query, in: both, limit: 10, todo: TodoData(), names: names).results.map(\.id)) }
    expect(ChatSearch.name(lead, todo: TodoData(), names: names) == "Coordinator · Lab"
           && ChatSearch.name(note, todo: TodoData(), names: names) == "Notes",
           "a search result names a coordinator with its project; an ordinary chat keeps its title")
    expect(found("Coordinator") == [room] && found("Coordinator Lab") == [room] && found(prefix) == [room],
           "search finds a coordinator by its fixed name and by its saved title")
    AppLanguage.current = .korean
    expect(ChatSearch.name(lead, todo: TodoData(), names: names) == "코디네이터 · Lab" && found("코디네이터") == [room],
           "in Korean the result reads and is found as 코디네이터")
}

private final class CoordinatorProbe: ToolProvider {
    let active = true
    let names = ["Bash", "WebSearch", "WebFetch", "read_document", "search_files", "job_start", "ai-face__set_expression"]
    func tools() -> [[String: Any]] { names.map { ["name": $0] } }
    func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] { ["ran": name] }
}

private func testCoordinatorProfile(_ f: CoordinatorFixture, lead: WorkspaceBinding, seat: WorkspaceBinding, leadBackup: String?, seatBackup: String?) throws {
    let probe = CoordinatorProbe(), hub = ToolHub(providers: { [probe, GitLink.shared, DelegateLink.shared, OpenRoomTools.shared] }, listenOnRegister: false)
    let normal = WorkspaceBinding(roots: [WorkspaceRoot(path: f.root.path, directory: true)], level: .execute, face: true)
    let dir = coordinatorFolder("profile")
    let claude = ["-p", "question", "--tools", "WebSearch,WebFetch", "--allowedTools", "WebSearch", "--chrome",
                  "--strict-mcp-config", "--mcp-config", "{}"]
    func value(_ flag: String, _ args: [String]) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
    // Coordinator now gets the same file/shell/web/MCP/Git tools as blank-room agents, plus its order/room tools (and no legacy delegate_plan).
    let coordSession = hub.register(room: f.room, roots: lead.roots, projectRun: lead.projectRunID, generation: lead.projectGeneration, asker: f.model.accounts[0])
    let coordList = hub.handle(["session": coordSession, "op": "tools"])["tools"] as? [[String: Any]] ?? []
    let coordOffered = Set(coordList.compactMap { $0["name"] as? String })
    expect(OpenRoomTools.lead.isSubset(of: coordOffered) && Set(probe.names).isSubset(of: coordOffered)
           && ["git_status", "git_diff", "git_commit", "project_run"].allSatisfy(coordOffered.contains)
           && !coordOffered.contains("delegate_plan"),
           "coordinator gets file/shell/web/MCP/Git tools plus order/room tools without legacy sub-rooms: \(coordOffered)")
    for name in probe.names {
        let reply = hub.handle(["session": coordSession, "op": "call", "name": name])
        expect(reply["ran"] as? String == name, "coordinator can call \(name) directly (including external MCP such as AI Face)")
    }
    for (binding, readOnly, backup) in [(lead, false, leadBackup), (seat, false, seatBackup), (normal, true, nil)] {
        let invocation = WorkspaceInvocation(binding: binding, room: f.room, readOnly: readOnly, backupPath: backup)
        let args = try invocation.arguments(provider: .claude, original: claude, directory: dir, web: true, tools: { _ in nil })
        let native = value("--tools", args) ?? "missing"
        expect(native == "default" || (native.contains("Bash") && native.contains("WebSearch")) || (readOnly && native.contains("Read") && native.contains("WebSearch")),
               "full Claude tools: \(native)")
    }
    // Coordinator keeps the room agents' safety rules: Undo backup, folder scope, approvals when fullAuto is off.
    let files = ChatFolders.folder(f.room).path
    expect(lead.project?.root == f.project.root && lead.projectRunID != nil && lead.fullAccessActive
           && leadBackup.map(FileManager.default.fileExists(atPath:)) == true,
           "coordinator runs with project binding, full auto and an Undo backup")
    let fullInvocation = WorkspaceInvocation(binding: lead, room: f.room, readOnly: false, backupPath: leadBackup)
    let (_, bridge) = try fullInvocation.prepare(in: dir, tools: { _ in nil })
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: bridge.last!))) as? [String: Any]
    expect(manifest?["appToolsOnly"] == nil && !((manifest?["roots"] as? [Any]) ?? []).isEmpty, "coordinator gets workspace file tools")
    let read = try fullInvocation.readRequests([["path": f.root.appendingPathComponent("README.md").path]], directory: dir, token: nil, tools: { _ in nil })
    expect(read.0.contains("First"), "coordinator can read project files through host fallback: \(read.0)")
    for suffix in [["exec", "--sandbox", "read-only", "prompt"], ["exec", "resume", "thread", "prompt"]] {
        let args = try fullInvocation.arguments(provider: .codex, original: ["--search", "-c", "features.shell_tool=true", "-c", "web_search=\"live\""] + suffix,
                                                directory: dir, web: true, tools: { _ in nil })
        expect(["sandbox_mode=\"danger-full-access\"", "features.shell_tool=true", "web_search=\"live\"",
                "mcp_servers.illuminati.required=true"].allSatisfy(args.contains)
               && !args.contains("--ignore-user-config") && !args.contains("features.shell_tool=false"),
               "Codex full-auto coordinator gets shell, web and MCP tools on fresh and resumed turns")
    }
    let agyDir = coordinatorFolder("profile-agy")
    let agy = try fullInvocation.arguments(provider: .gemini, original: ["-p", "question", "--sandbox"], directory: agyDir, web: true, tools: { _ in nil })
    let settings = try JSONSerialization.jsonObject(with: Data((value("--settings", agy) ?? "{}").utf8)) as? [String: Any]
    let rules = settings?["permissions"] as? [String: [String]]
    expect(!agy.contains("--sandbox") && rules?["allow"]?.contains("mcp(illuminati_illuminati/*)") == true
           && rules?["allow"]?.contains("command(*)") == true
           && !FileManager.default.fileExists(atPath: agyDir.appendingPathComponent(".agents/hooks.json").path),
           "agy full-auto coordinator allows shell, web and MCP tools without a coordinator-only hook")

    // Card mode (fullAuto == false): folder scope, protected paths, sandbox and approval cards stay enforced.
    var restrictedLead = lead
    restrictedLead.fullAuto = false
    let restricted = WorkspaceInvocation(binding: restrictedLead, room: f.room, readOnly: false, backupPath: leadBackup)
    expect(Set(restricted.executionFolders) == [f.project.root, files], "coordinator writable roots stay scoped to project and chat files: \(restricted.executionFolders)")
    let noBackup = WorkspaceInvocation(binding: restrictedLead, room: f.room, readOnly: false, backupPath: nil)
    expect((try? noBackup.prepare(in: dir, tools: { _ in nil })) == nil, "writes still require a completed Undo backup")
    let restrictedClaude = try restricted.arguments(provider: .claude, original: claude, directory: dir, web: true, tools: { _ in nil })
    expect(restrictedClaude.contains("--restricted") && (value("--tools", restrictedClaude)?.contains("Edit,Write,Bash,WebSearch,WebFetch") == true)
           && restrictedClaude.contains { $0.contains("\"allowWrite\":" + WorkspaceInvocation.jsonArgument(restricted.executionFolders)) },
           "card-mode coordinator stays sandboxed to backed-up roots with file/shell/web tools")
    let restrictedCodex = try restricted.arguments(provider: .codex, original: ["exec", "prompt"], directory: dir, web: true, tools: { _ in nil })
    expect(restrictedCodex.contains("sandbox_mode=\"workspace-write\"")
           && restrictedCodex.contains("sandbox_workspace_write.writable_roots=" + WorkspaceInvocation.jsonArgument(restricted.executionFolders))
           && restrictedCodex.contains("features.shell_tool=true") && restrictedCodex.contains("web_search=\"live\""),
           "card-mode Codex coordinator gets sandboxed workspace-write with shell and web")
    let restrictedAgyDir = coordinatorFolder("profile-agy-card")
    let restrictedAgy = try restricted.arguments(provider: .gemini, original: ["-p", "question", "--sandbox"], directory: restrictedAgyDir, web: true, tools: { _ in nil })
    expect(restrictedAgy.contains("--sandbox") && restrictedAgy.contains("accept-edits"), "card-mode agy coordinator stays sandboxed")

    let local = Account(id: "co-local", provider: .ollama, name: "Gemma", dir: nil, school: false)
    let localRun = RunConditions.app(local, fullInvocation, screen: true)
    expect(localRun.readSkill != nil, "local coordinator gets skill tools")
    if let tools = localRun.hands?(DebateCancellation(), .large) {
        defer { tools.close() }
        expect(tools.writes && ["find_files", "list_dir", "web_search"].allSatisfy(tools.offered.contains),
               "local coordinator hands include file and web tools: \(tools.offered)")
    }
}

private func testCoordinatorPriority() {
    let brief = OpenRoomBrief.coordinator(.init(), files: "/chats/lead.work/files")
    expect(brief + "\n" == (try? String(contentsOfFile: "tools/tests/coordinator_prompt.golden", encoding: .utf8)), "coordinator prompt golden")
    let agentNote = OpenRoomBrief.agentNote(files: "/chats/lead.work/files")
    expect(agentNote + "\n" == (try? String(contentsOfFile: "tools/tests/room_agent_prompt.golden", encoding: .utf8)), "room agent prompt golden")
    expect(!OpenRoomBrief.shell(fullAuto: false).contains("writes outside the project")
           && OpenRoomBrief.shell(fullAuto: false).contains("listed writable folders"), "restricted agents can use the listed files folder")
    expect(brief.contains("Do small checks yourself (one or two quick reads or commands)")
           && brief.contains("Send anything long, multi-file, a code change, a test run, web research, or anything that may wait on approval to a room as an order.")
           && brief.contains("After sending orders, end your answer at once.")
           && brief.contains("you are woken as each order ends (orders finishing within a few seconds are grouped)")
           && brief.contains("ai-face__set_expression") && brief.contains("fire-and-forget")
           && brief.contains("where: \"copy\"") && brief.contains("Set tier on each order.")
           && !brief.contains("You have no file, shell or web access")
           && !brief.contains("you are woken once when those sent together have ended"),
           "updated coordinator prompt rules, AI Face rule and per-order wake wording")

    let f = CoordinatorFixture("priority"), rooms = f.chat.openRooms
    let store = rooms.store(f.project.groupKey), release = DispatchSemaphore(value: 0)
    let room = try! rooms.openRoom(coordinator: f.room, title: "Priority")
    var prompts: [String] = [], lead: WorkspaceBinding?, seat: WorkspaceBinding?, activityOnRestart: ProjectActivity?
    f.chat.fakeModels.onWorkspace = { _, prompt, binding, token, progress in
        if prompt.contains("[Blank room]") {
            if prompt.contains("[Order #1 ") {
                DispatchQueue.main.sync { seat = binding }
                token.onCancel { release.signal() }
                _ = release.wait(timeout: .now() + 40)
                return .success("Long order ended")
            }
            return .success("Pending finding 742")
        }
        let first = DispatchQueue.main.sync { () -> Bool in
            prompts.append(prompt); lead = binding
            if prompts.count == 2 { activityOnRestart = ProjectActivity.all(in: f.chat)[f.project.groupKey] }
            return prompts.count == 1
        }
        if first {
            let interrupted = DispatchSemaphore(value: 0)
            token.onCancel { interrupted.signal() }
            progress?(.text("Partial summary"))
            _ = interrupted.wait(timeout: .now() + 30)
        }
        return .success(first ? "Old summary" : "New reply")
    }
    defer {
        release.signal()
        coordinatorSpin(10) { f.chat.runningRooms.isEmpty }
        f.chat.fakeModels.onWorkspace = nil
    }
    try! rooms.order(.init(to: ["Reviewer"], text: "Long task"), room: room, coordinator: f.room)
    try! rooms.order(.init(to: ["Lead"], text: "Short task"), room: room, coordinator: f.room)
    guard coordinatorSpin(15, until: { seat != nil && f.chat.conversation(f.room).turns.last?.partial == "Partial summary" }),
          let lead, let seat, let agent = store.book.order(1)?.runs.first?.seat, let running = f.chat.runToken(agent), let old = f.chat.runToken(f.room)
    else { expect(false, "the first result wakes the coordinator while another agent runs"); return }
    let leadBackup = f.chat.conversation(f.room).turns.last?.backupPath
    let seatBackup = f.chat.conversation(agent).turns.last?.backupPath
    do { try testCoordinatorProfile(f, lead: lead, seat: seat, leadBackup: leadBackup, seatBackup: seatBackup) } catch { expect(false, "coordinator tools: \(error)") }
    let files = ChatFolders.folder(f.room).path
    expect(lead.fullAccessActive && lead.roots.contains(WorkspaceRoot(path: f.project.root, directory: true, writable: true))
           && lead.roots.contains(WorkspaceRoot(path: files, directory: true, writable: true))
           && seat.fullAccessActive && seat.roots.contains(WorkspaceRoot(path: files, directory: true, writable: true)),
           "both the coordinator and the agent get the project and coordinator files roots")
    do {
        var restricted = seat
        restricted.fullAuto = false
        let backup = f.chat.conversation(agent).turns.last?.backupPath
        let invocation = WorkspaceInvocation(binding: restricted, room: agent, readOnly: false, backupPath: backup)
        let dir = coordinatorFolder("seat-profile")
        let writable = invocation.executionFolders
        expect(Set(writable) == [f.project.root, ChatFolders.folder(agent).path, files], "only the project and two files folders are writable: \(writable)")
        let args = try invocation.arguments(provider: .claude, original: ["-p", "question", "--tools", "Read"], directory: dir, web: false, tools: { _ in nil })
        expect(args.contains { $0.contains("\"allowWrite\":" + WorkspaceInvocation.jsonArgument(writable)) }
               && args.contains { $0.contains("Edit(/" + files + "/**)") }, "Claude allows both shell and file writes in the coordinator folder")
        let codex = try invocation.arguments(provider: .codex, original: ["exec", "question"], directory: dir, web: false, tools: { _ in nil })
        expect(codex.contains("sandbox_workspace_write.writable_roots=" + WorkspaceInvocation.jsonArgument(writable)), "Codex allows the same backed-up folders")
    } catch { expect(false, "agent sandbox: \(error)") }
    if var redirected = SeatRuns.shared.run(seat: agent) {
        redirected.coordinator = UUID()
        let folder = redirected.files
        try! FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: folder, withDestinationURL: coordinatorFolder("outside"))
        expect((try? redirected.deliverableRoot()) == nil, "a symlink cannot redirect the agent's writable root")
    }
    // A turn that can take the message now (its tool runs) gets it live: no restart, nothing queued.
    if let channel = f.chat.scheduler.steeringChannel(for: f.room), channel.attach() {
        var written: [String] = []
        channel.tools { written.append($0); return true }
        f.chat.enqueue(QueuedMessage(text: "Hand it to a room"), room: f.room)
        expect(written.count == 1 && written[0].contains("Hand it to a room") && !old.isCancelled && f.chat.conversation(f.room).queued == nil
               && f.chat.steering[f.room]?.count == 1, "the coordinator's message goes into the running turn, not the queue: \(written)")
        if let first = written.first { channel.read(first) }
        channel.tools(nil); channel.detach()
        expect(coordinatorSpin(10) { f.chat.conversation(f.room).turns.last?.followUps == ["Hand it to a room"] }, "read live, it is that turn's follow-up")
    } else { expect(false, "the coordinator's turn has a steering channel") }
    f.chat.enqueue(QueuedMessage(text: "Change direction now"), room: f.room)
    expect(old.isCancelled && !running.isCancelled, "the user interrupts only the coordinator")
    expect(coordinatorSpin(10) { prompts.count >= 2 && !f.chat.runningRooms.contains(f.room) }, "the queued turn starts without waiting for agents")
    let chat = f.chat.conversation(f.room)
    expect(activityOnRestart?.results == 1, "restarting for a user message does not park unread results: \(String(describing: activityOnRestart))")
    expect(prompts.count == 2 && prompts[0].contains("Pending finding 742") && prompts[1].contains("Change direction now")
           && prompts[1].contains("New results") && prompts[1].contains("Pending finding 742") && prompts[1].contains("You can search the web.")
           && chat.turns.last?.final == "New reply" && chat.queued == nil && store.book.order(2)?.told == true, "the new turn receives and acknowledges the pending result with full tools")
    expect(f.chat.runToken(agent) === running && !running.isCancelled && store.book.order(1)?.state == .running, "the original order is still alive")
    expect(f.chat.startTurn(room: f.room, question: "Stop check") == nil, "start an explicit Stop check")
    _ = f.chat.stop(room: f.room)
    expect(running.isCancelled && coordinatorSpin(10) { store.book.order(1)?.state == .stopped }, "explicit Stop still stops orders")
}

// The coordinator's tools enforce the plan's rules: why, the goal only from the user's turn, one step at a time, two
// failures, done only with a commit inside the scope; off, there are none and the chat answers as any project chat.
func testCoordinatorGuards() {
    testCoordinatorPriority()
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    testCoordinatorTitles()
    let f = CoordinatorFixture("guards")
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
    let set = f.call("plan_update", ["new_item": ["goal": "Sync the papers", "done_when": ["refs.bib written"]], "why": "the user asked",
                                     "add": [["title": "Parse", "brief": "Parse refs.bib", "scope": ["app/Bib/"]], ["title": "Write", "brief": "Write refs.bib", "scope": ["refs.bib"]]]])
    expect(!coordinatorFailed(set), "the user's turn sets the goal and adds steps: \(coordinatorText(set))")
    var ledger = f.store.load()!
    expect(ledger.goal == "Sync the papers" && ledger.steps.map(\.id) == ["S1", "S2"] && ledger.decisions.contains { $0.by == "user" }, "the goal is the user's decision: \(ledger.decisions)")
    expect(ledger.decisions.count == 1 && ledger.decisions.first?.why == "the user asked"
           && ledger.decisions.first?.what == "goal: Sync the papers, done when: refs.bib written, add S1, add S2",
           "one update lists all changes with a single reason: \(ledger.decisions)")
    f.closeTurn()
    _ = userTurn

    _ = f.openTurn(CoordinatorBrief.wakeMark + " report S1")
    expect(coordinatorFailed(f.call("plan_update", ["new_item": ["goal": "Other", "done_when": ["ok"]], "why": "wake"])),
           "a wake cannot create a new work item")
    expect(coordinatorFailed(f.call("plan_update", ["item": "W1", "drop_item": true, "why": "wake"])), "a wake cannot cancel an item")
    let wakeGoal = f.call("plan_update", ["item": "W1", "goal": "Something else", "why": "I think so"])
    expect(coordinatorFailed(wakeGoal) && f.store.load()!.goal == "Sync the papers", "a woken turn cannot change the goal: \(coordinatorText(wakeGoal))")
    expect(coordinatorFailed(f.call("plan_update", ["item": "W1", "edit": [["id": "S1", "state": "done"]], "why": "x"])), "a planned step cannot be marked done")
    try! f.store.update { try $0.move("S1", to: .running) }
    expect(!coordinatorFailed(f.call("plan_update", ["item": "W1", "edit": [["id": "S2", "scope": ["app/Bib/refs.bib"]]], "why": "inside S1's folder"])), "a planned step's scope changes")
    let second = f.call("dispatch", ["step": "S2"])
    expect(coordinatorFailed(second) && coordinatorText(second).contains("S2's app/Bib/refs.bib is inside S1's app/Bib/ (S1 running)"),
           "a step whose scope overlaps a running one waits: \(coordinatorText(second))")
    expect(coordinatorFailed(f.call("plan_update", ["item": "W1", "edit": [["id": "S1", "title": "New"]], "why": "x"])), "a running step's text does not change")
    try! f.store.update { l in try l.move("S1", to: .failed); l.steps[0].attempts = Ledger.mostAttempts }
    let third = f.call("dispatch", ["step": "S1"])
    expect(coordinatorFailed(third) && coordinatorText(third).contains("not handed out again"), "a step failed twice is refused: \(coordinatorText(third))")
    expect(!coordinatorFailed(f.call("plan_update", ["item": "W1", "drop": ["S1"], "why": "replaced"])), "a failed step can be dropped")
    expect(coordinatorFailed(f.call("step_diff", ["range": "HEAD; rm -rf /"])) && CoordinatorLink.validRange("abcd1234..HEAD") && CoordinatorLink.validRange("HEAD~5..HEAD") && CoordinatorLink.validRange("abcd1234^")
           && !CoordinatorLink.validRange("--output=x") && !CoordinatorLink.validRange("HEAD~5;x") && !CoordinatorLink.validRange("HEAD@{1}"),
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
}

// One round with fake AIs: plan, dispatch, the agent commits and reports, the coordinator wakes, marks it done, hands out
// the next step, which fails twice: no third dispatch, and a needs-you line. The coordinator's turns read only.
func testCoordinatorRound() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let f = CoordinatorFixture("round")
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
            // Each step's agent works in its own work tree, not in the main one.
            let tree = URL(fileURLWithPath: binding.project?.root ?? f.root.path)
            if tree.path == f.project.root { note("an agent worked in the main work tree") }
            if prompt.contains("Step S1:") {
                try! FileManager.default.createDirectory(at: tree.appendingPathComponent("app/Bib"), withIntermediateDirectories: true)
                try! "parser\n".write(to: tree.appendingPathComponent("app/Bib/Parser.swift"), atomically: true, encoding: .utf8)
                let commit = GitLink.shared.call("git_commit", ["paths": ["app/Bib/Parser.swift"], "message": "S1"], context: context)
                if coordinatorFailed(commit) { note("S1 commit failed: \(coordinatorText(commit))") }
                return .success("Parsed.\n[report]\nstatus: done\ncommit: \(f.git(["rev-parse", "HEAD"], at: tree))\nchanged: app/Bib/Parser.swift\ntests: test-quick pass\nunsure: none\noutside: none\n[/report]")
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
            _ = call("plan_update", ["new_item": ["goal": "Sync the papers", "done_when": ["verified"]], "why": "the user asked",
                                     "add": [["title": "Parse", "brief": "Parse refs.bib", "scope": ["app/Bib/"]], ["title": "Write", "brief": "Write refs.bib", "scope": ["refs.bib"]]]])
            let sent = call("dispatch", ["step": "S1"])
            if coordinatorFailed(sent) { note("dispatch S1: \(coordinatorText(sent))") }
            return .success("Planned S1, S2; S1 handed out.")
        }
        if ledger.step("S1")?.state == .review {
            let report = call("read_report", ["step": "S1"])
            if !coordinatorText(report).contains("1 commit") { note("read_report: \(coordinatorText(report))") }
            if !coordinatorFailed(call("plan_update", ["item": "W1", "edit": [["id": "S1", "state": "done"]], "why": "x"])) { note("a work tree step was marked done without merge") }
            let done = call("merge", ["step": "S1"])
            if coordinatorFailed(done) { note("merge S1: \(coordinatorText(done))") }
            _ = call("dispatch", ["step": "S2"])
            return .success("S1 done, S2 handed out.")
        }
        if ledger.step("S2")?.state == .failed {
            let again = call("dispatch", ["step": "S2"])
            if ledger.step("S2")!.attempts >= Ledger.mostAttempts {
                if !coordinatorFailed(again) { note("a third dispatch passed") }
                if !coordinatorFailed(call("plan_update", ["item": "W1", "goal": "Other", "why": "x"])) { note("a woken turn changed the goal") }
                _ = call("plan_update", ["item": "W1", "drop": ["S2"], "why": "failed twice; the user looks at it"])
            }
            return .success("Handled S2.")
        }
        return .success("Nothing to do.")
    }
    expect(f.chat.startTurn(room: f.room, question: "Sync the papers: parse and write refs.bib") == nil, "the user's message starts the coordinator")
    expect(f.chat.conversation(f.room).title == L("코디네이터", "Coordinator"), "the coordinator keeps its name after the first message")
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
    expect(s1?.state == .done && s1?.merged == f.git(["rev-parse", "HEAD"]) && s1?.commit.map { f.git(["merge-base", "--is-ancestor", $0, "HEAD"]) } == "",
           "S1 is done, merged into main with its commit: \(String(describing: s1))")
    expect(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("app/Bib/Parser.swift").path) && f.git(["status", "--porcelain"]).isEmpty,
           "its work reached the main work tree by the merge, which is clean")
    expect(s2?.attempts == Ledger.mostAttempts && s2?.lastFailure?.contains("the bib file is missing") == true, "S2 failed twice with the agent's reason: \(String(describing: s2))")
    expect(ledger.events.contains { $0.kind == .report && $0.step == "S1" } && ledger.events.allSatisfy(\.seen), "reports are recorded and shown")
    let requests = f.chat.conversation(f.room).turns.compactMap(\.inputRequest)
    expect(requests.contains { $0.contains("S2") && $0.contains("Write") }, "the second failure asks the user: \(requests)")
    expect(f.git(["rev-parse", "refs/heads/main"], at: f.origin) == initial, "nothing was pushed")
    expect(ledger.goal == "Sync the papers", "the goal stays the user's")
}

// While the coordinator answers, two agents' ends become one woken turn after it.
func testCoordinatorWakeMerge() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let f = CoordinatorFixture("merge")
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    var woken = 0
    f.chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in
        if prompt.contains("[Project coordinator]") && prompt.contains(CoordinatorBrief.wakeMark) { woken += 1 }
        return .success("ok")
    }
    try! f.store.update { l in
        for n in 1...2 {
            let id = l.addItem(goal: "Work \(n)")
            l.steps.append(LedgerStep(id: l.nextStepID, item: id, title: "Step", brief: "b", scope: []))
        }
        l.events.append(LedgerEvent(kind: .report, step: "S1", text: "one"))
    }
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
    expect(turns.first.map { $0.question.contains("W1 S1: one") && $0.question.contains("W2 S2: two") } == true, "it names both events: \(turns.first?.question ?? "")")
}

// After a restart: a step still answering is registered again, one that ended meanwhile is read from its answer, one with
// no trace is lost (failed, not counted).
func testCoordinatorRestart() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let f = CoordinatorFixture("restart")
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("ok") }
    let app = CoordinatorCenter.shared.chats!
    let base = f.git(["rev-parse", "HEAD"])
    let rooms = (1...3).map { app.agentRoom(project: f.project, title: "S\($0)", coordinator: f.room, step: "S\($0)", lock: nil) }
    let runs = (0..<3).map { _ in UUID() }
    let handed = Date().addingTimeInterval(-60)
    try! f.store.update { l in
        l.addItem(goal: "Recover")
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
    expect(coordinatorSpin(15) { f.store.load()?.step("S2")?.state == .review }, "Git verification finishes off the main thread")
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
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let f = CoordinatorFixture("stall")
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("Nothing to do.") }
    for n in 1...CoordinatorScheduler.stallTurns {
        f.chat.coordinators.wake(f.room)
        coordinatorSpin(30) { f.chat.conversation(f.room).turns.count == n && f.chat.runningRooms.isEmpty }
        coordinatorSpin(0.2) { false }
        // Nothing runs and nothing will wake it again: the first idle wake already asks the user, without pausing.
        if n == 1 {
            expect(f.chat.conversation(f.room).turns.last?.inputRequest?.contains("waiting for you") == true && f.store.load()?.paused == nil,
                   "an idle woken turn with nothing left to wake it asks the user: \(String(describing: f.chat.conversation(f.room).turns.last?.inputRequest))")
        }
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
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let base = coordinatorFolder("ship")
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git"), mode = base.appendingPathComponent("mode.sh")
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? root).path) }
    _ = git(["init", "-q", "--bare", origin.path], at: base); _ = git(["init", "-q", "-b", "main", root.path], at: base)
    _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"]); _ = git(["remote", "add", "origin", origin.path])
    try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Initial"]); _ = git(["push", "-q", "-u", "origin", "main"])
    let project = try! ProjectProcess.inspect(root.path)
    let store = LedgerStore(project: project.groupKey, base: coordinatorFolder("ship-ledger"))
    var ledger = Ledger(project: project.groupKey, room: UUID(), goal: "Ship it", doneWhen: ["tests pass"])
    ledger.decisions = [LedgerDecision(item: "W1", by: "user", what: "goal: Ship it", why: "ready")]
    ledger.steps = [LedgerStep(id: "S1", title: "Done", brief: "b", scope: ["a"]), LedgerStep(id: "S2", title: "Dropped", brief: "b", scope: ["b"])]
    let retained = try! SubWork.create(project, split: "co-dropped-s2", n: 1)
    _ = git(["commit", "-q", "--allow-empty", "-m", "Unmerged work"], at: URL(fileURLWithPath: retained.path))
    ledger.steps[1].tree = retained
    try! ledger.move("S1", to: .running); try! ledger.move("S1", to: .review); try! ledger.move("S1", to: .done); try! ledger.move("S2", to: .dropped)
    try! store.update(new: ledger) { _ in }
    let savedGate = CoordinatorCenter.shared.onGate
    var gates = 0
    CoordinatorCenter.shared.onGate = { if $0 == project.groupKey { gates += 1 } }
    defer { CoordinatorCenter.shared.onGate = savedGate }
    func remote() -> String { git(["rev-parse", "refs/heads/main"], at: origin) }
    func ship(fullAuto: Bool = true) -> CoordinatorShip.Result { CoordinatorShip.ship(item: "W1", project: project, store: store, room: ledger.room, fullAuto: fullAuto) }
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

    // A parallel shard fails past the command reply's prefix and other shards keep logging.
    let output = String(repeating: "shard 1 running\n", count: 4000)
        + "shard 2 FAIL testMiddle\nCompiler.swift:9: error: broken\n"
        + String(repeating: "NSLog noise\n", count: 300) + "last shard stopped\n"
    let old = (1...5).map { "ship-W9-\($0).log" }
    for name in old { try! Data().write(to: store.folder.appendingPathComponent(name)) }
    setMode("cat <<'END'\n\(output)END\nexit 1\n")
    let failed = ship()
    expect(refused(failed, "failed (exit 1)") && remote() == pushedBefore, "a failing test pushes nothing: \(failed)")
    let event = store.load()!.events.last!.text
    expect(refused(failed, "shard 2 FAIL testMiddle") && event.contains("error: broken") && event.contains("last shard stopped")
           && event.prefix(600).contains("FAIL testMiddle"), "the gate shows the failure before the noisy tail: \(event)")
    let logs = try! FileManager.default.contentsOfDirectory(atPath: store.folder.path)
        .filter { $0.hasPrefix("ship-") && $0.hasSuffix(".log") }
    expect(logs.count == 5 && logs.filter { $0.hasPrefix("ship-W9-") }.sorted() == Array(old.dropFirst()),
           "only the latest five ship logs remain: \(logs)")
    let name = logs.first { $0.hasPrefix("ship-W1-") } ?? ""
    let log = store.folder.appendingPathComponent(name)
    expect(!name.isEmpty && event.prefix(600).contains(log.path), "expected \(log.path) in \(event.prefix(600))")
    let saved = try? String(contentsOf: log, encoding: .utf8)
    expect(saved == output, "expected \(output.utf8.count) bytes, got \(saved?.utf8.count ?? 0): \(saved?.prefix(160) ?? "")")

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
    let before = store.load()!
    expect(before.history.isEmpty && before.goal == ledger.goal && before.steps.count == 3, "refusals keep the active plan")
    let head = git(["rev-parse", "HEAD"])
    let ok = ship()
    expect(ok == .pushed(head) && remote() == head, "a passing test pushes the tested SHA: \(ok)")
    let after = store.load()!, item = after.history.first
    expect(after.items.isEmpty && after.steps.isEmpty && after.decisions.isEmpty && after.nextStepID == "S4",
           "ship clears just this plan and keeps numbering")
    expect(after.history.count == 1 && item?.goal == before.goal && item?.doneWhen == before.items[0].doneWhen
           && item?.decisions == before.decisions && item?.shipped == head && item.map { (before.updated...after.updated).contains($0.date) } == true,
           "ship archives the goal, criteria, decisions, date and tested SHA")
    expect(item?.steps.map(\.id) == ["S1", "S2", "S3"] && item?.steps.map(\.title) == ["Done", "Dropped", "Review"]
           && item?.steps.map(\.state) == [.done, .dropped, .done], "done and dropped steps remain in history")
    expect(item?.steps.first { $0.id == "S2" }?.tree == retained && FileManager.default.fileExists(atPath: retained.path),
           "an unmerged dropped branch and its work tree remain findable")
    let markdown = try! String(contentsOf: store.markdownURL, encoding: .utf8)
    expect(markdown.contains("## History") && markdown.contains("Ship it") && markdown.contains(String(head.prefix(9))), "ledger.md summarizes history")
    expect(!CoordinatorDock.showsPlan(after, saveFailed: false), "history alone leaves the dock hidden")
    let events = after.events.filter { $0.kind == .gate }
    expect(events.count == 8 && events.last?.text.contains(head) == true && events.dropLast().allSatisfy { $0.text.hasPrefix("not shipped") },
           "every gate result is recorded: \(events.map(\.text))")
    expect(gates == 8, "the coordinator is woken after every gate: \(gates)")
    try! store.update { $0.record(LedgerDecision(by: "coordinator", what: "note", why: "between goals")) }
    let next = try! store.update { l in
        let id = l.addItem(goal: "Next")
        let step = LedgerStep(id: l.nextStepID, item: id, title: "Next task", brief: "b", scope: ["d"])
        l.steps.append(step)
        l.record(LedgerDecision(item: id, by: "user", what: "goal: Next, add S4", why: "new work"))
    }
    let records = try! String(contentsOf: store.archiveURL, encoding: .utf8)
    expect(next.steps.map(\.id) == ["S4"] && next.decisions.map(\.why) == ["new work"] && records.contains("between goals"),
           "a fresh plan continues the numbers and leaves earlier notes in JSONL")
    do {
        try store.update { $0.steps.append(LedgerStep(id: "S5", title: "Orphan", brief: "b", scope: [])) }
        expect(false, "a step with a stale owner must be rejected before writing")
    } catch {}
    expect(store.load()?.steps == next.steps, "an invalid edit never corrupts the saved ledger")
    expect(after.anyStep("S1") == .done && after.anyStep("S2") == .dropped && after.anyStep("unknown") == nil,
           "archived agents keep their final state")
    try! store.update { l in
        try l.move("S4", to: .running)
        let other = l.addItem(goal: "Independent")
        l.steps.append(LedgerStep(id: l.nextStepID, item: other, title: "Other", brief: "b", scope: ["e"]))
        try l.move("S5", to: .dropped)
        l.record(LedgerDecision(item: other, by: "user", what: "drop S5", why: "not needed"))
    }
    let pair = store.load()!   // compare persisted dates on both sides (ISO 8601 drops fractional seconds)
    func shipItem(_ id: String) -> CoordinatorShip.Result {
        CoordinatorShip.ship(item: id, project: project, store: store, room: ledger.room, fullAuto: true)
    }
    expect(refused(shipItem("W2"), "S4 is running"), "the item's own running step blocks ship")
    expect(shipItem("W3") == .pushed(head), "another item can ship while W2 runs")
    let remaining = store.load()!
    expect(remaining.items == [pair.items[0]] && remaining.steps == [pair.steps[0]] && remaining.decisions == [pair.decisions[0]]
           && remaining.history.last?.id == "W3" && remaining.history.last?.state == .shipped
           && remaining.history.last?.decisions == [pair.decisions[1]] && remaining.anyStep("S4") == .running
           && remaining.anyStep("S5") == .dropped && remaining.nextStepID == "S6", "only W3 and its decisions moved to history")
    try! store.update { l in
        try l.move("S4", to: .review); try l.move("S4", to: .done)
        let id = l.addItem(goal: "Ready too")
        l.steps.append(LedgerStep(id: l.nextStepID, item: id, title: "Ready", brief: "b", scope: ["f"]))
        try l.move("S6", to: .dropped)
    }
    expect(shipItem("W2") == .pushed(head) && shipItem("W4") == .pushed(head)
           && store.load()?.history.compactMap(\.id) == ["W1", "W3", "W2", "W4"] && store.load()?.items.isEmpty == true,
           "two ready items ship in sequence at the same HEAD without reusing an id")
    testCoordinatorSafety()
    testCoordinatorDuringShip()

}

// Stage 5: each step in its own work tree, steps with overlapping scopes one after another, strict merges.

// SubWork.merge(strict:) refuses a step that changed files outside its scope before merging anything; without strict (the
// sub-rooms) the same merge goes through with the files reported. The scope overlap rule errs on the side of overlap.
func testCoordinatorStrictMerge() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let overlaps: [(String, String, Bool)] = [
        ("app/A/", "app/A/x.swift", true), ("app/A", "app/A/x.swift", true), ("app/A/", "app/AB/x.swift", false), ("./README.md", "README.md", true),
        ("app/A/", "app/B/", false), ("docs/", "app/", false), ("app/*.swift", "app/A/", true), ("app/*.swift", "docs/a.md", false),
        ("*.md", "docs/a.md", true), ("*.md", "app/", true), ("app/a*", "app/b.swift", false), ("", "app/", false),
    ]
    var differ: [String] = []
    for (a, b, want) in overlaps where Scope.overlaps([a], [b]) != want || Scope.overlaps([b], [a]) != want { differ.append("\(a) ~ \(b)") }
    expect(differ.isEmpty, "the scope overlap table: \(differ)")
    expect(!Scope.overlaps([], ["app/"]), "an empty scope overlaps nothing")
    let pair = Scope.firstOverlap(["tools/tests/"], ["docs/a.md", "tools/tests/coordinator.swift"])
    expect(pair?.0 == "tools/tests/" && pair?.1 == "tools/tests/coordinator.swift", "firstOverlap names the pair: \(String(describing: pair))")
    expect(Scope.firstOverlap(["tools/tests/a.swift", "docs/"], ["tools/tests/b.swift", "app/"]) == nil, "disjoint scopes have no pair")

    // A coordinator agent's commit: files outside a running step's scope are named (merge will refuse them); a main step's never.
    var steps = Ledger(project: "p", room: UUID())
    steps.steps = [LedgerStep(id: "S4", title: "t", brief: "b", scope: ["tools/tests/coordinator.swift", "app/A/"])]
    try! steps.move("S4", to: .running)
    let running = steps.steps[0]
    let committed = ["tools/tests/coordinator.swift", "app/A/x.swift", "tools/tests/mode2.swift", "README.md"]
    expect(GitLink.outsideScope(committed, step: running) == ["tools/tests/mode2.swift", "README.md"], "outside files of a running step")
    expect(GitLink.outsideScope(committed, step: LedgerStep(id: "S5", title: "t", brief: "b", scope: Ledger.mainScope, main: true)).isEmpty
           && GitLink.outsideScope(committed, step: nil).isEmpty, "a main step or no step: no warning")
    let warning = GitLink.scopeWarning(["tools/tests/mode2.swift", "README.md"]) ?? ""
    expect(warning.contains("tools/tests/mode2.swift, README.md outside this step's scope: merge will refuse them. Ask for them with request_scope, or revert them and list them under outside: in your report.")
           && GitLink.scopeWarning([]) == nil, "the commit warning: \(warning)")

    let base = coordinatorFolder("strict")
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? root).path) }
    _ = git(["init", "-q", "--bare", origin.path], at: base); _ = git(["init", "-q", "-b", "main", root.path], at: base)
    _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"]); _ = git(["remote", "add", "origin", origin.path])
    try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "."]); _ = git(["commit", "-q", "-m", "Initial"]); _ = git(["push", "-q", "-u", "origin", "main"])
    let project = try! ProjectProcess.inspect(root.path)
    let tree = try! SubWork.create(project, split: "co-strict-s1", n: 1)
    let at = URL(fileURLWithPath: tree.path)
    try! FileManager.default.createDirectory(at: at.appendingPathComponent("app/A"), withIntermediateDirectories: true)
    try! "a\n".write(to: at.appendingPathComponent("app/A/x.swift"), atomically: true, encoding: .utf8)
    try! "changed\n".write(to: at.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "."], at: at); _ = git(["commit", "-q", "-m", "A and README"], at: at)
    let sha = git(["rev-parse", "HEAD"], at: at), head = git(["rev-parse", "HEAD"])
    do {
        _ = try SubWork.merge(project, tree, sha: sha, owned: ["app/A/"], reported: true, strict: true)
        expect(false, "a strict merge with a file outside the scope throws")
    } catch { expect(error.localizedDescription.contains("README.md"), "it names the file outside: \(error.localizedDescription)") }
    expect(git(["rev-parse", "HEAD"]) == head && git(["status", "--porcelain"]).isEmpty && !SubWork.halfMerged(project), "nothing was merged and main is untouched")
    let loose = try! SubWork.merge(project, tree, sha: sha, owned: ["app/A/"], reported: true)
    expect(loose.merged != nil && loose.outside == ["README.md"], "without strict the merge goes on and only reports it: \(loose)")

    // Main moved a file out of the scope after the tree started; the step's edit of it would follow the rename out of the scope.
    let moved = try! SubWork.create(project, split: "co-strict-s2", n: 1)
    let mt = URL(fileURLWithPath: moved.path)
    try! (1...30).map { "line \($0)" }.joined(separator: "\n").write(to: mt.appendingPathComponent("app/A/x.swift"), atomically: true, encoding: .utf8)
    _ = git(["add", "."], at: mt); _ = git(["commit", "-q", "-m", "edit x"], at: mt)
    try! FileManager.default.createDirectory(at: root.appendingPathComponent("other"), withIntermediateDirectories: true)
    _ = git(["mv", "app/A/x.swift", "other/x.swift"]); _ = git(["commit", "-q", "-m", "move x out"])
    let beforeMove = git(["rev-parse", "HEAD"])
    do {
        _ = try SubWork.merge(project, moved, sha: git(["rev-parse", "HEAD"], at: mt), owned: ["app/A/"], reported: true, strict: true)
        expect(false, "a strict merge that would change a renamed file outside the scope throws")
    } catch { expect(error.localizedDescription.contains("other/x.swift"), "it names where the change would land: \(error.localizedDescription)") }
    expect(git(["rev-parse", "HEAD"]) == beforeMove && git(["status", "--porcelain"]).isEmpty, "nothing was merged")

    // The coordinator's merge tool is strict: a step in review with a file outside its scope stays in review.
    let f = CoordinatorFixture("strict-tool")
    var step = LedgerStep(id: "S1", title: "A", brief: "b", scope: ["app/A/"])
    let stepTree = try! SubWork.create(f.project, split: "co-tool-s1", n: 1)
    let st = URL(fileURLWithPath: stepTree.path)
    try! "outside\n".write(to: st.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."], at: st); _ = f.git(["commit", "-q", "-m", "outside"], at: st)
    step.tree = stepTree; step.base = stepTree.base; step.commit = f.git(["rev-parse", "HEAD"], at: st)
    try! f.store.update { l in l.addItem(goal: "Strict"); l.steps = [step]; try l.move("S1", to: .running); try l.move("S1", to: .review) }
    _ = f.openTurn(CoordinatorBrief.wakeMark + " report S1")
    let refused = f.call("merge", ["step": "S1"])
    expect(coordinatorFailed(refused) && coordinatorText(refused).contains("outside"), "merge refuses a step outside its scope: \(coordinatorText(refused))")
    expect(coordinatorFailed(f.call("plan_update", ["item": "W1", "edit": [["id": "S1", "state": "done"]], "why": "x"])), "nor can it be marked done another way")
    let report = coordinatorText(f.call("read_report", ["step": "S1"]))
    expect(report.contains("WARNING: files changed outside the scope: README.md") && report.contains(stepTree.branch), "read_report warns and names its work tree: \(report)")
    expect(f.store.load()?.step("S1")?.state == .review && f.git(["rev-parse", "HEAD"]) == f.git(["rev-parse", "refs/remotes/origin/main"]), "S1 stays in review, main unchanged")
    f.closeTurn()
}

// Steps whose scopes overlap a running or unmerged step are refused; a separate scope runs beside it; at most
// Ledger.mostRunning run at once. A merge that conflicts with main records the files, and handing it out again puts main
// into its work tree for the agent to resolve.
func testCoordinatorScopeOverlap() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    var crowded = Ledger(project: "p", room: UUID())
    crowded.steps = (1...(Ledger.mostRunning + 1)).map { LedgerStep(id: "S\($0)", title: "t", brief: "b", scope: ["m\($0)/"]) }
    for n in 1...Ledger.mostRunning { try! crowded.move("S\(n)", to: .running) }
    expect(CoordinatorLink.refusal("S\(Ledger.mostRunning + 1)", in: crowded)?.contains("at most \(Ledger.mostRunning)") == true, "at most \(Ledger.mostRunning) run at once")

    let f = CoordinatorFixture("overlap")
    // No wakes here: this test drives the coordinator's tools on one open turn itself (the agents' ends are not settled).
    let savedFinished = CoordinatorCenter.shared.onFinished
    CoordinatorCenter.shared.onFinished = { _ in }
    defer { CoordinatorCenter.shared.onFinished = savedFinished }
    let release = DispatchSemaphore(value: 0)
    var conflictPrompt = ""
    f.chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        guard prompt.contains("[Coordinator's agent]") else { return .success("ok") }
        if prompt.contains("Step S1:") { _ = release.wait(timeout: .now() + 60) }   // S1 keeps running while the others are handed out
        if prompt.contains("conflict markers") { conflictPrompt = prompt }
        return .success("[report]\nstatus: blocked\n[/report]")
    }
    _ = f.openTurn("Three steps")
    _ = f.call("plan_update", ["new_item": ["goal": "Code", "done_when": ["works"]], "why": "user",
                               "add": [["title": "A", "brief": "b", "scope": ["app/A/"]]]])
    _ = f.call("plan_update", ["new_item": ["goal": "Docs", "done_when": ["published"]], "why": "user",
                               "add": [["title": "A file", "brief": "b", "scope": ["app/A/x.swift"]]]])
    _ = f.call("plan_update", ["item": "W2", "why": "more docs", "add": [["title": "Docs", "brief": "b", "scope": ["docs/"]]]])
    let both = f.store.load()!
    let brief = CoordinatorBrief.prompt(both, ledgerFile: "ledger")
    expect(both.steps.map(\.item) == ["W1", "W2", "W2"] && both.items.map(\.goal) == ["Code", "Docs"]
           && brief.contains("W1 (active) Goal: Code") && brief.contains("W2 (active) Goal: Docs")
           && brief.contains("Done when 1: published") && CoordinatorBrief.agent(both.steps[2], ledger: both).contains("Goal of W2: Docs"),
           "the coordinator sees both goals and the agent gets its own")
    expect(coordinatorFailed(f.call("plan_update", ["item": "W2", "edit": [["id": "S1", "title": "wrong"]], "why": "bad"]))
           && coordinatorFailed(f.call("plan_update", ["item": "W1", "drop": ["S1", "S3"], "why": "bad"]))
           && coordinatorFailed(f.call("plan_update", ["goal": "wrong", "why": "missing id"]))
           && f.store.load() == both, "cross-item edits and drops fail atomically")
    expect(!coordinatorFailed(f.call("dispatch", ["step": "S1"])), "S1 is handed out")
    expect(coordinatorFailed(f.call("ship", ["item": "W1"])) && !CoordinatorShip.running(f.project.groupKey), "running item cannot ship")
    let s2 = f.call("dispatch", ["step": "S2"])
    expect(coordinatorFailed(s2) && coordinatorText(s2).contains("S2's app/A/x.swift is inside S1's app/A/ (S1 running)")
           && coordinatorText(s2).contains("file-level scopes"), "S2 overlaps the running S1, and the refusal names both paths: \(coordinatorText(s2))")
    expect(brief.contains("Never give a shared folder such as tools/tests/ or docs/ as a scope: list only the files the step will touch")
           && brief.contains("tools/tests/title_center.swift"), "the rules ask for file-level scopes in shared folders")
    let s3 = f.call("dispatch", ["step": "S3"])
    expect(!coordinatorFailed(s3), "S3's scope is apart: it runs beside S1: \(coordinatorText(s3))")
    var ledger = f.store.load()!
    let t1 = ledger.step("S1")?.tree, t3 = ledger.step("S3")?.tree
    expect(ledger.steps.filter { $0.state == .running }.count == 2 && t1 != nil && t3 != nil && t1?.path != t3?.path && t1?.branch != t3?.branch,
           "two steps run at once, each in its own work tree: \(String(describing: t1)) \(String(describing: t3))")
    expect(f.chat.conversation(ledger.step("S1")!.room!).workspace?.project?.root == t1?.path, "the agent chat works in its step's tree")
    expect(f.chat.conversation(ledger.step("S1")!.room!).workspace?.roots.contains { $0.path == f.project.root && $0.writable != true } == true
           && f.chat.soloBinding(ledger.step("S1")!.room!).roots.contains { $0.path == f.project.root && $0.writable != true }, "the main repository is read only for it, also in its turn")
    release.signal()
    expect(coordinatorSpin(60) { f.chat.runningRooms.isEmpty }, "both agent chats ended")
    f.closeTurn()

    var wrong = f.store.load()!.step("S1")!
    wrong.tree?.path = f.root.path
    do {
        _ = try CoordinatorLink.workTree(wrong, ledger: ledger, project: f.project)
        expect(false, "never use main as a writable agent tree")
    } catch {}
    // A merge that conflicts with main: the files are recorded, nothing merged; dispatched again, main goes into its tree.
    let tree = f.store.load()!.step("S3")!.tree!
    let at = URL(fileURLWithPath: tree.path)
    try! FileManager.default.createDirectory(at: at.appendingPathComponent("docs"), withIntermediateDirectories: true)
    try! "mine\n".write(to: at.appendingPathComponent("docs/a.md"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."], at: at); _ = f.git(["commit", "-q", "-m", "S3 docs"], at: at)
    try! FileManager.default.createDirectory(at: f.root.appendingPathComponent("docs"), withIntermediateDirectories: true)
    try! "theirs\n".write(to: f.root.appendingPathComponent("docs/a.md"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-q", "-m", "main docs"])
    try! f.store.update { l in
        try l.move("S3", to: .planned); try l.move("S3", to: .running); try l.move("S3", to: .review)
        l.steps[2].commit = f.git(["rev-parse", "HEAD"], at: at)
    }
    _ = f.openTurn(CoordinatorBrief.wakeMark + " report S3")
    let mainHead = f.git(["rev-parse", "HEAD"])
    let conflicted = f.call("merge", ["step": "S3"])
    ledger = f.store.load()!
    expect(coordinatorText(conflicted).contains("conflicts") && ledger.step("S3")?.conflicts == ["docs/a.md"] && f.git(["rev-parse", "HEAD"]) == mainHead,
           "a conflicting merge records the files and merges nothing: \(coordinatorText(conflicted))")
    expect(!coordinatorFailed(f.call("plan_update", ["item": "W2", "edit": [["id": "S3", "state": "planned"]], "why": "resolve the conflict"])), "S3 is planned again")
    expect(!coordinatorFailed(f.call("dispatch", ["step": "S3"])), "S3 is handed out again")
    expect(coordinatorSpin(60) { !conflictPrompt.isEmpty && f.chat.runningRooms.isEmpty }, "conflict agent finished")
    expect(conflictPrompt.contains("docs/a.md") && SubWork.halfMerged(try! ProjectProcess.inspect(tree.path)),
           "main went into S3's tree with the conflict left for its agent: \(conflictPrompt.suffix(300))")
    expect(f.store.load()?.step("S3")?.tree == tree && f.store.load()?.step("S3")?.base == mainHead, "it kept its work tree; its work starts at the main it takes in")
    // The resolving agent stopped before it committed: the next try goes on with the merge left open (no second resync).
    try! f.store.update { try $0.move("S3", to: .failed) }
    conflictPrompt = ""
    let again = f.call("dispatch", ["step": "S3"])
    expect(!coordinatorFailed(again), "a half-done merge of main in its tree does not block the next try: \(coordinatorText(again))")
    expect(coordinatorSpin(60) { !conflictPrompt.isEmpty && f.chat.runningRooms.isEmpty }, "conflict agent finished")
    expect(conflictPrompt.contains("docs/a.md") && f.store.load()?.step("S3")?.base == mainHead, "the agent is told the same conflict again")
    f.closeTurn()
    testCoordinatorSharedFiles()
    testCoordinatorRequestScope()
}

// request_scope (docs/COORDINATOR.md "Widening a scope mid-work"): a running step's agent widens its scope at once when no
// other running step's scope overlaps (a shared file does not count); broad paths and a fourth widening are refused; a main
// step's agent has no such tool; merge's strict check accepts a file it added.
func testCoordinatorRequestScope() {
    let f = CoordinatorFixture("request-scope")
    try! FileManager.default.createDirectory(at: f.root.appendingPathComponent("tools"), withIntermediateDirectories: true)
    try! "CHANGELOG.md\n".write(to: f.root.appendingPathComponent(Scope.sharedList), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-q", "-m", "Shared list"])
    let tree = try! SubWork.create(f.project, split: "co-scope-s1", n: 1)
    let run = UUID(), mainRun = UUID()
    var s1 = LedgerStep(id: "S1", title: "A", brief: "b", scope: ["app/A/x.swift"]); s1.tree = tree; s1.base = tree.base; s1.run = run
    try! f.store.update { l in
        l.addItem(goal: "A"); l.addItem(goal: "B")
        l.steps = [s1, LedgerStep(id: "S2", item: "W2", title: "B", brief: "b", scope: ["app/B/y.swift", "CHANGELOG.md"]),
                   LedgerStep(id: "S3", title: "Main", brief: "b", scope: [], main: true)]
        try l.move("S1", to: .running); try l.move("S2", to: .running)
    }
    let agent = ProjectRun(room: UUID(), binding: try! ProjectProcess.inspect(tree.path), token: DebateCancellation(), fullAuto: true)
    agent.coordinatorRun = run
    ProjectWork.register(agent); agent.nextAttempt()
    CoordinatorCenter.shared.register(run: run, room: agent.room, step: "S1", project: f.project.groupKey)
    defer { ProjectWork.finish(agent); CoordinatorCenter.shared.cancel(room: agent.room, run: run) }
    let context = ToolContext(room: agent.room, roots: [WorkspaceRoot(path: tree.path, directory: true, writable: true)], projectRun: agent.id, projectGeneration: agent.generation)
    func ask(_ paths: [String], _ why: String = "needs it") -> [String: Any] { GitLink.shared.call("request_scope", ["paths": paths, "why": why], context: context) }
    func step() -> LedgerStep { f.store.load()!.step("S1")! }
    expect(GitLink.shared.tools(context: context).contains { $0["name"] as? String == "request_scope" }, "a coordinator's agent in its own work tree is offered request_scope")

    let allowed = ask(["app/A/z.swift"], "the parser needs a helper")
    let ledger = f.store.load()!
    expect(!coordinatorFailed(allowed) && coordinatorText(allowed).contains("Scope now: app/A/x.swift, app/A/z.swift"), "a file no other step has is allowed: \(coordinatorText(allowed))")
    expect(step().scope == ["app/A/x.swift", "app/A/z.swift"] && step().scopeRequests == 1, "the scope is widened in the ledger: \(step().scope)")
    expect(ledger.events.last?.kind == .dispatch && ledger.events.last?.text == "S1 scope widened: app/A/z.swift — the parser needs a helper" && ledger.events.last?.seen == false
           && ledger.decisions.last?.what == "widen S1 scope: app/A/z.swift", "an event and a decision are recorded: \(String(describing: ledger.events.last))")
    expect(CoordinatorBrief.prompt(ledger, ledgerFile: "x").contains("- dispatch W1 S1: S1 scope widened: app/A/z.swift"), "the coordinator sees it under New events")

    let overlap = ask(["app/B/y.swift"]), folder = ask(["app/B/"])
    expect(coordinatorFailed(overlap) && coordinatorText(overlap).contains("app/B/y.swift is also in S2's app/B/y.swift (W2 S2 running)") && coordinatorText(overlap).contains("outside:"),
           "a path in another running step's scope is refused with the pair: \(coordinatorText(overlap))")
    expect(coordinatorFailed(folder) && coordinatorText(folder).contains("app/B/ contains S2's app/B/y.swift"), "and a folder around it: \(coordinatorText(folder))")
    expect(!coordinatorFailed(ask(["CHANGELOG.md"])), "an overlap only on a shared file is allowed")
    let broad = ["**", ".git/x", "*", "", ".", "/", "./", "app/**/x.swift", "*.md", ".*", ".g*", "\n", "docs/a\tb.md", "../x.md", "/etc/hosts", "app/.git/config"].filter { !coordinatorFailed(ask([$0])) }
    expect(broad.isEmpty, "broad paths, Git's own and paths leaving the project are refused: \(broad)")
    expect(coordinatorText(ask(["./app/A/z.swift"])).contains("Already in your scope") && step().scopeRequests == 2, "a path already in the scope changes nothing and does not count")
    expect(!coordinatorFailed(ask(["docs/a.md"])), "the third widening is allowed")
    let fourth = ask(["docs/b.md"])
    expect(coordinatorFailed(fourth) && coordinatorText(fourth).contains("3 times already") && step().scope == ["app/A/x.swift", "app/A/z.swift", "CHANGELOG.md", "docs/a.md"],
           "the fourth is refused and nothing else joined: \(coordinatorText(fourth)) \(step().scope)")

    // A main step's agent: its scope is already everything, so no tool, and calling it by name is refused.
    let mainAgent = ProjectRun(room: UUID(), binding: f.project, token: DebateCancellation(), fullAuto: true)
    mainAgent.coordinatorRun = mainRun
    ProjectWork.register(mainAgent); mainAgent.nextAttempt()
    CoordinatorCenter.shared.register(run: mainRun, room: mainAgent.room, step: "S3", project: f.project.groupKey)
    let mainContext = ToolContext(room: mainAgent.room, roots: [WorkspaceRoot(path: f.root.path, directory: true, writable: true)], projectRun: mainAgent.id, projectGeneration: mainAgent.generation)
    let mainNames = GitLink.shared.tools(context: mainContext).compactMap { $0["name"] as? String }
    let mainCall = GitLink.shared.call("request_scope", ["paths": ["docs/c.md"], "why": "x"], context: mainContext)
    expect(!mainNames.contains("request_scope") && mainNames.contains("git_commit") && coordinatorFailed(mainCall), "a main step's agent has no request_scope: \(mainNames) \(coordinatorText(mainCall))")
    CoordinatorCenter.shared.cancel(room: mainAgent.room, run: mainRun); ProjectWork.finish(mainAgent)

    // The added files commit without a warning and merge takes them in.
    let at = URL(fileURLWithPath: tree.path)
    for dir in ["app/A", "docs"] { try! FileManager.default.createDirectory(at: at.appendingPathComponent(dir), withIntermediateDirectories: true) }
    for file in ["app/A/x.swift", "app/A/z.swift", "docs/a.md"] { try! "\(file)\n".write(to: at.appendingPathComponent(file), atomically: true, encoding: .utf8) }
    let commit = GitLink.shared.call("git_commit", ["paths": ["app/A/x.swift", "app/A/z.swift", "docs/a.md"], "message": "S1"], context: context)
    expect(!coordinatorFailed(commit) && !coordinatorText(commit).contains("WARNING"), "no scope warning for widened files: \(coordinatorText(commit))")
    let sha = f.git(["rev-parse", "HEAD"], at: at)
    try! f.store.update { l in
        if let i = l.steps.firstIndex(where: { $0.id == "S1" }) { l.steps[i].commit = sha }
        try l.move("S1", to: .review)
    }
    _ = f.openTurn(CoordinatorBrief.wakeMark + " report S1")
    let merged = f.call("merge", ["step": "S1"])
    expect(!coordinatorFailed(merged) && step().state == .done && FileManager.default.fileExists(atPath: f.root.appendingPathComponent("app/A/z.swift").path),
           "merge accepts a file added by request_scope: \(coordinatorText(merged))")
    f.closeTurn()
}

// Shared files (tools/coordinator_shared.txt in the main work tree): the same listed file on both sides is no overlap; a
// folder or glob around it, or the same unlisted file, still is. Folder and glob lines are ignored and named.
func testCoordinatorSharedFiles() {
    let shared: Set<String> = ["CHANGELOG.md", "docs/USAGE.md"]
    func overlaps(_ a: [String], _ b: [String]) -> Bool { Scope.firstOverlap(a, b, shared: shared) != nil }
    expect(!overlaps(["CHANGELOG.md", "app/A/x.swift"], ["./CHANGELOG.md", "app/B/y.swift"])
           && overlaps(["docs/"], ["docs/USAGE.md"]) && overlaps(["docs/USAGE.md"], ["*.md"])
           && overlaps(["README.md"], ["README.md"]) && Scope.overlaps(["CHANGELOG.md"], ["CHANGELOG.md"]),
           "only the same listed file is shared; a folder or glob around it and an unlisted file overlap")
    let pair = Scope.firstOverlap(["CHANGELOG.md", "app/A/"], ["CHANGELOG.md", "app/A/x.swift"], shared: shared)
    expect(pair?.0 == "app/A/" && pair?.1 == "app/A/x.swift", "the refusal names the pair past the shared file: \(String(describing: pair))")

    let folder = coordinatorFolder("shared-list")
    expect(Scope.shared(root: folder.path).files.isEmpty && Scope.shared(root: folder.path).ignored.isEmpty, "no list: nothing shared")
    try! FileManager.default.createDirectory(at: folder.appendingPathComponent("tools/tests"), withIntermediateDirectories: true)
    try! "# shared\nCHANGELOG.md  # notes\n./docs/USAGE.md\n\ndocs/\n*.md\ntools/tests\n../x.md\n./\n".write(to: folder.appendingPathComponent(Scope.sharedList), atomically: true, encoding: .utf8)
    let list = Scope.shared(root: folder.path)
    expect(list.files == shared && list.ignored == ["docs/", "*.md", "tools/tests", "../x.md", "./"], "exact files only; folders and globs are ignored: \(list)")

    var ledger = Ledger(project: "p", room: UUID())
    ledger.steps = [LedgerStep(id: "S1", title: "t", brief: "b", scope: ["app/A/", "README.md"]), LedgerStep(id: "S2", title: "t", brief: "b", scope: ["app/B/", "README.md"])]
    try! ledger.move("S1", to: .running)
    expect(CoordinatorLink.refusal("S2", in: ledger, shared: shared)?.contains("S2's README.md is also in S1's README.md") == true
           && CoordinatorLink.refusal("S2", in: ledger, shared: ["README.md"]) == nil, "the same file overlaps unless it is listed")

    // Through dispatch: two steps that share only the listed CHANGELOG.md run at the same time; a folder line is named.
    let f = CoordinatorFixture("shared")
    let savedFinished = CoordinatorCenter.shared.onFinished
    CoordinatorCenter.shared.onFinished = { _ in }
    defer { CoordinatorCenter.shared.onFinished = savedFinished }
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("[report]\nstatus: blocked\n[/report]") }
    try! FileManager.default.createDirectory(at: f.root.appendingPathComponent("tools"), withIntermediateDirectories: true)
    try! "CHANGELOG.md\ndocs/\n".write(to: f.root.appendingPathComponent(Scope.sharedList), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-q", "-m", "Shared list"])
    _ = f.openTurn("Two steps")
    _ = f.call("plan_update", ["new_item": ["goal": "Both", "done_when": ["works"]], "why": "user",
                               "add": [["title": "A", "brief": "b", "scope": ["app/A/x.swift", "CHANGELOG.md"]],
                                       ["title": "B", "brief": "b", "scope": ["app/B/y.swift", "CHANGELOG.md"]],
                                       ["title": "C", "brief": "b", "scope": ["docs/"]]]])
    let s1 = f.call("dispatch", ["step": "S1"]), s2 = f.call("dispatch", ["step": "S2"])
    expect(!coordinatorFailed(s1) && !coordinatorFailed(s2) && coordinatorText(s2).contains("ignores docs/"),
           "steps overlapping only on a shared file both run, and the folder line is named: \(coordinatorText(s1)) \(coordinatorText(s2))")
    expect(coordinatorSpin(60) { f.chat.runningRooms.isEmpty }, "both agent chats ended")
    try! FileManager.default.removeItem(at: f.root.appendingPathComponent(Scope.sharedList))
    try! f.store.update { l in l.steps[2].scope = ["CHANGELOG.md"] }
    let s3 = f.call("dispatch", ["step": "S3"])
    expect(coordinatorFailed(s3) && coordinatorText(s3).contains("S3's CHANGELOG.md is also in S1's CHANGELOG.md"),
           "without the list the same file overlaps as before: \(coordinatorText(s3))")
    f.closeTurn()
}

// Three steps in separate modules with fake AIs: the agents run at the same time in their own work trees, the coordinator
// merges each one in turn, ships the tested SHA and the merged work trees go.
func testCoordinatorParallel() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    if ProcessInfo.processInfo.environment["AI_ILLUMINATI_COORDINATOR_SAMPLES"] == "1" { coordinatorSamples() }
    let f = CoordinatorFixture("parallel")
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    try! #"{"version":1,"commands":{"test":{"executable":"/usr/bin/true","args":[]}}}"#.write(to: f.root.appendingPathComponent(".ai-illuminati.json"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-q", "-m", "Test command"]); _ = f.git(["push", "-q", "origin", "main"])
    let lock = NSLock()
    var active = 0, most = 0, roots = Set<String>(), notes: [String] = [], merges: [String] = []
    func note(_ text: String) { lock.lock(); notes.append(text); lock.unlock() }
    let modules = ["S1": "app/A", "S2": "app/B", "S3": "docs", "S4": "tmp"]
    f.chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        if prompt.contains("[Coordinator's agent]") {
            guard let id = modules.keys.first(where: { prompt.contains("Step \($0):") }), let root = binding.project?.root else { return .failure(.failed("no step")) }
            lock.lock(); active += 1; most = max(most, active); roots.insert(root); lock.unlock()
            // Wait a little for a second agent, so two are seen at once (only while none has been).
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline { lock.lock(); let seen = most; lock.unlock(); if seen >= 2 { break }; Thread.sleep(forTimeInterval: 0.05) }
            if id == "S4" { lock.lock(); active -= 1; lock.unlock(); return .success("[report]\nstatus: blocked\nunsure: nothing to do\n[/report]") }
            let agent = DispatchQueue.main.sync { f.chat.conversations.first { $0.coordinatorAgent?.step == id }?.id }
            let context = ToolContext(room: agent ?? UUID(), roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
            let folder = URL(fileURLWithPath: root).appendingPathComponent(modules[id]!)
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try! "\(id)\n".write(to: folder.appendingPathComponent("\(id).txt"), atomically: true, encoding: .utf8)
            let commit = GitLink.shared.call("git_commit", ["paths": ["\(modules[id]!)/\(id).txt"], "message": id], context: context)
            if coordinatorFailed(commit) { note("\(id) commit: \(coordinatorText(commit))") }
            lock.lock(); active -= 1; lock.unlock()
            return .success("Done.\n[report]\nstatus: done\ncommit: x\nchanged: \(modules[id]!)/\(id).txt\n[/report]")
        }
        guard prompt.contains("[Project coordinator]") else { return .success("ok") }
        let context = f.context()
        func call(_ name: String, _ args: [String: Any]) -> [String: Any] { CoordinatorLink.shared.call(name, args, context: context) }
        var ledger = f.store.load()!
        if !ledger.history.isEmpty { return .success("Shipped.") }
        if ledger.steps.isEmpty {
            _ = call("plan_update", ["new_item": ["goal": "Three modules", "done_when": ["verified"]], "why": "the user asked",
                                     "add": ["S1", "S2", "S3", "S4"].map { ["title": $0, "brief": "Add \($0).txt", "scope": [modules[$0]! + "/"]] }])
            ledger = f.store.load()!
        }
        for step in ledger.steps where step.state == .failed { _ = call("plan_update", ["item": "W1", "drop": [step.id], "why": "blocked"]) }
        for step in ledger.steps where step.state == .review {
            let merged = call("merge", ["step": step.id])
            if coordinatorFailed(merged) { note("merge \(step.id): \(coordinatorText(merged))") } else { lock.lock(); merges.append(step.id); lock.unlock() }
        }
        for step in f.store.load()!.steps where step.state == .planned { _ = call("dispatch", ["step": step.id]) }   // as many as places allow
        ledger = f.store.load()!
        if ledger.steps.allSatisfy({ $0.state == .done || $0.state == .dropped }) && !ledger.events.contains(where: { $0.kind == .gate && $0.text.hasPrefix("ship") }) {
            let shipped = call("ship", ["item": "W1"])
            if coordinatorFailed(shipped) { note("ship: \(coordinatorText(shipped))") }
        }
        return .success("ok")
    }
    expect(f.chat.startTurn(room: f.room, question: "Add the three modules") == nil, "the user's message starts the coordinator")
    let shipped = coordinatorSpin(240) {
        f.store.load()!.events.contains { $0.kind == .gate && $0.text.hasPrefix("shipped") && $0.seen } && f.chat.runningRooms.isEmpty
    }
    let ledger = f.store.load()!
    expect(shipped, "the plan ships: \(ledger.steps.map { "\($0.id) \($0.state)" }) events \(ledger.events.suffix(6).map(\.text)) notes \(notes)")
    expect(notes.isEmpty, "every tool did what was asked: \(notes)")
    expect(most >= 2, "two agents ran at the same time: \(most)")
    expect(roots.count == 4 && !roots.contains(f.project.root), "each agent had its own work tree: \(roots)")
    expect(Set(merges) == ["S1", "S2", "S3"] && merges.count == 3, "each step was merged once: \(merges)")
    let head = f.git(["rev-parse", "HEAD"])
    expect(f.git(["rev-parse", "refs/heads/main"], at: f.origin) == head, "the tested HEAD was pushed")
    expect(f.chat.conversation(f.room).turns.last?.inputRequest == nil, "the ship result wake does not ask for input on an archived plan")
    let archived = ledger.history.last?.steps ?? []
    expect(ledger.steps.isEmpty && archived.count == 4 && archived.last?.state == .dropped && archived.last?.id == "S4"
           && archived.dropLast().allSatisfy { s in s.merged != nil && f.git(["merge-base", "--is-ancestor", s.commit ?? "x", head]) == "" },
           "every merged step's commit is in the pushed main; the blocked one was dropped")
    expect(["app/A/S1.txt", "app/B/S2.txt", "docs/S3.txt"].allSatisfy { FileManager.default.fileExists(atPath: f.root.appendingPathComponent($0).path) }, "all three files are in main")
    expect(archived.allSatisfy { $0.tree == nil } && roots.allSatisfy { !FileManager.default.fileExists(atPath: $0) },
           "the merged and dropped work trees were removed after the push")
    expect(f.git(["branch", "--list", "sub/*"]).isEmpty, "and their branches")
}

// After real use (2026-12-31): someone's work left staged in the main work tree. The coordinator sees it in its brief, hands
// it to a main step (no work tree of its own; nothing else runs beside it), whose agent finishes and commits it on main and runs
// the full test; merge marks it done and ship pushes that SHA without running the same test again. A later commit is tested.
func testCoordinatorMainStep() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let f = CoordinatorFixture("main-step")
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    try! #"{"version":1,"commands":{"test":{"executable":"/usr/bin/true","args":[]}}}"#.write(to: f.root.appendingPathComponent(".ai-illuminati.json"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-q", "-m", "Test command"]); _ = f.git(["push", "-q", "origin", "main"])
    // The unfinished work: one new file staged, one change staged.
    try! "half done\n".write(to: f.root.appendingPathComponent("codex.txt"), atomically: true, encoding: .utf8)
    try! "First\nSecond\n".write(to: f.root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "codex.txt", "README.md"])
    let lock = NSLock()
    var notes: [String] = [], briefs: [String] = [], agentRoots: [String] = [], tested: [String] = []
    func note(_ text: String) { lock.lock(); notes.append(text); lock.unlock() }
    f.chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        if prompt.contains("[Coordinator's agent]") {
            lock.lock(); agentRoots.append(binding.project?.root ?? "none"); lock.unlock()
            if !prompt.contains("Scope (change only these): the whole repository") || !prompt.contains("main work tree") { note("the main step's brief: \(prompt.prefix(600))") }
            guard let root = binding.project?.root else { return .failure(.failed("no project")) }
            if !(try! ProjectProcess.git(["status", "--porcelain"], root: root)).contains("codex.txt") { note("the agent did not see the staged work") }
            let agent = DispatchQueue.main.sync { f.chat.conversations.first { $0.coordinatorAgent?.step == "S1" }?.id }
            let context = ToolContext(room: agent ?? UUID(), roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
            try! "done\n".write(to: URL(fileURLWithPath: root).appendingPathComponent("codex.txt"), atomically: true, encoding: .utf8)
            let commit = GitLink.shared.call("git_commit", ["paths": ["codex.txt", "README.md"], "message": "Finish the staged work"], context: context)
            if coordinatorFailed(commit) { note("main step commit: \(coordinatorText(commit))") }
            let test = GitLink.shared.call("project_run", ["name": "test"], context: context)
            if !coordinatorText(test).hasPrefix("exit=0") { note("the agent's full test: \(coordinatorText(test))") }
            lock.lock(); tested.append(try! ProjectProcess.git(["rev-parse", "HEAD"], root: root)); lock.unlock()
            return .success("Finished.\n[report]\nstatus: done\ncommit: x\nchanged: codex.txt, README.md\ntests: test pass\n[/report]")
        }
        guard prompt.contains("[Project coordinator]") else { return .success("ok") }
        lock.lock(); briefs.append(prompt); lock.unlock()
        let context = f.context()
        func call(_ name: String, _ args: [String: Any]) -> [String: Any] { CoordinatorLink.shared.call(name, args, context: context) }
        let ledger = f.store.load()!
        if !ledger.history.isEmpty { return .success("Shipped.") }
        if ledger.steps.isEmpty {
            let planned = call("plan_update", ["new_item": ["goal": "Finish the stopped work", "done_when": ["verified"]], "why": "the user asked",
                                               "add": [["title": "Finish and commit", "brief": "Finish the staged work and commit it", "main": true],
                                                       ["title": "Docs", "brief": "Add docs/x.md", "scope": ["docs/"]]]])
            if coordinatorFailed(planned) { note("plan_update: \(coordinatorText(planned))") }
            let sent = call("dispatch", ["step": "S1"])
            if coordinatorFailed(sent) { note("dispatch S1: \(coordinatorText(sent))") }
            let beside = call("dispatch", ["step": "S2"])
            if !coordinatorFailed(beside) || !coordinatorText(beside).contains("S1 works in the main work tree and runs alone") { note("a step ran beside the main step: \(coordinatorText(beside))") }
            return .success("S1 handed out.")
        }
        if ledger.step("S1")?.state == .review {
            if ledger.step("S1")?.tree != nil || ledger.step("S1")?.scope != ["*"] { note("wrong main step tree or scope") }
            if !coordinatorFailed(call("plan_update", ["item": "W1", "edit": [["id": "S1", "state": "done"]], "why": "x"])) { note("a main step was marked done without merge") }
            let done = call("merge", ["step": "S1"])
            if coordinatorFailed(done) { note("merge S1: \(coordinatorText(done))") }
            _ = call("plan_update", ["item": "W1", "drop": ["S2"], "why": "not needed"])
            let shipped = call("ship", ["item": "W1"])
            if coordinatorFailed(shipped) { note("ship: \(coordinatorText(shipped))") }
        }
        return .success("ok")
    }
    expect(f.chat.startTurn(room: f.room, question: "Codex stopped half way: check it and finish it") == nil, "the user's message starts the coordinator")
    let shipped = coordinatorSpin(180) { f.store.load()!.events.contains { $0.kind == .gate && $0.text.hasPrefix("shipped") && $0.seen } && f.chat.runningRooms.isEmpty }
    let ledger = f.store.load()!
    expect(shipped, "the main step ships: \(ledger.steps.map { "\($0.id) \($0.state)" }) events \(ledger.events.suffix(6).map(\.text)) notes \(notes)")
    expect(notes.isEmpty, "every tool did what was asked: \(notes)")
    expect(briefs.first?.contains("Main work tree: 2 uncommitted file(s), 2 staged") == true && briefs.first?.contains("main step") == true,
           "the coordinator saw the staged work in its brief: \(briefs.first?.components(separatedBy: "\n").filter { $0.hasPrefix("Main work tree") } ?? [])")
    expect(agentRoots == [f.project.root], "the main step's agent worked in the main work tree: \(agentRoots)")
    let head = f.git(["rev-parse", "HEAD"])
    let main = ledger.history.last?.steps.first
    expect(main?.id == "S1" && main?.state == .done && main?.merged == head && main?.commit == head,
           "the main step is archived with its commit on main: \(String(describing: main))")
    expect(f.git(["status", "--porcelain"]).isEmpty && (try? String(contentsOf: f.root.appendingPathComponent("codex.txt"), encoding: .utf8)) == "done\n", "the staged work was finished and committed")
    expect(f.git(["rev-parse", "refs/heads/main"], at: f.origin) == head && tested == [head], "the SHA the agent tested was pushed")
    expect(ledger.events.last { $0.kind == .gate && $0.text.hasPrefix("shipped") }?.text.contains("not run again") == true, "ship reused the agent's full test on that SHA")

    // A new commit: the earlier pass does not cover it, so ship runs the test.
    _ = f.git(["commit", "-q", "--allow-empty", "-m", "Later"])
    try! f.store.update { _ = $0.addItem(goal: "Later") }
    let later = CoordinatorShip.ship(item: "W2", project: f.project, store: f.store, room: f.room, fullAuto: true)
    expect(later == .pushed(f.git(["rev-parse", "HEAD"])) && f.store.load()!.events.last?.text.contains("not run again") == false,
           "a SHA the test did not pass on is tested before the push: \(later)")
    expect(f.store.load()?.history.map(\.id) == ["W1", "W2"], "the later work ships separately")
}

// Keep the registered test name. Questions used to trigger a reminder, then a needs-you line.
func testCoordinatorNudge() {
    coordinatorLedger(true); defer { coordinatorLedger(false) }
    let f = CoordinatorFixture("nudge")
    let savedGather = CoordinatorScheduler.gatherDelay; CoordinatorScheduler.gatherDelay = 0.05
    defer { CoordinatorScheduler.gatherDelay = savedGather }
    var empty = f.store.load()!
    expect(!CoordinatorDock.showsPlan(empty, saveFailed: false) && CoordinatorDock.showsPlan(empty, saveFailed: true),
           "the empty plan stays hidden unless storage failed")
    empty.pendingOperation = "ship"
    expect(CoordinatorDock.showsPlan(empty, saveFailed: false), "an interrupted operation stays visible")
    empty.pendingOperation = nil; empty.paused = "Stopped"
    expect(CoordinatorDock.showsPlan(empty, saveFailed: false), "a pause stays visible")
    empty.paused = nil; empty.addItem(goal: ""); empty.steps = [LedgerStep(id: "S1", title: "A", brief: "B", scope: ["a"])]
    expect(CoordinatorDock.showsPlan(empty, saveFailed: false), "steps alone show the plan")

    f.chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in
        guard prompt.contains("[Project coordinator]") else { return .success("ok") }
        let question = DispatchQueue.main.sync { f.chat.conversation(f.room).turns.last?.question }
        if question == "Finish the work" {
            let context = f.context()
            _ = CoordinatorLink.shared.tools(context: context)
            _ = CoordinatorLink.shared.call("plan_update", ["new_item": ["goal": "Finish the work", "done_when": ["verified"]], "why": "the user asked"], context: context)
            return .success("Planned.")
        }
        return .success("Here is the status.")
    }
    func send(_ question: String, count: Int) {
        expect(f.chat.startTurn(room: f.room, question: question) == nil, "user turn starts")
        expect(coordinatorSpin(30) { f.chat.runningRooms.isEmpty && f.chat.conversation(f.room).turns.count >= count }, "answer ends")
        coordinatorSpin(0.3) { false }   // allow a queued reminder to run
        let turns = f.chat.conversation(f.room).turns
        expect(turns.count == count && turns.last?.question == question && turns.last?.inputRequest == nil,
               "one answer without a reminder or needs-you: \(turns.map(\.question))")
    }
    send("What is the status?", count: 1)
    let first = f.chat.conversation(f.room).turns.first
    expect(first?.final == "Here is the status." && f.store.load()!.decisions.isEmpty, "a direct answer needs no plan_update")
    expect(first?.routeNote?.hasPrefix("Coordinator") == true, "the coordinator's turn says Coordinator")
    expect(first?.projectLog?.contains { $0.contains("never asked for") } == true, "the record shows no tools were requested")
    send("Finish the work", count: 2)
    let work = f.chat.conversation(f.room).turns.last
    expect(work?.projectLog?.contains { $0.hasPrefix("coordinator tools listed:") && $0.contains("plan_update") && $0.contains("dispatch") } == true
           && work?.projectLog?.contains("plan_update → ok") == true, "the work turn lists its tools and call: \(work?.projectLog ?? [])")
    let plan = f.store.load()!
    expect(plan.goal == "Finish the work" && CoordinatorDock.showsPlan(plan, saveFailed: false), "a goal alone shows the plan")
    send("And the docs?", count: 3)
    expect(f.store.load()!.decisions == plan.decisions, "discussion leaves the current plan alone")

    _ = f.openTurn("Record this")
    for why in ["waiting", "waiting", "second", "third"] {
        expect(!coordinatorFailed(f.call("plan_update", ["why": why])), "why alone can still record a note")
    }
    let noted = f.store.load()!
    expect(noted.decisions.filter { $0.what == "note" }.map(\.why) == ["waiting", "second", "third"], "identical consecutive decisions are skipped")
    expect(CoordinatorDock.recentChanges(noted, item: "W1") == plan.decisions, "notes never displace the last plan changes")
    let cancel = f.call("plan_update", ["item": "W1", "drop_item": true, "why": "cancelled"])
    let cancelled = f.store.load()!
    expect(!coordinatorFailed(cancel) && cancelled.items.isEmpty && cancelled.history.last?.state == .dropped
           && cancelled.history.last?.shipped == nil && !CoordinatorShip.running(f.project.groupKey), "cancel archives without a gate")
    f.closeTurn()
}

// Keep the gate open until another item has created its own branch from the locked main tree.
private func testCoordinatorDuringShip() {
    let f = CoordinatorFixture("during-ship")
    let priorGate = CoordinatorCenter.shared.onGate
    CoordinatorCenter.shared.onGate = nil
    let priorFinished = CoordinatorCenter.shared.onFinished
    CoordinatorCenter.shared.onFinished = nil
    defer { CoordinatorCenter.shared.onGate = priorGate; CoordinatorCenter.shared.onFinished = priorFinished }
    let marker = f.root.deletingLastPathComponent().appendingPathComponent("testing")
    let script = marker.appendingPathExtension("sh")
    try! "touch '\(marker.path)'\nn=0; while [ $n -lt 400 ]; do n=$((n+1)); test -e '\(marker.path)' || break; sleep 0.1; done\n".write(to: script, atomically: true, encoding: .utf8)
    let cmd = #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["\#(script.path)"]}}}"#
    try! cmd.write(to: f.root.appendingPathComponent(".ai-illuminati.json"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-qm", "fixture"])
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("[report]\nstatus: blocked\n[/report]") }
    _ = f.openTurn("Ship, then handle new work")
    try! f.store.update { _ = $0.addItem(goal: "Ready") }
    expect(!coordinatorFailed(f.call("ship", ["item": "W1"])), "start W1 ship")
    expect(coordinatorSpin(20) { FileManager.default.fileExists(atPath: marker.path) }, "gate holds the main tree")
    let plan = f.call("plan_update", ["new_item": ["goal": "Concurrent", "done_when": ["checked"]], "why": "next",
                                      "add": [["title": "Files", "brief": "b", "scope": ["docs/"]],
                                              ["title": "Main", "brief": "b", "main": true]]])
    expect(!coordinatorFailed(plan), "W2 can be planned during W1 ship: \(coordinatorText(plan))")
    expect(coordinatorFailed(f.call("plan_update", ["item": "W1", "goal": "Changed", "why": "x"]))
           && coordinatorFailed(f.call("dispatch", ["step": "S2"]))
           && coordinatorFailed(f.call("ship", ["item": "W2"])), "the shipping item, main and other ships stay locked")
    let sent = f.call("dispatch", ["step": "S1"])
    expect(!coordinatorFailed(sent), "the independent agent can start while the gate holds main: \(coordinatorText(sent))")
    // The coordinator's turn only reads, so the user can still write while the ship tests and pushes.
    f.closeTurn()
    let asked = f.chat.startTurn(room: f.room, question: "How is the ship going?")
    expect(asked == nil && CoordinatorShip.running(f.project.groupKey), "the coordinator chat takes a message during a live ship: \(asked ?? "")")
    try? FileManager.default.removeItem(at: marker)
    expect(coordinatorSpin(30) { !CoordinatorShip.running(f.project.groupKey) && f.chat.runningRooms.isEmpty }, "both operations finish")
    let result = f.store.load()!
    expect(result.items.map(\.id) == ["W2"] && result.history.last?.id == "W1" && result.step("S1")?.tree != nil,
           "the result save keeps the concurrent item and tree")
    f.closeTurn()
}

// No external push. Stop and permission changes must leave the fixture remote untouched.
private func testCoordinatorSafety() {
    let f = CoordinatorFixture("safety")
    let priorGate = CoordinatorCenter.shared.onGate
    CoordinatorCenter.shared.onGate = nil
    defer { CoordinatorCenter.shared.onGate = priorGate }
    f.chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("fixture") }
    let key = f.project.groupKey, center = CoordinatorCenter.shared
    let before = f.git(["rev-parse", "HEAD"])
    let marker = f.root.deletingLastPathComponent().appendingPathComponent("testing")
    let script = marker.appendingPathExtension("sh")
    try! "touch '\(marker.path)'\nsleep 1\n".write(to: script, atomically: true, encoding: .utf8)
    let cmd = #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["\#(script.path)"]}}}"#
    try! cmd.write(to: f.root.appendingPathComponent(".ai-illuminati.json"), atomically: true, encoding: .utf8)
    _ = f.git(["add", "."]); _ = f.git(["commit", "-qm", "fixture"])
    _ = f.openTurn("ship")
    try! f.store.update { _ = $0.addItem(goal: "Test gate") }
    for action in ["stop", "revoke"] {
        // A new SHA each time: a test that passed before the stop took effect would be reused on the same one (ProjectCommands).
        _ = f.git(["commit", "-q", "--allow-empty", "-m", action])
        try? FileManager.default.removeItem(at: marker)
        try! f.store.update { $0.paused = nil }
        expect(!coordinatorFailed(f.call("ship", ["item": "W1"])), "ship accepted")
        expect(f.store.load()?.items.first?.state == .shipping && coordinatorFailed(f.call("ship", ["item": "W1"])),
               "duplicate ship rejected before testing")
        expect(coordinatorSpin(20) { FileManager.default.fileExists(atPath: marker.path) }, "test reached")
        expect(f.chat.deleteAsked(f.room) != nil && f.chat.conversations.contains { $0.id == f.room }, "cannot delete during ship")
        switch action {
        case "stop": f.chat.coordinators.stop(f.room)
        default: f.chat.change(f.room) { $0.workspace?.fullAuto = false }
        }
        expect(coordinatorSpin(20) { !CoordinatorShip.running(key) }, "ship ends after \(action)")
        expect(f.store.load()?.items.first?.state == .active, "the item is active after a stopped gate")
        expect(f.git(["rev-parse", "refs/heads/main"], at: f.origin) == before, "\(action) prevents push")
    }
    try! f.store.update { $0.pendingOperation = "ship" }
    f.chat.coordinators.recover()
    expect(coordinatorFailed(f.call("ship", ["item": "W1"])) && !CoordinatorShip.running(key), "interrupted ship is never replayed")
    let cut = f.chat.startTurn(room: f.room, question: "What happened?")
    expect(cut?.contains("(ship)") == true && cut?.contains(L("Git 확인 완료", "I checked Git")) == true && f.chat.runningRooms.isEmpty,
           "an interrupted operation holds the chat and names the dock's button: \(cut ?? "started")")
    try! f.store.update { $0.pendingOperation = nil }
    let saved = try! Data(contentsOf: f.store.url)
    chmod(f.store.folder.path, 0o555)
    do { try f.store.update { $0.items[0].goal = "lost" }; expect(false, "read-only plan rejected") } catch {}
    chmod(f.store.folder.path, 0o755)
    expect(coordinatorSpin(3) { center.saveFailures.contains(key) }, "plan failure reaches the UI")
    let unsaved = f.chat.startTurn(room: f.room, question: "What happened?")
    expect(unsaved?.contains(L("다시 확인", "Retry")) == true && f.chat.runningRooms.isEmpty, "a plan save failure holds the chat: \(unsaved ?? "started")")
    expect((try? Data(contentsOf: f.store.url)) == saved && coordinatorFailed(f.call("ship", ["item": "W1"])), "original preserved and push blocked")
    expect(center.retry(project: key) && !center.saveFailures.contains(key), "explicit plan recovery")
    f.closeTurn()
    let agent = center.chats!.agentRoom(project: f.project, title: "Stale", coordinator: f.room, step: "S1", lock: nil)
    var stale = ChatTurn(question: "Earlier work", final: "done")
    stale.coordinatorRunID = UUID()
    f.chat.change(agent, save: true) { $0.turns.append(stale) }
    try! f.store.update { l in
        var step = LedgerStep(id: "S1", title: "Check", brief: "Check", scope: ["README.md"])
        step.run = UUID(); step.room = agent
        l.steps.append(step)
        try l.move("S1", to: .running)
    }
    f.chat.coordinators.recover()
    expect(f.store.load()?.step("S1")?.state == .failed && f.store.load()?.paused != nil, "wrong run cannot complete or restart a step")
    expect(f.chat.deleteAsked(f.room) == nil && !f.chat.conversations.contains { $0.id == agent }, "deleting the coordinator removes its agent")
    let replacement = f.chat.openCoordinator(project: f.project, open: false)
    let retained = f.store.load()
    expect(replacement != f.room && retained?.room == replacement && retained?.paused != nil && retained?.step("S1") != nil,
           "recreated coordinator retains a paused project plan")
}

// Compare orchestration up to the same local result. Fake model time and prompt bytes are not billing estimates.
private func coordinatorSamples() {
    let cases = [("readme", ["README.md"]), ("ui", ["Label.swift"]), ("bug", ["Fix.swift"]),
                 ("multi", ["Data.swift", "View.swift"]), ("independent", ["A.swift", "B.swift", "C.swift"]),
                 ("retry", ["Retry.swift"])]
    for (label, paths) in cases {
        for coordinated in [false, true] {
            let f = CoordinatorFixture("sample-\(label)-\(coordinated)")
            defer { f.chat.fakeModels.onWorkspace = nil }
            let room = coordinated ? f.room : f.chat.addProjectChat(f.project, title: "Direct", open: false)
            if !coordinated { f.chat.configure(room: room) { $0.mode = 0; $0.leadID = "co-lead" } }
            let units = label == "independent" ? paths.map { [$0] } : [paths]
            let lock = NSLock()
            var calls = 0, bytes = 0, attempts = 0, reviews = 0
            f.chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
                lock.withLock { calls += 1; bytes += prompt.utf8.count }
                if prompt.hasPrefix("[REVIEW]") {
                    lock.withLock { reviews += 1 }
                    return .success("No issues")
                }
                if prompt.contains("[Project coordinator]") {
                    if f.store.load()!.steps.isEmpty {
                        _ = f.call("plan_update", ["goal": label, "why": "fixture",
                            "add": units.map { ["title": $0[0], "brief": "Write fixture", "scope": $0] as [String: Any] }])
                    }
                    for step in f.store.load()!.steps where step.state == .review {
                        lock.withLock { reviews += 1 }
                        _ = f.call("merge", ["step": step.id])
                    }
                    for step in f.store.load()!.steps where step.state == .planned || step.state == .failed {
                        _ = f.call("dispatch", ["step": step.id])
                    }
                    return .success("ok")
                }
                guard let root = binding.project?.root else { return .failure(.failed("missing project")) }
                let url = URL(fileURLWithPath: root)
                let files = coordinated ? units.enumerated().first { prompt.contains("Step S\($0.offset + 1):") }?.element ?? [] : paths
                guard !files.isEmpty else { return .failure(.failed("missing scope")) }
                let fail = lock.withLock { attempts += 1; return label == "retry" && attempts == 1 }
                if fail && !FileManager.default.fileExists(atPath: url.appendingPathComponent(files[0]).path) {
                    if coordinated { return .success("[report]\nstatus: blocked\nunsure: fixture check failed\n[/report]") }
                    lock.withLock { attempts += 1 }
                }
                for file in files {
                    try! "fixture\n".write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8)
                }
                _ = f.git(["add", "--"] + files, at: url)
                _ = f.git(["commit", "-qm", label], at: url)
                return .success("[report]\nstatus: done\ncommit: x\nchanged: \(files.joined(separator: ", "))\n[/report]")
            }
            let start = Date()
            expect(f.chat.startTurn(room: room, question: "Edit " + paths.joined(separator: " "), mentioned: ["co-lead"],
                                    forced: coordinated ? .one : .work) == nil, "sample starts")
            let ok = coordinatorSpin(90) {
                guard f.chat.runningRooms.isEmpty else { return false }
                if !coordinated { return true }
                let steps = f.store.load()!.steps
                return steps.count == units.count && steps.allSatisfy { $0.state == .done }
            }
            let ms = Int(-start.timeIntervalSinceNow * 1000)
            expect(ok && paths.allSatisfy { (try? String(contentsOf: f.root.appendingPathComponent($0), encoding: .utf8)) == "fixture\n" }
                   && f.git(["status", "--porcelain"]).isEmpty, "same result \(label) \(coordinated) \(f.store.load()!.events.suffix(3).map(\.text))")
            print("CO_SAMPLE scenario=\(label) coordinated=\(coordinated) ms=\(ms) calls=\(calls) bytes=\(bytes) attempts=\(attempts) reviews=\(reviews)")
        }
    }
}
