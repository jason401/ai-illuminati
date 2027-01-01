import Cocoa
import SwiftUI
import AIAccounts
@testable import AIProjects
@testable import AIChat

// Screens that hold still must not redraw themselves. A TODO report card once set its @Published flag on every
// redraw (the same value), which redrew it again: the app sat at 100% CPU and stopped answering (2026-11-14).
// Hosted for 2 seconds with nothing changing, a card must use almost no CPU; with the loop the run loop never
// returned, so the stage's time limit catches that too.
@main struct ScreensIdle { static func main() {
    let list = UUID(), other = UUID()
    var ordered: [TodoItem] = []
    for n in 0..<25 {
        var item = TodoItem(listID: list, title: "Finished \(n)")
        item.state = n % 2 == 0 ? .done : .cancelled
        item.updatedAt = Date(timeIntervalSince1970: Double(n))
        item.finishedAt = n == 24 ? nil : item.updatedAt
        ordered.append(item)
    }
    // A newer edit must not override an existing completion time.
    ordered[0].updatedAt = Date(timeIntervalSince1970: 1000)
    let active = [TodoItem.State.draft, .ready, .running, .review, .needsYou].map { state -> TodoItem in
        var item = TodoItem(listID: list, title: "Active"); item.state = state; return item
    }
    ordered.insert(contentsOf: active, at: 12)
    func check(_ limit: Int, count: Int, hidden: Int) {
        let shown = TodoDraft.shownRows(ordered, showDone: true, doneLimit: limit)
        let expected = ordered.filter { active.map(\.id).contains($0.id) || ($0.finishedAt ?? $0.updatedAt) >= Date(timeIntervalSince1970: Double(25 - count)) && $0.id != ordered[0].id }
        precondition(shown.rows.map(\.id) == expected.map(\.id) && shown.hiddenDone == hidden)
    }
    check(10, count: 10, hidden: 15)
    check(20, count: 20, hidden: 5)
    let all = TodoDraft.shownRows(ordered, showDone: true, doneLimit: 30)
    precondition(all.rows.map(\.id) == ordered.map(\.id) && all.hiddenDone == 0)
    precondition(TodoDraft.shownRows(ordered, showDone: false, doneLimit: 30).rows.map(\.id) == active.map(\.id))
    precondition(TodoDraft.shownRows([], showDone: true, doneLimit: 10).hiddenDone == 0)
    let tied = Array(ordered.prefix(2)).map { item -> TodoItem in
        var copy = item; copy.finishedAt = Date(timeIntervalSince1970: 1); return copy
    }
    precondition(TodoDraft.shownRows(tied, showDone: true, doneLimit: 1).rows.first?.id == tied.first?.id)
    let draft = TodoDraft()
    draft.showDone = true; draft.showMoreDone(list); draft.showMoreDone(list)
    precondition(draft.doneLimit(list) == 30 && draft.doneLimit(other) == 10)
    draft.showLessDone(list); precondition(draft.doneLimit(list) == 10)
    draft.showMoreDone(list); draft.showDone = false; draft.showDone = true
    precondition(draft.doneLimits.isEmpty && draft.doneLimit(list) == 10)
    print("PASS: TODO finished rows page by recency and preserve board order")
    for item in active {
        let initial = item.state == .review || item.state == .needsYou
        precondition(draft.showsGoal(item) == initial)
        draft.toggleGoal(item)
        precondition(draft.showsGoal(item) != initial && !draft.resultsOpen.contains(item.id))
        var next = item
        next.state = .running
        if initial { precondition(!draft.showsGoal(next)) }
        next.state = .review; next.stateSince = Date()
        precondition(draft.showsGoal(next))
        draft.toggleGoal(item)
        precondition(draft.showsGoal(item) == initial)
    }
    print("PASS: TODO checklist defaults and toggles independently of the result")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    // Use the real parser with an in-memory fixture. No project or user data is needed.
    func checkDiffPanel() {
        let records = [":100644 100644 1111111 2222222 M", "file.swift",
                       ":000000 100644 0000000 3333333 A", "large", "2\t2\tfile.swift", "5000\t0\tlarge", "", ""]
        let patch = """
        diff --git a/file.swift b/file.swift
        @@ -1,2 +1,2 @@
         unchanged
        -before
        +after
        @@ -55 +55 @@
        -old
        +new
        diff --git a/large b/large
        @@ -0,0 +1,5000 @@

        """ + String(repeating: "+another line\n", count: 5000)
        let parser = ReviewDiffParser()
        parser.consume(Data((records.joined(separator: "\0") + patch).utf8))
        let fixture = try! parser.finish()
        func target(_ source: DiffSource) -> DiffTarget { DiffTarget(root: "", source: source) }
        let sources: [DiffSource] = [.turn(start: "a"), .turn(start: "a", end: "b"), .twoTurns("a", "b"),
                                     .orderRun(base: "a"), .subRoom(base: "a", branch: "copy/1"),
                                     .workingTree, .commit("0123456789"), .range("a", "b")]
        precondition(Set(sources.map { target($0).title }).count == sources.count)
        precondition(target(sources[4]).title.contains("copy/1") && target(sources[6]).title.hasSuffix("012345678"))
        let model = DiffPanelModel(target(sources[2]), fixture: fixture)
        precondition(model.file?.path == "file.swift" && model.rows.count == 8)
        guard case .gap(old: 3, new: 3, count: 52) = model.rows[4] else { fatalError("Missing folded context") }
        model.select(5)
        precondition(model.selection == 0)
        model.select(1)
        precondition(model.file?.path == "large" && model.hasMore && model.rows.count == DiffPanelModel.page + 1)
        model.more()
        precondition(model.rows.count == DiffPanelModel.page * 2 + 1)
        for _ in 2..<20 { model.more() }
        precondition(!model.hasMore && model.rows.count == 5001)
        model.select(0)
        precondition(model.rows.count == 8 && !model.hasMore)
        let host = NSHostingView(rootView: DiffPanel(model: model, close: {}).frame(width: 680, height: 480))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        host.layoutSubtreeIfNeeded()
        precondition(host.fittingSize.width == 680 && host.fittingSize.height == 480)
        print("PASS: Diff panel selection, 5,000-line paging, context folds, source titles and fixture layout")
    }
    checkDiffPanel()
    func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 }
    let discussion = Discussion(model: AppModel())
    for (state, withGoal) in [(TodoItem.State.review, false), (.needsYou, false), (.review, true), (.needsYou, true)] {
        var item = TodoItem(listID: UUID(), title: "Check")
        item.state = state
        item.result = "Done"
        if withGoal {
            var lines = (1...12).map { TodoGoalSnapshot.Line(id: $0, text: "Check", state: "done", evidence: "commit 4d0d467") }
            if state == .needsYou { lines.append(.init(id: 13, text: "Access", state: "blocked", reason: "Grant access")) }
            item.goal = TodoGoalSnapshot(total: lines.count, done: 12, lines: lines, moved: true)
        }
        let host = NSHostingView(rootView: TodoCard(item: item, discussion: discussion).frame(width: 700, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); window.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let start = cpu()
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let used = cpu() - start
        guard used < 0.5 else { print("FAIL: a TODO card (\(state)) redraws itself while nothing changes (\(used) s CPU in 2 s)"); exit(1) }
        window.contentView = nil
    }
    print("PASS: TODO cards stay still when nothing changes")

    // Settings > Skills & Memory > Manage skills (SkillsWindow.swift): the window shows and holds still, its toggle and
    // turn-all buttons reach the stores, and a skill turned off leaves the [Skills] list the AIs get.
    let project = SkillProject(id: "/tmp/skills-window-project", name: "Demo")
    func saved(_ outcome: SkillOutcome) -> Bool { if case .saved = outcome { return true }; return false }
    precondition(saved(SkillStore.shared.save(name: "tidy-notes", description: "Tidy meeting notes", body: "Steps", by: .user)))
    precondition(saved(SkillStore.shared.setLocked("tidy-notes", true)))
    precondition(saved(SkillStore.shared.save(name: "ai-helper", description: "Added by an AI", body: "Steps", by: .ai)))
    precondition(saved(ProjectSkillStore.shared.save(name: "build-check", description: "Build first", body: "Steps", by: .meeting, project: project.id)))
    let skillsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
    skillsWindow.contentView = NSHostingView(rootView: SkillsView(projects: { [project] }, close: {}).frame(width: 880, height: 580))
    func settle() { for _ in 0..<5 { skillsWindow.contentView?.layoutSubtreeIfNeeded(); skillsWindow.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
    settle()
    let skillsStart = cpu()
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    guard cpu() - skillsStart < 0.5 else { print("FAIL: the skills window redraws itself while nothing changes"); exit(1) }
    func enabled(_ filter: SkillsFilter) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: SkillsCatalog.rows(filter, projects: [project]).map { ($0.skill.name, $0.skill.record.enabled) })
    }
    func listed() -> String { SkillLink.rule(project: project.id, question: "", local: false) }
    precondition(enabled(.all) == ["tidy-notes": true, "ai-helper": true, "build-check": true])
    precondition(Set(enabled(.global).keys) == ["tidy-notes", "ai-helper"] && Set(enabled(.project(project.id)).keys) == ["build-check"])
    let rows = SkillsCatalog.rows(.all, projects: [project])
    precondition(rows.first { $0.skill.name == "tidy-notes" }?.skill.record.userLocked == true)
    for filter in [SkillsFilter.all, .global, .project(project.id), .project("/tmp/gone")] {   // the window filters rows in memory
        precondition(rows.filter { SkillsCatalog.shows($0, filter) }.map(\.id) == SkillsCatalog.rows(filter, projects: [project]).map(\.id))
    }
    precondition(rows.first { $0.skill.name == "build-check" }?.project == project)
    precondition(SkillsCatalog.set(rows.first { $0.skill.name == "tidy-notes" }!, false) == nil)
    precondition(enabled(.all) == ["tidy-notes": false, "ai-helper": true, "build-check": true])
    precondition(!listed().contains("tidy-notes") && listed().contains("ai-helper") && listed().contains("build-check"))
    precondition(SkillsCatalog.setAll(false, filter: .project(project.id), projects: [project]) == nil)
    precondition(enabled(.all) == ["tidy-notes": false, "ai-helper": true, "build-check": false])
    precondition(SkillsCatalog.setAll(true, filter: .all, projects: [project]) == nil)
    precondition(enabled(.all).values.allSatisfy { $0 })
    precondition(SkillsCatalog.setAll(false, filter: .global, projects: [project]) == nil)
    precondition(enabled(.all) == ["tidy-notes": false, "ai-helper": false, "build-check": true])
    precondition(!listed().contains("ai-helper") && listed().contains("build-check"))
    settle()   // the window redraws with the stores' changes
    print("PASS: the skills window shows every skill, and its toggles and turn-all buttons reach the stores")

    // The detail pane: opening a skill clears its "new" badge (lock unchanged) and holds still; saving there keeps the
    // lock as it was, [🔒 Lock] makes an AI need approval; delete keeps a tombstone and [Undo] brings that delete back.
    func globalRow(_ name: String) -> SkillRowItem? { SkillsCatalog.rows(.global, projects: [project]).first { $0.skill.name == name } }
    let aiID = globalRow("ai-helper")!.skill.record.id
    precondition(globalRow("ai-helper")!.skill.record.isNew && !globalRow("ai-helper")!.skill.record.userLocked)
    skillsWindow.contentView = NSHostingView(rootView: SkillsView(projects: { [project] }, close: {}, selected: globalRow("ai-helper")!.id).frame(width: 880, height: 580))
    settle()
    precondition(!globalRow("ai-helper")!.skill.record.isNew && !globalRow("ai-helper")!.skill.record.userLocked)
    let detailStart = cpu()
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    guard cpu() - detailStart < 0.5 else { print("FAIL: the skills window with a skill open redraws itself while nothing changes"); exit(1) }
    // A change made after the editor opened is noticed before saving over it.
    let opened = SkillsCatalog.detail(globalRow("ai-helper")!)!
    precondition(SkillsCatalog.changed(globalRow("ai-helper")!, since: opened) == nil)
    if case .saved = SkillStore.shared.save(name: "ai-helper", description: opened.document.description, body: "AI's newer steps", by: .ai) {} else { preconditionFailure("the AI's edit") }
    precondition(SkillsCatalog.changed(globalRow("ai-helper")!, since: opened)?.document.body == "AI's newer steps")
    precondition(SkillsCatalog.save(globalRow("ai-helper")!, name: "ai-helper", description: "Edited by me", body: "New steps") == nil)
    let edited = globalRow("ai-helper")!
    precondition(!edited.skill.record.userLocked && edited.skill.record.id == aiID && edited.skill.record.createdBy == .ai
                 && SkillsCatalog.detail(edited)?.document.body == "New steps" && SkillsCatalog.changes(edited).first?.action == .add
                 && SkillsCatalog.changes(edited).last?.action == .update)
    let historyBeforeLock = SkillsCatalog.changes(edited).count
    precondition(SkillsCatalog.setLocked(edited, true) == nil && globalRow("ai-helper")!.skill.record.userLocked
                 && SkillsCatalog.changes(globalRow("ai-helper")!).count == historyBeforeLock)
    settle()   // the pane redraws with [🔓 Unlock]
    if case .needsApproval = SkillStore.shared.save(name: "ai-helper", description: "AI again", body: "x", by: .ai) {} else { preconditionFailure("an AI changed a skill the user locked") }
    // A SKILL.md put in by hand is locked; renaming it moves its folder instead of leaving a copy.
    let outside = SkillStore.folder.appendingPathComponent("outside-note", isDirectory: true)
    try! FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try! SkillDocument.render(name: "outside-note", description: "By hand", body: "Hand steps").write(to: outside.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    precondition(globalRow("outside-note")!.skill.externallyModified && globalRow("outside-note")!.skill.record.userLocked
                 && SkillsCatalog.setLocked(globalRow("outside-note")!, false) != nil)
    // A rename onto a name in use is refused before anything is written: the hand-made file keeps its text.
    precondition(SkillsCatalog.save(globalRow("outside-note")!, name: "tidy-notes", description: "Changed", body: "Changed steps") != nil
                 && SkillsCatalog.detail(globalRow("outside-note")!)?.document.body == "Hand steps"
                 && SkillsCatalog.detail(globalRow("tidy-notes")!)?.document.body != "Changed steps")
    precondition(SkillsCatalog.save(globalRow("outside-note")!, name: "outside-renamed", description: "By hand", body: "Hand steps") == nil)
    precondition(globalRow("outside-note") == nil && !FileManager.default.fileExists(atPath: outside.path)
                 && SkillsCatalog.detail(globalRow("outside-renamed")!)?.document.body == "Hand steps")
    settle()
    let removal = SkillsCatalog.delete(edited)
    precondition(removal.error == nil && removal.removed?.name == "ai-helper" && globalRow("ai-helper") == nil
                 && SkillStore.shared.tombstones().contains { $0.id == aiID } && !listed().contains("ai-helper"))
    precondition(SkillsCatalog.set(globalRow("tidy-notes")!, true) == nil)   // a later change to another skill does not get in the way
    precondition(SkillsCatalog.undo(removal.removed!) == nil)
    let restored = globalRow("ai-helper")!
    precondition(restored.skill.record.id == aiID && restored.skill.record.userLocked && SkillsCatalog.detail(restored)?.document.body == "New steps"
                 && !SkillStore.shared.tombstones().contains { $0.id == aiID } && globalRow("tidy-notes")!.skill.record.enabled)
    precondition(SkillsCatalog.undo(removal.removed!) != nil)   // that delete is already undone
    let normalRec = KnowledgeReviewRecord(id: UUID(), at: Date(), attendees: ["Claude", "ChatGPT"], candidates: [], partial: false)
    let partialRec = KnowledgeReviewRecord(id: UUID(), at: Date(), attendees: ["Claude", "Gemma"], candidates: [], partial: true)
    let normalSummary = SkillsCatalog.reviewSummary(normalRec)
    let partialSummary = SkillsCatalog.reviewSummary(partialRec)
    precondition(!normalSummary.contains("부분 검토") && !normalSummary.contains("Partial review")
                 && (partialSummary.contains("부분 검토") || partialSummary.contains("Partial review")))
    settle()
    skillsWindow.contentView = nil
    print("PASS: the skills window opens a skill (clears new), saves it as the user's (locked), and deletes it with Undo")
    // A streamed answer redraws the chat window on every piece but not its sidebar (ChatSidebar is Equatable; without it
    // the sidebar's body ran once per piece, docs/aichat-split-measure.md "사이드바 다시 그리기").
    let streamingModel = AppModel(persist: false)
    let streaming = Discussion(model: streamingModel)
    var answered = ChatTurn(question: "Earlier"); answered.final = "Answer"
    streaming.conversations = [Conversation(title: "Streaming", turns: [answered])]
    let room = streaming.conversations[0].id
    streaming.currentID = room
    SidebarPin.shared.peek = false; SidebarPin.shared.pinned = true
    let chatWindow = ChatDragWindow(contentViewController: NSHostingController(rootView: ChatView(discussion: streaming, model: streamingModel)))
    chatWindow.setContentSize(NSSize(width: 1040, height: 720))
    func pump() { chatWindow.contentView?.layoutSubtreeIfNeeded(); chatWindow.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    for _ in 0..<20 { pump() }
    let views = SidebarCount.chatView, bodies = SidebarCount.body
    streaming.change(room, save: true) { $0.turns.append(ChatTurn(question: "Long answer")) }
    streaming.runningRooms.insert(room)
    for _ in 0..<5 { pump() }
    precondition(SidebarCount.body > bodies, "the sidebar did not redraw when the answer started")
    for piece in 0..<40 {
        streaming.changeWriting(room, 1) { $0.partial = String(repeating: "word ", count: piece + 1); $0.partialBy = "Claude (School)" }
        pump()
    }
    let bodiesBeforeEnd = SidebarCount.body
    streaming.runningRooms.remove(room)
    for _ in 0..<20 { pump() }
    precondition(SidebarCount.body > bodiesBeforeEnd, "the sidebar did not redraw when the answer ended")
    precondition(SidebarCount.chatView - views >= 30, "the chat window redraws while the answer streams: \(SidebarCount.chatView - views)")
    precondition(SidebarCount.body - bodies <= 5, "the sidebar redrew \(SidebarCount.body - bodies) times for 40 pieces")
    chatWindow.contentView = nil
    print("PASS: a streamed answer redraws the chat window, not its sidebar (\(SidebarCount.body - bodies) of \(SidebarCount.chatView - views))")
}}
