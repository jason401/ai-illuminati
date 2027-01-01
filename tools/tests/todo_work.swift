import Foundation
import Combine
import Cocoa
import AIAccounts
import AIChatRecords
import AILocalization
import AIModels
@testable import AIRuntime
import AIWorkspace
@testable import AIProjects
@testable import AIChat

// TODO work (Todo.swift): the store and its order rules, task_done / task_ask, and the scheduler running TODOs
// in their own chats with fake AI answers. Every store is a file in the test folder, never the real todos.json.
private func todoProject(_ name: String) -> ProjectBinding {
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent(name)
    try? FileManager.default.removeItem(at: root)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
    git(["init", "-b", "main"]); git(["config", "user.name", "Fixture"]); git(["config", "user.email", "fixture@example.invalid"])
    git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    git(["add", "README.md"]); git(["commit", "-m", "Initial"])
    return try! ProjectProcess.inspect(root.path)
}
// A TODO's task_done waits for its goal (TODO Goal 2/4). These fixtures have no steps in their detail, so they set a one-item
// goal (kept by the TODO's next attempts, which add the change requests) and finish every open item first, as the AI would.
private func todoDone(_ arguments: [String: Any], context: ToolContext) -> [String: Any] {
    _ = GoalLink.shared.call("goal_set", ["title": "fixture", "items": [["text": "the TODO"]]], context: context)
    let open = ProjectWork.run(for: context).flatMap { GoalLink.shared.goal(run: $0.id) }?.open ?? []
    if !open.isEmpty {
        _ = GoalLink.shared.call("goal_update", ["updates": open.map { ["id": $0.id, "state": "done", "evidence": "fixture test passed"] }], context: context)
    }
    return TaskLink.shared.call("task_done", arguments, context: context)
}
private func todoStoreFile(_ name: String) -> URL {
    let url = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-tests/\(name).json")
    try? FileManager.default.removeItem(at: url)
    return url
}

func testTodoStore() {
    let a = ProjectBinding(root: "/tmp/todo-a", common: "", remote: "", remoteURL: "")
    let b = ProjectBinding(root: "/tmp/todo-b", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("store")
    let store = TodoStore(url: url)
    let one = try! store.add(title: "one", project: a, projectName: "A")
    let two = try! store.add(title: "two", project: a, projectName: "A")
    let three = try! store.add(title: "three", project: a, projectName: "A")
    let other = try! store.add(title: "other", project: b, projectName: "B", after: [two.id])
    let free = { (_: String) in false }
    expect(store.current.lists.count == 2 && store.current.items.allSatisfy { $0.state == .draft }, "one list per project; new TODOs are drafts")
    expect(store.current.eligible(held: free).isEmpty, "drafts are never taken")
    store.startDrafts()
    // In order: only the first of A; B waits for "two" in A.
    expect(store.current.eligible(held: free).map(\.title) == ["one"], "a list in order starts its first TODO only: \(store.current.eligible(held: free).map(\.title))")
    try! store.change(one.id) { $0.state = .running }
    expect(store.current.eligible(held: free).isEmpty, "one TODO per folder at a time, and the next waits")
    try! store.change(one.id) { $0.state = .review }
    expect(store.current.eligible(held: free).map(\.title) == ["two"], "the next starts when the previous waits for the check")
    expect(store.current.list(one.listID)?.mode == .aiThenPark, "a new list is aiThenPark")
    try! store.setList(store.current.lists[0].id, mode: .checkEach)
    expect(store.current.eligible(held: free).isEmpty, "checkEach: the next waits for Done")
    store.accept(one.id)
    expect(store.current.item(one.id)?.state == .done && store.current.eligible(held: free).map(\.title) == ["two"], "Done lets the next one start")
    expect(store.current.eligible(held: { $0 == a.root }).isEmpty, "a folder a chat is writing is skipped")
    // A question holds the list in every mode until it is parked; parked, the next one goes on, but an "after" link waits.
    try! store.change(two.id) { $0.state = .needsYou; $0.question = TodoQuestion(kind: .choice, reason: "q", items: [.init(text: "q")]) }
    for mode in RunMode.allCases {
        try! store.setList(store.current.lists[0].id, mode: mode)
        expect(store.current.eligible(held: free).isEmpty, "\(mode): the next waits for the answer")
    }
    try! store.change(two.id) { $0.parked = TodoPark(questionID: $0.question!.id, at: Date(), reason: "test") }
    expect(store.current.eligible(held: free).map(\.title) == ["three"], "parked, the next starts; a link to it waits: \(store.current.eligible(held: free).map(\.title))")
    expect(TodoStore(url: url).current.item(two.id)?.isParked == true, "the park is saved")
    store.answer(two.id, "yes")
    expect(store.current.item(two.id)?.parked == nil && store.current.item(two.id)?.wasParked == true, "the answer lifts the park, and the next attempt is told to look first")
    expect(TodoScheduler.question(store.current.item(two.id)!).contains("git status"), "a TODO that was parked checks the current state first")
    expect(store.current.eligible(held: free).map(\.title) == ["two"], "answered, it is next again and the order holds: \(store.current.eligible(held: free).map(\.title))")
    // A parked TODO's newer question is not parked.
    try! store.change(two.id) { $0.state = .needsYou; $0.question = TodoQuestion(kind: .choice, reason: "q2", items: [.init(text: "q2")]); $0.parked = TodoPark(questionID: UUID(), at: Date(), reason: "old") }
    expect(store.current.item(two.id)?.parked == nil && store.current.eligible(held: free).isEmpty, "a park for another question is dropped")
    try! store.change(two.id) { $0.state = .ready; $0.question = nil }
    // Across lists and cycles.
    try! store.change(two.id) { $0.state = .review }
    expect(store.current.eligible(held: free).map(\.title) == ["three", "other"], "a TODO in another list waits for its link: \(store.current.eligible(held: free).map(\.title))")
    do { try store.setAfter(one.id, [other.id]); expect(false, "a circle is refused") } catch { expect(error as? TodoError == .cycle, "the circle error is shown") }
    do { try store.setAfter(two.id, [three.id]); expect(false, "a circle through the list order is refused") } catch {}
    expect(store.current.item(one.id)?.after.isEmpty == true, "a refused change leaves the store as it was")
    // Order: move up and down.
    try! store.move(three.id, by: -1)
    expect(store.current.ordered(store.current.lists[0].id).map(\.title) == ["one", "three", "two"], "move changes the order")
    try! store.move(three.id, by: 1)
    // A cancelled link: the TODO needs the user, and the answer drops the link.
    try! store.change(two.id) { $0.state = .ready }
    try! store.cancel(two.id)
    expect(store.current.cancelledBlockers(store.current.item(other.id)!).map(\.title) == ["two"], "a cancelled TODO it waits for is found")
    try! store.change(other.id) { $0.state = .needsYou }
    store.answer(other.id, "go ahead")
    let answered = store.current.item(other.id)!
    expect(answered.state == .ready && answered.after.isEmpty && answered.notes.last?.text == "go ahead", "the answer makes it ready, drops the cancelled link and keeps the answer")
    expect(store.current.blockers(store.current.item(three.id)!) == [one.id], "a list in order skips a cancelled TODO above")
    // Saved, read back, and older files with missing or unknown fields.
    let again = TodoStore(url: url)
    expect(again.current == store.current, "the store reads back what it saved")
    let old = """
        {"lists":[{"id":"\(UUID().uuidString)","title":"Old","future":1}],"items":[{"id":"\(UUID().uuidString)","listID":"\(UUID().uuidString)","title":"t","extra":true}]}
        """
    let oldURL = todoStoreFile("old")
    try! FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! old.write(to: oldURL, atomically: true, encoding: .utf8)
    let read = TodoStore(url: oldURL).current
    expect(read.lists.first?.mode == .aiThenPark && read.items.first?.state == .draft && read.version == 1, "older files: defaults for missing fields, unknown ones ignored")
    do { try store.delete(three.id) } catch { expect(false, "delete") }
    try! store.change(one.id) { $0.state = .running }
    do { try store.delete(one.id); expect(false, "a running TODO is not deleted") } catch {}
    // Added while its list is going (one running): it joins the queue as ready and is next after it; another project's list stays a draft.
    let joined = try! store.add(title: "joined", project: a, projectName: "A")
    expect(store.current.item(joined.id)?.state == .ready, "a TODO added to a running list is ready")
    let idle = try! store.add(title: "idle", project: ProjectBinding(root: "/tmp/todo-c", common: "", remote: "", remoteURL: ""), projectName: "C")
    expect(store.current.item(idle.id)?.state == .draft, "a TODO added to a list that is not going is a draft")
    // A chat letting go of a repository is announced (the scheduler wakes for the next TODO at once).
    var released = 0
    let releaseWatch = NotificationCenter.default.addObserver(forName: .projectReleased, object: nil, queue: nil) { _ in released += 1 }
    ProjectWork.release([]); ProjectWork.release(["/tmp/todo-not-held"])
    NotificationCenter.default.removeObserver(releaseWatch)
    expect(released == 1, "releasing locks is announced, releasing none is not: \(released)")
    // A save that fails changes nothing and says so (a folder stands where the file goes).
    let blockedURL = todoStoreFile("blocked")
    let blocked = TodoStore(url: blockedURL)   // read while missing, so not held; the folder comes after
    try! FileManager.default.createDirectory(at: blockedURL.appendingPathComponent("inside"), withIntermediateDirectories: true)
    do { _ = try blocked.add(title: "lost", project: a, projectName: "A"); expect(false, "a failed save is an error") } catch { expect(error is TodoError, "the save error is a TODO error: \(error)") }
    expect(blocked.current.items.isEmpty && blocked.snapshot.items.isEmpty && blocked.saveError != nil, "a failed save leaves the TODOs as they were and is shown")
    // A file this version cannot read (broken, a field that does not fit, a newer state or version, a folder that
    // cannot be opened) is held: nothing is saved over it and the board says why.
    let listText = "{\"id\":\"\(UUID().uuidString)\",\"title\":\"Keep\"}"
    for (name, text) in [("broken", "{\"lists\": ["), ("badfield", "{\"lists\":[\(listText)],\"items\":[{\"id\":\"\(UUID().uuidString)\",\"listID\":\"\(UUID().uuidString)\",\"notes\":\"oops\"}]}"),
                         ("newstate", "{\"lists\":[\(listText)],\"items\":[{\"id\":\"\(UUID().uuidString)\",\"listID\":\"\(UUID().uuidString)\",\"state\":\"someday\"}]}"),
                         ("newversion", "{\"version\":2,\"lists\":[\(listText)]}"),
                         ("nullitems", "{\"lists\":[\(listText)],\"items\":null}"),
                         ("nullstate", "{\"lists\":[\(listText)],\"items\":[{\"id\":\"\(UUID().uuidString)\",\"listID\":\"\(UUID().uuidString)\",\"state\":null}]}")] {
        let heldURL = todoStoreFile("held-" + name)
        try! FileManager.default.createDirectory(at: heldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! text.write(to: heldURL, atomically: true, encoding: .utf8)
        let held = TodoStore(url: heldURL)
        expect(held.locked != nil && held.saveError != nil, "\(name): the file is held and the board says so")
        do { _ = try held.add(title: "over", project: a, projectName: "A"); expect(false, "\(name): a held file refuses changes") } catch {
            expect(error as? TodoError == .locked(held.locked!), "\(name): the refusal is the held reason: \(error)")
        }
        held.startDrafts()
        expect((try? String(contentsOf: heldURL, encoding: .utf8)) == text, "\(name): the file is left byte for byte")
    }
    let unreadable = todoStoreFile("unreadable")
    try! FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
    expect(TodoStore(url: unreadable).locked != nil, "a todos.json that cannot be opened is held too")
    expect(TodoStore(url: todoStoreFile("missing-\(UUID().uuidString)")).locked == nil, "only a missing file starts empty")
    let nullRoom = "{\"id\":\"\(UUID().uuidString)\",\"listID\":\"\(UUID().uuidString)\",\"room\":null,\"report\":null}"
    expect((try? JSONDecoder().decode(TodoItem.self, from: Data(nullRoom.utf8)))?.room == nil, "null in a field that may be empty is just empty")
    // Deleting a project's lists: only theirs go (TODOs and attachments), links from other lists are dropped, a running one refuses.
    let gone = TodoStore(url: todoStoreFile("delete-lists"))
    let first = try! gone.add(title: "first", project: a, projectName: "A")
    let second = try! gone.add(title: "second", project: a, projectName: "A")
    let shot = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-tests/shot.txt")
    try! "x".write(to: shot, atomically: true, encoding: .utf8)
    try! gone.attach(first.id, files: [shot])
    let kept = try! gone.add(title: "kept", project: b, projectName: "B", after: [second.id])
    let listA = gone.current.item(first.id)!.listID, listB = gone.current.item(kept.id)!.listID
    try! gone.change(second.id) { $0.state = .running }
    do { try gone.deleteLists([listA]); expect(false, "a running TODO keeps its list") } catch { expect(error as? TodoError == .busy && gone.current.items.count == 3, "refused while running, nothing deleted") }
    try! gone.change(second.id) { $0.state = .review }
    expect(try! gone.deleteLists([listA]) == 2, "both TODOs of the list deleted")
    expect(gone.current.lists.map(\.id) == [listB] && gone.current.items.map(\.title) == ["kept"] && gone.current.item(kept.id)?.after.isEmpty == true,
           "only the other list is left, and it no longer waits for a deleted TODO")
    expect(!FileManager.default.fileExists(atPath: gone.folder(first.id).path) && FileManager.default.fileExists(atPath: shot.path), "attachment copies go, the original stays")
    expect(TodoStore(url: gone.url).current == gone.current && (try! gone.deleteLists([])) == 0, "saved; nothing to delete is fine")
    testTodoSplitStorage()
    print("PASS: TODO store (held unreadable files, drafts, joining a running list, release wakes, order and folder, gate review/done, other lists, circles refused, move, cancelled link, saved and read back, older files, failed save, split storage and recovery)")
}

private func testTodoSplitStorage() {
    // This fixture decoder models the old item keys used for scheduling.
    struct OldItem: Decodable {
        let id: UUID
        let listID: UUID
        let title: String
        let state: TodoItem.State
        let after: [UUID]
        let createdAt: Date

        var item: TodoItem {
            var item = TodoItem(listID: listID, title: title, after: after)
            item.id = id
            item.state = state
            item.createdAt = createdAt
            return item
        }
    }
    struct OldFile: Decodable {
        let version: Int
        let lists: [TodoList]
        let items: [OldItem]
    }

    let project = ProjectBinding(root: "/tmp/todo-split", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("split")
    let store = TodoStore(url: url)
    let before = try! store.add(title: "before", project: project, projectName: "Split")
    let original = try! store.add(title: "original", detail: "Original details", project: project, projectName: "Split", after: [before.id], originRoom: UUID())
    let below = try! store.add(title: "below", project: project, projectName: "Split")
    store.startDrafts()
    try! store.change(before.id) { $0.state = .done }
    // Pre-split todos.json keys and board order, independent of the current encoder.
    let legacyURL = todoStoreFile("split-legacy")
    let legacy = """
        {
          "version": 1,
          "lists": [{"id":"\(original.listID)","title":"Split","mode":"aiThenPark","order":["\(before.id)","\(original.id)"]}],
          "items": [
            {"id":"\(original.id)","listID":"\(original.listID)","title":"original","state":"ready","after":["\(before.id)"],"createdAt":0,"updatedAt":1},
            {"id":"\(before.id)","listID":"\(original.listID)","title":"before","state":"done","after":[],"createdAt":1,"updatedAt":2}
          ]
        }
        """
    try! legacy.write(to: legacyURL, atomically: true, encoding: .utf8)
    let legacyStore = TodoStore(url: legacyURL)
    let oldItem = legacyStore.current.item(original.id)!
    expect(oldItem.group == nil && oldItem.piece == nil && oldItem.byAI == nil && oldItem.splitDeclined == nil && oldItem.splitRecord == nil,
           "pre-split JSON reads as ordinary TODOs")
    expect(oldItem.after == [before.id] && legacyStore.current.ordered(original.listID).map(\.id) == [before.id, original.id],
           "pre-split JSON preserves explicit dependencies and list order")

    try! store.change(original.id) {
        $0.state = .running
        $0.room = UUID()
        $0.workers = ["fixture"]
        $0.report = TodoReport(summary: "prior attempt")
        $0.attempts = 2
        $0.notes = [TodoNote(kind: .retry, text: "previous failure")]
        $0.lastError = "previous failure"
        $0.question = TodoQuestion(kind: .failed, reason: "previous failure")
        $0.interrupted = true
        $0.unreported = true
        $0.standIns = 1
        $0.delegated = 2
        $0.aiHelped = 1
        $0.wasParked = true
    }
    let running = store.current.item(original.id)!
    let steps: [TodoStore.SplitStep] = [
        .init(title: "first", detail: "First check", files: ["a.swift"]),
        .init(title: "second", detail: "Second check", files: ["b.swift", "c.swift"])
    ]
    let reason = "Two dependent parts"
    func split(_ store: TodoStore, _ id: UUID, with steps: [TodoStore.SplitStep]) throws {
        try store.split(id, steps: steps, estimatedMinutes: 90, reason: reason, finishFiles: ["tests.swift"])
    }
    func refused(_ store: TodoStore, _ id: UUID, _ steps: [TodoStore.SplitStep], minutes: Int = 90, reason: String = "Two dependent parts", error: TodoError) {
        let before = store.current
        let raw = try! Data(contentsOf: store.url)
        do {
            try store.split(id, steps: steps, estimatedMinutes: minutes, reason: reason, finishFiles: [])
            expect(false, "invalid split was saved")
        }
        catch let caught { expect(caught as? TodoError == error, "split refusal: \(caught)") }
        expect(store.current == before && store.snapshot == before && (try! Data(contentsOf: store.url)) == raw,
               "refused split leaves the original rows and file intact")
    }

    refused(store, original.id, steps, minutes: 0, error: .invalidSplit)
    refused(store, original.id, steps, minutes: -1, error: .invalidSplit)
    refused(store, original.id, steps, reason: " \n", error: .invalidSplit)
    refused(store, original.id, [.init(title: " \t", detail: steps[0].detail, files: [])], error: .invalidSplit)
    refused(store, original.id, [], error: .splitCount)
    refused(store, original.id, Array(repeating: steps[0], count: 6), error: .splitCount)
    try! store.change(original.id) { $0.splitDeclined = true }
    expect(TodoStore(url: url).current.item(original.id)?.splitDeclined == true, "a declined split is saved")
    refused(store, original.id, steps, error: .cannotSplit)
    try! store.change(original.id) { $0.splitDeclined = nil }

    try! split(store, original.id, with: steps)
    let saved = TodoStore(url: url)
    expect(saved.current == store.current && saved.current.version == 1, "split round trips without changing the file version")
    let rows = saved.current.ordered(original.listID)
    expect(rows.map(\.title) == ["before", "first", "second", "original", "below"], "steps are inserted directly above the original")
    let first = rows[1], second = rows[2], finish = rows[3]
    let pieces = rows.filter { $0.group == original.id }
    expect(pieces.map(\.piece) == [.step, .step, .finish] && pieces.allSatisfy { $0.state == .ready },
           "one group has exactly one finish at the end, and every piece is ready")
    expect(first.byAI == true && second.byAI == true && finish.byAI == original.byAI, "only the newly created steps are marked as AI-authored")
    expect(first.after == [before.id] && second.after == [first.id] && finish.after == [second.id], "explicit dependencies are chained")
    expect(finish.id == original.id && finish.detail == original.detail && finish.room == running.room && finish.originRoom == original.originRoom
           && finish.report == nil && finish.workers == nil, "finish preserves original identity and context and closes the old attempt's stored report")
    expect(finish.attempts == 0 && finish.lastError == nil && finish.question == nil && !finish.unreported
           && !finish.interrupted && !finish.wasParked && finish.standIns == 0 && finish.delegated == 0 && finish.aiHelped == 0,
           "the first finish attempt starts with clean retry and question state")
    expect(finish.notes == running.notes && TodoScheduler.retrying(finish) == nil, "the finish keeps history without showing the prior retry")
    let record = finish.splitRecord
    expect(record?.estimatedMinutes == 90 && record?.reason == reason && record?.files.map(\.id) == [first.id, second.id, finish.id]
           && record?.files.map(\.paths) == [["a.swift"], ["b.swift", "c.swift"], ["tests.swift"]], "the finish keeps the plan with each piece's files")

    let old = try! JSONDecoder().decode(OldFile.self, from: Data(contentsOf: url))
    var oldData = TodoData()
    oldData.lists = old.lists
    oldData.items = old.items.map(\.item)
    expect(old.version == 1 && oldData.ordered(original.listID).map(\.id) == rows.map(\.id) && !oldData.hasCycle,
           "the old format keeps the same board order without cycles")
    for id in [first.id, second.id, finish.id, below.id] {
        expect(oldData.eligible(held: { _ in false }).map(\.id) == [id], "the old format can start only the next row")
        oldData.items[oldData.items.firstIndex { $0.id == id }!].state = .done
    }

    let chats = DoneChats()
    let scheduler = TodoScheduler(chats: chats, store: saved)
    scheduler.held = { _ in false }
    scheduler.recover()
    expect(saved.current.item(finish.id) == finish, "restart does not recover the finish as an interrupted attempt")
    scheduler.tick()
    expect(chats.started.count == 1 && saved.current.item(first.id)?.state == .running && saved.current.item(finish.id)?.state == .ready,
           "the first step alone starts after recovery")
    refused(saved, first.id, steps, error: .cannotSplit)
    try! saved.change(first.id) { $0.state = .done }
    try! saved.change(second.id) { $0.state = .done }
    try! saved.change(finish.id) { $0.state = .running }
    refused(saved, finish.id, steps, error: .cannotSplit)

    let maxURL = todoStoreFile("split-max")
    let maxStore = TodoStore(url: maxURL)
    let maxOriginal = try! maxStore.add(title: "max", project: project, projectName: "Split")
    try! maxStore.change(maxOriginal.id) { $0.state = .running }
    let maxSteps = Array(repeating: steps[0], count: 5)
    let backupURL = todoStoreFile("split-backup")
    try! FileManager.default.moveItem(at: maxURL, to: backupURL)
    try! FileManager.default.createDirectory(at: maxURL, withIntermediateDirectories: false)
    let unchanged = maxStore.current
    do { try split(maxStore, maxOriginal.id, with: maxSteps); expect(false, "a failed split write must throw") }
    catch { expect(maxStore.saveError != nil, "the split write error is published") }
    expect(maxStore.current == unchanged && maxStore.snapshot == unchanged && TodoStore(url: backupURL).current == unchanged,
           "a failed write does not publish any part of the split")
    try! FileManager.default.removeItem(at: maxURL)
    try! FileManager.default.moveItem(at: backupURL, to: maxURL)
    try! split(maxStore, maxOriginal.id, with: maxSteps)
    expect(TodoStore(url: maxURL).current.ordered(maxOriginal.listID).map(\.piece) == [.step, .step, .step, .step, .step, .finish],
           "the largest valid split saves all six pieces")
}

func testTodoSplitExecution() {
    let project = todoProject("todo-split-execution")
    let root = URL(fileURLWithPath: project.root)
    let origin = project.remoteURL
    func git(_ args: [String], at path: String? = nil) -> String {
        try! ProjectProcess.git(args, root: path ?? project.root)
    }
    _ = git(["init", "--bare", origin])
    _ = git(["config", "core.logAllRefUpdates", "true"], at: origin)
    _ = git(["push", "origin", "main"])
    let initialHead = git(["rev-parse", "HEAD"])
    func remoteHead() -> String { git(["rev-parse", "refs/heads/main"], at: origin) }
    func write(_ name: String) { try! name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    func failed(_ reply: [String: Any]) -> Bool { reply["isError"] as? Bool == true }
    func names(_ tools: [[String: Any]]) -> Set<String> { Set(tools.compactMap { $0["name"] as? String }) }

    let saved = TodoStore.shared, oldHost = DelegateLink.shared.host
    let store = TodoStore(url: todoStoreFile("split-execution"))
    TodoStore.shared = store
    defer {
        TodoStore.shared = saved
        DelegateLink.shared.host = oldHost
    }

    let model = AppModel()
    model.accounts = [Account(id: "split-lead", provider: .claude, name: "Lead"), Account(id: "split-reviewer", provider: .codex, name: "Reviewer")]
    for account in model.accounts {
        var usage = AIUsage(name: account.name)
        usage.fiveHour = UsageWindow(usedPercent: 10, resetsAt: nil)
        usage.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
        model.latestUsage[account.id] = usage
    }
    let chat = Discussion(model: model)
    DelegateLink.shared.host = chat
    let scheduler = TodoScheduler(discussion: chat, store: store)
    let finish = try! store.add(title: "Finish", project: project, projectName: "Split", askFirst: true)
    try! store.setList(finish.listID, mode: .checkEach)
    let originalRoom = chat.addProjectChat(project, title: "Original", open: false)
    chat.change(originalRoom) { $0.workspace?.fullAuto = false }
    try! store.change(finish.id) {
        $0.room = originalRoom
        $0.notes.append(TodoNote(kind: .answer, text: "Use the existing format"))
    }
    let attachment = store.url.deletingLastPathComponent().appendingPathComponent("split-attachment.txt")
    try! "original attachment".write(to: attachment, atomically: true, encoding: .utf8)
    try! store.attach(finish.id, files: [attachment])

    let cut = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    var work: [String] = [], reviews: [String] = [], failReview = true
    let gitRestricted: Set<String> = ["git_push", "git_pull", "git_branch", "git_switch", "git_publish_stable"]
    let delegation: Set<String> = ["delegate_plan", "delegate_status", "delegate_result", "delegate_message",
                                   "delegate_cancel", "delegate_resync", "git_merge_sub", "sub_report", "sub_blocked"]
    chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        if prompt.hasPrefix("[REVIEW]") {
            reviews.append(prompt)
            // The finish's review fails: the review is advice, so the group still pushes once, with a note on the TODO.
            if failReview { failReview = false; return .failure(.failed("reviewer crashed")) }
            return .success("No issues")
        }
        let item = store.current.items.first { $0.state == .running }!
        let context = ToolContext(room: item.room!, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
        let run = ProjectWork.run(for: context)!
        func tool(_ name: String, _ args: [String: Any] = [:]) -> [String: Any] { GitLink.shared.call(name, args, context: context) }
        func done(_ summary: String) -> [String: Any] { todoDone(["summary": summary], context: context) }
        if item.piece == nil {
            expect(!run.todoSplitFullAuto && !binding.isFullAuto && !run.fullAuto && !binding.fullAccessActive && prompt.contains("ask with task_ask what is unclear"),
                   "the chat's full auto off reaches both the split decision and the TODO's own run")
            expect(names(DelegateLink.shared.tools(context: context)).contains("delegate_plan"), "an ordinary TODO can still delegate")
            // Even if a caller splits after an early commit, its changes must reach the finish review.
            write("Early.txt")
            expect(!failed(tool("git_commit", ["paths": ["Early.txt"], "message": "Early commit"])), "the original turn has a change to review")
            expect(!failed(tool("git_push")) && remoteHead() == initialHead, "the original turn queued a push")
            let live = TaskLink.shared.live(context)!
            expect(live.id == item.id, "the report passed the live check before splitting")
            try! store.split(item.id, steps: [
                .init(title: "First", detail: "Check first file", files: ["First.txt"]),
                .init(title: "Second", detail: "Check second file", files: ["Second.txt"])
            ], estimatedMinutes: 75, reason: "Sequential changes", finishFiles: ["Finish.txt"], context: context)
            do { try store.record(live.id, context: context) { $0.summary = "late done" }; expect(false, "stale task_done should fail inside the save") }
            catch {}
            do {
                try store.record(live.id, context: context) { $0.question = TodoQuestion(kind: .approval, reason: "late ask") }
                expect(false, "stale task_ask should fail inside the save")
            } catch {}
            expect(failed(done("late")) && failed(TaskLink.shared.call("task_ask", ["kind": "blocked", "reason": "late"], context: context)),
                   "both late tool calls are refused")
            expect(GitLink.shared.tools(context: context).isEmpty && failed(tool("git_branch"))
                   && DelegateLink.shared.tools(context: context).isEmpty && failed(DelegateLink.shared.call("delegate_plan", [:], context: context)),
                   "the superseded turn loses its Git and delegation tools")
            cut.signal()
            expect(resume.wait(timeout: .now() + 15) == .success, "the original fake AI can finish")
            return .success("Split saved.")
        }

        work.append(item.title)
        expect(names(DelegateLink.shared.tools(context: context)).isEmpty && delegation.allSatisfy {
            failed(DelegateLink.shared.call($0, [:], context: context))
        }, "every split piece has delegation tools disabled")
        let gitTools = names(GitLink.shared.tools(context: context))
        if item.piece == .step {
            expect(run.todoSplitFullAuto && !prompt.contains("[Push at the end]") && prompt.contains("Run the tests for this step"),
                   "steps see their automatic workspace and local test instructions")
            expect(gitTools.isDisjoint(with: gitRestricted) && gitRestricted.allSatisfy { failed(tool($0)) },
                   "the step cannot discover or call remote and branch tools")
            expect(prompt.contains("split-attachment.txt"), "the original attachment reaches both steps")
        } else {
            expect(gitRestricted.isSubset(of: gitTools) && prompt.contains("Run the full test suite"), "the finish can push and gets full test instructions")
            expect(item.askFirst && prompt.contains("Use the existing format") && prompt.contains("Ask only questions that are still unresolved."),
                   "the finish keeps ask-first for unresolved questions and sees the earlier answer")
        }
        expect(remoteHead() == initialHead, "the group stays local until finish")
        let name = item.title + (work.filter { $0 == item.title }.count > 1 ? "2" : "") + ".txt"
        write(name)
        expect(!failed(tool("git_commit", ["paths": [name], "message": item.title])), "each piece can commit")
        if item.piece == .finish {
            expect(!failed(tool("git_push")) && remoteHead() == initialHead, "finish schedules its push after review")
        }
        expect(!failed(done(item.title + " report")), "the current piece can report completion")
        return .success(item.title + " done.")
    }
    func spin(_ until: () -> Bool, tick: Bool = false, timeout: TimeInterval = 60) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !until() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if tick { scheduler.tick() }
        }
    }
    var notices: [String] = []
    let watch = NotificationCenter.default.addObserver(forName: .todoNeedsUser, object: nil, queue: nil) {
        if let title = $0.userInfo?["title"] as? String { notices.append(title) }
    }
    defer { NotificationCenter.default.removeObserver(watch) }

    scheduler.startNow()
    var hasSplit = false
    spin { hasSplit = cut.wait(timeout: .now()) == .success; return hasSplit }
    expect(hasSplit && store.current.item(finish.id)?.report == nil, "split clears and keeps out the old reports")
    scheduler.held = { _ in false }
    scheduler.tick()
    expect(store.current.items.allSatisfy { $0.state == .ready }, "the first step waits for the original turn even without a repo lock")
    scheduler.held = ProjectWork.isHeld
    let restartURL = todoStoreFile("split-restarted")
    try! FileManager.default.copyItem(at: store.url, to: restartURL)
    let reopened = TodoStore(url: restartURL)
    let restarted = TodoScheduler(chats: RaceChats(base: root), store: reopened)
    restarted.recover()
    let restored = reopened.current
    expect(restored.eligible(held: { _ in false }).map(\.title) == ["First"]
           && restored.item(finish.id)?.state == .ready && restored.item(finish.id)?.interrupted == false,
           "after restart only the first piece is eligible and the original TODO has no recovery retry")
    resume.signal()
    spin { !chat.anyRunning }
    let original = chat.conversation(originalRoom).turns.last
    expect(!chat.anyRunning && original?.projectPushed == false && original?.peerNotes == nil && reviews.isEmpty,
           "the old turn ends without its review or queued push")
    // A later read-only answer in the finish room is independent of the first step.
    chat.runningRooms.insert(originalRoom)
    spin({ store.current.ordered(finish.listID).first?.state == .running }, tick: true)
    expect(chat.runningRooms.contains(originalRoom) && store.current.ordered(finish.listID).first?.state == .running,
           "the first step starts while the finish room is answering a later message")
    chat.runningRooms.remove(originalRoom)
    // The finish runs Git and review while the other app test shards are also running.
    spin({ store.current.item(finish.id)?.state == .review && !chat.anyRunning }, tick: true, timeout: 100)
    let pieces = store.current.ordered(finish.listID)
    let results = pieces.map { "\($0.title)/\($0.state)/\($0.result ?? "-")/\($0.lastError ?? "-")" }
    expect(work == ["First", "Second", "Finish"] && pieces.map(\.state) == [.done, .done, .review]
           && pieces.map(\.result) == ["First report", "Second report", "Finish report"] && notices == ["Finish"]
           && pieces.last?.lastError == nil && pieces.last?.notes.contains { $0.kind == .system && $0.text.contains(L("검토 없이", "without a review")) } == true,
           "checkEach executes in order, a failed group review still pushes once (a note, not an error), and only the finish asks for a check; work \(work), pieces \(results), notices \(notices), waiting \(scheduler.waiting ?? "-"), reviews \(reviews.count)")
    expect(reviews.count == 1 && reviews[0].contains(String(initialHead.prefix(8)))
           && ["Early.txt", "First.txt", "Second.txt", "Finish.txt"].allSatisfy { reviews[0].contains($0) },
           "the finish's review covers every piece and the original turn's early commit")
    expect(TodoStore(url: store.url).current.item(finish.id)?.splitRecord?.reviewBase == initialHead,
           "the review base survives reopening the board")
    let pushCount = Set(pieces.compactMap(\.room)).flatMap { chat.conversation($0).turns }.filter { $0.projectPushed == true }.count
    expect(pushCount == 1 && remoteHead() == git(["rev-parse", "HEAD"])
           && git(["reflog", "show", "--format=%H", "refs/heads/main"], at: origin).split(separator: "\n").count == 2,
           "the fake remote changed only once after the initial push and has the final SHA")

    let piecesStore = TodoStore(url: todoStoreFile("split-blockers"))
    let blocked = try! piecesStore.add(title: "Blocked finish", project: project, projectName: "Split")
    try! piecesStore.setList(blocked.listID, mode: .auto)
    try! piecesStore.change(blocked.id) { $0.state = .running }
    try! piecesStore.split(blocked.id, steps: [.init(title: "First", detail: "Test it", files: []),
                                            .init(title: "Second", detail: "Test it", files: [])],
                          estimatedMinutes: 60, reason: "Sequence", finishFiles: [])
    let order = piecesStore.current.ordered(blocked.listID)
    let question = TodoQuestion(kind: .approval, reason: "Blocked")
    let blockedChats = RaceChats(base: root)
    let blockedScheduler = TodoScheduler(chats: blockedChats, store: piecesStore)
    blockedScheduler.held = { _ in false }
    try! piecesStore.change(order[0].id) { $0.state = .needsYou; $0.question = TodoQuestion(kind: .failed, reason: "Tests failed") }
    blockedScheduler.tick()
    expect(piecesStore.current.item(order[0].id)?.isParked == true && blockedChats.questions.isEmpty,
           "auto can park the blocked step, but the following pieces still wait")
    try! piecesStore.change(order[0].id) { $0.state = .done }
    try! piecesStore.cancel(order[1].id)
    blockedScheduler.tick()
    expect(piecesStore.current.item(blocked.id)?.state == .ready && blockedChats.questions.isEmpty && blockedScheduler.waiting != nil,
           "a cancelled piece does not offer the finish a bypass")
    for delegate in [false, true] {
        try! piecesStore.change(blocked.id) { $0.state = .needsYou; $0.question = question }
        if delegate { blockedScheduler.delegate(blocked.id) }
        else { piecesStore.answer(blocked.id, "Continue") }
        blockedScheduler.tick()
        expect(piecesStore.current.item(blocked.id)?.after == [order[1].id]
               && piecesStore.current.item(blocked.id)?.state == .ready && blockedChats.questions.isEmpty,
               "answering or delegating the finish cannot drop its cancelled step")
    }
    expect(TodoStore.restartable(piecesStore.current.item(order[1].id)!, in: piecesStore.current), "a cancelled step of an open split can be restarted")
    try! piecesStore.restartStep(order[1].id)
    expect(piecesStore.current.item(order[1].id)?.state == .ready && piecesStore.current.item(order[1].id)?.attempts == 0, "restarted, the step is ready again")
    try! piecesStore.cancel(order[1].id)
    try! piecesStore.delete(order[1].id)
    blockedScheduler.tick()
    expect(piecesStore.current.item(blocked.id)?.state == .ready && blockedChats.questions.isEmpty
           && blockedScheduler.waiting == L("Blocked finish의 묶음에서 필요한 조각을 찾을 수 없어요.", "A required piece of the split for Blocked finish is missing."),
           "a deleted prerequisite keeps the finish blocked and explains why")
    // The list's mode decides past a stuck step: parked (aiThenPark, auto), the TODOs below its group go on; not parked, they wait.
    let modeStore = TodoStore(url: todoStoreFile("split-modes"))
    let grouped = try! modeStore.add(title: "Grouped", project: project, projectName: "Split")
    try! modeStore.change(grouped.id) { $0.state = .running }
    try! modeStore.split(grouped.id, steps: [.init(title: "One", detail: "Test it", files: []), .init(title: "Two", detail: "Test it", files: [])],
                         estimatedMinutes: 60, reason: "Sequence", finishFiles: [])
    let below = try! modeStore.add(title: "Below", project: project, projectName: "Split")
    try! modeStore.setReady(below.id, true)
    let row = modeStore.current.ordered(grouped.listID)
    let stuck = TodoQuestion(kind: .failed, reason: "Tests failed")
    try! modeStore.change(row[0].id) { $0.state = .needsYou; $0.question = stuck }
    expect(modeStore.current.eligible(held: { _ in false }).isEmpty, "a stuck step that is not parked holds the TODOs below its group")
    try! modeStore.change(row[0].id) { $0.parked = TodoPark(questionID: stuck.id, at: Date(), reason: "parked") }
    expect(modeStore.current.eligible(held: { _ in false }).map(\.title) == ["Below"], "a parked step lets the list go on past its group, the group itself waits")
    // A done step deleted from the board: its committed work stays, so the next step and the finish do not wait for it.
    try! modeStore.change(row[0].id) { $0.state = .done; $0.parked = nil; $0.question = nil }
    try! modeStore.delete(row[0].id)
    expect(modeStore.current.item(grouped.id)?.splitRecord?.files.map(\.id) == [row[1].id, grouped.id]
           && modeStore.current.eligible(held: { _ in false }).map(\.title) == ["Two"], "deleting a done step does not stop its split")
    print("PASS: TODO split execution (late reports, exact turn boundary, recover, tools, checkEach, group review and one push, missing and cancelled steps, auto needsYou)")
}

// task_split / task_pieces (docs/TODO_SPLIT_PLAN.md 7: 8 tool part, 10 full auto without a card; always on).
func testTodoSplitTool() {
    let project = todoProject("todo-split-tool")
    let root = URL(fileURLWithPath: project.root)
    let saved = TodoStore.shared
    let store = TodoStore(url: todoStoreFile("split-tool"))
    TodoStore.shared = store
    var runs: [ProjectRun] = []
    defer {
        runs.forEach(ProjectWork.finish)
        TodoStore.shared = saved
    }
    func names(_ context: ToolContext) -> Set<String> { Set(TaskLink.shared.tools(context: context).compactMap { $0["name"] as? String }) }
    func call(_ name: String, _ args: [String: Any], _ context: ToolContext) -> (ok: Bool, text: String) {
        let reply = TaskLink.shared.call(name, args, context: context)
        return (reply["isError"] as? Bool != true, ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "")
    }
    // A running TODO with its own project turn, as the scheduler starts one.
    func running(_ id: UUID, auto: Bool) -> ToolContext {
        let room = UUID()
        try! store.change(id) { $0.room = room; $0.state = .running }
        let run = ProjectRun(room: room, binding: project, token: DebateCancellation(), fullAuto: true, todoSplitFullAuto: auto)
        ProjectWork.register(run); runs.append(run)
        return ToolContext(room: room, roots: [], projectRun: run.id, projectGeneration: run.generation)
    }
    func todo(_ title: String, auto: Bool = true) -> (id: UUID, context: ToolContext) {
        let item = try! store.add(title: title, project: project, projectName: "Split tool")
        return (item.id, running(item.id, auto: auto))
    }
    func piece(_ title: String, finish: Bool = false, done: String? = "Its test passes", files: [String] = ["A.swift"]) -> [String: Any] {
        var p: [String: Any] = ["title": title, "detail": title + " detail", "files": files]
        if let done { p["done_when"] = done }
        if finish { p["finish"] = true }
        return p
    }
    func plan(_ pieces: [[String: Any]]) -> [String: Any] { ["pieces": pieces, "estimated_minutes": 90, "reason": "Storage before behavior"] }
    let good = plan([piece("Storage", files: ["Store.swift"]), piece("Behavior", files: ["Run.swift"]), piece("", finish: true, done: "Full test passes", files: ["Screen.swift"])])

    // Always on: a false saved by the old switch still offers task_split.
    UserDefaults.app.set(false, forKey: TaskLink.splitEnabledKey)
    let old = todo("Old switch off")
    expect(names(old.context).contains("task_split"), "a saved false from the old switch still offers task_split")
    UserDefaults.app.removeObject(forKey: TaskLink.splitEnabledKey)
    expect(!TodoScheduler.instruction(store.current.item(old.id)!).contains("[Splitting]"), "no splitting note unless the run may split")
    let note = TodoScheduler.instruction(store.current.item(old.id)!, split: true)
    expect(note.contains("[Splitting]") && note.contains("60 minutes") && note.contains("나눠서") && note.contains("sub-rooms"),
           "the splitting note gives the 1.5 rules")
    try! store.change(old.id) { $0.state = .cancelled }

    // 8: refused plans change nothing.
    let refuse = todo("Refuse")
    expect(names(refuse.context).contains("task_split") && !names(refuse.context).contains("task_pieces"), "a first run is offered task_split")
    let seven = plan((1...6).map { piece("Step \($0)") } + [piece("", finish: true)])
    let cases: [(String, [String: Any], String)] = [
        ("more than 6 pieces", seven, "2 to 6"),
        ("one piece", plan([piece("", finish: true)]), "2 to 6"),
        ("no finish", plan([piece("A"), piece("B")]), "must be the finish"),
        ("two finishes", plan([piece("A", finish: true), piece("", finish: true)]), "Only one piece"),
        ("finish not last", plan([piece("", finish: true), piece("A")]), "must be the last"),
        ("no done_when", plan([piece("A", done: nil), piece("", finish: true)]), "done_when"),
        ("blank done_when", plan([piece("A", done: "  "), piece("", finish: true)]), "done_when"),
        ("no estimate", ["pieces": [piece("A"), piece("", finish: true)], "reason": "r"], "estimated_minutes"),
        ("a step without detail", plan([piece("A").merging(["detail": ""]) { $1 }, piece("", finish: true)]), "a detail"),
        ("a finish without files", plan([piece("A"), piece("", finish: true).filter { $0.key != "files" }]), "needs files"),
        ("files of the wrong type", plan([piece("A"), piece("", finish: true).merging(["files": "Screen.swift"]) { $1 }]), "needs files"),
    ]
    for (what, args, says) in cases {
        let reply = call("task_split", args, refuse.context)
        expect(!reply.ok && reply.text.contains(says) && store.current.item(refuse.id)?.group == nil
               && store.current.items.count == 2, "\(what) is refused: \(reply.text)")
    }
    // After a file change in this run: refused, also once the file is committed.
    try! "edit".write(to: root.appendingPathComponent("Changed.txt"), atomically: true, encoding: .utf8)
    let changed = call("task_split", good, refuse.context)
    expect(!changed.ok && changed.text.contains("changed") && store.current.item(refuse.id)?.group == nil, "a split after changing files is refused: \(changed.text)")
    _ = try! ProjectProcess.git(["add", "Changed.txt"], root: project.root); _ = try! ProjectProcess.git(["commit", "-m", "Changed"], root: project.root)
    expect(!call("task_split", good, refuse.context).ok, "a split after a commit is refused")
    try! store.change(refuse.id) { $0.state = .cancelled }
    // A file already changed before the run, edited again (or staged): refused; untouched it may split.
    try! "dirty".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    let dirty = todo("Dirty")
    expect(names(dirty.context).contains("task_split"), "an earlier uncommitted change alone does not block the offer")
    try! "dirty again".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    let edited = call("task_split", good, dirty.context)
    expect(!edited.ok && edited.text.contains("changed"), "editing a file that was dirty before the run blocks the split: \(edited.text)")
    try! "dirty".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = try! ProjectProcess.git(["add", "README.md"], root: project.root)
    expect(!call("task_split", good, dirty.context).ok, "staging it blocks the split too")
    _ = try! ProjectProcess.git(["checkout", "HEAD", "--", "README.md"], root: project.root)
    try! store.change(dirty.id) { $0.state = .cancelled }
    // Sub-rooms first: no split.
    let delegated = todo("Delegated")
    ProjectWork.run(for: delegated.context)!.usedSubRooms = true
    let both = call("task_split", good, delegated.context)
    expect(!both.ok && both.text.contains("sub-rooms") && store.current.item(delegated.id)?.group == nil, "a TODO that used sub-rooms cannot split: \(both.text)")
    try! store.change(delegated.id) { $0.state = .cancelled }
    // Not the first run (after an answer, an error or a restart).
    let again = todo("Again")
    try! store.change(again.id) { $0.state = .ready }
    let second = running(again.id, auto: true)
    expect(!names(second).contains("task_split") && call("task_split", good, second).text.contains("first run"),
           "a later run of a TODO cannot split it")
    try! store.change(again.id) { $0.state = .cancelled }

    // 10: full auto splits at once, without a card.
    let auto = todo("Auto")
    var autoCards = 0   // any card at all for this run, also one shown and taken down again
    let watch = ProjectCenter.shared.$requests.sink { autoCards += $0.filter { $0.run == auto.context.projectRun }.count }
    let split = call("task_split", good, auto.context)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    watch.cancel()
    let finish = store.current.item(auto.id)!
    let steps = store.current.ordered(finish.listID).filter { $0.group == auto.id && $0.piece == .step }
    expect(split.ok && autoCards == 0 && finish.piece == .finish && finish.state == .ready
           && steps.map(\.title) == ["Storage", "Behavior"] && steps.allSatisfy { $0.byAI == true && $0.detail.contains("Done when: Its test passes") },
           "full auto splits without a card: \(split.text)")
    expect(finish.splitRecord?.estimatedMinutes == 90 && finish.splitRecord?.reason == "Storage before behavior"
           && finish.splitRecord?.files.map(\.paths) == [["Store.swift"], ["Run.swift"], ["Screen.swift"]] && finish.splitRecord?.finishDone == "Full test passes"
           && TodoStore(url: store.url).current.item(auto.id)?.splitRecord == finish.splitRecord,
           "the estimate, reason and files of each piece are saved in the split record")
    // Twice: the old turn has no tools any more, and the store refuses too.
    expect(!call("task_split", good, auto.context).ok && names(auto.context).isEmpty, "the split turn cannot split again")
    do { try store.split(auto.id, steps: [.init(title: "X", detail: "", files: [])], estimatedMinutes: 9, reason: "r", finishFiles: []); expect(false, "a second split must throw") }
    catch {}
    // A piece cannot split again; it reads its own group only.
    let other = try! store.add(title: "Unrelated", project: project, projectName: "Split tool")
    let first = running(steps[0].id, auto: true)
    let firstNames = names(first)
    expect(firstNames.contains("task_pieces") && !firstNames.contains("task_split"), "a piece gets task_pieces, not task_split: \(firstNames)")
    let resplit = call("task_split", good, first)
    expect(!resplit.ok && resplit.text.contains("cannot be split again") && store.current.items.count == steps.count + 7,
           "a piece cannot be split again: \(resplit.text)")
    try! store.change(steps[0].id) { $0.state = .done; $0.result = "Storage report"; $0.files = ["Store.swift"] }
    let secondPiece = running(steps[1].id, auto: true)
    let before = store.current.items
    let read = call("task_pieces", [:], secondPiece)
    expect(read.ok && read.text.contains("Original TODO (the finish): Auto") && read.text.contains("Report: Storage report")
           && read.text.contains("Behavior — running (yours)") && read.text.contains("Storage before behavior") && read.text.contains("Done when: Full test passes")
           && read.text.contains("Planned: detail") && !read.text.contains("Unrelated") && !read.text.contains("Refuse"), "task_pieces shows the group and the earlier reports:\n\(read.text)")
    expect(store.current.items == before && store.current.item(other.id) != nil, "task_pieces only reads")
    // The board's lines (TodoData.splitLine): "①" on a step; "마무리 · 1/3", the record, a stuck step and unpushed commits on the finish.
    let lines = store.current
    let firstLine = lines.splitLine(lines.item(steps[0].id)!), finishLine = lines.splitLine(lines.item(auto.id)!)
    expect(firstLine?.number == 1 && firstLine?.isFinish == false && finishLine?.isFinish == true && finishLine?.number == 3
           && finishLine?.done == 1 && finishLine?.pieces.count == 3 && finishLine?.pieces.last?.finish == true
           && finishLine?.minutes == 90 && finishLine?.reason == "Storage before behavior" && finishLine?.finishDone == "Full test passes"
           && finishLine?.pieces.map(\.files) == [["Store.swift"], ["Run.swift"], ["Screen.swift"]] && finishLine?.stuck == nil
           && lines.splitLine(lines.item(other.id)!) == nil, "the board reads a split's place, progress and record: \(String(describing: finishLine))")
    expect(TodoStore.unpushedPieceCommits(finishLine!) == 0, "no piece commit yet")
    // Only the steps' own commits: HEAD at a step run's start and end (taken while its chat holds the repository).
    func commit(_ name: String) { try! name.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        _ = try! ProjectProcess.git(["add", name], root: project.root); _ = try! ProjectProcess.git(["commit", "-m", name], root: project.root) }
    let pieceRun = ProjectWork.run(for: secondPiece)!
    expect((try? pieceRun.todoReviewBase()) == .some(nil) && store.current.item(steps[1].id)?.pieceRuns?.count == 1, "a step run records its start")
    commit("Run.swift")
    expect(TodoStore.unpushedPieceCommits(store.current.splitLine(store.current.item(auto.id)!)!) == 1, "the running step's commit counts up to HEAD")
    pieceRun.todoPieceEnded()
    commit("Other.swift")   // another chat's commit between the pieces
    let ended = store.current.splitLine(store.current.item(auto.id)!)!
    expect(store.current.item(steps[1].id)?.pieceRuns?.last?.end != nil && TodoStore.unpushedPieceCommits(ended) == 1,
           "another chat's commit between the pieces is not a piece commit")
    // A step cannot report done with its changes left uncommitted (they would miss the finish's push).
    try! "loose".write(to: root.appendingPathComponent("Loose.swift"), atomically: true, encoding: .utf8)
    let loose = call("task_done", ["summary": "done"], secondPiece)
    expect(!loose.ok && loose.text.contains("Loose.swift") && store.current.item(steps[1].id)?.report == nil, "an uncommitted step change blocks task_done: \(loose.text)")
    commit("Loose.swift")
    try! store.change(auto.id) { $0.state = .cancelled }
    expect(TodoStore.unpushedPieceCommits(store.current.splitLine(store.current.item(auto.id)!)!) == 1, "a cancelled split still counts its local step commits")
    try! store.change(auto.id) { $0.state = .ready }
    try! store.change(steps[1].id) { $0.state = .needsYou }
    expect(store.current.splitLine(store.current.item(auto.id)!)?.stuck == 2, "a stuck step shows on the finish")
    let pieceNote = TodoScheduler.instruction(store.current.item(steps[1].id)!, split: true)
    expect(pieceNote.contains("task_pieces") && !pieceNote.contains("[Splitting]"), "a piece is told to read its group, not to split")
    try! store.change(steps[1].id) { $0.state = .cancelled }
    try! store.change(auto.id) { $0.state = .cancelled }

    // Without full auto: a card. Declined, the TODO goes on as one and is never offered a split again.
    func carded(_ context: ToolContext, allow: Bool) -> (ok: Bool, text: String, detail: String) {
        var reply: (ok: Bool, text: String)?
        DispatchQueue.global().async { let r = call("task_split", good, context); DispatchQueue.main.async { reply = r } }
        let deadline = Date().addingTimeInterval(20)
        var card: ProjectApproval?
        while Date() < deadline, card == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); card = ProjectCenter.shared.requests.first { $0.run == context.projectRun } }
        if let card { ProjectCenter.shared.decide(card.id, allow: allow) }
        while Date() < deadline, reply == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return (reply?.ok == true, reply?.text ?? "no reply", card?.detail ?? "no card")
    }
    let manual = todo("Manual", auto: false)
    let declined = carded(manual.context, allow: false)
    expect(!declined.ok && ["Storage", "Its test passes", "Store.swift", "Behavior", "Run.swift", "Screen.swift", "Full test passes", "90", "Storage before behavior"]
               .allSatisfy(declined.detail.contains)
           && store.current.item(manual.id)?.splitDeclined == true && store.current.item(manual.id)?.state == .running
           && store.current.item(manual.id)?.group == nil, "a declined card leaves the TODO running as one: \(declined.text) / \(declined.detail)")
    expect(!names(manual.context).contains("task_split") && names(manual.context).contains("task_done")
           && call("task_split", good, manual.context).text.contains("declined")
           && !TodoScheduler.instruction(store.current.item(manual.id)!, split: true).contains("[Splitting]"),
           "after declining, no new split is offered or accepted")
    try! store.change(manual.id) { $0.state = .cancelled }
    let approved = todo("Approved", auto: false)
    let yes = carded(approved.context, allow: true)
    expect(yes.ok && store.current.item(approved.id)?.piece == .finish, "an approved card splits: \(yes.text)")
    // A board set to check each one asks even in full auto.
    try! store.setList(store.current.item(approved.id)!.listID, mode: .checkEach)
    let checked = todo("Checked", auto: true)
    let asked = carded(checked.context, allow: true)
    expect(asked.ok && asked.detail != "no card" && store.current.item(checked.id)?.piece == .finish, "checkEach shows the card in full auto: \(asked.text)")
    print("PASS: TODO split tools (always on, refusals, changed files, first run only, full auto without a card, no resplit, task_pieces, board lines, declined card)")
}

// Settle a single turn without tick starting the next attempt, or opening any repository.
private func checkTodoGoalSettlement() {
    let store = TodoStore(url: todoStoreFile("goal-settle"))
    let chats = StandInChats(), scheduler = TodoScheduler(chats: chats, store: store)
    let project = ProjectBinding(root: "/tmp/goal-settle", common: "", remote: "", remoteURL: "")
    let item = try! store.add(title: "settle", project: project, projectName: "fixture")
    typealias Line = TodoGoalSnapshot.Line
    let complete = Line(id: 1, text: "Build", state: "done", evidence: "build passed")
    let blocked = Line(id: 2, text: "Connect", state: "blocked", reason: "Need device")
    let pending = [complete, blocked, Line(id: 3, text: "Test", state: "doing"), Line(id: 4, text: "Save", state: "todo")]
    let done = TodoReport(summary: "built", assumptions: ["fixture"], files: ["a.swift"])
    func run(_ lines: [Line], moved: Bool = false, error: String? = nil, report: TodoReport? = nil,
             attempts: Int = 0, step: Bool = false) -> TodoItem {
        chats.failing = error
        chats.goal = TodoGoalSnapshot(total: lines.count, done: lines.filter { ["done", "skipped"].contains($0.state) }.count, lines: lines, moved: moved)
        try! store.change(item.id) { t in
            t = item; t.state = .running; t.room = UUID(); t.attempts = attempts; t.report = report
            if step { t.piece = .step }
        }
        scheduler.settle()
        return store.current.item(item.id)!
    }
    let limit = TodoScheduler.maxAttempts
    let timeout = "Time limit " + String(repeating: "x", count: 200) + "tail"
    var t = run(pending, moved: true, error: timeout, attempts: limit)
    expect(t.state == .ready && t.attempts == limit && t.notes.last?.kind == .retry && t.notes.last?.text.contains("#3, #4") == true
           && t.notes.last?.text.contains(timeout.prefix(200)) == true && t.notes.last?.text.contains("tail") == false, "progress at timeout costs no attempt")
    expect(t.goal == chats.goal && TodoStore(url: store.url).current.item(item.id)?.goal == t.goal, "the full goal survives a store reload")
    let legacy = try! JSONEncoder().encode(item)
    let decoded = try! JSONDecoder().decode(TodoItem.self, from: legacy)
    expect(!String(decoding: legacy, as: UTF8.self).contains("\"goal\"") && decoded.goal == nil, "a TODO saved without a goal still loads")
    t = run(pending, error: timeout)
    expect(t.state == .ready && t.attempts == 1, "no progress costs an attempt")
    t = run(pending, error: timeout, attempts: limit)
    expect(t.question?.kind == .failed && t.question?.reason.contains("#3 [doing] Test") == true && t.question?.reason.contains("#1 [done]") == false,
           "failed retries list only remaining work")
    t = run(pending, moved: true)
    expect(t.state == .ready && t.attempts == 0 && t.notes.last?.text.contains("#3, #4") == true, "progress without a report continues before asking")
    t = run(pending)
    expect(t.question?.kind == .noReport && t.question?.reason.hasSuffix(chats.goal!.listing) == true, "no progress without a report shows where work stopped")
    t = run(pending, report: done)
    expect(t.state == .ready && t.report == nil && t.notes.last?.text.contains("#3, #4") == true && t.attempts == 0, "open work after task_done takes priority")
    t = run([complete, blocked], report: done)
    expect(t.state == .needsYou && t.question?.kind == .approval && t.question?.items == [.init(text: "#2 Connect", recommended: "Need device")]
           && t.result == done.summary && t.assumptions == done.assumptions && t.files == done.files, "blocked after task_done keeps the report")
    let another = Line(id: 5, text: "Allow", state: "blocked", reason: "Need permission")
    t = run([complete, blocked, another], moved: true)
    expect(t.state == .needsYou && t.question?.kind == .approval && t.question?.items.map(\.text) == ["#2 Connect", "#5 Allow"], "blocked without a report asks once")
    // A stand-in or delegated answer does not reopen a blocked goal. Repeating it must not delegate in a loop.
    try! store.setList(item.listID, mode: .auto)
    for report in [done, nil] {
        t = run([blocked], report: report)
        store.now = { Date().addingTimeInterval(TodoScheduler.autoAnswerDelay + 1) }
        scheduler.standIn()
        expect(store.current.item(item.id)?.delegated == 1, "first approval uses the normal automatic delegation")
        try! store.change(item.id) { $0.state = .running; $0.report = report }
        scheduler.settle()
        t = store.current.item(item.id)!
        expect(t.question?.kind == .approval && store.current.autoAnswerDue(t) == nil && store.current.standInDue(t) == nil,
               "the same blocker waits for the user after delegation")
        store.now = { Date() }
    }
    let q = TodoQuestion(kind: .choice, reason: "Choose", items: [.init(text: "One?"), .init(text: "Two?")])
    t = run(pending + [another], moved: true, report: TodoReport(question: q))
    expect(t.question?.id == q.id && t.question?.kind == .choice && t.question?.items.map(\.text) == ["One?", "Two?", "#2 Connect — Need device"]
           && t.question?.reason == "Choose\n\n#5 Allow — Need permission", "task_ask includes blocked items, overflow in the reason")
    expect(run([complete], report: done).state == .review && run([complete], report: done, step: true).state == .done, "completed step skips review")
}

// A blank room's agent in the main folder and a TODO never write it at once: the later one waits, then starts when the
// first ends; an agent in its own copy blocks no TODO.
private func todoSeatLock() {
    let r = RoomsFixture("rooms-todo-lock")
    let saved = (TodoStore.shared, RunScheduler.lockWaitStep, r.chat.fakeModels.onWorkspace)
    let store = TodoStore(url: todoStoreFile("seat-lock"))
    TodoStore.shared = store; RunScheduler.lockWaitStep = 0.05
    defer { r.done(); (TodoStore.shared, RunScheduler.lockWaitStep) = (saved.0, saved.1) }
    let scheduler = TodoScheduler(discussion: r.chat, store: store), root = r.f.root.path
    let agent = DispatchSemaphore(value: 0), todo = DispatchSemaphore(value: 0)
    var todoRuns = 0
    r.chat.fakeModels.onWorkspace = { account, prompt, binding, a, b in
        guard prompt.contains("[TODO work]") else { return saved.2!(account, prompt, binding, a, b) }
        todoRuns += 1
        _ = todo.wait(timeout: .now() + 20)
        let room = store.current.items.first { $0.state == .running }?.room ?? UUID()
        _ = todoDone(["summary": "Done"], context: ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration))
        return .success("TODO done.")
    }
    for n in 1...3 { r.orders[n] = { _, _, _, _ in _ = agent.wait(timeout: .now() + 20); return "done" } }
    func add(_ title: String) -> UUID { let item = try! store.add(title: title, project: r.f.project, projectName: "P"); store.startDrafts(); return item.id }
    func state(_ id: UUID) -> TodoItem.State? { store.current.item(id)?.state }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Lock")
    var ask = OpenRooms.Ask(); ask.to = ["Lead"]; ask.text = "Work in main."

    // 1. The agent works in the main folder: a TODO there waits, and starts once it ends.
    try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    r.wait { r.prompts(1).count == 1 }
    let first = add("after the agent")
    scheduler.tick()
    expect(ProjectWork.isHeld(root) && state(first) == .ready && todoRuns == 0, "a main-folder agent holds the folder; the TODO waits: \(String(describing: state(first)))")
    agent.signal(); r.quiet()
    expect(!ProjectWork.isHeld(root) && r.book.order(1)?.state == .done, "the agent ended and let go of the folder")
    r.wait { scheduler.tick(); return todoRuns == 1 }
    expect(state(first) == .running && todoRuns == 1, "the TODO starts when the agent ends: \(String(describing: state(first)))")

    // 2. The TODO works first: the agent waits (not failed) and starts once it ends.
    try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    let seat = { r.book.order(2)?.runs.first?.seat }
    r.wait { seat().map { r.chat.conversation($0).turns.last?.status.contains(L("메인 폴더", "main folder")) == true } ?? false }
    expect(r.prompts(2).isEmpty && r.book.order(2)?.state == .running, "the agent waits for the TODO, with a note: \(String(describing: seat().flatMap { r.chat.conversation($0).turns.last?.status }))")
    todo.signal()
    r.wait { r.prompts(2).count == 1 }
    expect(r.prompts(2).count == 1, "the agent starts once the TODO ends")
    agent.signal(); r.quiet()
    expect(r.book.order(2)?.state == .done, "and its order ends as usual: \(String(describing: r.book.order(2)?.state))")

    // 3. An agent in its own copy takes no lock on the main folder: a TODO starts meanwhile.
    ask.place = .copy
    try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    r.wait { r.prompts(3).count == 1 }
    let second = add("beside the copy")
    r.wait { scheduler.tick(); return state(second) == .running }
    expect(!ProjectWork.isHeld(root) && state(second) == .running && r.book.order(3)?.state == .running, "a copy's agent blocks no TODO: \(String(describing: state(second)))")
    todo.signal(); agent.signal(); r.quiet()
    r.wait { !r.chat.anyRunning }

    // 4. Two main-folder agents work at the same time (shared lock) while a TODO waits until both end.
    let release1 = DispatchSemaphore(value: 0), release2 = DispatchSemaphore(value: 0)
    r.orders[4] = { _, _, _, _ in _ = release1.wait(timeout: .now() + 20); return "a" }
    r.orders[5] = { _, _, _, _ in _ = release2.wait(timeout: .now() + 20); return "b" }
    var firstMain = OpenRooms.Ask(); firstMain.to = ["Lead"]; firstMain.text = "Main A."
    var secondMain = OpenRooms.Ask(); secondMain.to = ["Reviewer"]; secondMain.text = "Main B."
    try! r.rooms.order(firstMain, room: room, coordinator: r.f.room)
    try! r.rooms.order(secondMain, room: room, coordinator: r.f.room)
    expect(r.wait { r.prompts(4).count == 1 && r.prompts(5).count == 1 }, "two main-folder agents run concurrently")
    let third = add("after two main agents")
    scheduler.tick()
    expect(ProjectWork.isHeld(root) && state(third) == .ready, "TODO waits while main-folder agents hold the shared lock")
    release1.signal()
    expect(r.wait { r.book.order(4)?.state == .done }, "first main-folder agent ended")
    scheduler.tick()
    expect(ProjectWork.isHeld(root) && state(third) == .ready, "TODO still waits while the second main-folder agent runs")
    release2.signal(); r.quiet()
    expect(!ProjectWork.isHeld(root) && r.book.order(5)?.state == .done, "both ended and released the folder")
    r.wait { scheduler.tick(); return state(third) == .running }
    expect(state(third) == .running, "TODO starts once all main-folder agents end")
    todo.signal(); r.wait { !r.chat.anyRunning }
}

func testTodoScheduler() {
    checkTodoGoalSettlement()
    todoSeatLock()
    let project = todoProject("todo-project")
    let saved = TodoStore.shared
    let store = TodoStore(url: todoStoreFile("scheduler"))
    TodoStore.shared = store
    defer { TodoStore.shared = saved }
    let model = AppModel()
    model.accounts = [Account(id: "todo-claude", provider: .claude, name: "Todo Claude"), Account(id: "todo-codex", provider: .codex, name: "Todo Codex"),
                      Account(id: "todo-gemini", provider: .gemini, name: "Todo Gemini")]
    func left(_ five: Double, _ week: Double) -> AIUsage {
        var u = AIUsage(name: "x"); u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: nil); return u
    }
    model.latestUsage["todo-claude"] = left(80, 70)
    model.latestUsage["todo-codex"] = left(5, 90)   // under 10%: no TODO work, so no reviewer either
    model.latestUsage["todo-gemini"] = left(5, 100)   // Gemini takes TODOs like the others; under 10% it does not either
    let chat = Discussion(model: model)
    let open = chat.currentID
    chat.draft = "my own message"
    let scheduler = TodoScheduler(discussion: chat, store: store)
    var asked: [String] = [], toolsSeen: [String] = []
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in
        asked.append(account.id)
        let room = store.current.items.first { $0.state == .running }?.room ?? UUID()
        let context = ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
        toolsSeen = TaskLink.shared.tools(context: context).compactMap { $0["name"] as? String }
        var elsewhere = context; elsewhere.room = UUID()
        expect(TaskLink.shared.tools(context: elsewhere).isEmpty && TaskLink.shared.call("task_done", ["summary": "x"], context: elsewhere)["isError"] as? Bool == true,
               "task tools only in the TODO's own chat")
        let current = prompt.components(separatedBy: "[User]\n").last ?? ""
        if current.hasPrefix("TODO: first") {
            expect(prompt.contains("[TODO work]") && prompt.contains("Never publish stable") && prompt.contains("reasonable assumption"), "the TODO instructions are sent")
            let r = todoDone(["summary": "Did the first", "assumptions": ["kept the API"], "files": ["a.swift"]], context: context)
            expect(r["isError"] as? Bool == false, "task_done is accepted: \(r)")
            return .success("First done.")
        }
        if current.hasPrefix("TODO: second") {
            if current.contains("Answer: use B") { _ = todoDone(["summary": "Used B"], context: context); return .success("Second done.") }
            expect(prompt.contains("ask with task_ask what is unclear"), "ask first: the AI asks before changing anything")
            let tooMany = TaskLink.shared.call("task_ask", ["kind": "question", "reason": "r", "questions": [["text": "1"], ["text": "2"], ["text": "3"], ["text": "4"]]], context: context)
            expect(tooMany["isError"] as? Bool == true, "more than 3 questions are refused")
            _ = TaskLink.shared.call("task_ask", ["kind": "question", "reason": "Which way?", "questions": [["text": "A or B?", "options": ["A", "B"], "recommended": "B"]]], context: context)
            return .success("I need your decision.")
        }
        if current.hasPrefix("TODO: late") {
            // Reported, then the rest of the attempt (the review, the fixes) fails: not waiting for the check.
            _ = todoDone(["summary": "Too early"], context: context)
            let now = store.current.items.first { $0.room == room }
            expect(now?.state == .running && now?.report?.summary == "Too early" && toolsSeen.contains("task_ask"), "task_done keeps the TODO running until the attempt is over")
            return .failure(.failed("review broke"))
        }
        if current.hasPrefix("TODO: secret") { _ = todoDone(["summary": "Kept inside"], context: context); return .success("Done.") }
        if current.hasPrefix("TODO: flaky") { return asked.filter { $0 == account.id }.count < 99 ? .failure(.failed("network down")) : .success("") }
        return .success("Ended without a report.")
    }
    func settle(_ until: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline && (!until() || chat.anyRunning) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); scheduler.tick() }
    }
    var notices: [String] = []
    let watcher = NotificationCenter.default.addObserver(forName: .todoNeedsUser, object: nil, queue: nil) { notices.append($0.userInfo?["title"] as? String ?? "") }
    defer { NotificationCenter.default.removeObserver(watcher) }

    let first = try! store.add(title: "first", project: project, projectName: "P", originRoom: open)
    let second = try! store.add(title: "second", project: project, projectName: "P", askFirst: true)
    scheduler.tick()
    expect(store.current.items.allSatisfy { $0.state == .draft } && !chat.anyRunning, "drafts wait for Start")
    scheduler.startNow()
    expect(store.current.item(first.id)?.state == .running && store.current.item(second.id)?.state == .ready, "Start: the first in order runs, the second waits")
    let room = store.current.item(first.id)!.room!
    expect(chat.currentID == open && chat.draft == "my own message" && chat.conversation(room).isProjectChat, "the TODO runs in its own project chat; the open chat is untouched")
    settle { store.current.item(second.id)?.state == .needsYou }
    let done = store.current.item(first.id)!
    expect(done.state == .review && done.result == "Did the first" && done.assumptions == ["kept the API"] && done.files == ["a.swift"], "task_done: waits for the check with the report")
    expect(asked.allSatisfy { $0 == "todo-claude" } && toolsSeen == ["task_done", "task_ask", "task_split"], "only the account with 10% left works: \(asked) \(toolsSeen)")
    expect(chat.conversation(room).configuration?.memberIDs == ["todo-claude"], "no reviewer under 10%")
    // The second started when the first waited for the check (in order, the default gate), and asked.
    let asking = store.current.item(second.id)!
    expect(asking.question?.items.first?.recommended == "B" && asking.room != room, "task_ask: the user decides, in the second TODO's own chat")
    expect(notices.sorted() == ["first", "second"], "the result and the question are announced once: \(notices)")
    // The answer goes with the next attempt, in the same chat.
    store.answer(second.id, "use B")
    settle { store.current.item(second.id)?.state == .review }
    expect(store.current.item(second.id)?.result == "Used B" && store.current.item(second.id)?.room == asking.room, "the answer is sent and the work finishes in the same chat")
    // Change request on the first: ready again, the feedback in the next question.
    store.accept(first.id)
    expect(store.current.item(first.id)?.state == .done, "Done")
    // No report: the user decides.
    let silent = try! store.add(title: "silent", project: project, projectName: "P")
    scheduler.startNow()
    settle { store.current.item(silent.id)?.state == .needsYou }
    expect(store.current.item(silent.id)?.question?.blocked == true, "ending without task_done/task_ask asks the user")
    try! store.cancel(silent.id)
    // Errors: retried twice, then the user decides.
    let flaky = try! store.add(title: "flaky", project: project, projectName: "P")
    scheduler.startNow()
    settle { store.current.item(flaky.id)?.state == .needsYou }
    let failed = store.current.item(flaky.id)!
    expect(failed.attempts == 3 && failed.notes.filter { $0.kind == .retry }.count == 2 && failed.question?.reason.contains("network down") == true,
           "an error is retried \(TodoScheduler.maxAttempts) times, then asks: \(failed.attempts)")
    try! store.cancel(flaky.id)
    // One place stays free for the user: with all but one place answering, no TODO starts.
    let waits = try! store.add(title: "later", project: project, projectName: "P")
    store.startDrafts()
    chat.runningRooms = Set((1..<Discussion.maxRunning).map { _ in UUID() })
    scheduler.tick()
    expect(store.current.item(waits.id)?.state == .ready && scheduler.waiting != nil, "one of the \(Discussion.maxRunning) places stays free for the user's chats")
    chat.runningRooms = []
    // Nobody with 10% left: it waits.
    model.latestUsage["todo-claude"] = left(5, 70)
    scheduler.tick()
    expect(store.current.item(waits.id)?.state == .ready && scheduler.waiting?.contains("10%") == true, "accounts under 10% do not take TODOs")
    model.latestUsage["todo-claude"] = left(80, 70)
    // A chat writing the repository: the TODO waits.
    let locks = try! ProjectWork.acquire(WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], level: .execute))
    expect(ProjectWork.isHeld(project.root), "isHeld sees the lock")
    scheduler.tick()
    expect(store.current.item(waits.id)?.state == .ready && !chat.anyRunning, "a folder in use is not started")
    ProjectWork.release(locks)
    // The app quit while it ran: ready again, and the next attempt checks git status first.
    try! store.change(waits.id) { $0.state = .running }
    scheduler.recover()
    let back = store.current.item(waits.id)!
    expect(back.state == .ready && back.interrupted && back.attempts == 1 && TodoScheduler.question(back).contains("git status"), "restart: running TODOs are ready again with a note")
    try! store.cancel(waits.id)
    // task_done, then an error later in the attempt: retried (checking what is there first), never "waits for the check".
    let late = try! store.add(title: "late", project: project, projectName: "P")
    scheduler.startNow()
    settle { store.current.item(late.id)?.state == .needsYou }
    let broke = store.current.item(late.id)!
    expect(broke.result == nil && broke.report == nil && broke.interrupted && broke.question?.reason.contains("review broke") == true, "a report before an error is not kept: \(broke.state)")
    try! store.cancel(late.id)
    // Its chat answering (the user talks in it): it stays ready without saving again and again, and waits a while.
    let queued = try! store.add(title: "queued", project: project, projectName: "P")
    store.startDrafts()
    let busyRoom = chat.addProjectChat(project, title: "q", open: false)
    try! store.change(queued.id) { $0.room = busyRoom }
    chat.runningRooms = [busyRoom]
    scheduler.held = { _ in false }   // the last attempt's folder lock may still be letting go
    scheduler.tick()
    let stamp = store.current.item(queued.id)!.updatedAt
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); scheduler.tick() }
    expect(store.current.item(queued.id)?.state == .ready && store.current.item(queued.id)?.updatedAt == stamp && scheduler.waiting != nil,
           "a TODO whose chat is answering is not started and not saved again")
    chat.runningRooms = []
    scheduler.held = ProjectWork.isHeld
    try! store.cancel(queued.id)
    // A project worked on in an Enterprise chat: its TODO goes only to that organization's accounts, in a locked chat.
    model.accounts.append(Account(id: "todo-school", provider: .claude, name: "Claude (학교)"))
    model.latestUsage["todo-school"] = left(80, 50)   // less left than the personal Claude: picked only because of the lock
    _ = chat.addProjectChat(project, title: "school", open: false, lock: EnterpriseLock(organization: "학교", name: "학교", lockedAt: Date()))
    let secret = try! store.add(title: "secret", project: project, projectName: "P")
    asked = []
    scheduler.startNow()
    settle { store.current.item(secret.id)?.state == .review }
    let secretRoom = store.current.item(secret.id)?.room.map { chat.conversation($0) }
    expect(asked == ["todo-school"] && secretRoom?.enterpriseLock?.organization == "학교" && secretRoom?.configuration?.memberIDs == ["todo-school"],
           "an Enterprise project's TODO keeps the lock: \(asked)")
    print("PASS: TODO scheduler (drafts wait, own chat, 10% rule, task_done/task_ask scoped, order gate, answer resent, no report, retries, one place free, folder lock, restart, report final at the end, busy chat waits, Enterprise lock)")
}

// The order of TODO state changes through the app (Discussion as TodoChats, the project chat's own repository lock):
// an error is retried in the same chat before the next TODO, the next one starts only once the chat that worked on the
// repository has let it go, and nothing here calls tick: the chats finishing and the lock's release wake the scheduler.
// The same promises without the app: projects_contract.swift.
func testTodoOrder() {
    let project = todoProject("todo-order")
    let saved = TodoStore.shared
    let store = TodoStore(url: todoStoreFile("order"))
    TodoStore.shared = store
    defer { TodoStore.shared = saved }
    let model = AppModel()
    model.accounts = [Account(id: "order-claude", provider: .claude, name: "Order Claude")]
    var u = AIUsage(name: "x"); u.fiveHour = UsageWindow(usedPercent: 10, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
    model.latestUsage["order-claude"] = u
    let chat = Discussion(model: model)
    let scheduler = TodoScheduler(discussion: chat, store: store)
    var events: [String] = [], failures = ["Repository is busy in another app instance.", "flaky network"]
    let watcher = NotificationCenter.default.addObserver(forName: .projectReleased, object: nil, queue: nil) { _ in events.append("released") }
    defer { NotificationCenter.default.removeObserver(watcher) }
    let a = try! store.add(title: "order A", project: project, projectName: "O")
    let b = try! store.add(title: "order B", project: project, projectName: "O")
    chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        let current = prompt.components(separatedBy: "[User]\n").last ?? ""
        let title = current.hasPrefix("TODO: order A") ? "A" : current.hasPrefix("TODO: order B") ? "B" : "?"
        events.append(title + (ProjectWork.isHeld(project.root) ? " (held)" : " (not held)"))
        let room = store.current.items.first { $0.state == .running }?.room ?? UUID()
        let context = ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
        // First another app instance holds the repository (not the TODO's fault), then a real error.
        if title == "A" && !failures.isEmpty { return .failure(.failed(failures.removeFirst())) }
        if title == "B" { events.append("A was " + (store.current.item(a.id)?.state.rawValue ?? "-")) }
        _ = todoDone(["summary": "did " + title], context: context)
        return .success("Done " + title + ".")
    }
    scheduler.start()
    store.startDrafts()   // the board's change wakes the scheduler too
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && !(store.current.item(b.id)?.state == .review && !chat.anyRunning) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let works = events.filter { $0 != "released" }
    expect(works == ["A (held)", "A (held)", "A (held)", "B (held)", "A was review"], "A, its retries, then B, each while its chat holds the repository: \(events)")
    // Every start comes after the release of the work before it.
    let starts = events.indices.filter { events[$0].hasSuffix("(held)") }
    expect(starts.count == 4 && zip(starts, starts.dropFirst()).allSatisfy { events[$0.0 + 1..<$0.1].contains("released") }, "each next start follows a release: \(events)")
    let first = store.current.item(a.id)!
    expect(first.state == .review && first.attempts == 1 && first.notes.filter { $0.kind == .retry }.count == 1 && first.result == "did A",
           "A: the busy repository is not counted, the error is (one retry noted), then it waits for the check: \(first.attempts)")
    expect(store.current.item(b.id)?.result == "did B" && store.current.item(b.id)?.room != first.room, "B in a chat of its own")
    print("PASS: TODO order through the app (a busy repository not counted, retry first in the same chat, next only after the repository is let go, woken without tick)")
}

// The sidebar by project (SidebarProjects.swift): worktrees of one repository in one folder, TODO chats and meetings
// in their place, pinned projects, folds kept per Mac, and ▶ on one project's board starting only its drafts.
func testSidebarProjects() {
    let common = "/tmp/side-repo/.git"
    let main = ProjectBinding(root: "/tmp/side-repo", common: common, remote: "origin", remoteURL: "")
    let tree = ProjectBinding(root: "/tmp/side-repo-wt", common: common, remote: "origin", remoteURL: "")
    let other = ProjectBinding(root: "/tmp/side-other", common: "/tmp/side-other/.git", remote: "origin", remoteURL: "")
    let quiet = ProjectBinding(root: "/tmp/side-quiet", common: "/tmp/side-quiet/.git", remote: "origin", remoteURL: "")
    let base = Date().addingTimeInterval(60)
    func chat(_ title: String, _ project: ProjectBinding?, minutes: Double, pinned: Bool = false) -> Conversation {
        var c = Conversation()
        c.title = title
        c.updatedAt = base.addingTimeInterval(minutes * 60)   // after the TODOs below, made now
        if let project { c.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], project: project) }
        if pinned { c.pinned = true }
        return c
    }
    let a = chat("A", main, minutes: 1, pinned: true), b = chat("B", tree, minutes: 5), c = chat("C", other, minutes: 9)
    let plain = chat("plain", nil, minutes: 7), plainPinned = chat("plain pinned", nil, minutes: 2, pinned: true)
    let todoChat = chat("TODO · fix", main, minutes: 3)
    let store = TodoStore(url: todoStoreFile("sidebar"))
    let fix = try! store.add(title: "fix", project: main, projectName: "Main repo")
    try! store.change(fix.id) { $0.room = todoChat.id; $0.state = .running }
    _ = try! store.add(title: "later", project: quiet, projectName: "Quiet")
    let chats = [plain, a, b, c, plainPinned, todoChat]

    let grouped = SidebarProjects.group(chats, todo: store.current, pinned: [])
    let repo = grouped.projects.first { $0.id == common }
    expect(grouped.projects.map(\.id) == ["/tmp/side-other/.git", common, "/tmp/side-quiet/.git"],
           "folders by repository, newest first; a project with only TODOs still has one: \(grouped.projects.map(\.id))")
    expect(repo.map(SidebarProjects.isGit) == true, "a Git project's folder gets the branch badge")
    let docs = ProjectBinding(root: "/tmp/side-docs", common: "/tmp/side-docs", remote: "", remoteURL: "", kind: ProjectBinding.documentsKind)
    let docsGroup = SidebarProjects.group([chat("docs", docs, minutes: 4)], todo: TodoData(), pinned: []).projects.first
    expect(docsGroup.map(SidebarProjects.isGit) == false, "a documents project's folder has no branch badge")
    expect(repo?.chats.map(\.title) == ["B", "A"] && repo?.todoRooms.map(\.title) == ["TODO · fix"] && repo?.name == "Main repo"
           && repo?.bindings.map(\.root) == ["/tmp/side-repo-wt", "/tmp/side-repo"] && repo?.lists.count == 1,
           "worktrees share the folder (each root kept), newest chat first, the TODO chat apart: \(String(describing: repo))")
    expect(grouped.loose.map(\.title) == ["plain pinned", "plain"], "chats without a project stay in Pinned and Recents")
    expect(SidebarProjects.pinned(grouped).map(\.title) == ["plain pinned", "A"] && repo?.chats.contains { $0.id == a.id } == true,
           "a pinned project chat shows in Pinned at the top and stays in its folder: \(SidebarProjects.pinned(grouped).map(\.title))")
    let all = grouped.projects.flatMap { $0.chats + $0.todoRooms } + grouped.loose
    expect(all.count == chats.count && Set(all.map(\.id)).count == chats.count, "every chat shows once")
    expect(SidebarProjects.group(chats, todo: store.current, pinned: [], withLists: false).projects.map(\.id) == ["/tmp/side-other/.git", common],
           "searching: no folder for a project without a matching chat")
    expect(SidebarProjects.group(chats, todo: store.current, pinned: ["/tmp/side-quiet/.git"]).projects.first?.id == "/tmp/side-quiet/.git",
           "a pinned project comes first")
    let renamed = SidebarProjects.group(chats, todo: store.current, pinned: [], names: [common: "My app", "/tmp/side-quiet/.git": "Quiet one", "/tmp/nowhere/.git": "Gone"]).projects
    expect(renamed.first { $0.id == common }?.name == "My app" && renamed.first { $0.id == "/tmp/side-quiet/.git" }?.name == "Quiet one"
           && renamed.first { $0.id == "/tmp/side-other/.git" }?.name == grouped.projects.first { $0.id == "/tmp/side-other/.git" }?.name
           && renamed.map(\.id) == grouped.projects.map(\.id),
           "a name the user gave comes before the TODO list title and the folder name; others and the order stay: \(renamed.map(\.name))")
    let options = [(name: "My app", binding: main), (name: "My app", binding: tree), (name: "Other", binding: other)]
    expect(options.map { SidebarProjects.pickerName($0, among: options, board: nil) } == ["My app · side-repo", "My app · side-repo-wt", "Other"]
           && SidebarProjects.pickerName(options[1], among: options, board: common) == "side-repo-wt",
           "worktrees sharing a project name are told apart by their folder in the TODO project picker")
    expect(SidebarProjects.folderName(tree) == "side-repo" && SidebarProjects.key(ProjectBinding(root: "/x", common: "", remote: "", remoteURL: "")) == "/x",
           "a folder is named after its repository; no common dir falls back to the root")

    // A chat with any open TODO still belongs with ongoing work.
    var rooms: [Conversation] = [], data = TodoData()
    for (i, state) in [TodoItem.State.done, .running, .done, .cancelled, .needsYou, .review].enumerated() {
        let room = chat("t\(i)", main, minutes: Double(20 - i))
        var item = TodoItem(listID: UUID(), title: "t\(i)")
        item.room = room.id; item.state = state
        rooms.append(room); data.items.append(item)
    }
    var again2 = TodoItem(listID: UUID(), title: "t2 again")
    again2.room = rooms[2].id; again2.state = .ready
    data.items.append(again2)
    let split = SidebarProjects.todoRooms(rooms, todo: data)
    expect(split.going.map(\.title) == ["t1", "t2", "t4", "t5"] && split.finished.map(\.title) == ["t0", "t3"],
           "finished TODO chats apart, review/needsYou and a chat with an unfinished TODO stay: \(split.going.map(\.title)) \(split.finished.map(\.title))")

    // Chats answering now go to the top of their folder (a TODO chat, a finished one, a plain chat), the rest keep their order.
    let own = [chat("p0", main, minutes: 1), chat("p1", main, minutes: 2)]
    let liftGroup = ProjectGroup(id: common, name: "x", bindings: [main], lists: [], chats: own, todoRooms: rooms, pinned: false, updatedAt: Date())
    let lifted = SidebarProjects.runningFirst(liftGroup, todo: data, running: [own[1].id, rooms[3].id, rooms[4].id])
    expect(lifted.running.map(\.title) == ["t4", "p1", "t3"] && lifted.going.map(\.title) == ["t1", "t2", "t5"]
           && lifted.chats.map(\.title) == ["p0"] && lifted.finished.map(\.title) == ["t0"],
           "answering chats first, each shown once: \(lifted.running.map(\.title)) \(lifted.going.map(\.title)) \(lifted.chats.map(\.title)) \(lifted.finished.map(\.title))")
    let idle = SidebarProjects.runningFirst(liftGroup, todo: data, running: [])
    expect(idle.running.isEmpty && idle.going.map(\.title) == split.going.map(\.title) && idle.chats.map(\.title) == ["p0", "p1"],
           "nothing answering: the folder looks as before")
    func visibleFinished(open: UUID? = nil, searching: Bool = false) -> [UUID] {
        SidebarProjects.visibleFinished(idle.finished, pieces: idle.pieces, open: open, searching: searching).map(\.id)
    }
    expect(visibleFinished().isEmpty && visibleFinished(open: rooms[3].id) == [rooms[3].id]
           && visibleFinished(searching: true) == [rooms[0].id, rooms[3].id],
           "finished TODO rows are hidden unless open or already matched by search")

    let splitStore = TodoStore(url: todoStoreFile("sidebar-split"))
    let finish = try! splitStore.add(title: "Finish", project: main, projectName: "Main repo")
    let ordinary = try! splitStore.add(title: "Ordinary", project: main, projectName: "Main repo")
    let parent = chat("Finish", main, minutes: 1), first = chat("First", main, minutes: 2)
    let second = chat("Second", tree, minutes: 3), unsplit = chat("Ordinary", main, minutes: 4)
    try! splitStore.change(finish.id) { $0.room = parent.id; $0.state = .running }
    try! splitStore.change(ordinary.id) { $0.room = unsplit.id; $0.state = .ready }
    try! splitStore.split(finish.id, steps: [.init(title: "First", detail: "First step", files: []),
                                            .init(title: "Second", detail: "Second step", files: [])],
                          estimatedMinutes: 60, reason: "Two steps", finishFiles: [])
    let plan = splitStore.current.splitLine(splitStore.current.item(finish.id)!)!.pieces
    try! splitStore.change(plan[0].id) { $0.room = first.id; $0.state = .done }
    try! splitStore.change(plan[1].id) { $0.room = second.id; $0.state = .running }
    let splitData = splitStore.current
    let splitGroup = SidebarProjects.group([parent, first, second, unsplit], todo: splitData, pinned: []).projects[0]
    let nested = SidebarProjects.splitPieces(splitGroup.todoRooms, todo: splitData)
    let pieceRows = nested.pieces[parent.id]
    expect(nested.top.map(\.id) == [unsplit.id, parent.id] && pieceRows?.rows.map(\.id) == [first.id, second.id]
           && pieceRows?.rows.map(\.number) == [1, 2] && pieceRows?.rows.map(\.state) == [.done, .running]
           && pieceRows?.total == 2 && pieceRows?.finished == 1,
           "only the finish and ordinary TODO stay at the top; pieces carry their planned order and progress")
    let partial = SidebarProjects.splitPieces([parent, second], todo: splitData)
    expect(partial.pieces[parent.id]?.rows.map(\.number) == [2] && partial.pieces[parent.id]?.total == 2,
           "a missing piece chat leaves the plan count and remaining number intact")
    let withoutParent = splitGroup.todoRooms.filter { $0.id != parent.id }
    var withoutFinish = splitData
    withoutFinish.items.removeAll { $0.id == finish.id }
    expect(SidebarProjects.splitPieces(withoutParent, todo: splitData).top.map(\.id) == withoutParent.map(\.id)
           && SidebarProjects.splitPieces(splitGroup.todoRooms, todo: withoutFinish).pieces.isEmpty,
           "pieces stay flat when the parent chat or the finish TODO is missing")
    let splitGoing = SidebarProjects.runningFirst(splitGroup, todo: splitData, running: [], groupPieces: true)
    expect(splitGoing.going.map(\.id) == [unsplit.id, parent.id] && splitGoing.finishedChats.isEmpty,
           "a completed piece belongs to its going finish and is outside the cleanup scope")
    expect(pieceRows.map { SidebarProjects.visiblePieces($0, open: nil, contextOnly: false, expanded: true).map(\.id) } == [first.id, second.id]
           && pieceRows.map { SidebarProjects.visiblePieces($0, open: first.id, contextOnly: false, expanded: false).isEmpty } == true,
           "ongoing splits expand to show all pieces, including finished ones, and can be folded")
    let splitLifted = SidebarProjects.runningFirst(splitGroup, todo: splitData, running: [second.id], groupPieces: true)
    expect(splitLifted.running.map(\.id) == [parent.id] && splitLifted.going.map(\.id) == [unsplit.id]
           && splitLifted.finished.isEmpty && splitLifted.finishedChats.isEmpty,
           "an answering piece lifts its parent once")
    let flat = SidebarProjects.runningFirst(splitGroup, todo: splitData, running: [second.id], groupPieces: false)
    expect(flat.running.map(\.id) == [second.id] && flat.finished.map(\.id) == [first.id] && flat.pieces.isEmpty,
           "the flat list still shows pieces individually during search")
    try! splitStore.change(plan[1].id) { $0.state = .cancelled }
    try! splitStore.change(finish.id) { $0.state = .review }
    let finishInReview = SidebarProjects.runningFirst(splitGroup, todo: splitStore.current, running: [], groupPieces: true)
    expect(finishInReview.going.contains { $0.id == parent.id }
           && finishInReview.pieces[parent.id].map { SidebarProjects.visiblePieces($0, open: nil, contextOnly: false, expanded: true).map(\.id) } == [first.id, second.id],
           "a finish in review keeps its progress and all of its pieces even after every piece ends")
    try! splitStore.change(finish.id) { $0.state = .done }
    let finishedData = splitStore.current
    let finishedSplit = SidebarProjects.runningFirst(splitGroup, todo: finishedData, running: [], groupPieces: true)
    expect(finishedSplit.finished.map(\.id) == [parent.id] && finishedSplit.finishedChats.map(\.id) == [parent.id, first.id, second.id]
           && finishedSplit.pieces[parent.id]?.finished == 2 && finishedSplit.pieces[parent.id]?.rows.last?.state == .cancelled
           && finishedSplit.going.map(\.id) == [unsplit.id],
           "cleanup sees all three chats and progress counts a cancelled piece without changing its status")
    let selectedPieces = finishedSplit.pieces[parent.id].map { SidebarProjects.visiblePieces($0, open: second.id, contextOnly: true, expanded: false) } ?? []
    expect(SidebarProjects.visibleFinished(finishedSplit.finished, pieces: finishedSplit.pieces, open: second.id, searching: false).map(\.id) == [parent.id]
           && selectedPieces.map(\.id) == [second.id] && selectedPieces.map(\.number) == [2],
           "the finished context shared by folded and open folders shows the parent and the originally numbered piece without expanding the split")
    expect(SidebarProjects.visibleFinished(finishInReview.finished, pieces: finishInReview.pieces, open: second.id, searching: false).isEmpty,
           "a finished piece of an ongoing split does not show as finished context in a folded folder")
    try! splitStore.change(plan[1].id) { $0.state = .review }
    let awaiting = SidebarProjects.runningFirst(splitGroup, todo: splitStore.current, running: [], groupPieces: true)
    expect(awaiting.going.map(\.id) == [unsplit.id, parent.id] && awaiting.finishedChats.isEmpty,
           "a finish with a piece still waiting for review stays with ongoing work and is protected from cleanup")
    let liftedFinished = SidebarProjects.runningFirst(splitGroup, todo: finishedData, running: [first.id], groupPieces: true)
    expect(liftedFinished.running.map(\.id) == [parent.id] && liftedFinished.finishedChats.isEmpty
           && SidebarProjects.visibleFinished(liftedFinished.finished, pieces: liftedFinished.pieces, open: second.id, searching: false).isEmpty,
           "a split that is answering again stays out of the folded folder's finished context and cleanup")

    // Folds and pins are kept, in the test's own defaults; old pinned project chats pin their project once.
    // A path as the suite name keeps the plist in a temp folder; a plain name leaves an empty one in ~/Library/Preferences.
    let suiteFolder = NSTemporaryDirectory() + "ai-illuminati-sidebar-test-\(UUID().uuidString)"
    try! FileManager.default.createDirectory(atPath: suiteFolder, withIntermediateDirectories: true)
    let defaults = UserDefaults(suiteName: suiteFolder + "/defaults")!
    defer { try? FileManager.default.removeItem(atPath: suiteFolder) }
    let fold = SidebarFold(defaults: defaults)
    expect(!fold.piecesShown(parent.id, automatically: false) && fold.piecesShown(parent.id, automatically: true),
           "piece chats start folded and can open automatically")
    fold.togglePieces(parent.id, automatically: true)
    expect(!fold.piecesShown(parent.id, automatically: true), "a manual fold overrides automatic expansion")
    fold.togglePieces(parent.id, automatically: true)
    expect(fold.piecesShown(parent.id, automatically: false), "a manual expansion stays when automatic expansion ends")
    fold.toggle("recents"); fold.toggle("project." + common)
    fold.adoptPins(chats)
    expect(fold.pinnedProjects == [common], "a pinned project chat pins its project: \(fold.pinnedProjects)")
    fold.togglePin(common)
    fold.adoptPins(chats)
    expect(fold.pinnedProjects.isEmpty, "the pins are adopted once; unpinning stays")
    let again = SidebarFold(defaults: defaults)
    expect(!again.piecesShown(parent.id, automatically: false), "piece folding stays in memory")
    expect(again.isFolded("recents") && again.isFolded("project." + common) && !again.isFolded("pinned") && again.pinnedProjects.isEmpty,
           "folds and pins come back after a restart")
    // A deleted project's fold and pin are forgotten.
    again.togglePin(common); again.togglePin("other")
    again.forget(common)
    let forgotten = SidebarFold(defaults: defaults)
    expect(!forgotten.isFolded("project." + common) && forgotten.isFolded("recents") && forgotten.pinnedProjects == ["other"],
           "a deleted project's sidebar state is forgotten")

    // Every list starts at firstPage (3) and each "Show more" adds morePage (5); the open chat stays listed, nothing is saved.
    struct Row: Identifiable { let id: Int }
    let rows = (0..<25).map(Row.init)
    expect(SidebarFold.listed(rows, limit: 10, open: nil).map(\.id) == Array(0..<10), "the newest rows are listed")
    expect(SidebarFold.listed(rows, limit: 10, open: 20).map(\.id) == Array(0..<10) + [20], "an older open chat is listed too, alone")
    expect(SidebarFold.listed(Array(rows.prefix(3)), limit: 10, open: 1).count == 3, "a short list is listed whole")
    var folder = (0..<8).map { _ in Conversation() }
    folder[1].pinned = true
    folder[6].pinned = true
    let folderIDs = folder.map(\.id)
    let projectKey = SidebarFold.projectChatsPrefix + common
    func projectRows() -> (rows: [Conversation], total: Int, listed: Int) {
        SidebarFold.listedChats(folder, limit: again.limit(projectKey), open: folder[7].id)
    }
    expect(again.firstPage == 3 && again.morePage == 5, "missing preferences default to three rows and five more")
    expect(["recents", "unread", "search", "device.x", projectKey].allSatisfy { again.limit($0) == 3 }, "every paged list starts at three")
    let paged = projectRows()
    expect(paged.rows.map(\.id) == Array(folderIDs.prefix(3)) + [folderIDs[7]] && paged.total - paged.listed == 4,
           "a pin takes one place in the first rows, an older pin stays hidden, and only the open chat is added")
    again.showMore(projectKey)
    expect(again.limit(projectKey) == 8 && projectRows().rows.map(\.id) == folderIDs, "Show more adds five and lists the open chat once")
    again.showLess(projectKey)
    expect(projectRows().rows.map(\.id) == paged.rows.map(\.id), "Show less goes back to the first rows")
    again.showMore("recents"); again.showMore("recents")
    expect(again.limit("recents") == 13 && again.limit("device.x") == 3 && again.limit(projectKey) == 3, "Show more adds five to that list only")
    // Changed settings apply at once: lengthened lists start again at the new first rows, and Show more adds the new step.
    var updates = 0
    let observation = again.objectWillChange.sink { updates += 1 }
    again.firstPage = 4; again.morePage = 2
    expect(updates > 0 && again.limit("recents") == 4 && again.limit(projectKey) == 4, "a new first-rows setting applies to every list at once")
    observation.cancel()
    let resized = projectRows()
    expect(resized.listed == 5 && resized.total - resized.listed == 3, "the new first rows include the older open chat")
    again.showMore(projectKey)
    expect(again.limit(projectKey) == 6 && projectRows().listed == 7, "Show more adds the new step")
    let restarted = SidebarFold(defaults: UserDefaults(suiteName: suiteFolder + "/defaults")!)
    expect(restarted.firstPage == 4 && restarted.morePage == 2 && restarted.limit(projectKey) == 4,
           "both settings survive a new SidebarFold while lengths reset")
    again.showLess(projectKey)
    expect(projectRows().rows.map(\.id) == resized.rows.map(\.id), "Show less uses the new first rows")
    again.firstPage = 0; again.morePage = 0
    expect(again.firstPage == 1 && again.morePage == 1 && projectRows().listed == 2, "minimum is one row (plus the open chat) and one more")
    again.firstPage = 21; again.morePage = 21
    let reloaded = SidebarFold(defaults: defaults)
    expect(again.firstPage == 20 && again.morePage == 20 && reloaded.firstPage == 20 && reloaded.morePage == 20
           && projectRows().listed == folder.count, "maximum is twenty each and short lists fit whole")
    let oldDefaults = UserDefaults(suiteName: suiteFolder + "/old")!
    oldDefaults.set(9, forKey: "sidebar.projectPage")
    expect(SidebarFold(defaults: oldDefaults).firstPage == 3, "the old project-chat count is ignored")
    expect(Discussion.maxRunning == 5, "Working keeps its five-row limit")

    // ▶ on one project's board: only its drafts become ready.
    let start = TodoStore(url: todoStoreFile("sidebar-start"))
    let mine = try! start.add(title: "mine", project: main, projectName: "Main")
    let theirs = try! start.add(title: "theirs", project: other, projectName: "Other")
    start.startDrafts(lists: [mine.listID])
    expect(start.current.item(mine.id)?.state == .ready && start.current.item(theirs.id)?.state == .draft, "one project's start leaves the other drafts")
    start.startDrafts()
    expect(start.current.item(theirs.id)?.state == .ready, "the start on every project's board takes them all")
    print("PASS: sidebar by project (worktrees, pins, paging, active TODOs, finished chat visibility, split context, one project's start)")
}

// Photos and files on a TODO: copied in before saving, removed with it, refused while it runs, and given to the AI
// in its chat's folder (photos also with the message, once per chat).
func testTodoPause() {
    let a = ProjectBinding(root: "/tmp/todo-pause-a", common: "", remote: "", remoteURL: "")
    let b = ProjectBinding(root: "/tmp/todo-pause-b", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("pause")
    let store = TodoStore(url: url)
    let one = try! store.add(title: "one", project: a, projectName: "A")
    let two = try! store.add(title: "two", project: a, projectName: "A")
    let three = try! store.add(title: "three", project: a, projectName: "A")
    let other = try! store.add(title: "other", project: b, projectName: "B")
    let free = { (_: String) in false }
    let listA = one.listID
    store.startDrafts()
    try! store.change(one.id) { $0.state = .running }
    try! store.pause(lists: [listA])
    expect(TodoStore(url: url).current.list(listA)?.paused == true, "the pause is saved")
    try! store.change(one.id) { $0.state = .review }
    expect(store.current.eligible(held: free).map(\.title) == ["other"], "a paused list starts nothing; other lists go on: \(store.current.eligible(held: free).map(\.title))")
    expect(store.current.item(two.id)?.state == .ready, "paused TODOs stay ready")
    let late = try! store.add(title: "late", project: a, projectName: "A")
    expect(late.state == .draft, "a TODO added to a paused list is a draft")
    store.requestChanges(one.id, "again")
    expect(!store.current.eligible(held: free).contains { $0.id == one.id }, "a change request waits while paused")
    try! store.resume(lists: [listA])
    expect(store.current.eligible(held: free).map(\.title) == ["one", "other"], "resume goes on with the ready ones: \(store.current.eligible(held: free).map(\.title))")
    expect(store.current.item(late.id)?.state == .draft, "resume keeps drafts")

    // Stop after "two": "three" and "late" below it never start (one and two wait for the check, so three would be next).
    try! store.stop(after: two.id)
    expect(TodoStore(url: url).current.list(listA)?.stopAfter == two.id, "the stop point is saved")
    try! store.change(one.id) { $0.state = .review }
    try! store.change(two.id) { $0.state = .review }
    try! store.change(late.id) { $0.state = .ready }
    expect(store.current.eligible(held: free).map(\.title) == ["other"], "below the stop point nothing starts: \(store.current.eligible(held: free).map(\.title))")
    try! store.move(three.id, by: -1)
    expect(store.current.eligible(held: free).map(\.title) == ["three", "other"], "the stop point follows the board order")
    try! store.stop(after: two.id)
    expect(store.current.list(listA)?.stopAfter == nil && store.current.eligible(held: free).map(\.title) == ["three", "other"] && store.current.blockers(store.current.item(late.id)!) == [two.id, three.id], "the same TODO again lifts it; late waits for three above the reviewed two: \(store.current.eligible(held: free).map(\.title))")
    try! store.stop(after: two.id)
    try! store.delete(two.id)
    expect(store.current.list(listA)?.paused == true && store.current.list(listA)?.stopAfter == nil, "deleting the stop point keeps the list stopped")
    store.startDrafts(lists: [other.listID])
    expect(store.current.list(listA)?.paused == true, "▶ on another project leaves this pause")
    store.startDrafts(lists: [listA])
    expect(store.current.list(listA)?.paused == false, "▶ Start lifts the pause")
    try! store.pause()
    expect(store.current.lists.allSatisfy(\.paused) && store.current.eligible(held: free).isEmpty, "pause all")
    // Old files without the fields load as not paused.
    let old = Data(#"{"version":1,"lists":[{"id":"\#(UUID().uuidString)","title":"x","sequential":true,"waitForDone":false,"order":[]}],"items":[]}"#.utf8)
    let decoded = try! JSONDecoder().decode(TodoData.self, from: old)
    expect(decoded.lists.first?.paused == false && decoded.lists.first?.stopAfter == nil, "an old todos.json is not paused")
    print("PASS: TODO pause (list pause, stop point, resume, saved)")
}

// A list in order with drafts among ready TODOs: the ready ones go top to bottom, skipping the drafts (the board's
// one-click draft/ready capsule is setReady); dragging is move(_:before:) inside the list.
func testTodoMixedOrder() {
    let p = ProjectBinding(root: "/tmp/todo-mixed", common: "", remote: "", remoteURL: "")
    let other = ProjectBinding(root: "/tmp/todo-mixed-other", common: "", remote: "", remoteURL: "")
    let store = TodoStore(url: todoStoreFile("mixed"))
    let free = { (_: String) in false }
    let a = try! store.add(title: "A", project: p, projectName: "P")
    let b = try! store.add(title: "B", project: p, projectName: "P")
    let c = try! store.add(title: "C", project: p, projectName: "P")
    let elsewhere = try! store.add(title: "elsewhere", project: other, projectName: "O")
    let list = a.listID
    func order() -> [UUID] { store.current.ordered(list).map(\.id) }
    func blockers(_ id: UUID) -> [UUID] { store.current.blockers(store.current.item(id)!) }
    func eligible() -> [String] { store.current.eligible(held: free).map(\.title) }
    try! store.setReady(a.id, true); try! store.setReady(c.id, true)
    expect(store.current.item(b.id)?.state == .draft && blockers(c.id) == [a.id], "C waits for A, not for the draft B above it: \(blockers(c.id))")
    expect(eligible() == ["A"], "A first: \(eligible())")
    try! store.change(a.id) { $0.state = .running }
    expect(eligible().isEmpty, "C waits while A runs")
    try! store.change(a.id) { $0.state = .review }
    expect(eligible() == ["C"], "C starts after A although B, a draft, is between: \(eligible())")
    // B made ready while A still runs: B waits for A, and C now waits for B (the user's order holds).
    try! store.change(a.id) { $0.state = .running }
    try! store.setReady(b.id, true)
    expect(blockers(b.id) == [a.id] && blockers(c.id) == [b.id], "B waits for A, C for B: \(blockers(b.id)) \(blockers(c.id))")
    try! store.change(a.id) { $0.state = .review }
    expect(eligible() == ["B"], "B goes next: \(eligible())")
    try! store.setReady(b.id, false)
    expect(store.current.item(b.id)?.state == .draft && eligible() == ["C"], "back to draft: skipped again")
    // setReady only for a draft or a ready one.
    try! store.change(a.id) { $0.state = .running }
    do { try store.setReady(a.id, false); expect(false, "setReady on a running TODO is refused") } catch { expect(store.current.item(a.id)?.state == .running, "a running TODO stays running") }
    try! store.change(a.id) { $0.state = .review }
    // The stop point still holds by board order, also after a draft.
    try! store.stop(after: b.id)
    expect(store.current.stopped(store.current.item(c.id)!) && eligible().isEmpty, "stop after the draft B: C below it does not start")
    try! store.stop(after: b.id)
    expect(eligible() == ["C"], "the stop point lifted")
    // Circles through the order that skips drafts are still refused.
    do { try store.setAfter(a.id, [c.id]); expect(false, "A after C while C waits for A is a circle") } catch { expect(error as? TodoError == .cycle, "the circle error") }
    expect(store.current.item(a.id)?.after.isEmpty == true, "a refused circle changes nothing")

    // Link choices: the list's unfinished TODOs in board order with the board's numbers; linked ones always (to take off).
    func choices(_ id: UUID?, linked: [UUID], all: Bool = false) -> [String] {
        store.current.linkChoices(list, except: id, linked: linked, showingDone: all).map { ($0.number.map(String.init) ?? "-") + $0.item.title }
    }
    expect(choices(c.id, linked: []) == ["1A", "2B"], "A (review) and B (draft) of the same list, not C or elsewhere: \(choices(c.id, linked: []))")
    expect(choices(nil, linked: []) == ["1A", "2B", "3C"], "a new TODO: every open one: \(choices(nil, linked: []))")
    try! store.change(a.id) { $0.state = .done }
    expect(choices(c.id, linked: []) == ["1B"], "done A gone, B renumbered as the board shows it: \(choices(c.id, linked: []))")
    expect(choices(c.id, linked: [a.id, elsewhere.id]) == ["-A", "1B", "-elsewhere"], "linked done A and another list's TODO stay: \(choices(c.id, linked: [a.id, elsewhere.id]))")
    expect(choices(c.id, linked: [a.id], all: true) == ["1A", "2B"], "with done ones shown, A has its number: \(choices(c.id, linked: [a.id], all: true))")
    try! store.change(a.id) { $0.state = .review }

    // move(_:before:): in front of a TODO, to the end, a running one too, never into another list.
    try! store.move(c.id, before: a.id)
    expect(order() == [c.id, a.id, b.id], "in front of A: \(order())")
    try! store.move(c.id, before: nil)
    expect(order() == [a.id, b.id, c.id], "to the end")
    try! store.move(a.id, before: c.id)
    expect(order() == [b.id, a.id, c.id], "in front of C")
    try! store.move(a.id, before: a.id)
    expect(order() == [b.id, a.id, c.id], "in front of itself: nothing changes")
    try! store.change(a.id) { $0.state = .running }
    try! store.move(a.id, before: b.id)
    expect(order() == [a.id, b.id, c.id] && store.current.item(a.id)?.state == .running, "a running TODO may move (its place only)")
    do { try store.move(a.id, before: elsewhere.id); expect(false, "not into another list") } catch { expect(order() == [a.id, b.id, c.id], "another list's TODO is refused") }
    try! store.change(a.id) { $0.state = .review }
    try! store.setAfter(c.id, [a.id])
    do { try store.move(c.id, before: a.id); expect(false, "a move that makes a circle is refused") }
    catch { expect(error as? TodoError == .cycle && order() == [a.id, b.id, c.id], "the circle is refused and the order kept: \(order())") }
    expect(TodoStore(url: store.url).current.ordered(list).map(\.id) == order(), "the new order is saved")
    print("PASS: TODO mixed order (ready ones skip drafts, setReady, stop point, circles, move before)")
}

// The chat side for testTodoStartRace: `meanwhile` runs while the scheduler is between reading a TODO and starting it
// (where todo_edit on the tool thread or the board may change it).
private final class RaceChats: TodoChats {
    let changed = PassthroughSubject<Void, Never>()
    var answering: Set<UUID> = []
    var answeringChanged: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }
    var maxAnswering = 3
    var importing = false
    var chats: [ProjectChatSummary] = []
    var questions: [String] = []
    var meanwhile: (() -> Void)?
    let base: URL
    init(base: URL) { self.base = base }
    func crew(lock: EnterpriseLock?, allowed: [String], local: Bool) -> (lead: Account, reviewer: Account?)? { (Account(id: "race-lead", provider: .claude, name: "Lead"), nil) }
    func noCrew(_ allowed: [String], lock: EnterpriseLock?) -> String { "nobody" }
    func addChat(_ project: ProjectBinding, title: String, lock: EnterpriseLock?) -> UUID {
        let id = UUID()
        chats.append(ProjectChatSummary(id: id, updatedAt: Date(), project: project, lock: lock, enterprise: false, openTurn: nil))
        meanwhile?(); meanwhile = nil
        return id
    }
    func setCrew(room: UUID, members: [String], lead: String) {}
    func folder(_ room: UUID) -> URL { base.appendingPathComponent(room.uuidString) }
    func sentPhotos(_ room: UUID) -> Set<UUID> { [] }
    func start(room: UUID, question: String, photos: [TodoPhoto], review: Bool, extra: String) -> String? { questions.append(question); answering.insert(room); return nil }
    func ended(_ room: UUID) -> TodoTurnEnd { TodoTurnEnd() }
    func stop(_ room: UUID) { answering.remove(room) }
}

// A TODO changed while the scheduler starts it: never started with the old text, never started as a draft; the
// chat made for it is kept for the next try.
func testTodoStartRace() {
    let p = ProjectBinding(root: "/tmp/todo-race", common: "", remote: "", remoteURL: "")
    let store = TodoStore(url: todoStoreFile("race"))
    let chats = RaceChats(base: URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-race-chats"))
    let scheduler = TodoScheduler(chats: chats, store: store)
    scheduler.held = { _ in false }
    let item = try! store.add(title: "old title", project: p, projectName: "P")
    try! store.setReady(item.id, true)
    chats.meanwhile = { _ = try! store.editForAI(item.id, title: "new title", detail: nil, askFirst: nil, organization: nil) }
    scheduler.tick()
    let room = store.current.item(item.id)?.room
    expect(chats.questions.isEmpty && store.current.item(item.id)?.state == .ready && room != nil, "changed meanwhile: not started with the old text")
    scheduler.tick()
    expect(chats.questions.count == 1 && chats.questions[0].contains("new title") && !chats.questions[0].contains("old title")
           && store.current.item(item.id)?.state == .running && store.current.item(item.id)?.room == room, "the next try sends the new text in the same chat")
    let second = try! store.add(title: "second", project: ProjectBinding(root: "/tmp/todo-race-2", common: "", remote: "", remoteURL: ""), projectName: "Q")
    try! store.setReady(second.id, true)
    chats.meanwhile = { try! store.setReady(second.id, false) }
    scheduler.tick()
    expect(store.current.item(second.id)?.state == .draft && chats.questions.count == 1, "made a draft meanwhile: not started")
    print("PASS: TODO start race (changed or made a draft while starting: not started with the old state)")
}

func testTodoEdit() {
    let a = ProjectBinding(root: "/tmp/todo-edit", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("edit")
    let store = TodoStore(url: url)
    let item = try! store.add(title: "old", detail: "old details", project: a, projectName: "A")
    try! store.edit(item.id, title: "  new  ", detail: " new details ", askFirst: true)
    let now = store.current.item(item.id)!
    expect(now.title == "new" && now.detail == "new details" && now.askFirst && now.state == .draft, "a draft is edited (trimmed): \(now.title) / \(now.detail)")
    expect(TodoStore(url: url).current.item(item.id)?.title == "new", "the edit is saved")
    try! store.edit(item.id, title: "   ", detail: "x", askFirst: false)
    expect(store.current.item(item.id)?.title == "new", "an empty title changes nothing")
    try! store.change(item.id) { $0.state = .ready }
    try! store.edit(item.id, title: "ready edit", detail: "", askFirst: false)
    expect(store.current.item(item.id)?.title == "ready edit", "a ready TODO is edited too")
    for state in [TodoItem.State.running, .review, .done, .needsYou, .cancelled] {
        try! store.change(item.id) { $0.state = state }
        do { try store.edit(item.id, title: "no", detail: "", askFirst: false); expect(false, "no edit when \(state)") }
        catch { expect(error as? TodoError == .notEditable && store.current.item(item.id)?.title == "ready edit", "editing is refused when \(state)") }
    }

    // The TODO open for editing is not started; once the edit ends it is.
    try! store.change(item.id) { $0.state = .ready }
    let scheduler = TodoScheduler(discussion: Discussion(model: AppModel()), store: store)
    scheduler.held = { _ in false }
    scheduler.editing = item.id
    scheduler.tick()
    expect(store.current.item(item.id)?.state == .ready && (scheduler.waiting?.contains("edited") == true || scheduler.waiting?.contains("고치는") == true),
           "the TODO being edited is not started: \(scheduler.waiting ?? "-")")
    scheduler.editing = nil
    scheduler.tick()
    expect(scheduler.waiting?.contains("edited") != true && scheduler.waiting?.contains("고치는") != true, "once the edit ends it may start: \(scheduler.waiting ?? "-")")
    print("PASS: TODO edit (draft and ready only, trimmed, saved; refused once taken)")
}

func testTodoAttachments() {
    let project = ProjectBinding(root: "/tmp/todo-files", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("files")
    let store = TodoStore(url: url)
    let sources = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-tests/sources")
    try? FileManager.default.removeItem(at: sources)
    try! FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    let note = sources.appendingPathComponent("notes.txt"), photo = sources.appendingPathComponent("shot.png")
    try! "read me".write(to: note, atomically: true, encoding: .utf8)
    let canvas = NSImage(size: NSSize(width: 8, height: 8)); canvas.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); canvas.unlockFocus()
    try! NSBitmapImageRep(data: canvas.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: photo)

    let item = try! store.add(title: "with files", detail: "see the shot", files: [note, photo], project: project, projectName: "F")
    expect(item.attachments.map(\.name) == ["notes.txt", "shot.png"] && item.attachments.map(\.image) == [false, true], "attachments are kept with names and kinds: \(item.attachments)")
    expect(item.attachments.allSatisfy { FileManager.default.fileExists(atPath: store.file(item.id, $0).path) } && FileManager.default.fileExists(atPath: note.path), "files are copied in; the originals stay")
    expect(TodoStore(url: url).current.item(item.id)?.attachments == item.attachments, "attachments are saved and read back")
    expect(TodoStore.safeName("../../.secret/x:y") == "_.._.secret_x_y" && TodoStore.safeName("...") == "file", "a name stays one plain file name: \(TodoStore.safeName("../../.secret/x:y"))")
    let long = TodoStore.safeName(String(repeating: "가", count: 120) + ".png")
    expect(long.utf8.count <= TodoStore.maxNameBytes && long.hasSuffix(".png") && (UUID().uuidString + "-" + long).utf8.count <= 255,
           "a long Korean name fits in bytes with its extension: \(long.utf8.count)")
    do { try store.attach(item.id, files: [sources]); expect(false, "a folder is refused") } catch { expect(store.current.item(item.id)?.attachments.count == 2, "a refused attachment changes nothing") }
    do { _ = try store.add(title: "many", files: Array(repeating: note, count: TodoStore.maxAttachments + 1), project: project, projectName: "F"); expect(false, "too many") } catch {}
    // Running: no changes to its files.
    try! store.change(item.id) { $0.state = .running }
    do { try store.attach(item.id, files: [note]); expect(false, "no attaching while running") } catch { expect(error as? TodoError == .busy, "attaching while running is refused") }
    do { try store.detach(item.id, item.attachments[0].id); expect(false, "no removing while running") } catch {}
    try! store.change(item.id) { $0.state = .ready }
    try! store.detach(item.id, item.attachments[0].id)
    expect(store.current.item(item.id)?.attachments.map(\.name) == ["shot.png"] && !FileManager.default.fileExists(atPath: store.file(item.id, item.attachments[0]).path), "removing an attachment removes its copy")
    try! store.attach(item.id, files: [note])

    // Delivery: into the chat's folder, listed in the question; the photo once per chat.
    let saved = TodoStore.shared
    TodoStore.shared = store
    defer { TodoStore.shared = saved }
    let chat = Discussion(model: AppModel())
    let scheduler = TodoScheduler(discussion: chat, store: store)
    let room = chat.addProjectChat(project, title: "files", open: false)
    let current = store.current.item(item.id)!
    let first = try! scheduler.deliver(current, room: room)
    expect(first.paths.count == 2 && first.paths.allSatisfy { $0.hasPrefix(ChatFolders.folder(room).path + "/") && FileManager.default.fileExists(atPath: $0) },
           "attachments go into the TODO chat's folder: \(first.paths)")
    expect(first.photos.map(\.id) == [current.attachments.first { $0.image }!.id], "the photo goes with the message, under its attachment's ID")
    let question = TodoScheduler.question(current, files: first.paths)
    expect(question.contains("see the shot") && first.paths.allSatisfy(question.contains), "the question lists where the files are")
    // The chat side sends it as a picture of that chat, under the same ID (TodoChatsApp `start`).
    let images = first.photos.compactMap { try? ImageStore.importImage(Data(contentsOf: $0.file), name: $0.name, conversationID: room, id: $0.id) }
    expect(images.map(\.id) == first.photos.map(\.id), "the photo becomes the chat's picture under the attachment's ID")
    chat.change(room, save: false) { c in var turn = ChatTurn(question: question); turn.images = images; c.turns.append(turn) }
    let again = try! scheduler.deliver(current, room: room)
    expect(again.paths == first.paths && again.photos.isEmpty, "a retry in the same chat reuses the copies and does not send the photo again")
    try! store.delete(item.id)
    expect(!FileManager.default.exists(store.folder(item.id)) && FileManager.default.fileExists(atPath: first.paths[0]), "deleting the TODO removes its files; the chat keeps its copies")
    print("PASS: TODO attachments (copied in, saved, safe names, limits, refused while running, removed, delivered to the chat once)")
}

private extension FileManager { func exists(_ url: URL) -> Bool { fileExists(atPath: url.path) } }

// Dragging a chat onto a project folder (SidebarProjects.moveRefusal/moved): which chats may go, and the link they get.
func testMoveChatToProject() {
    let repo = ProjectBinding(root: "/tmp/move-repo", common: "/tmp/move-repo/.git", remote: "origin", remoteURL: "")
    let other = ProjectBinding(root: "/tmp/move-other", common: "/tmp/move-other/.git", remote: "origin", remoteURL: "")
    func chat(_ title: String, _ project: ProjectBinding?) -> Conversation {
        var c = Conversation(); c.title = title
        c.turns = [ChatTurn(question: "hi")]
        if let project { c.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], project: project) }
        return c
    }
    let member = chat("member", repo), plain = chat("plain", nil), elsewhere = chat("elsewhere", other)
    let todoChat = chat("TODO · x", nil)
    var data = TodoData()
    var item = TodoItem(listID: UUID(), title: "x"); item.room = todoChat.id
    data.items.append(item)
    let group = SidebarProjects.group([member, plain, elsewhere, todoChat], todo: data, pinned: []).projects.first { $0.id == repo.common }!
    func refused(_ c: Conversation, running: Bool = false, mode: Int = 0, todo: TodoData? = nil) -> Bool {
        SidebarProjects.moveRefusal(c, into: group, todo: todo ?? data, running: running, mode: mode) != nil
    }
    expect(!refused(plain) && !refused(elsewhere), "a plain chat and another project's chat can move in")
    expect(refused(member), "a chat already in the project does not move")
    expect(refused(todoChat), "a TODO's chat stays with its TODO")
    expect(refused(plain, running: true) && refused(plain, mode: 1), "not while answering, and only plain chats")
    var locked = plain; locked.enterpriseLock = EnterpriseLock(organization: "acme", name: "Acme", lockedAt: Date())
    expect(refused(locked), "an Enterprise chat does not go into an open project")

    // The link: the project's root first and writable, other linked files kept, the earlier project's root gone.
    var linked = elsewhere.workspace!
    linked.roots.append(WorkspaceRoot(path: "/tmp/notes.txt", directory: false))
    linked.projectRunID = UUID()
    let moved = SidebarProjects.moved(linked, to: repo)
    expect(moved.project == repo && moved.roots.map(\.path) == ["/tmp/move-repo", "/tmp/notes.txt"] && moved.roots[0].writable == true
           && moved.projectRunID == nil, "moved link: \(moved.roots.map(\.path))")
    expect(SidebarProjects.moved(nil, to: repo).roots.map(\.path) == ["/tmp/move-repo"], "a chat with nothing linked gets the project root")
    expect(SidebarProjects.group([SidebarProjects.moved(nil, to: repo)].map { w -> Conversation in var c = plain; c.workspace = w; return c }, todo: TodoData(), pinned: [])
           .projects.first?.id == repo.common, "the moved chat shows under the project's folder")
    print("PASS: move chat to project (who may move, the new link, shows in the folder)")
}

// The project row's new-chat button: the project's blank chat opens again (one per project), extra blank ones go,
// pinned and named ones are reused but never removed; TODO, answering and differently locked chats are never reused;
// the loose new chat is as before.
func testReuseBlankProjectChat() {
    func project(_ name: String) -> ProjectBinding {
        let root = AccountStore.home + "/reuse-\(name)-" + UUID().uuidString
        return ProjectBinding(root: root, common: root + "/.git", remote: "origin", remoteURL: "")
    }
    let a = project("a"), b = project("b"), c = project("c"), d = project("d"), e = project("e")
    let chat = Discussion(model: AppModel())
    var todo = TodoData()
    func group(_ p: ProjectBinding) -> ProjectGroup {
        SidebarProjects.group(chat.listedConversations, todo: todo, pinned: []).projects.first { $0.id == SidebarProjects.key(p) }
            ?? ProjectGroup(id: SidebarProjects.key(p), name: "x", bindings: [p], lists: [], chats: [], todoRooms: [], pinned: false, updatedAt: .distantPast)
    }
    func press(_ p: ProjectBinding, lock: EnterpriseLock? = nil) -> UUID { chat.openOrAddProjectChat(group(p), p, lock: lock, todo: todo) }
    func chats(_ p: ProjectBinding) -> [Conversation] { chat.conversations.filter { $0.workspace?.project.map(SidebarProjects.key) == SidebarProjects.key(p) } }
    func blanks(_ p: ProjectBinding) -> [Conversation] { chats(p).filter { $0.turns.isEmpty } }
    func saved(_ id: UUID) -> Bool { ChatStore.loadAll().contains { $0.id == id } }

    let first = press(a)
    chat.draft = "typing"
    let again = press(a), third = press(a)
    expect(first == again && again == third && chat.currentID == first && blanks(a).count == 1, "three presses: one blank chat, the same one open")
    expect(chat.draft == "typing", "pressing again on the open blank chat keeps the draft")
    chat.draft = ""

    let other = press(b)
    expect(other != first && blanks(b).count == 1 && blanks(a).map(\.id) == [first], "another project gets its own; the first project's stays")

    chat.change(first, save: true) { $0.turns = [ChatTurn(question: "hi")] }
    let next = press(a)
    expect(next != first && chat.conversation(first).turns.count == 1 && blanks(a).map(\.id) == [next], "after a message a new chat starts")

    // The loose new chat: still one blank, also after a blank project chat was open.
    chat.newConversation(); chat.newConversation(); chat.newConversation()
    expect(chat.conversations.filter { !$0.hasContent }.count == 1 && chat.current.workspace == nil, "the loose new chat stays one")

    // A blank TODO chat (default title) is never reused or removed.
    let todoRoom = chat.addChat(c, title: L("새 대화", "New chat"), lock: nil)
    var item = TodoItem(listID: UUID(), title: "x"); item.room = todoRoom
    todo.items.append(item)
    let notTodo = press(c)
    expect(notTodo != todoRoom && chat.conversations.contains { $0.id == todoRoom } && saved(todoRoom), "a TODO's blank chat stays its own")
    let keepTodo = press(c)
    expect(keepTodo == notTodo && chat.conversations.contains { $0.id == todoRoom }, "pressing again does not merge it")

    // Blank chats piled up before: one press leaves the newest; pinned and named ones stay.
    let piled = (0..<3).map { _ in chat.addProjectChat(d, title: L("새 대화", "New chat"), open: false) }
    for (i, id) in piled.enumerated() { chat.change(id) { $0.updatedAt = Date(timeIntervalSinceNow: Double(i - 10)) } }
    let pinned = chat.addProjectChat(d, title: "New chat", open: false), named = chat.addProjectChat(d, title: "Plan", open: false)
    chat.change(pinned, save: true) { $0.pinned = true }
    for id in [pinned, named] { chat.change(id) { $0.updatedAt = Date(timeIntervalSinceNow: -100) } }
    let kept = press(d)
    expect(kept == piled[2] && chat.currentID == kept, "the newest piled blank chat opens")
    expect(Set(chats(d).map(\.id)) == [piled[2], pinned, named] && !saved(piled[0]) && !saved(piled[1]) && saved(pinned) && saved(named),
           "the other blank chats are deleted; pinned and named ones stay")
    let f = project("f"), onlyNamed = chat.addProjectChat(f, title: "Plan", open: false)
    expect(press(f) == onlyNamed && chats(f).count == 1, "a named blank chat is still reused, not added to")

    // Not reused: an answering chat or one under another lock.
    let busy = press(e)
    chat.runningRooms.insert(busy)
    let notBusy = press(e)
    chat.runningRooms.remove(busy)
    expect(notBusy != busy, "an answering chat is not reused")
    let lock = EnterpriseLock(organization: "acme", name: "Acme", lockedAt: Date())
    let locked = press(e, lock: lock)
    expect(locked != busy && locked != notBusy && chat.conversation(locked).enterpriseLock == lock, "a project now locked gets a locked chat")
    expect(press(e, lock: lock) == locked, "and reuses it while locked")

    chat.removeChats(chat.conversations.filter { [a, b, c, d, e, f].map(SidebarProjects.key).contains($0.workspace?.project.map(SidebarProjects.key) ?? "") })
    print("PASS: reuse blank project chat (one per project, kept draft, after a message, loose new chat, TODO chats, piled blanks, pinned/named kept, busy, lock)")
}

// The AIs picked for a project's TODOs: saved with the list (old files: automatic), only they work and review,
// never a fallback to the others, and the reason shown when none of them can.
func testTodoCrew() {
    let a = ProjectBinding(root: "/tmp/todo-crew", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("crew")
    let store = TodoStore(url: url)
    let item = try! store.add(title: "pick", project: a, projectName: "A")
    let listID = item.listID
    let old = try! JSONSerialization.data(withJSONObject: ["id": listID.uuidString, "title": "A"])
    expect(try! JSONDecoder().decode(TodoList.self, from: old).accounts.isEmpty, "an old list is automatic")
    let plain = String(data: try! TodoStore.encoder.encode(store.current.list(listID)!), encoding: .utf8)!
    expect(!plain.contains("accounts"), "automatic is not written")
    try! store.setList(listID, accounts: ["c2", "x1", "c2", ""])
    expect(TodoStore(url: url).current.list(listID)?.accounts == ["c2", "x1"], "the picked accounts are saved, once each")

    let model = AppModel()
    model.accounts = [Account(id: "c1", provider: .claude, name: "Claude One"), Account(id: "c2", provider: .claude, name: "Claude Two"),
                      Account(id: "x1", provider: .codex, name: "Codex One"), Account(id: "g1", provider: .gemini, name: "Gemini")]
    func left(_ five: Double, _ week: Double) -> AIUsage {
        var u = AIUsage(name: "x"); u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: nil); return u
    }
    model.latestUsage = ["c1": left(100, 100), "c2": left(60, 60), "x1": left(50, 50), "g1": left(100, 100)]
    let discussion = Discussion(model: model)
    let scheduler = TodoScheduler(discussion: discussion, store: store)
    let auto = scheduler.crew()
    expect(auto?.lead.id == "c1" && auto?.reviewer?.id == "g1", "automatic: the most left works, the other kind with the most left reviews (Gemini too)")
    // A local-ok TODO (stage 6): a model on this Mac with hands leads and the cloud crew's lead reviews and commits;
    // without such a model, or for a TODO that is not local-ok, the usual crew. The flag is saved only when set.
    let localModel = Account(id: "l1", provider: .ollama, name: "Qwen")
    model.accounts.append(localModel)
    LocalHands.set(false, for: localModel)   // hands are on unless turned off (stage 8)
    expect(scheduler.crew(local: true)?.lead.id == "c1", "local-ok without a local model with hands: the usual crew")
    LocalHands.set(true, for: localModel)
    let localCrew = scheduler.crew(local: true)
    expect(localCrew?.lead.id == "l1" && localCrew?.reviewer?.id == "c1" && scheduler.crew()?.lead.id == "c1",
           "local-ok: the local model with hands leads, a cloud AI reviews; other TODOs keep the cloud crew: \(localCrew.map { $0.lead.id } ?? "-")")
    LocalHands.set(false, for: localModel)
    model.accounts.removeLast()
    expect(!String(data: try! TodoStore.encoder.encode(store.current.item(item.id)!), encoding: .utf8)!.contains("localOK"), "local-ok is not written when off")
    try! store.change(item.id) { $0.localOK = true }
    expect(TodoStore(url: url).current.item(item.id)?.localOK == true, "local-ok is saved")
    try! store.change(item.id) { $0.localOK = false }
    let list = store.current.list(listID)!
    let picked = scheduler.crew(for: list)
    expect(picked?.lead.id == "c2" && picked?.reviewer?.id == "x1", "picked: only those work and review: \(picked.map { $0.lead.id } ?? "-")")
    try! store.setList(listID, accounts: ["c2"])
    let one = scheduler.crew(for: store.current.list(listID)!)
    expect(one?.lead.id == "c2" && one?.reviewer == nil, "one picked: it works without a review")
    model.latestUsage["c2"] = left(5, 60)
    expect(scheduler.crew(for: store.current.list(listID)!) == nil, "a picked AI under 10% waits, the others do not step in")
    expect(TodoScheduler.noCrew(["c2"], accounts: model.accounts, lock: nil).contains("10%"), "the reason is the usage")
    expect(!TodoScheduler.noCrew(["gone"], accounts: model.accounts, lock: nil).contains("10%"), "a removed account has its own reason")
    let lock = EnterpriseLock(organization: "school", name: "School", lockedAt: Date())
    expect(!TodoScheduler.noCrew(["c2"], accounts: model.accounts, lock: lock).contains("10%"), "an Enterprise lock has its own reason")

    // The scheduler: the picked AI waits; the TODO is not started by another.
    try! store.change(item.id) { $0.state = .ready }
    scheduler.held = { _ in false }
    scheduler.tick()
    expect(store.current.item(item.id)?.state == .ready && scheduler.waiting?.contains("10%") == true, "the scheduler waits for the picked AI: \(scheduler.waiting ?? "-")")
    // The picker's lock is the next TODO's, as the start uses: a finished first TODO does not decide it.
    let school = Account(id: "s1", provider: .claude, name: "Claude (학교)")
    let other = Account(id: "o1", provider: .codex, name: "ChatGPT (회사)")
    model.accounts += [school, other]
    let lockedChat = discussion.addProjectChat(a, title: "locked", open: false, lock: EnterpriseLock(organization: Enterprise.organization(other.name), name: "회사", lockedAt: Date()))
    try! store.change(item.id) { $0.state = .done }
    let next = try! store.add(title: "next", project: a, projectName: "A", originRoom: lockedChat)
    try! store.change(next.id) { $0.state = .draft }
    expect(scheduler.lock(for: store.current.list(listID)!)?.organization == Enterprise.organization(other.name),
           "the picker uses the next TODO's lock")
    try! store.setList(listID, accounts: [])
    expect(store.current.list(listID)?.accounts.isEmpty == true, "back to automatic")
    print("PASS: TODO crew (picked AIs saved, only they work, no fallback, reasons)")
}

// The TODO bar near a reset (AutoPick.need/surplus): lower only for TODOs and only close to a reset, never above 10%;
// chats keep 10%; the most surplus works first; the waiting text says the bar in use. Fixed `now`, made-up readings only.
func testTodoUsageBar() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func window(_ left: Double, in seconds: TimeInterval?) -> UsageWindow { UsageWindow(usedPercent: 100 - left, resetsAt: seconds.map { now.addingTimeInterval($0) }) }
    func weekNeed(_ days: Double?, _ purpose: AutoPick.Purpose = .todo) -> Double {
        AutoPick.need(window: window(50, in: days.map { $0 * 86400 }), kind: .weekly, purpose: purpose, now: now)
    }
    expect(weekNeed(3) == 10 && weekNeed(2) == 10 && weekNeed(1) == 5 && weekNeed(0.5) == 3 && weekNeed(nil) == 10, "weekly bar: 3 d 10, 2 d 10, 1 d 5, half a day 3, no reset 10")
    expect(AutoPick.need(window: nil, kind: .weekly, purpose: .todo, now: now) == 10 && weekNeed(-0.1) == 10, "no window or a reset already past: 10")
    func fiveNeed(_ minutes: Double) -> Double { AutoPick.need(window: window(50, in: minutes * 60), kind: .fiveHour, purpose: .todo, now: now) }
    expect(fiveNeed(61) == 10 && fiveNeed(59) == 3, "5-hour bar: 61 min 10, 59 min 3")
    expect(weekNeed(0.5, .chat) == 10 && AutoPick.need(window: window(50, in: 600), kind: .fiveHour, purpose: .chat, now: now) == 10, "chats keep 10%")
    expect(AutoPick.need(window: window(50, in: 43200), kind: .weekly, purpose: .todo, now: now, checkedAt: now.addingTimeInterval(-1800)) == 10
           && AutoPick.need(window: window(50, in: 43200), kind: .weekly, purpose: .todo, now: now, checkedAt: now.addingTimeInterval(-1700)) == 3,
           "a reading 30 minutes old keeps 10%")

    func usage(five: Double = 100, week: Double, resetIn: TimeInterval?) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = window(five, in: 4 * 3600); u.weekly = window(week, in: resetIn); return u
    }
    // Just the bar left passes (>=); a bit less does not; a chat still needs 10%.
    expect(AutoPick.enough(usage(week: 3, resetIn: 43200), purpose: .todo, now: now) && !AutoPick.enough(usage(week: 2.9, resetIn: 43200), purpose: .todo, now: now)
           && !AutoPick.enough(usage(week: 3, resetIn: 43200), purpose: .chat, now: now), "exactly the bar passes; chats still need 10%")
    let a = Account(id: "bar-a", provider: .claude, name: "Claude A"), b = Account(id: "bar-b", provider: .codex, name: "Codex B")
    var levels = ["bar-a": usage(week: 70, resetIn: 43200), "bar-b": usage(week: 72, resetIn: 5 * 86400)]
    expect(AutoPick.surplus(usage: levels["bar-a"], purpose: .todo, now: now) == 67 && AutoPick.surplus(usage: levels["bar-b"], purpose: .todo, now: now) == 62, "surplus 67 and 62")
    let crew = AutoPick.todoCrew([b, a], usage: levels, lock: nil, allowed: [], now: now)
    expect(crew?.lead.id == "bar-a" && crew?.reviewer?.id == "bar-b", "the most surplus works first (close reset, much left)")
    levels["bar-b"] = usage(week: 67 + 10, resetIn: 5 * 86400)   // same surplus: the most weekly left
    expect(AutoPick.todoCrew([a, b], usage: levels, lock: nil, allowed: [], now: now)?.lead.id == "bar-b", "same surplus: the most weekly left first")
    levels = ["bar-a": usage(week: 4, resetIn: 43200), "bar-b": usage(week: 8, resetIn: 5 * 86400)]
    expect(AutoPick.todoCrew([a, b], usage: levels, lock: nil, allowed: [], now: now).map { $0.lead.id == "bar-a" && $0.reviewer == nil } == true, "4% left half a day before the reset takes a TODO; 8% five days before does not")
    expect(AutoPick.choose([a, b], usage: levels, lock: nil, current: nil)?.id == "bar-b", "a chat is not lowered: nobody has 10%, the most left answers as before")

    // The waiting text shows the lowest bar of the accounts that could take it, from the function.
    let bar = AutoPick.todoBar([a, b], usage: ["bar-a": usage(week: 1, resetIn: 86400), "bar-b": usage(week: 1, resetIn: 5 * 86400)], now: now)
    expect(bar.percent == "5%" && bar.note.contains("1"), "the bar in use: \(bar.percent)\(bar.note)")
    let text = TodoScheduler.noCrew([], accounts: [a, b], lock: nil, percent: bar.percent, note: bar.note)
    expect(text.contains("5%") && text.contains(bar.note), "the waiting text says it: \(text)")
    expect(AutoPick.todoBar([a, b], usage: ["bar-a": usage(week: 1, resetIn: nil)], now: now).percent == "10%", "no reset time: 10%")
    expect(AutoPick.todoBar([a], usage: ["bar-a": usage(week: 1, resetIn: 1.1 * 86400)], now: now).percent == "5.5%", "a bar between whole numbers is shown as it is (5.5%, not 6%)")
    print("PASS: TODO usage bar near a reset (need, surplus order, chats unchanged, waiting text)")
}

// Chat Auto by reset pace (AutoPick.choose rank: .resetPace, through AccountRule since 2/5): the weekly left above 10% per
// day to its reset, so an account that resets soon spends its limit first; no weekly limit (school Claude) counts 90;
// Enterprise within 90% of the best; current kept at 10% (a new message moves over twice its pace); fallback, Peer.choose
// and todoCrew unchanged. Fixed `now`, made-up readings only.
func testChatResetPace() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86400
    func window(_ left: Double, in seconds: TimeInterval?) -> UsageWindow { UsageWindow(usedPercent: 100 - left, resetsAt: seconds.map { now.addingTimeInterval($0) }) }
    func usage(five: Double = 50, week: Double?, resetIn: TimeInterval?, checked: TimeInterval? = nil) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = window(five, in: 3 * 3600); u.weekly = week.map { window($0, in: resetIn) }
        u.checkedAt = checked.map { now.addingTimeInterval(-$0) }; return u
    }
    func pick(_ accounts: [Account], _ levels: [String: AIUsage], current: String? = nil) -> String? {
        AutoPick.choose(accounts, usage: levels, lock: nil, current: current, rank: .resetPace, now: now)?.id
    }
    func near(_ x: Double, _ y: Double) -> Bool { abs(x - y) < 1e-6 }
    let a = Account(id: "pace-a", provider: .claude, name: "Claude A", dir: nil, school: false)
    let b = Account(id: "pace-b", provider: .codex, name: "Codex B", dir: nil, school: false)
    let school = Account(id: "pace-s", provider: .claude, name: "Claude (학교)", dir: nil)
    let schoolCodex = Account(id: "pace-sc", provider: .codex, name: "ChatGPT (학교)", dir: nil, school: true)
    expect(school.isSchool && schoolCodex.isSchool && !a.isSchool && !b.isSchool, "school accounts by name or setting")

    // 1. New chat: A resets in a day (pace 40) beats B with more left but six days to go (11.7); the old rank still picks B.
    var levels = ["pace-a": usage(week: 50, resetIn: day), "pace-b": usage(week: 80, resetIn: 6 * day)]
    expect(near(AutoPick.pace(levels["pace-a"], now: now), 40) && near(AutoPick.pace(levels["pace-b"], now: now), 70.0 / 6), "pace 40 and 11.7")
    expect(pick([b, a], levels) == "pace-a", "new chat: the account that resets soon goes first")
    expect(AutoPick.choose([b, a], usage: levels, lock: nil, current: nil, now: now)?.id == "pace-b", "the default rank (reviewers, meetings) still takes the most weekly left")

    // 2. The current account stays while both limits keep 10% (exactly 10 passes), and is chosen again under it.
    levels["pace-b"] = usage(five: 10, week: 80, resetIn: 6 * day)
    expect(pick([a, b], levels, current: "pace-b") == "pace-b", "current kept at exactly 10% of the 5-hour limit")
    levels["pace-b"] = usage(five: 80, week: 10, resetIn: 6 * day)
    expect(pick([a, b], levels, current: "pace-b") == "pace-b", "current kept at exactly 10% of the weekly limit")
    levels["pace-b"] = usage(five: 9.9, week: 80, resetIn: 6 * day)
    expect(pick([a, b], levels, current: "pace-b") == "pace-a", "under 10%: chosen again (A)")

    // 3. Under 6 hours counts as 6 hours; a reset already past is 100% left over 7 days, not a jump ahead of everyone.
    expect(near(AutoPick.pace(usage(week: 30, resetIn: 600), now: now), 80), "10 minutes to the reset counts as 0.25 day (80)")
    let past = usage(week: 30, resetIn: -60)
    expect(AutoPick.weekly(past, now: now) == 100 && near(AutoPick.pace(past, now: now), 90.0 / 7), "a reset already past: 100% left, 7 days")
    expect(pick([b, a], ["pace-a": usage(week: 50, resetIn: day), "pace-b": past]) == "pace-a", "a freshly reset account does not jump ahead")

    // 4. School Claude (no weekly limit) counts 90: first while its 5-hour has 10%, out at 9.9%, first again once back.
    let noWeekly = { (five: Double) in usage(five: five, week: nil, resetIn: nil) }
    levels = ["pace-a": usage(week: 50, resetIn: day), "pace-s": noWeekly(10)]
    expect(AutoPick.pace(levels["pace-s"], now: now) == 90 && pick([a, school], levels) == "pace-s", "school 90 before personal 40")
    levels["pace-s"] = noWeekly(9.9)
    expect(pick([a, school], levels, current: "pace-s") == "pace-a", "school under 10% of its 5-hour: personal takes over")
    levels["pace-s"] = noWeekly(60)
    expect(pick([a, school], levels) == "pace-s" && pick([a, school], levels, current: "pace-a") == "pace-a",
           "5-hour back: a new choice takes school again; a current account with enough stays")

    // 5. School 90 against personal 100 (60% in 12 h): school (within 90%); against 120 (70% in 12 h): personal.
    levels["pace-a"] = usage(week: 60, resetIn: day / 2)
    expect(near(AutoPick.pace(levels["pace-a"], now: now), 100) && pick([a, school], levels) == "pace-s", "school 90 vs personal 100: school")
    levels["pace-a"] = usage(week: 70, resetIn: day / 2)
    expect(near(AutoPick.pace(levels["pace-a"], now: now), 120) && pick([a, school], levels) == "pace-a", "school 90 vs personal 120: personal")

    // 6. Not the no-weekly rule: no reading (50%), a failed reading, a weekly limit used up before its reset.
    var failed = AIUsage(name: "u"); failed.note = "Unrecognized usage format"
    expect(near(AutoPick.pace(nil, now: now), 40.0 / 7) && near(AutoPick.pace(failed, now: now), 40.0 / 7), "unknown: 50% over 7 days, not 90")
    let spent = usage(five: 90, week: 0, resetIn: 2 * day)
    expect(AutoPick.pace(spent, now: now) < 0 && !AutoPick.enough(spent, purpose: .chat, now: now), "weekly used up: not 90 and not a candidate")
    expect(pick([a, school], ["pace-a": usage(week: 50, resetIn: day), "pace-s": spent]) == "pace-a", "a used-up account is not chosen")

    // 7. A weekly limit without a reset time, or a reading 30 minutes old: 7 days.
    expect(near(AutoPick.pace(usage(week: 80, resetIn: nil), now: now), 10), "no reset time: 7 days")
    expect(near(AutoPick.pace(usage(week: 50, resetIn: day, checked: 1800), now: now), 40.0 / 7)
           && near(AutoPick.pace(usage(week: 50, resetIn: day, checked: 1700), now: now), 40), "a reading 30 minutes old: 7 days; 28 minutes: the reset counts")

    // 8. Enterprise within 90% of the best: 36 of 40 takes it, 35 does not.
    levels = ["pace-b": usage(week: 50, resetIn: day), "pace-sc": usage(week: 46, resetIn: day)]
    expect(pick([b, schoolCodex], levels) == "pace-sc", "Enterprise 36 vs personal 40: Enterprise")
    levels["pace-sc"] = usage(week: 45, resetIn: day)
    expect(pick([b, schoolCodex], levels) == "pace-b", "Enterprise 35 vs personal 40: personal")

    // 9. Same pace: the most 5-hour left.
    levels = ["pace-a": usage(five: 30, week: 50, resetIn: day), "pace-b": usage(five: 60, week: 50, resetIn: day)]
    expect(pick([a, b], levels) == "pace-b" && pick([b, a], levels) == "pace-b", "same pace: the most 5-hour left")

    // 10. Nobody with enough: the old fallback (most left of the two limits, above 0) under either rank.
    levels = ["pace-a": usage(five: 5, week: 90, resetIn: day), "pace-b": usage(five: 8, week: 20, resetIn: 6 * day)]
    expect(pick([a, b], levels) == "pace-b" && AutoPick.choose([a, b], usage: levels, lock: nil, current: nil, now: now)?.id == "pace-b",
           "nobody has 10%: the most left answers as before")
    levels = ["pace-a": usage(five: 0, week: 90, resetIn: day), "pace-b": usage(five: 50, week: 0, resetIn: 6 * day)]
    expect(pick([a, b], levels) == nil, "nothing left anywhere: nobody")

    // 11. Reviewers and the TODO crew keep their rules: the most weekly left / the most surplus, not the pace.
    let asker = Account(id: "pace-asker", provider: .gemini, name: "Gemini", dir: nil)
    // Peer.choose reads the clock itself: readings without a reset time so the fixed `now` does not matter.
    levels = ["pace-a": usage(week: 50, resetIn: nil), "pace-b": usage(week: 80, resetIn: nil)]
    expect(Peer.choose(asker: asker, picked: nil, accounts: [asker, a, b], usage: levels, lock: nil)?.id == "pace-b", "Peer.choose: the most weekly left")
    levels = ["pace-a": usage(week: 50, resetIn: day), "pace-b": usage(week: 80, resetIn: 6 * day)]
    expect(AutoPick.todoCrew([a, b], usage: levels, lock: nil, allowed: [], now: now)?.lead.id == "pace-b", "todoCrew: same surplus, the most weekly left")

    // 12. AccountRule (2/5): previous A at 15 against school 90. A new message moves (more than twice), the same work stays;
    // the default moment is continuing, so callers that pass none keep A.
    levels = ["pace-a": usage(week: 25, resetIn: day), "pace-s": noWeekly(60)]
    let moved = AutoPick.paced([a, school], usage: levels, lock: nil, current: "pace-a", moment: .newMessage, now: now)
    expect(moved?.account.id == "pace-s" && moved?.why == .doubled
           && AutoPick.choose([a, school], usage: levels, lock: nil, current: "pace-a", rank: .resetPace, moment: .newMessage, now: now)?.id == "pace-s",
           "new message: school 90 > 2 × 15, moved")
    expect(pick([a, school], levels, current: "pace-a") == "pace-a"
           && AutoPick.paced([a, school], usage: levels, lock: nil, current: "pace-a", moment: .continuing, now: now)?.why == .kept,
           "continuing (the default): kept at 15")
    expect(AutoPick.switchNote("Claude (학교)").contains("Claude (학교)"), "the switch line names the account")

    // 13. A plain chat: soloNext shows the account the answer's first pick takes, and the switch shows as one line. Readings
    // without reset times, since both read the clock: A 1.4 (20% weekly over 7 days) against school 90.
    let m = AppModel()
    m.accounts = [a, school]
    m.latestUsage = ["pace-a": usage(week: 20, resetIn: nil), "pace-s": noWeekly(60)]
    let chat = Discussion(model: m)
    chat.configure { $0.lastSoloAccountID = "pace-a" }
    let lock = NSLock()
    var asked: [String] = []
    chat.fakeModels.onWorkspace = { account, _, _, _, _ in lock.lock(); asked.append(account.id); lock.unlock(); return .success("ok") }
    chat.fakeModels.onAnswer = { _, _, _, _, _ in .success("ok") }
    let shown = chat.picks.soloNext?.id
    chat.draft = "next question"
    chat.send(); waitFor(chat)
    let turn = chat.current.turns.last
    expect(shown == "pace-s" && asked == ["pace-s"], "soloNext (\(shown ?? "nil")) is the account that answered first (\(asked))")
    expect(turn?.orderNote == AutoPick.switchNote(chat.label(school)) && chat.configuration.lastSoloAccountID == "pace-s",
           "one switch line instead of a hand-over note: \(turn?.orderNote ?? "nil")")
    print("PASS: chat Auto by reset pace (soon-reset first, 6 h floor, 7 days when unknown, school 90, Enterprise 90%, new message moves over 2×, soloNext = first pick, others unchanged)")
}

// The one Auto account rule (AIRuntime AccountRule.pick, chat Auto's since 2/5): the reset-pace rule moved from
// AutoPick.choose, plus a new message moving to an account whose pace is more than twice the previous one's. Fixed `now`,
// made-up readings, this Mac's model ready only through the injected check.
func testAccountRule() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86400
    func window(_ left: Double, in seconds: TimeInterval?) -> UsageWindow { UsageWindow(usedPercent: 100 - left, resetsAt: seconds.map { now.addingTimeInterval($0) }) }
    func usage(five: Double = 50, week: Double?, resetIn: TimeInterval?) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = window(five, in: 3 * 3600); u.weekly = week.map { window($0, in: resetIn) }; return u
    }
    func pick(_ accounts: [Account], _ levels: [String: AIUsage], previous: String? = nil, _ moment: PickMoment = .newMessage,
              local: Bool = false) -> String? {
        AccountRule.pick(accounts, usage: levels, previous: previous, moment: moment, now: now, localReady: { _ in local }).map { "\($0.account.id) \($0.why)" }
    }
    func near(_ x: Double, _ y: Double) -> Bool { abs(x - y) < 1e-6 }
    let a = Account(id: "rule-a", provider: .claude, name: "Claude A", dir: nil, school: false)
    let b = Account(id: "rule-b", provider: .codex, name: "Codex B", dir: nil, school: false)
    let c = Account(id: "rule-c", provider: .gemini, name: "Gemini C", dir: nil, school: false)
    let school = Account(id: "rule-s", provider: .claude, name: "Claude (학교)", dir: nil)
    let all = [a, b, c, school]
    let noWeekly = { (five: Double) in usage(five: five, week: nil, resetIn: nil) }

    // 1. New chat: school without a weekly limit (90) against 15, 10 and 13.
    var levels = ["rule-a": usage(week: 25, resetIn: day), "rule-b": usage(week: 20, resetIn: day), "rule-c": usage(week: 23, resetIn: day), "rule-s": noWeekly(60)]
    expect(near(AccountRule.pace(levels["rule-a"], now: now), 15) && near(AccountRule.pace(levels["rule-b"], now: now), 10)
           && near(AccountRule.pace(levels["rule-c"], now: now), 13) && AccountRule.pace(levels["rule-s"], now: now) == 90, "paces 15, 10, 13, 90")
    expect(pick(all, levels) == "rule-s best", "new chat: school")

    // 2. Previous school with 25% of its 5-hour limit: kept either way.
    levels["rule-s"] = noWeekly(25)
    expect(pick(all, levels, previous: "rule-s") == "rule-s kept"
           && pick(all, levels, previous: "rule-s", .continuing) == "rule-s kept", "previous school at 25%: kept")

    // 3. Previous at 15 while the best is 90: a new message moves (more than twice), the same work stays.
    expect(pick(all, levels, previous: "rule-a") == "rule-s doubled", "new message, 90 > 2 × 15: moved")
    expect(pick(all, levels, previous: "rule-a", .continuing) == "rule-a kept", "continuing: kept at 15")

    // 4. Previous under 10% of its 5-hour limit: the best of the rest, even when continuing.
    levels["rule-a"] = usage(five: 8, week: 25, resetIn: day)
    expect(pick(all, levels, previous: "rule-a", .continuing) == "rule-s best", "previous at 8%: the best of the rest")

    // 5. 40% weekly six hours before its reset (120) beats school 90 in a new chat; previous school stays (120 < 180).
    levels = ["rule-a": usage(week: 40, resetIn: day / 4), "rule-s": noWeekly(60)]
    expect(near(AccountRule.pace(levels["rule-a"], now: now), 120), "40% in 6 h: 120")
    expect(pick([a, school], levels) == "rule-a best", "new chat: 120 beats school 90 (not within 90%)")
    expect(pick([a, school], levels, previous: "rule-s") == "rule-s kept", "previous school 90: 120 is not over 180, kept")

    // 6. Exactly twice is not more than twice: kept. Just over: moved.
    levels = ["rule-a": usage(week: 55, resetIn: day), "rule-s": noWeekly(60)]
    expect(AccountRule.pace(levels["rule-a"], now: now) == 45 && pick([a, school], levels, previous: "rule-a") == "rule-a kept",
           "best 90 = 2 × 45: kept")
    levels["rule-a"] = usage(week: 54.9, resetIn: day)
    expect(pick([a, school], levels, previous: "rule-a") == "rule-s doubled", "best 90 > 2 × 44.9: moved")

    // 7. Nobody with 10%: this Mac's model when ready, else the most left above 0, else nobody. Local is never kept.
    let local = Illuminati.account
    levels = ["rule-a": usage(five: 5, week: 90, resetIn: day), "rule-b": usage(five: 8, week: 20, resetIn: 6 * day)]
    expect(pick([a, b, local], levels, local: true) == "\(Illuminati.id) local", "nobody has 10%: local when ready")
    expect(pick([a, b, local], levels) == "rule-b last", "local not ready: the most left above 0")
    expect(pick([a, b], levels, local: true) == "rule-b last", "local not offered: the most left above 0")
    levels = ["rule-a": usage(five: 0, week: 90, resetIn: day), "rule-b": usage(five: 50, week: 0, resetIn: 6 * day)]
    expect(pick([a, b], levels) == nil, "nothing left anywhere: nobody")
    levels = ["rule-a": usage(five: 9, week: 90, resetIn: day), "rule-s": noWeekly(5)]
    expect(pick([a, school], levels) == "rule-s last", "nobody has 10%: school 5 + 10 beats personal 9")
    levels = ["rule-a": usage(week: 50, resetIn: day)]
    expect(pick([a, local], levels, previous: Illuminati.id, .continuing, local: true) == "rule-a best",
           "a chat local took goes back to the cloud once one has enough")

    // 8. Continuing gives AutoPick.choose(rank: .resetPace)'s answer for the same accounts and readings.
    let schoolCodex = Account(id: "rule-sc", provider: .codex, name: "ChatGPT (학교)", dir: nil, school: true)
    let accounts = [a, b, c, school, schoolCodex]
    let cases: [[String: AIUsage]] = [
        ["rule-a": usage(week: 50, resetIn: day), "rule-b": usage(week: 80, resetIn: 6 * day)],
        ["rule-a": usage(week: 60, resetIn: day / 2), "rule-s": noWeekly(60), "rule-c": usage(week: 30, resetIn: 600)],
        ["rule-a": usage(week: 70, resetIn: day / 2), "rule-s": noWeekly(9.9), "rule-b": usage(five: 9.9, week: 80, resetIn: 6 * day)],
        ["rule-b": usage(week: 50, resetIn: day), "rule-sc": usage(week: 46, resetIn: day), "rule-s": noWeekly(5)],
        ["rule-b": usage(week: 50, resetIn: day), "rule-sc": usage(week: 45, resetIn: day), "rule-c": usage(week: 30, resetIn: -60)],
        ["rule-a": usage(five: 30, week: 50, resetIn: day), "rule-b": usage(five: 60, week: 50, resetIn: day)],
        ["rule-a": usage(five: 5, week: 90, resetIn: day), "rule-b": usage(five: 8, week: 20, resetIn: 6 * day), "rule-c": usage(five: 0, week: 0, resetIn: nil), "rule-s": noWeekly(5), "rule-sc": usage(five: 3, week: 50, resetIn: day)],
        ["rule-a": usage(five: 0, week: 90, resetIn: day), "rule-b": usage(five: 50, week: 0, resetIn: 6 * day), "rule-c": usage(five: 0, week: 50, resetIn: nil), "rule-s": noWeekly(0), "rule-sc": usage(five: 0, week: 0, resetIn: day)],
    ]
    var compared = 0
    for (k, levels) in cases.enumerated() {
        for previous in [nil] + accounts.map(\.id) {
            let old = AutoPick.choose(accounts, usage: levels, lock: nil, current: previous, rank: .resetPace, now: now)?.id
            let offered = AutoPick.candidates(accounts, usage: levels, lock: nil)
            let new = AccountRule.pick(offered, usage: levels, previous: previous, moment: .continuing, now: now)?.account.id
            expect(old == new, "case \(k), previous \(previous ?? "none"): AutoPick \(old ?? "nil"), AccountRule \(new ?? "nil")")
            compared += 1
        }
    }

    // 9. spent (an account picked by hand): 0% of a limit with a fresh reading and a reset ahead; the later reset when both are out.
    func stamped(_ u: AIUsage, ago: TimeInterval?) -> AIUsage { var u = u; u.checkedAt = ago.map { now.addingTimeInterval(-$0) }; return u }
    let weekOut = usage(five: 60, week: 0, resetIn: 2 * day)
    expect(AccountRule.spent(stamped(weekOut, ago: 60), now: now).map { $0.weekly && $0.resets == now.addingTimeInterval(2 * day) } == true,
           "weekly 0%: its reset, weekly")
    expect(AccountRule.spent(usage(five: 0, week: 40, resetIn: day), now: now).map { !$0.weekly && $0.resets == now.addingTimeInterval(3 * 3600) } == true,
           "5-hour 0% (no checkedAt counts as fresh): the 5-hour reset")
    expect(AccountRule.spent(usage(five: 0, week: 0, resetIn: day), now: now).map { $0.weekly && $0.resets == now.addingTimeInterval(day) } == true,
           "both 0%: the later reset (weekly)")
    expect(AccountRule.spent(usage(five: 3, week: 3, resetIn: day), now: now) == nil, "3% left: not spent (no 10% floor)")
    expect(AccountRule.spent(nil, now: now) == nil, "no reading: tried")
    expect(AccountRule.spent(stamped(weekOut, ago: 2 * 3600), now: now) == nil, "a 2-hour-old reading: tried")
    expect(AccountRule.spent(usage(five: 60, week: 0, resetIn: -60), now: now) == nil, "the reset already passed: tried")
    expect(AccountRule.spent(usage(five: 60, week: 0, resetIn: nil), now: now) == nil, "no reset time known: tried")
    print("PASS: AccountRule (school 90 first, kept, doubled over 2× only on a new message, 6 h floor, fallback, \(compared) AutoPick matches)")
}

// Time per TODO: work (running, all attempts), waiting for the user, since the first start; the app's off time is not work.
func testTodoTime() {
    let a = ProjectBinding(root: "/tmp/todo-time", common: "", remote: "", remoteURL: "")
    let url = todoStoreFile("time")
    let store = TodoStore(url: url)
    var clock = Date(timeIntervalSince1970: 1_000_000)
    store.now = { clock }
    let item = try! store.add(title: "timed", project: a, projectName: "T")
    expect(store.current.item(item.id)?.timeLine(at: clock) == nil, "a TODO that never started shows no time")
    clock += 3600; try! store.change(item.id) { $0.state = .running }
    clock += 600; try! store.change(item.id) { $0.report = TodoReport(summary: "half") }
    expect(store.current.item(item.id)?.work(at: clock + 60) == 660, "other changes keep the running clock")
    clock += 300; try! store.change(item.id) { $0.state = .review }
    clock += 120; store.requestChanges(item.id, "more")
    clock += 60; try! store.change(item.id) { $0.state = .running }
    // Quit during the second attempt: closed at quit, the time the app is off is not counted.
    clock += 240
    let scheduler = TodoScheduler(discussion: Discussion(model: AppModel()), store: store)
    scheduler.closeClocks(); scheduler.closeClocks()
    clock += 86_400; scheduler.recover()
    var t = store.current.item(item.id)!
    expect(t.state == .ready && t.workSeconds == 1140 && t.waitSeconds == 120, "work sums both attempts, quit time is not work: \(t.workSeconds) \(t.waitSeconds)")
    clock += 60; try! store.change(item.id) { $0.state = .running }
    // A crash: the run counts up to its last saved change.
    clock += 100; try! store.change(item.id) { $0.report = TodoReport(summary: "x") }
    clock += 5000; scheduler.recover()
    t = store.current.item(item.id)!
    expect(t.workSeconds == 1240, "after a crash only the run up to its last change counts: \(t.workSeconds)")
    clock += 10; try! store.change(item.id) { $0.state = .review }
    clock += 30; store.accept(item.id)
    t = TodoStore(url: url).current.item(item.id)!
    expect(t.finishedAt == clock && t.startedAt == Date(timeIntervalSince1970: 1_003_600) && t.waitSeconds == 150, "start, finish and wait are saved: \(t.waitSeconds)")
    expect(t.timeLine(at: clock + 99_999) == L("AI 작업 20분 · 확인 기다림 2분 · 시작 후 1일 1시간", "AI work 20 min · waiting for you 2 min · since start 1 d 1 h"),
           "the line stops at done: \(t.timeLine(at: clock) ?? "-")")
    expect(TodoItem.span(30) == L("1분 미만", "<1 min") && TodoItem.span(7200) == L("2시간", "2 h"), "short and round spans")
    print("PASS: TODO time (work over attempts, waiting for you, since start, app off time not work, crash lower bound, saved)")
}

// Deleting finished TODO chats (SidebarProjects.deletable): only chats whose TODOs are all done or cancelled, never
// pinned or protected ones (running, open), and with a cutoff only those with nothing newer (chat, TODO, meeting).
func testFinishedTodoCleanup() {
    let project = ProjectBinding(root: "/tmp/clean-repo", common: "/tmp/clean-repo/.git", remote: "origin", remoteURL: "")
    let other = ProjectBinding(root: "/tmp/clean-other", common: "/tmp/clean-other/.git", remote: "origin", remoteURL: "")
    let now = Date(), old = now.addingTimeInterval(-40 * 86400), cutoff = now.addingTimeInterval(-30 * 86400)
    func chat(_ title: String, updated: Date, pinned: Bool = false, in project: ProjectBinding) -> Conversation {
        var c = Conversation(); c.title = title; c.updatedAt = updated; c.pinned = pinned
        c.workspace = WorkspaceBinding(roots: [], project: project)
        return c
    }
    var oldDone = chat("old done", updated: old, in: project)
    oldDone.turns = [ChatTurn(question: "Completed cleanup search fixture")]
    let talkedLately = chat("talked lately", updated: now, in: project)
    let mixed = chat("mixed", updated: old, in: project), pinned = chat("pinned", updated: old, pinned: true, in: project)
    let open = chat("open", updated: old, in: project), withMeeting = chat("meeting lately", updated: old, in: project)
    let freshDone = chat("fresh done", updated: old, in: project), unrelated = chat("other project", updated: old, in: other)
    let store = TodoStore(url: todoStoreFile("cleanup"))
    let savedStore = TodoStore.shared
    TodoStore.shared = store
    defer { TodoStore.shared = savedStore }
    func todo(_ room: Conversation, _ state: TodoItem.State, finished: Date) {
        let item = try! store.add(title: room.title, project: room.workspace!.project!, projectName: "Clean")
        try! store.update { data in
            let i = data.items.firstIndex { $0.id == item.id }!
            data.items[i].room = room.id; data.items[i].state = state; data.items[i].finishedAt = finished; data.items[i].updatedAt = finished
        }
    }
    for room in [oldDone, talkedLately, pinned, open, withMeeting] { todo(room, .done, finished: old) }
    todo(mixed, .cancelled, finished: old); todo(mixed, .review, finished: old)
    todo(freshDone, .done, finished: now)
    todo(unrelated, .cancelled, finished: old)
    var meeting = Conversation()
    meeting.updatedAt = now
    meeting.meetingOf = MeetingLink(room: withMeeting.id, turn: UUID())
    meeting.turns = [ChatTurn(question: "A later meeting")]
    let rooms = [oldDone, talkedLately, mixed, pinned, open, withMeeting, freshDone]
    let meetings: (UUID) -> [Conversation] = { $0 == withMeeting.id ? [meeting] : [] }
    let aged = SidebarProjects.deletable(rooms, todo: store.current, meetings: meetings, before: cutoff, protected: [open.id]).map(\.title)
    expect(aged == ["old done"], "30 days: only a chat quiet in every part (chat, TODO finish, meetings), not pinned, open or half finished: \(aged)")
    let all = SidebarProjects.deletable(rooms, todo: store.current, protected: [open.id]).map(\.title)
    expect(all == ["old done", "talked lately", "meeting lately", "fresh done"], "all: every finished, unpinned, unprotected chat: \(all)")
    expect(SidebarProjects.deletable([chat("no todo", updated: old, in: project)], todo: store.current).isEmpty, "a chat with no TODO is never a finished TODO chat")

    let host = Discussion(model: AppModel())
    var sub = Conversation()
    sub.subOf = SubRoomLink(room: open.id, split: UUID().uuidString, n: 1)
    sub.meetingOf = MeetingLink(room: open.id, turn: UUID())
    sub.turns = [ChatTurn(question: "The selected sub-room")]
    let fixtures = rooms + [meeting, sub, unrelated], ids = Set(fixtures.map(\.id))
    fixtures.forEach(ChatStore.save)
    defer { fixtures.forEach { try? ChatStore.delete($0) } }
    host.conversations = fixtures
    host.open(meeting.id)
    expect(host.openTodoChat == withMeeting.id, "an open meeting keeps its finished TODO parent in the sidebar")
    host.open(sub.id)
    expect(host.openTodoChat == open.id, "an open sub-room keeps its finished TODO parent in the sidebar")
    let key = SidebarProjects.key(project)
    host.openBoard(project: key, tab: .todo)
    expect(host.openTodoChat == nil, "the board hides the previous chat's selection context")
    let counts = host.finishedTodoChatCounts(project: key)
    expect(counts.old == 1 && counts.all == 4, "the board counts this project and protects the selected sub-room's parent")
    let phoneProjects = RemoteChats.list(host).first { $0["fold"] as? String == "projects" }?["chats"] as? [[String: Any]] ?? []
    let phoneIDs = phoneProjects.compactMap { $0["id"] as? String }
    expect(phoneIDs.contains(mixed.id.uuidString) && !phoneIDs.contains(oldDone.id.uuidString),
           "the iPhone project list still shows open TODO work and omits finished chats")
    let query = "Completed cleanup search fixture"
    expect(ChatSearch.search(query, in: host.listedConversations).first?.id == oldDone.id, "sidebar search can find the hidden chat")
    let account = Account(id: "cleanup-reader", provider: .claude, name: "Reader", dir: nil, school: false)
    let context = ToolContext(room: mixed.id, roots: [], asker: account)
    func chatTool(_ name: String, _ args: [String: Any]) -> String {
        let result = ChatLink.shared.call(name, args, context: context)
        return (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
    }
    expect(chatTool("search_chats", ["query": query, "project_only": true]).contains(oldDone.id.uuidString)
           && chatTool("read_chat", ["id": oldDone.id.uuidString]).contains(query),
           "another chat can find and read the completed TODO through the existing tools")
    let todosBefore = store.current
    var asked = 0
    host.deleteFinishedTodoChats(project: key, olderThan: nil) { alert in
        asked += 1
        expect(alert.buttons.count == 2 && alert.buttons[0].hasDestructiveAction, "cleanup asks for explicit confirmation")
        return false
    }
    func savedIDs() -> Set<UUID> { Set(ChatStore.loadAll().map(\.id)).intersection(ids) }
    expect(asked == 1 && savedIDs() == ids && Set(host.conversations.map(\.id)) == ids && store.current == todosBefore,
           "cancelling the board action preserves all chat files, rows and TODOs")
    host.deleteFinishedTodoChats(project: key, olderThan: 30) { _ in true }
    expect(savedIDs() == ids.subtracting([oldDone.id]) && store.current == todosBefore,
           "confirming the 30-day action deletes only the eligible chat files and keeps TODO records")
    host.runningRooms = [meeting.id]
    host.deleteFinishedTodoChats(project: key, olderThan: nil) { _ in
        host.open(freshDone.id)
        return true
    }
    expect(savedIDs() == ids.subtracting([oldDone.id, talkedLately.id]) && store.current == todosBefore,
           "the all action keeps the active meeting's chat, the new selection, the other project and the original protected rooms")
    expect(host.currentID == freshDone.id && host.openTodoChat == freshDone.id,
           "opening the finished TODO's existing chat selects it")
    print("PASS: finished TODO board cleanup (project scope, cancel, both cutoffs, protected chats, TODO records kept)")
}

// todo_add: any chat writes a draft TODO for a project the user names; Enterprise chats only their organization's.
func testTodoAddTool() {
    let store = TodoStore(url: todoStoreFile("add-tool"))
    let link = TodoAddLink.shared
    let savedChats = ChatLink.shared.conversations, savedStore = link.store, savedNames = link.names
    defer { ChatLink.shared.conversations = savedChats; link.store = savedStore; link.names = savedNames }
    link.store = { store }; link.names = { ["/tmp/todo-add-face": "AI Face"] }
    let app = ProjectBinding(root: "/tmp/todo-add-app", common: "", remote: "", remoteURL: "")
    let face = ProjectBinding(root: "/tmp/todo-add-face", common: "", remote: "", remoteURL: "")
    let school = ProjectBinding(root: "/tmp/todo-add-school", common: "", remote: "", remoteURL: "")
    let lock = EnterpriseLock(organization: "학교", name: "학교", lockedAt: Date())
    func chat(_ title: String, _ project: ProjectBinding?, _ lock: EnterpriseLock? = nil) -> Conversation {
        var c = Conversation(); c.title = title; var t = ChatTurn(question: title); t.askedAt = Date(); c.turns = [t]
        if let project { c.workspace = WorkspaceBinding(roots: project.linkedRoots, project: project) }
        c.enterpriseLock = lock; return c
    }
    let plain = chat("다른 얘기", nil), work = chat("앱 작업", app), faceChat = chat("얼굴", face), locked = chat("학교 일", school, lock)
    var chats = [plain, work, faceChat, locked]
    ChatLink.shared.conversations = { chats }
    let claude = Account(id: "todo-add-claude", provider: .claude, name: "Claude", dir: nil, school: false)
    func session(_ c: Conversation) -> ToolContext { ToolContext(room: c.id, roots: [], asker: claude, turn: chats.first { $0.id == c.id }?.turns.last?.id) }
    func offered(_ c: Conversation) -> String? { link.tools(context: session(c)).first { $0["name"] as? String == "todo_add" }?["description"] as? String }
    func add(_ c: Conversation, _ args: [String: Any]) -> (ok: Bool, text: String) {
        let r = link.call("todo_add", args, context: session(c))
        return (r["isError"] as? Bool == false, ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "")
    }
    func run2(_ c: Conversation) -> String { ((link.call("todo_list", [:], context: session(c))["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }

    let menu = offered(plain) ?? ""
    expect(menu.contains("AI Face") && menu.contains("todo-add-app") && !menu.contains("todo-add-school"), "a plain chat is offered the projects without a lock: \(menu)")
    expect(add(plain, ["title": "아이디어"]).text.contains("not linked to a project") && store.current.items.isEmpty, "no project named in an unlinked chat: ask, add nothing")
    let idea = add(plain, ["title": "  얼굴에 날씨 표정 추가\n둘째 줄", "detail": "다른 대화에서 나온 아이디어", "project": "ai face"])
    let item = store.current.items.first
    expect(idea.ok && item?.title == "얼굴에 날씨 표정 추가" && item?.state == .draft && item?.originRoom == plain.id
           && store.current.list(item!.listID)?.project?.root == face.root, "named by its name from another chat: a one-line draft on that board, card in the asking chat")
    expect(add(plain, ["title": "얼굴에 날씨 표정 추가 ", "project": "AI Face"]).text.contains("Already") && store.current.items.count == 1, "the same open TODO is not added twice")
    expect(!add(plain, ["title": "x", "project": "todo-add-school"]).ok && !add(plain, ["title": "x", "project": "nothing"]).ok && store.current.items.count == 1,
           "an Enterprise project or an unknown one is refused")
    // A running list: the tool's TODO still waits for Start (the board's would join the queue).
    let running = try! store.add(title: "진행 중", project: app, projectName: "App")
    store.startDrafts(); try! store.change(running.id) { $0.state = .running }
    expect(add(work, ["title": "후속 작업"]).ok && store.current.items.first { $0.title == "후속 작업" }?.state == .draft
           && store.current.items.first { $0.title == "후속 작업" }?.originRoom == work.id, "this chat's project by default, a draft even in a running list")
    expect(add(chat("경로", nil), ["title": "y", "project": "/tmp/todo-add-app/"]).ok == false, "a chat that is not in the app gets no tool")
    chats.append(chat("경로", nil)); let byPath = chats.last!
    expect(add(byPath, ["title": "경로로", "project": "/tmp/todo-add-app/"]).ok, "a folder path picks the project too")
    // after: open TODOs of the same board only; a bad id adds nothing.
    expect(menu.contains("never saw this chat") && menu.contains("done when") && menu.contains("todo_list") && menu.contains("after:"), "todo_add says how to write a TODO another AI can start")
    let first = store.current.items.first { $0.title == "후속 작업" }!
    let count = store.current.items.count
    let chained = add(work, ["title": "그 다음", "after": [running.id.uuidString, first.id.uuidString]])
    expect(chained.ok && chained.text.contains("waits for") && chained.text.contains("후속 작업")
           && store.current.items.first { $0.title == "그 다음" }?.after == [running.id, first.id], "after saves the links and says what it waits for: \(chained.text)")
    expect(!add(work, ["title": "모름", "after": [UUID().uuidString]]).ok && !add(work, ["title": "다른 보드", "after": [item!.id.uuidString]]).ok
           && !add(work, ["title": "엉터리", "after": ["abc"]]).ok && store.current.items.count == count + 1, "an unknown or other-board id fails and adds nothing")
    try! store.change(first.id) { $0.state = .done }
    expect(!add(work, ["title": "끝난 것 뒤", "after": [first.id.uuidString]]).ok && store.current.items.count == count + 1, "a done TODO cannot be waited for")
    expect((try? store.add(title: "저장 때 검사", project: app, projectName: "App", after: [first.id], fromAI: true)) == nil && store.current.items.count == count + 1,
           "the store checks after in the same save (done in between: nothing added)")
    expect(run2(work).contains("after: \(running.id.uuidString)"), "todo_list shows after")
    // Enterprise: only its organization's projects, with the lock.
    let lockedMenu = offered(locked) ?? ""
    expect(lockedMenu.contains("todo-add-school") && !lockedMenu.contains("AI Face"), "an Enterprise chat sees only its organization's projects")
    expect(!add(locked, ["title": "개인 쪽", "project": "AI Face"]).ok, "an Enterprise chat cannot write to a personal project")
    // The list was made without a lock (from the board) and only the chat on the project is locked: shown, so it can be written.
    let schoolList = try! store.add(title: "보드에서", project: school, projectName: "School")
    expect(store.current.list(schoolList.listID)?.lock == nil, "fixture: the school list starts without a lock")
    expect(add(locked, ["title": "학교 과제"]).ok && store.current.lists.first { $0.project?.root == school.root }?.lock?.organization == "학교", "the Enterprise project's list takes the chat's lock")
    expect(!add(plain, ["title": "개인에서", "project": "/tmp/todo-add-school"]).ok, "once locked, a personal chat still cannot write to it")
    let otherOrg = chat("다른 회사", school, EnterpriseLock(organization: "회사", name: "회사", lockedAt: Date())); chats.append(otherOrg)
    expect(!add(otherOrg, ["title": "다른 조직"]).ok, "another organization's chat cannot write to a list locked for this one")
    // Only while the newest message is being answered.
    let earlier = session(plain)
    if let i = chats.firstIndex(where: { $0.id == plain.id }) { chats[i].turns[0].answeredAt = Date() }
    expect(offered(plain) == nil && !add(plain, ["title": "늦게"]).ok, "once the answer is done the tool closes")
    if let i = chats.firstIndex(where: { $0.id == plain.id }) { chats[i].turns.append(ChatTurn(question: "다음")) }
    expect(link.call("todo_add", ["title": "옛 세션", "project": "AI Face"], context: earlier)["isError"] as? Bool == true, "an earlier answer's session adds nothing")
    print("PASS: todo_add (any chat, by name or path, drafts only, no repeats, Enterprise apart, only for the newest answer)")
}

// todo_list / todo_edit: the AI reads the board in order and changes what is not running, within the projects its chat may write.
func testTodoEditTool() {
    let store = TodoStore(url: todoStoreFile("edit-tool"))
    let link = TodoAddLink.shared
    let savedChats = ChatLink.shared.conversations, savedStore = link.store, savedNames = link.names
    defer { ChatLink.shared.conversations = savedChats; link.store = savedStore; link.names = savedNames }
    link.store = { store }; link.names = { [:] }
    let app = ProjectBinding(root: "/tmp/todo-edit-app", common: "", remote: "", remoteURL: "")
    let school = ProjectBinding(root: "/tmp/todo-edit-school", common: "", remote: "", remoteURL: "")
    let lock = EnterpriseLock(organization: "학교", name: "학교", lockedAt: Date())
    func chat(_ title: String, _ project: ProjectBinding?, _ lock: EnterpriseLock? = nil) -> Conversation {
        var c = Conversation(); c.title = title; var t = ChatTurn(question: title); t.askedAt = Date(); c.turns = [t]
        if let project { c.workspace = WorkspaceBinding(roots: project.linkedRoots, project: project) }
        c.enterpriseLock = lock; return c
    }
    let work = chat("앱 작업", app), locked = chat("학교 일", school, lock)
    let chats = [work, locked]
    ChatLink.shared.conversations = { chats }
    let claude = Account(id: "todo-edit-claude", provider: .claude, name: "Claude", dir: nil, school: false)
    func session(_ c: Conversation) -> ToolContext { ToolContext(room: c.id, roots: [], asker: claude, turn: c.turns.last?.id) }
    func run(_ c: Conversation, _ tool: String, _ args: [String: Any]) -> (ok: Bool, text: String) {
        let r = link.call(tool, args, context: session(c))
        return (r["isError"] as? Bool == false, ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "")
    }

    let draft = try! store.add(title: "초안", detail: "처음 설명", project: app, projectName: "App")
    let ready = try! store.add(title: "준비됨", project: app, projectName: "App")
    try! store.change(ready.id) { $0.state = .ready }
    let schoolDraft = try! store.add(title: "학교 초안", project: school, projectName: "School", lock: lock)
    let names = Set(link.tools(context: session(work)).compactMap { $0["name"] as? String })
    expect(names.isSuperset(of: ["todo_add", "todo_list", "todo_edit"]) && !names.contains("todo_drafts"), "the edit tools are offered with todo_add: \(names)")
    let editHelp = link.tools(context: session(work)).first { $0["name"] as? String == "todo_edit" }?["description"] as? String ?? ""
    expect(editHelp.contains("Never on your own") && editHelp.contains("when the user asks") && editHelp.contains("done when"), "todo_edit is only for what the user asks")
    let listed = run(work, "todo_list", [:])
    expect(listed.ok && listed.text.contains(draft.id.uuidString) && listed.text.contains("처음 설명") && listed.text.contains(ready.id.uuidString)
           && listed.text.contains("state: ready") && listed.text.contains("state: draft") && listed.text.contains("place: 2")
           && !listed.text.contains(schoolDraft.id.uuidString), "this chat's project only, in order with id, state and detail: \(listed.text)")
    expect(listed.text.range(of: draft.id.uuidString)!.lowerBound < listed.text.range(of: ready.id.uuidString)!.lowerBound, "in the board's order")
    let edited = run(work, "todo_edit", ["id": draft.id.uuidString, "detail": "고친 설명", "ask_first": true])
    let after = store.current.item(draft.id)
    expect(edited.ok && after?.title == "초안" && after?.detail == "고친 설명" && after?.askFirst == true && after?.state == .draft,
           "only the given fields change, and it stays a draft")
    // Ready ones too, and state / before.
    expect(run(work, "todo_edit", ["id": ready.id.uuidString, "title": "준비 수정"]).ok && store.current.item(ready.id)?.title == "준비 수정"
           && store.current.item(ready.id)?.state == .ready, "a ready TODO is changed and stays ready")
    expect(run(work, "todo_edit", ["id": ready.id.uuidString, "state": "draft"]).ok && store.current.item(ready.id)?.state == .draft, "state draft")
    expect(run(work, "todo_edit", ["id": ready.id.uuidString, "state": "ready"]).ok && store.current.item(ready.id)?.state == .ready, "state ready")
    expect(!run(work, "todo_edit", ["id": ready.id.uuidString, "state": "running"]).ok && store.current.item(ready.id)?.state == .ready, "only draft or ready")
    let appList = store.current.item(draft.id)!.listID
    expect(run(work, "todo_edit", ["id": ready.id.uuidString, "before": draft.id.uuidString]).ok
           && store.current.ordered(appList).map(\.id) == [ready.id, draft.id], "before puts it in front of that TODO")
    expect(run(work, "todo_edit", ["id": ready.id.uuidString, "before": "end"]).ok
           && store.current.ordered(appList).map(\.id) == [draft.id, ready.id], "before end puts it last")
    expect(!run(work, "todo_edit", ["id": ready.id.uuidString, "before": schoolDraft.id.uuidString]).ok
           && store.current.ordered(appList).map(\.id) == [draft.id, ready.id], "before must be on the same board")
    try! store.change(ready.id) { $0.state = .running }
    let busy = run(work, "todo_edit", ["id": ready.id.uuidString, "before": draft.id.uuidString])
    expect(!busy.ok && busy.text.contains("running") && store.current.ordered(appList).map(\.id) == [draft.id, ready.id], "a running TODO is not changed, not even moved")
    expect(!run(work, "todo_edit", ["id": ready.id.uuidString, "title": "x"]).ok && store.current.item(ready.id)?.title == "준비 수정", "nor its text")
    expect((try? store.editForAI(ready.id, title: nil, detail: nil, askFirst: nil, before: .some(nil), organization: nil)) == nil, "the store refuses a running one too")
    for state in [TodoItem.State.review, .needsYou, .done, .cancelled] {
        try! store.change(ready.id) { $0.state = state }
        let text = run(work, "todo_edit", ["id": ready.id.uuidString, "title": "바꿈"])
        expect(!text.ok && store.current.item(ready.id)?.title == "준비 수정", "\(state): its text is not changed")
        expect(!run(work, "todo_edit", ["id": ready.id.uuidString, "state": "ready"]).ok && store.current.item(ready.id)?.state == state, "\(state): nor its state")
        expect(run(work, "todo_edit", ["id": ready.id.uuidString, "before": draft.id.uuidString]).ok && store.current.ordered(appList).first?.id == ready.id, "\(state): it may move")
        try! store.move(ready.id, before: nil)
    }
    let hidden = run(work, "todo_list", [:]), shownDone = run(work, "todo_list", ["include_done": true])
    expect(!hidden.text.contains(ready.id.uuidString) && shownDone.text.contains(ready.id.uuidString) && shownDone.text.contains("state: cancelled"), "done/cancelled only with include_done")
    try! store.change(ready.id) { $0.state = .ready }
    expect(run(work, "todo_edit", ["id": draft.id.uuidString, "title": "새 제목\n둘째 줄"]).ok && store.current.item(draft.id)?.title == "새 제목", "a title is one line")
    expect(!run(work, "todo_edit", ["id": draft.id.uuidString, "title": "  "]).ok && store.current.item(draft.id)?.title == "새 제목", "an empty title is refused")
    expect(!run(work, "todo_edit", ["id": draft.id.uuidString]).ok, "nothing to change is refused")
    expect(!run(work, "todo_edit", ["id": schoolDraft.id.uuidString, "title": "바꿈"]).ok && store.current.item(schoolDraft.id)?.title == "학교 초안",
           "a personal chat cannot change an Enterprise project's draft")
    expect(!run(work, "todo_edit", ["id": schoolDraft.id.uuidString, "state": "ready"]).ok && store.current.item(schoolDraft.id)?.state == .draft,
           "nor make it ready")
    expect(!run(locked, "todo_edit", ["id": ready.id.uuidString, "title": "바꿈"]).ok && store.current.item(ready.id)?.title == "준비 수정",
           "an Enterprise chat cannot change a personal project's TODO")
    expect(run(locked, "todo_edit", ["id": schoolDraft.id.uuidString, "title": "학교 수정"]).ok && store.current.item(schoolDraft.id)?.title == "학교 수정",
           "its organization's chat can")
    expect((try? store.editForAI(schoolDraft.id, title: "x", detail: nil, askFirst: nil, organization: nil)) == nil, "the store checks the lock too")
    expect((try? store.editForAI(schoolDraft.id, title: nil, detail: nil, askFirst: nil, before: .some(nil), organization: "다른 곳")) == nil, "another organization too")
    // Long details are not cut, too long ones refused; more than 30 drafts come by offset.
    let long = String(repeating: "가", count: 9000)
    try! store.change(draft.id) { $0.detail = long }
    expect(run(work, "todo_edit", ["id": draft.id.uuidString, "detail": long + "끝"]).ok == false && store.current.item(draft.id)?.detail == long, "a detail over the limit is refused, not cut")
    expect(run(work, "todo_edit", ["id": draft.id.uuidString, "detail": "앞" + long.dropFirst()]).ok && store.current.item(draft.id)?.detail.count == 9000, "a board detail longer than 8000 is kept whole")
    for n in 0..<31 { _ = try! store.add(title: "많은 초안 \(n)", project: app, projectName: "App", fromAI: true) }   // drafts although a TODO is ready
    let first = run(work, "todo_list", [:]), second = run(work, "todo_list", ["offset": 30])
    expect(first.text.contains("offset 30") && !first.text.contains("많은 초안 30") && second.text.contains("많은 초안 30") && second.text.contains("많은 초안 29"), "the next drafts by offset")
    // state "done": from any state when the user asks; another chat's running work is stopped, the TODO chat's own answer just ends.
    var stopped: [UUID] = []
    let savedStop = link.stopChat
    link.stopChat = { stopped.append($0) }
    defer { link.stopChat = savedStop }
    let finish = try! store.add(title: "끝낼 것", project: app, projectName: "App", fromAI: true)
    expect(editHelp.contains("\"done\" only when the user asks"), "done is only for the user's word")
    expect(!run(work, "todo_edit", ["id": finish.id.uuidString, "state": "done", "title": "x"]).ok && store.current.item(finish.id)?.state == .draft
           && store.current.item(finish.id)?.title == "끝낼 것", "done goes alone")
    for state in [TodoItem.State.draft, .ready, .needsYou, .review, .cancelled] {
        try! store.change(finish.id) { $0.state = state; $0.question = TodoQuestion(blocked: true, reason: "q") }
        let r = run(work, "todo_edit", ["id": finish.id.uuidString, "state": "done"])
        expect(r.ok && store.current.item(finish.id)?.state == .done && store.current.item(finish.id)?.question == nil, "\(state): todo_edit marks it done: \(r.text)")
    }
    let again = run(work, "todo_edit", ["id": finish.id.uuidString, "state": "done"])
    expect(again.ok && again.text.contains("already done"), "already done: nothing changes")
    let elsewhere = UUID()
    try! store.change(finish.id) { $0.state = .running; $0.room = elsewhere }
    let fromOther = run(work, "todo_edit", ["id": finish.id.uuidString, "state": "done"])
    expect(fromOther.ok && store.current.item(finish.id)?.state == .done && stopped == [elsewhere] && fromOther.text.contains("stopped"),
           "a running TODO marked done from another chat: its chat is stopped: \(fromOther.text)")
    try! store.change(finish.id) { $0.state = .running; $0.room = work.id }
    let fromOwn = run(work, "todo_edit", ["id": finish.id.uuidString, "state": "done"])
    expect(fromOwn.ok && store.current.item(finish.id)?.state == .done && stopped == [elsewhere] && fromOwn.text.contains("task_done"),
           "in the TODO's own chat the answer is not stopped, it just ends: \(fromOwn.text)")
    expect(!run(work, "todo_edit", ["id": schoolDraft.id.uuidString, "state": "done"]).ok && store.current.item(schoolDraft.id)?.state == .draft,
           "a personal chat cannot mark an Enterprise TODO done")
    expect(!run(locked, "todo_edit", ["id": ready.id.uuidString, "state": "done"]).ok && store.current.item(ready.id)?.state == .ready,
           "an Enterprise chat cannot mark a personal TODO done")
    expect((try? store.markDone(schoolDraft.id, organization: .some(nil))) == nil && store.current.item(schoolDraft.id)?.state == .draft, "the store checks the lock too")
    expect(run(locked, "todo_edit", ["id": schoolDraft.id.uuidString, "state": "done"]).ok && store.current.item(schoolDraft.id)?.state == .done,
           "its organization's chat can")
    // state "cancelled": the user's word removes any TODO that is not running or done; it goes alone.
    let drop = try! store.add(title: "지울 것", project: app, projectName: "App", fromAI: true)
    expect(editHelp.contains("\"cancelled\" only when the user asks"), "cancelled is only for the user's word")
    expect(!run(work, "todo_edit", ["id": drop.id.uuidString, "state": "cancelled", "title": "x"]).ok && store.current.item(drop.id)?.state == .draft, "cancelled goes alone")
    for state in [TodoItem.State.draft, .ready, .review, .needsYou] {
        try! store.change(drop.id) { $0.state = state }
        let r = run(work, "todo_edit", ["id": drop.id.uuidString, "state": "cancelled"])
        expect(r.ok && store.current.item(drop.id)?.state == .cancelled, "\(state): todo_edit cancels it: \(r.text)")
    }
    expect(run(work, "todo_edit", ["id": drop.id.uuidString, "state": "cancelled"]).text.contains("already cancelled"), "already cancelled: nothing changes")
    try! store.change(drop.id) { $0.state = .running; $0.room = UUID() }
    let busyDrop = run(work, "todo_edit", ["id": drop.id.uuidString, "state": "cancelled"])
    expect(!busyDrop.ok && busyDrop.text.contains("running") && store.current.item(drop.id)?.state == .running, "a running TODO is not cancelled: \(busyDrop.text)")
    try! store.change(drop.id) { $0.state = .done }
    expect(!run(work, "todo_edit", ["id": drop.id.uuidString, "state": "cancelled"]).ok && store.current.item(drop.id)?.state == .done, "a done TODO is not cancelled")
    expect(!run(work, "todo_edit", ["id": schoolDraft.id.uuidString, "state": "cancelled"]).ok, "a personal chat cannot cancel an Enterprise TODO")
    // What this answer wrote is kept for its turn (the busy card is left out over it), and only for that turn.
    let writtenNow = link.written(room: work.id, turn: work.turns.last!.id)
    expect(writtenNow.contains(drop.id) && writtenNow.contains(draft.id) && !writtenNow.contains(schoolDraft.id)
           && link.written(room: work.id, turn: UUID()).isEmpty && link.written(room: UUID(), turn: work.turns.last!.id).isEmpty,
           "the TODOs this answer changed are listed for its turn only")
    print("PASS: todo_list/todo_edit (board order and states, draft and ready text, state/before, running refused, others only move, Enterprise apart, long details whole, offset, done from any state, cancel)")
}

// The chat side for testTodoMarkDone: chats answer until stopped; a stopped chat's turn ended with an error.
private final class DoneChats: TodoChats {
    let changed = PassthroughSubject<Void, Never>()
    var answering: Set<UUID> = []
    var answeringChanged: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }
    var maxAnswering = 5
    var importing = false
    var chats: [ProjectChatSummary] = []
    var started: [UUID] = [], stopped: [UUID] = []
    func crew(lock: EnterpriseLock?, allowed: [String], local: Bool) -> (lead: Account, reviewer: Account?)? { (Account(id: "done-lead", provider: .claude, name: "Lead"), nil) }
    func noCrew(_ allowed: [String], lock: EnterpriseLock?) -> String { "nobody" }
    func addChat(_ project: ProjectBinding, title: String, lock: EnterpriseLock?) -> UUID { UUID() }
    func setCrew(room: UUID, members: [String], lead: String) {}
    func folder(_ room: UUID) -> URL { URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-done-chats/" + room.uuidString) }
    func sentPhotos(_ room: UUID) -> Set<UUID> { [] }
    func start(room: UUID, question: String, photos: [TodoPhoto], review: Bool, extra: String) -> String? { started.append(room); answering.insert(room); return nil }
    func ended(_ room: UUID) -> TodoTurnEnd { TodoTurnEnd(error: "Stopped by the user") }
    func stop(_ room: UUID) { stopped.append(room); answering.remove(room) }
}

// The global TODO cap and the user's reserved answering place apply across distinct project roots.
func testTodoConcurrency() {
    expect(TodoScheduler.maxTodos == 4, "the app-wide TODO limit is four")
    for (maxAnswering, userChat, limit) in [(6, false, 4), (5, false, 4), (5, true, 3)] {
        let store = TodoStore(url: todoStoreFile("concurrency-\(maxAnswering)-\(userChat)"))
        let chats = DoneChats()
        chats.maxAnswering = maxAnswering
        let userRoom = UUID()
        if userChat { chats.answering.insert(userRoom) }
        let scheduler = TodoScheduler(chats: chats, store: store)
        scheduler.held = { _ in false }
        for index in 0..<5 {
            let project = ProjectBinding(root: "/tmp/todo-concurrency-\(maxAnswering)-\(index)", common: "", remote: "", remoteURL: "")
            _ = try! store.add(title: "TODO \(index)", project: project, projectName: "Project \(index)")
        }
        scheduler.startNow()
        let running = Set(store.current.items.filter { $0.state == .running }.map(\.id))
        let ready = Set(store.current.items.filter { $0.state == .ready }.map(\.id))
        expect(running.count == limit && ready.count == 5 - limit
               && chats.started.count == limit && chats.answering.count == limit + (userChat ? 1 : 0), "\(maxAnswering) answering places: exactly \(limit) TODOs start")
        scheduler.tick()   // The board shows the waiting reason on a tick that starts nothing.
        let note = userChat
            ? L("다른 대화가 답하는 중이라 기다려요.", "Waiting for other chats to finish.")
            : L("TODO는 한 번에 4개까지 진행해요. 다른 프로젝트의 TODO가 끝나면 시작돼요.",
                "At most 4 TODOs run at once. This starts when another project's TODO finishes.")
        expect(scheduler.waiting == note, "the board explains the active limit: \(scheduler.waiting ?? "nil")")
        expect(chats.answering.count < chats.maxAnswering && (!userChat || chats.answering.contains(userRoom)),
               "one answering place stays free and the user's chat keeps answering")

        let finished = running.first!
        try! scheduler.markDone(finished)
        scheduler.tick()
        let next = Set(store.current.items.filter { $0.state == .running }.map(\.id))
        expect(store.current.item(finished)?.state == .done && next.intersection(ready).count == 1
               && running.subtracting([finished]).isSubset(of: next)
               && next.count == limit && chats.started.count == limit + 1,
               "the next waiting TODO starts when one finishes")
        expect(chats.answering.count < chats.maxAnswering && (!userChat || chats.answering.contains(userRoom)),
               "finishing a TODO preserves the user's answering place")
    }
    print("PASS: TODO concurrency (four across projects, board limit note, user chat reserves capacity, next tick fills a freed place)")
}

// [Mark as done] from any state: question, report and stand-ins cleared, the clocks closed; a running TODO is saved done
// and then its chat stops, so settle does not turn it back; the TODO below it and one waiting by "after" start.
func testTodoMarkDone() {
    let p = ProjectBinding(root: "/tmp/todo-markdone", common: "", remote: "", remoteURL: "")
    let q = ProjectBinding(root: "/tmp/todo-markdone-2", common: "", remote: "", remoteURL: "")
    let store = TodoStore(url: todoStoreFile("mark-done"))
    var clock = Date(timeIntervalSince1970: 3_000_000)
    store.now = { clock }
    let chats = DoneChats()
    let scheduler = TodoScheduler(chats: chats, store: store)
    scheduler.held = { _ in false }
    let states = ProjectBinding(root: "/tmp/todo-markdone-states", common: "", remote: "", remoteURL: "")
    for state in [TodoItem.State.draft, .ready, .needsYou, .review, .cancelled] {
        let item = try! store.add(title: "s-\(state)", project: states, projectName: "S")
        try! store.change(item.id) { t in
            t.state = state; t.question = TodoQuestion(blocked: true, reason: "q"); t.report = TodoReport(summary: "r"); t.unreported = true; t.standIns = 1
        }
        let set = clock
        clock += 60
        try! scheduler.markDone(item.id)
        let t = store.current.item(item.id)!
        // A cancelled one keeps its finishing time (clock's rule: finished once, done or cancelled).
        expect(t.state == .done && t.question == nil && t.report == nil && !t.unreported && t.standIns == 0 && t.finishedAt == (state == .cancelled ? set : clock) && t.stateSince == clock,
               "\(state): marked done at once with everything cleared")
        if state == .needsYou || state == .review { expect(t.waitSeconds == 60, "\(state): its waiting time is kept: \(t.waitSeconds)") }
        clock += 60
        try! scheduler.markDone(item.id)
        expect(store.current.item(item.id) == t, "\(state): done again changes nothing")
    }
    expect(chats.stopped.isEmpty && chats.started.isEmpty, "no chat stopped or started for TODOs that do not run")
    expect(TodoStore(url: store.url).current.items.allSatisfy { $0.state == .done }, "saved")

    // Running: A runs, B below it waits in order, C on another project waits for A by an "after" link.
    let a = try! store.add(title: "A", project: p, projectName: "P")
    let b = try! store.add(title: "B", project: p, projectName: "P")
    let c = try! store.add(title: "C", project: q, projectName: "Q", after: [a.id])
    scheduler.startNow()
    expect(store.current.item(a.id)?.state == .running && store.current.item(b.id)?.state == .ready && store.current.item(c.id)?.state == .ready
           && chats.started.count == 1, "A runs, B and C wait for it")
    let room = store.current.item(a.id)!.room!
    clock += 120
    expect((try? store.markDone(a.id)) == nil && store.current.item(a.id)?.state == .running, "the store alone refuses a running TODO")
    try! scheduler.markDone(a.id)
    let done = store.current.item(a.id)!
    expect(done.state == .done && chats.stopped == [room] && done.workSeconds == 120 && done.finishedAt == clock, "the chat is stopped and A is done, its work time kept")
    scheduler.tick()   // settle sees the stopped chat's error: A is not running any more, so it stays done
    let after = store.current.item(a.id)!
    expect(after.state == .done && after.attempts == 0 && after.lastError == nil && !after.notes.contains { $0.kind == .retry }, "settle does not overwrite it: \(after.state)")
    expect(store.current.item(b.id)?.state == .running && store.current.item(c.id)?.state == .running && chats.started.count == 3,
           "the TODO below and the one waiting by \"after\" start")
    print("PASS: mark done (every state at once, cleared and timed, done twice nothing; running: saved, chat stopped, settle passes it; B and C go on)")
}

// The chat side for testTodoStandIn: records what the AI answering in the user's place is asked; `reply` answers at
// once, or nil keeps `done` for later (the user may answer first).
private final class StandInChats: TodoChats {
    let changed = PassthroughSubject<Void, Never>()
    var answering: Set<UUID> = []
    var answeringChanged: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }
    var maxAnswering = 3
    var importing = false
    var chats: [ProjectChatSummary] = []
    var briefs: [String] = []
    var questions: [String] = []
    var reply: TodoStandInReply? = TodoStandInReply(by: "Codex", text: "ANSWER: B, it is easy to undo")
    var later: ((TodoStandInReply) -> Void)?
    var tokens: [DebateCancellation] = []
    var wrote: Set<UUID> = []   // rooms where the user wrote since the question
    var failing: String?        // every attempt ends with this error
    func crew(lock: EnterpriseLock?, allowed: [String], local: Bool) -> (lead: Account, reviewer: Account?)? { (Account(id: "standin-lead", provider: .claude, name: "Lead"), nil) }
    func noCrew(_ allowed: [String], lock: EnterpriseLock?) -> String { "nobody" }
    func addChat(_ project: ProjectBinding, title: String, lock: EnterpriseLock?) -> UUID { UUID() }
    func setCrew(room: UUID, members: [String], lead: String) {}
    func folder(_ room: UUID) -> URL { URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-standin-chats/" + room.uuidString) }
    func sentPhotos(_ room: UUID) -> Set<UUID> { [] }
    func start(room: UUID, question: String, photos: [TodoPhoto], review: Bool, extra: String) -> String? { questions.append(question); return nil }
    var goal: TodoGoalSnapshot?
    func ended(_ room: UUID) -> TodoTurnEnd { TodoTurnEnd(error: failing, goal: goal) }
    func stop(_ room: UUID) {}
    func userWrote(_ room: UUID, since: Date) -> Bool { wrote.contains(room) }
    func standIn(room: UUID, brief: String, token: DebateCancellation, done: @escaping (TodoStandInReply) -> Void) {
        briefs.append(brief); tokens.append(token)
        if let reply { done(reply) } else { later = done }
    }
}

// A question nobody answered: another AI answers in the user's place after 15 minutes, and the app hands the decision
// to the AI after 30 (each once until the user answers); failures and missing reports, lists that turned it off and a
// user in the chat wait for the user; an answer that comes after the user's is dropped; the card's "알아서 해" settles at once.
func testTodoStandIn() {
    var n = 0
    func project() -> ProjectBinding { n += 1; return ProjectBinding(root: "/tmp/todo-standin-\(n)", common: "", remote: "", remoteURL: "") }
    let store = TodoStore(url: todoStoreFile("standin"))
    var clock = Date(timeIntervalSince1970: 2_000_000)
    store.now = { clock }
    let chats = StandInChats()
    let scheduler = TodoScheduler(chats: chats, store: store)
    scheduler.held = { _ in false }
    let question = TodoQuestion(kind: .choice, reason: "Which layout?", items: [.init(text: "Layout", options: ["A", "B"], recommended: "B")])
    // Asked now (a fresh state, so its clock starts now), in its own chat; draft first so the scheduler does not start it meanwhile.
    func ask(_ id: UUID, _ q: TodoQuestion = question) {
        try! store.change(id) { $0.state = .draft; $0.report = nil }
        try! store.change(id) { $0.state = .needsYou; $0.room = $0.room ?? UUID(); $0.question = q }
    }
    func item(_ id: UUID) -> TodoItem { store.current.item(id)! }
    // Each in a list of its own: auto (another AI, then the app's delegation) unless said.
    func add(_ title: String, _ mode: RunMode = .auto) -> TodoItem {
        let t = try! store.add(title: title, project: project(), projectName: "S"); try! store.setList(t.listID, mode: mode); return t
    }

    // Choice: another AI at 15 minutes; its answer goes on.
    let a = add("layout")
    ask(a.id)
    clock += 14 * 60; scheduler.tick()
    expect(chats.briefs.isEmpty, "not before 15 minutes")
    clock += 2 * 60; scheduler.tick()
    var t = item(a.id)
    expect(chats.briefs.count == 1 && chats.briefs[0].contains("Which layout?") && chats.briefs[0].contains("recommended: B") && chats.briefs[0].contains("15 minutes"), "after 15 minutes another AI is asked the question")
    expect(t.state != .needsYou && t.standIns == 1 && t.aiHelped == 1 && t.notes.last?.by == "Codex" && t.notes.last?.text == "B, it is easy to undo", "its answer goes on: \(t.state)")
    expect(chats.questions.last?.contains("Codex") == true && chats.questions.last?.contains("B, it is easy to undo") == true, "the next attempt is told who answered")
    expect(TodoStore(url: store.url).current.item(a.id)?.notes.last?.by == "Codex", "who answered is saved")
    // Asked again after the other AI's answer (auto): the decision is handed over at once, no second stand-in.
    try! store.change(a.id) { $0.state = .running; $0.report = TodoReport(question: TodoQuestion(kind: .choice, reason: "And the size?", items: [.init(text: "Size", options: ["S", "M"], recommended: "M")])) }
    scheduler.tick()
    t = item(a.id)
    expect(chats.briefs.count == 1 && t.notes.last?.by == TodoNote.appDelegated && t.notes.last?.text.contains("Size") == true && t.delegated == 1 && t.aiHelped == 2 && t.state == .running,
           "asked again after a stand-in answer: delegated at once: \(t.state)")
    // Asked again right after: the recommended answers go on once, then it failed, and auto parks the failure.
    try! store.change(a.id) { $0.report = TodoReport(question: TodoQuestion(kind: .choice, reason: "Really M?", items: [.init(text: "Size", options: ["S", "M"], recommended: "M")])) }
    scheduler.tick()
    t = item(a.id)
    expect(t.state == .running && t.delegated == 2 && t.notes.last?.by == TodoNote.appDelegated && t.notes.last?.text.contains("Size → M") == true, "a question after the delegation goes on with the recommendation: \(t.state)")
    try! store.change(a.id) { $0.report = TodoReport(question: TodoQuestion(kind: .choice, reason: "Really, really?", items: [.init(text: "Size", recommended: "M")])) }
    scheduler.tick()
    t = item(a.id)
    expect(t.state == .needsYou && t.question?.kind == .failed && t.question?.reason.contains("Really, really?") == true && t.isParked, "asked again once more: it failed and is parked")
    expect(store.current.standInDue(t) == nil && store.current.autoAnswerDue(t) == nil && t.question?.delegable == false, "a failure is not answered for the user, and the card has no 알아서 해")
    store.answer(a.id, "red")
    t = item(a.id)
    expect(t.standIns == 0 && t.delegated == 0 && t.aiHelped == 0 && t.parked == nil, "the user's answer allows both steps again and lifts the park")

    // Declined at 15 minutes: the app hands it over at 30.
    let a2 = add("color")
    chats.reply = TodoStandInReply(by: "Codex", text: "DECLINE: taste")
    ask(a2.id, TodoQuestion(kind: .choice, reason: "And the color?", items: [.init(text: "Color", options: ["red", "blue"], recommended: "blue")]))
    clock += 16 * 60; scheduler.tick()
    t = item(a2.id)
    expect(chats.briefs.count == 2 && chats.briefs[1].contains("And the color?") && store.current.standInDue(t) == nil && store.current.autoAnswerDue(t) == t.stateSince!.addingTimeInterval(1800) && t.state == .needsYou && !t.isParked,
           "its own stand-in; declined, auto does not park; the app's step is still due")
    chats.reply = TodoStandInReply(by: "Codex", text: "ANSWER: B, it is easy to undo")
    clock += 15 * 60; scheduler.tick()
    t = item(a2.id)
    let auto = t.notes.last!
    expect(auto.by == TodoNote.appDelegated && auto.delegation && auto.text.contains("Color") && auto.text.contains("blue") && auto.text.contains("publish") && t.standIns == 2 && t.delegated == 1,
           "30 minutes: the app hands the decision over with the recommended answer: \(auto.text)")
    expect(t.state == .running && chats.questions.last?.contains(L("판단 위임", "decision handed to you")) == true, "it goes on, and the attempt is told the decision is its own")

    // Approval with no choices: the stand-in may decline; the app hands it over at 30 minutes.
    let b = add("approval")
    chats.reply = TodoStandInReply(by: "Codex", text: "DECLINE: only the user knows the budget")
    ask(b.id, TodoQuestion(kind: .approval, reason: "Update the guard hash?"))
    clock += 16 * 60; scheduler.tick()
    t = item(b.id)
    expect(chats.briefs.count == 3 && chats.briefs[2].contains("guard hash") && t.state == .needsYou && t.standIns == 1 && t.notes.last?.kind == .system && t.notes.last?.text.contains("budget") == true,
           "an approval goes to the other AI too; a decline waits")
    clock += 10 * 60; scheduler.tick()
    expect(chats.briefs.count == 3 && item(b.id).state == .needsYou, "not asked again")
    clock += 5 * 60; scheduler.tick()
    t = item(b.id)
    expect(t.notes.last?.by == TodoNote.appDelegated && t.notes.last?.text.contains(L("네 판단으로", "your call")) == true && t.state != .needsYou, "30 minutes: handed over with the AI's own judgment")
    expect(TodoScheduler.standInAnswer("I think B").answer == nil && TodoScheduler.standInAnswer("answer: B").answer == "B", "only a reply that starts with ANSWER: answers")

    // Nobody could be asked: the app still hands it over at 30 minutes, once.
    let c = add("nobody")
    chats.reply = TodoStandInReply(error: "No AI is free")
    ask(c.id, TodoQuestion(kind: .missingInfo, reason: "Which API key name?"))
    clock += 16 * 60; scheduler.tick()
    expect(chats.briefs.count == 4 && item(c.id).standIns == 0 && item(c.id).state == .needsYou, "a failed ask is not counted")
    clock += 60; scheduler.tick()
    expect(chats.briefs.count == 4, "and not tried again at once")
    clock += 14 * 60; scheduler.tick()
    expect(chats.briefs.count == 4 && item(c.id).notes.filter(\.delegation).count == 1 && item(c.id).state != .needsYou, "30 minutes: handed over, no second ask")

    // Failed retries and no report (auto): no stand-in, no button, parked at once.
    for kind in [TodoQuestion.Kind.failed, .noReport] {
        let f = add("\(kind)")
        ask(f.id, TodoQuestion(kind: kind, reason: "Failed"))
        scheduler.tick()
        scheduler.delegate(f.id)
        t = item(f.id)
        expect(chats.briefs.count == 4 && t.state == .needsYou && t.notes.isEmpty && store.current.autoAnswerDue(t) == nil && t.question?.delegable == false && t.isParked, "\(kind) is parked at once")
    }
    // checkEach and stopOnIssue: neither step, never parked.
    for mode in [RunMode.checkEach, .stopOnIssue] {
        let off = add("\(mode)", mode)
        ask(off.id)
        clock += 3600; scheduler.tick()
        t = item(off.id)
        expect(chats.briefs.count == 4 && t.state == .needsYou && t.notes.isEmpty && !t.isParked && store.current.standInDue(t) == nil && store.current.parkDue(t) == nil, "\(mode) waits for the user")
    }

    // The user wrote in the TODO's chat since it asked: nobody answers for them.
    chats.reply = TodoStandInReply(by: "Codex", text: "ANSWER: B")
    let here = add("here")
    ask(here.id)
    chats.wrote.insert(item(here.id).room!)
    let parkHere = add("here, park", .aiThenPark)
    ask(parkHere.id, TodoQuestion(kind: .failed, reason: "Failed"))
    chats.wrote.insert(item(parkHere.id).room!)
    clock += 3600; scheduler.tick()
    expect(chats.briefs.count == 4 && item(here.id).state == .needsYou && item(here.id).notes.isEmpty, "a user message in the chat holds both steps")
    expect(!item(parkHere.id).isParked && item(parkHere.id).notes.isEmpty, "and parking")
    chats.wrote = []
    scheduler.cancel(parkHere.id)

    // 알아서 해 while the other AI is still answering: ready at once, a delegation note, the other AI stopped, its late answer dropped.
    chats.reply = nil
    let d = add("button")
    ask(d.id)
    clock += 16 * 60; scheduler.tick()
    expect(chats.briefs.count == 5 && scheduler.standingIn.contains(d.id), "the other AI answers now")
    scheduler.delegate(d.id)
    t = item(d.id)
    expect(t.state != .needsYou && t.notes.last?.by == TodoNote.userDelegated && t.notes.last?.text.contains("B") == true && t.standIns == 2 && t.delegated == 1, "the button hands it over at once")
    expect(chats.tokens[4].isCancelled && !scheduler.standingIn.contains(d.id), "and stops the other AI")
    chats.later?(TodoStandInReply(by: "Codex", text: "ANSWER: A"))
    expect(item(d.id).notes.filter { $0.by == "Codex" }.isEmpty, "its late answer is dropped")
    expect(try! scheduler.chatMessage(room: item(d.id).room!, text: "also do X") && item(d.id).delegated == 0, "a message of the user's while it waits ends the delegation's guard")

    // The user answers while the other AI is still thinking: its answer is dropped, nothing is handed over.
    let e = add("mine")
    ask(e.id)
    clock += 16 * 60; scheduler.tick()
    expect(chats.briefs.count == 6 && !chats.tokens[5].isCancelled, "asked")
    store.answer(e.id, "mine")
    scheduler.tick()
    expect(chats.tokens[5].isCancelled && !scheduler.standingIn.contains(e.id), "the user's answer stops the AI still answering")
    chats.later?(TodoStandInReply(by: "Codex", text: "ANSWER: theirs"))
    t = item(e.id)
    expect(t.notes.last?.text == "mine" && t.notes.allSatisfy { $0.by == nil } && t.standIns == 0, "an answer after the user's is dropped")

    // Asked again in the same words before the late answer came: it is not the question it answered.
    let g = add("again")
    ask(g.id)
    clock += 16 * 60; scheduler.tick()
    let late = chats.later
    store.answer(g.id, "A")
    ask(g.id, TodoQuestion(kind: .choice, reason: question.reason, items: question.items))
    late?(TodoStandInReply(by: "Codex", text: "ANSWER: B"))
    t = item(g.id)
    expect(chats.briefs.count == 7 && t.state == .needsYou && t.notes.allSatisfy { $0.by == nil } && t.standIns == 0, "a late answer to the same words is dropped")
    // Stopping the TODO stops a stand-in that runs.
    clock += 16 * 60; scheduler.tick()
    expect(chats.briefs.count == 8 && scheduler.standingIn.contains(g.id), "the new question is asked after its own 15 minutes")
    scheduler.cancel(g.id)
    expect(chats.tokens[7].isCancelled && !scheduler.standingIn.contains(g.id), "Stop cancels it")

    // After a restart: both steps are timed from the saved stateSince.
    let r = add("restart")
    ask(r.id)
    let asked = item(r.id).stateSince!
    clock += 31 * 60
    let reopened = TodoStore(url: store.url); reopened.now = { clock }
    expect(reopened.current.item(r.id)?.stateSince == asked && reopened.current.autoAnswerDue(reopened.current.item(r.id)!) == asked.addingTimeInterval(1800), "the due times come back from the file")
    let restarted = TodoScheduler(chats: chats, store: reopened)
    restarted.held = { _ in false }
    restarted.tick()
    expect(chats.briefs.count == 8 && reopened.current.item(r.id)?.notes.last?.by == TodoNote.appDelegated, "past 30 minutes after a restart: handed over at once, no stand-in first")

    // The delegation's wording.
    let words = TodoScheduler.delegateAnswer(TodoQuestion(kind: .choice, reason: "r", items: [.init(text: "One", recommended: "X"), .init(text: "Two")]))
    expect(words.contains("One" + L(" → 추천안: X", " → recommended: X")) && words.contains("Two" + L(" → 네 판단으로", " → your call")) && words.contains("assumptions")
           && words.contains("task_done") && words.contains("secret") && words.contains("git status"), "the delegation: recommended or own call, and what it may not do: \(words)")

    // A question saved before it had an id or a kind gets them; a saved one stays.
    let saved = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(question)) as! [String: Any]
    expect(saved["id"] as? String == question.id.uuidString && saved["kind"] as? String == "choice" && saved["blocked"] as? Bool == false
           && (try! JSONDecoder().decode(TodoQuestion.self, from: JSONEncoder().encode(question))) == question, "the id and kind are saved, blocked too for older apps")
    var bare = saved; bare.removeValue(forKey: "id"); bare.removeValue(forKey: "kind")
    let older = try! JSONDecoder().decode(TodoQuestion.self, from: JSONSerialization.data(withJSONObject: bare))
    expect(older.reason == question.reason && older.items == question.items && older.id != question.id && older.kind == .choice, "an older question gets a new id, its kind from blocked")
    bare["blocked"] = true
    expect((try! JSONDecoder().decode(TodoQuestion.self, from: JSONSerialization.data(withJSONObject: bare))).kind == .approval, "an older blocked question is an approval")
    bare["kind"] = "someNewerKind"
    expect((try! JSONDecoder().decode(TodoQuestion.self, from: JSONSerialization.data(withJSONObject: bare))).kind == .approval, "a newer kind reads as its blocked says")

    // An older file without a mode (whatever its waitForDone, sequential or standIn said): aiThenPark, and those are not written again.
    var data = TodoData(); data.lists = [TodoList(title: "old", project: project())]
    var json = try! JSONSerialization.jsonObject(with: TodoStore.encoder.encode(data)) as! [String: Any]
    var lists = json["lists"] as! [[String: Any]]
    lists[0].removeValue(forKey: "mode"); lists[0]["waitForDone"] = true; lists[0]["sequential"] = false; lists[0]["standIn"] = false; json["lists"] = lists
    let old = try! TodoStore.decoder.decode(TodoData.self, from: JSONSerialization.data(withJSONObject: json))
    expect(old.lists[0].mode == .aiThenPark, "an older list is aiThenPark")
    let rewritten = String(data: try! TodoStore.encoder.encode(old), encoding: .utf8)!
    expect(rewritten.contains("\"mode\" : \"aiThenPark\"") && !rewritten.contains("waitForDone") && !rewritten.contains("sequential") && !rewritten.contains("\"standIn\""), "only the mode is saved")
    lists[0]["mode"] = "someNewerMode"; json["lists"] = lists
    expect((try! TodoStore.decoder.decode(TodoData.self, from: JSONSerialization.data(withJSONObject: json))).lists[0].mode == .aiThenPark, "a newer mode reads as the default")
    print("PASS: TODO stand-in and delegation (auto: 15 min another AI, 30 min the app hands it over, at once when asked again after an answer, approval/missing info too, failed/no report parked, checkEach/stopOnIssue/user in the chat wait, decline and no AI handed over once, 알아서 해 stops the other AI, asked again after delegation: recommended once then failed, late answers dropped, restart, old JSON)")
}

// The list's RunMode (one project per case, A above B): what holds B, when another AI answers or proposes a fix, when A is
// parked and B goes on, what an "after" link does with a parked TODO, late answers, a mode changed meanwhile, Pause, restart.
func testTodoRunModes() {
    var n = 0
    let store = TodoStore(url: todoStoreFile("run-modes"))
    var clock = Date(timeIntervalSince1970: 3_000_000)
    store.now = { clock }
    let chats = StandInChats()
    let scheduler = TodoScheduler(chats: chats, store: store)
    scheduler.held = { _ in false }
    func item(_ id: UUID) -> TodoItem { store.current.item(id)! }
    func started(_ t: TodoItem) -> Bool { chats.questions.contains { $0.hasPrefix("TODO: " + t.title) } }
    func clear(_ ts: TodoItem...) { for t in ts { scheduler.cancel(t.id) } }   // out of the way of the next case
    let choice = TodoQuestion(kind: .choice, reason: "Which layout?", items: [.init(text: "Layout", options: ["A", "B"], recommended: "B")])
    // A waits on `q` (asked now), B is ready below it.
    func pair(_ mode: RunMode, _ q: TodoQuestion? = nil) -> (TodoItem, TodoItem) {
        n += 1
        let p = ProjectBinding(root: "/tmp/todo-modes-\(n)", common: "", remote: "", remoteURL: "")
        let a = try! store.add(title: "A\(n)", project: p, projectName: "M"), b = try! store.add(title: "B\(n)", project: p, projectName: "M")
        try! store.setList(a.listID, mode: mode)
        try! store.change(b.id) { $0.state = .ready }
        try! store.change(a.id) { $0.state = .needsYou; $0.room = UUID(); $0.question = q ?? TodoQuestion(kind: choice.kind, reason: choice.reason, items: choice.items) }
        return (item(a.id), item(b.id))
    }

    // What holds B, by mode: a result to check only checkEach; a question or failure every mode (until parked).
    for mode in RunMode.allCases {
        let (a, b) = pair(mode)
        let eligible = { store.current.eligible(held: { _ in false }).contains { $0.id == b.id } }
        expect(!eligible(), "\(mode): a question holds B")
        try! store.change(a.id) { $0.question = TodoQuestion(kind: .failed, reason: "down") }
        expect(!eligible(), "\(mode): a failure holds B")
        try! store.change(a.id) { $0.state = .review; $0.question = nil }
        expect(eligible() == (mode != .checkEach), "\(mode): a result to check holds B only when checking each")
        try! store.change(a.id) { $0.state = .cancelled }; try! store.change(b.id) { $0.state = .cancelled }
    }

    // aiThenPark: B does not start before 15 minutes; then another AI answers and A goes on, not B.
    chats.reply = TodoStandInReply(by: "Codex", text: "ANSWER: B")
    var (a, b) = pair(.aiThenPark)
    let briefs = chats.briefs.count
    clock += 15 * 60 - 1; scheduler.tick()
    expect(chats.briefs.count == briefs && !started(b) && item(a.id).state == .needsYou, "14:59: nothing yet, B waits")
    clock += 1; scheduler.tick()
    expect(chats.briefs.count == briefs + 1 && started(a) && !started(b) && item(a.id).aiHelped == 1, "15:00: another AI answers, A goes on, B still waits")
    // A fails again after the help (no report this time): parked at once, and B starts.
    scheduler.tick()
    expect(item(a.id).question?.kind == .noReport && item(a.id).isParked && item(a.id).parked?.reason.contains(L("다시 막혀", "Stuck again")) == true && started(b) && chats.briefs.count == briefs + 1,
           "stuck again after the help: parked at once, no second stand-in, B goes on")
    expect(store.current.parkDue(item(a.id)) == nil && store.current.standInDue(item(a.id)) == nil, "a parked TODO has no more steps")
    store.answer(a.id, "do it this way")
    expect(item(a.id).parked == nil && item(a.id).aiHelped == 0 && item(a.id).state == .ready, "the user's answer lifts the park")
    clear(a, b)

    // aiThenPark: an error after the other AI's fix is not retried: it fails and is parked at once, and B starts.
    chats.reply = TodoStandInReply(by: "Codex", text: "ANSWER: try the other port")
    (a, b) = pair(.aiThenPark)
    clock += 15 * 60; scheduler.tick()
    expect(started(a) && item(a.id).aiHelped == 1, "the fix goes on")
    chats.failing = "connection refused"
    scheduler.tick()
    chats.failing = nil
    expect(item(a.id).question?.kind == .failed && item(a.id).question?.reason.contains("connection refused") == true && item(a.id).attempts == 1 && item(a.id).isParked && started(b),
           "failed again after the help: no retries, parked with the error, B goes on: \(item(a.id).state) \(item(a.id).attempts)")
    clear(a, b)

    // aiThenPark, declined: parked at once, B starts.
    chats.reply = TodoStandInReply(by: "Codex", text: "DECLINE: only the user knows")
    (a, b) = pair(.aiThenPark)
    clock += 15 * 60; scheduler.tick()
    expect(item(a.id).isParked && item(a.id).parked?.reason.contains("only the user knows") == true && started(b), "declined: parked at once, B goes on")
    expect(item(a.id).question?.reason == "Which layout?", "the question stays for the user")
    clear(a, b)

    // aiThenPark, no answer: at 30 minutes parked (the AI still answering is stopped), B starts; its late answer is dropped.
    chats.reply = nil
    (a, b) = pair(.aiThenPark)
    clock += 16 * 60; scheduler.tick()
    let token = chats.tokens.last!, late = chats.later
    expect(scheduler.standingIn.contains(a.id) && !item(a.id).isParked, "asked, still answering")
    clock += 13 * 60; scheduler.tick()
    expect(!item(a.id).isParked && !started(b), "29 minutes: still waiting")
    clock += 60; scheduler.tick()
    expect(item(a.id).isParked && token.isCancelled && !scheduler.standingIn.contains(a.id) && started(b), "30 minutes: parked, the other AI stopped, B goes on")
    late?(TodoStandInReply(by: "Codex", text: "ANSWER: late"))
    expect(item(a.id).isParked && item(a.id).notes.allSatisfy { $0.by == nil }, "a late answer to a parked TODO is dropped")
    clear(a, b)

    // aiThenPark, a failure: another AI proposes a fix at 15 minutes, given to the work AI as an answer.
    chats.reply = TodoStandInReply(by: "Codex", text: "ANSWER: the test needs the fixture; add it first")
    (a, b) = pair(.aiThenPark, TodoQuestion(kind: .failed, reason: "Failed after 2 retries: missing fixture"))
    try! store.change(a.id) { $0.lastError = "fixture not found" }
    clock += 15 * 60; scheduler.tick()
    let brief = chats.briefs.last!
    expect(brief.contains("failed") && brief.contains("missing fixture") && brief.contains("fixture not found") && brief.contains("DECLINE"), "the failure brief asks for a fix: \(brief)")
    expect(item(a.id).notes.last?.by == "Codex" && started(a) && chats.questions.last?.contains("add it first") == true && !started(b), "the fix goes to A's next attempt")
    clear(a, b)

    // auto: a failure is parked at once and B starts.
    (a, b) = pair(.auto, TodoQuestion(kind: .failed, reason: "down"))
    scheduler.tick()
    expect(item(a.id).isParked && started(b) && item(a.id).parked?.reason.contains(L("완전 자동", "Fully automatic")) == true, "auto: a failure parked at once, B goes on")
    clear(a, b)

    // An "after" link waits for a parked TODO; a question above a done TODO still holds the ones below (before it is parked).
    for mode in [RunMode.aiThenPark, .auto] {
        n += 1
        let p = ProjectBinding(root: "/tmp/todo-modes-\(n)", common: "", remote: "", remoteURL: "")
        let qa = try! store.add(title: "QA\(n)", project: p, projectName: "M"), qb = try! store.add(title: "QB\(n)", project: p, projectName: "M"), qc = try! store.add(title: "QC\(n)", project: p, projectName: "M")
        let linked = try! store.add(title: "L\(n)", project: ProjectBinding(root: "/tmp/todo-modes-link-\(n)", common: "", remote: "", remoteURL: ""), projectName: "L", after: [qa.id])
        try! store.setList(qa.listID, mode: mode)
        try! store.change(qa.id) { $0.state = .needsYou; $0.question = TodoQuestion(kind: .choice, reason: "q", items: [.init(text: "q")]) }
        try! store.change(qb.id) { $0.state = .done }
        try! store.change(qc.id) { $0.state = .ready }; try! store.change(linked.id) { $0.state = .ready }
        let ready = { store.current.eligible(held: { _ in false }).map(\.id) }
        expect(!ready().contains(qc.id) && store.current.blockers(item(qc.id)) == [qb.id, qa.id], "\(mode): C does not pass A, asking above the done B")
        try! store.change(qb.id) { $0.state = .review }
        expect(!ready().contains(qc.id) && store.current.blockers(item(qc.id)) == [qb.id, qa.id], "\(mode): nor above a B that waits for the check")
        try! store.change(qa.id) { $0.parked = TodoPark(questionID: $0.question!.id, at: clock, reason: "t") }
        expect(ready().contains(qc.id) && !ready().contains(linked.id), "\(mode): parked, C goes on, the TODO linked after A waits")
        for t in [qa, qb, qc, linked] { try! store.change(t.id) { $0.state = .cancelled } }
    }

    // A mode changed while another AI answers: its late answer is dropped, and nothing is parked.
    chats.reply = nil
    (a, b) = pair(.aiThenPark)
    clock += 16 * 60; scheduler.tick()
    let pending = chats.later
    try! store.setList(a.listID, mode: .stopOnIssue)
    pending?(TodoStandInReply(by: "Codex", text: "ANSWER: B"))
    clock += 60 * 60; scheduler.tick()
    expect(item(a.id).state == .needsYou && !item(a.id).isParked && item(a.id).notes.isEmpty && item(a.id).standIns == 0 && !started(b), "stopOnIssue now: the answer is dropped, nothing parks")
    // A late delegation or park after the mode changed is refused by the store too.
    expect(!store.delegating(a.id, question: item(a.id).question!, text: "x", by: TodoNote.appDelegated) && !store.park(a.id, question: item(a.id).question!.id, reason: "x"), "the store checks the mode again")
    clear(a, b)

    // Paused: the answer and the park come, but nothing starts.
    chats.reply = TodoStandInReply(by: "Codex", text: "DECLINE: no")
    (a, b) = pair(.aiThenPark)
    try! store.pause(lists: [a.listID])
    clock += 15 * 60; scheduler.tick()
    expect(item(a.id).isParked && !started(b) && item(b.id).state == .ready, "paused: parked, but B does not start")
    try! store.resume(lists: [a.listID]); scheduler.tick()
    expect(started(b), "resumed: B goes on")
    clear(a, b)

    // After a restart the steps are timed from the saved stateSince: past 30 minutes, parked at once.
    chats.reply = TodoStandInReply(error: "No AI is free")
    (a, b) = pair(.aiThenPark)
    clock += 31 * 60
    let reopened = TodoStore(url: store.url); reopened.now = { clock }
    expect(reopened.current.parkDue(reopened.current.item(a.id)!) == item(a.id).stateSince!.addingTimeInterval(1800), "the park time comes back from the file")
    let restarted = TodoScheduler(chats: chats, store: reopened)
    restarted.held = { _ in false }
    restarted.tick()
    expect(reopened.current.item(a.id)!.isParked && started(b), "past 30 minutes after a restart: parked, B goes on")
    print("PASS: TODO run modes (what holds the next one by mode, aiThenPark 15 min AI then park, declined/no answer/stuck again parked, failures get a fix, auto parks failures, after links wait for parked, late answers and changed modes dropped, pause, restart)")
}

// A question answered again goes back in board order: [A needsYou → ready, B running, C ready] in one folder; once
// B is over, A starts before C (the scheduler takes eligible TODOs in board order, not by when they became ready).
func testTodoReadyOrder() {
    let p = ProjectBinding(root: "/tmp/todo-ready-order", common: "", remote: "", remoteURL: "")
    let store = TodoStore(url: todoStoreFile("ready-order"))
    let chats = StandInChats()
    let scheduler = TodoScheduler(chats: chats, store: store)
    scheduler.held = { _ in false }
    let a = try! store.add(title: "A", project: p, projectName: "O"), b = try! store.add(title: "B", project: p, projectName: "O"), c = try! store.add(title: "C", project: p, projectName: "O")
    let busy = UUID()
    try! store.change(b.id) { $0.state = .running; $0.room = busy }
    chats.answering.insert(busy)
    try! store.change(c.id) { $0.state = .ready }
    try! store.change(a.id) { $0.state = .needsYou; $0.room = UUID(); $0.question = TodoQuestion(kind: .choice, reason: "Which?", items: [.init(text: "Which?")]) }
    scheduler.tick()
    store.answer(a.id, "this one")
    scheduler.tick()
    expect(chats.questions.isEmpty && store.current.item(a.id)?.state == .ready, "nothing starts while B runs in the same folder")
    try! store.change(b.id) { $0.report = TodoReport(summary: "B done") }
    chats.answering.remove(busy)
    scheduler.tick()
    expect(store.current.item(b.id)?.state == .review && store.current.item(a.id)?.state == .running && store.current.item(c.id)?.state == .ready
           && chats.questions.count == 1 && chats.questions[0].hasPrefix("TODO: A"), "A, above C on the board, starts first")
    print("PASS: TODO ready order (an answered TODO goes in board order after the running one)")
}

// A message written in a TODO's own chat (TodoScheduler.chatMessage through Discussion.send): it answers the question,
// asks for changes or makes a draft ready, and the next attempt starts in the same chat with that message first, never a
// plain turn the TODO does not know about; messages queued while it ran go the same way; a done TODO's chat is a plain chat.
func testTodoChatMessage() {
    let project = todoProject("todo-chat-message")
    let saved = TodoStore.shared, savedScheduler = TodoScheduler.shared
    let store = TodoStore(url: todoStoreFile("chat-message"))
    TodoStore.shared = store
    let model = AppModel()
    model.accounts = [Account(id: "chatmsg-claude", provider: .claude, name: "Chat Claude")]
    var u = AIUsage(name: "x"); u.fiveHour = UsageWindow(usedPercent: 10, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
    model.latestUsage["chatmsg-claude"] = u
    let chat = Discussion(model: model)
    let scheduler = TodoScheduler(discussion: chat, store: store)
    TodoScheduler.shared = scheduler
    defer { TodoStore.shared = saved; TodoScheduler.shared = savedScheduler }
    var asks: [String] = [], askReply = ""
    chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        let current = prompt.components(separatedBy: "[User]\n").last ?? ""
        asks.append(current)
        guard current.contains("TODO: chatty") else { return .success("You're welcome.") }
        let room = store.current.items.first { $0.state == .running }?.room ?? UUID()
        let context = ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
        func done(_ summary: String) -> Result<String, ModelFailure> { _ = todoDone(["summary": summary], context: context); return .success(summary) }
        if current.hasPrefix("and docs") { return done("Docs too") }
        if current.hasPrefix("add docs") { return done("Docs") }
        if current.hasPrefix("TODO: chatty") && current.contains("later please") { return done("Later") }
        if current.hasPrefix("add tests") { Thread.sleep(forTimeInterval: 0.3); return done("Added tests") }
        if current.hasPrefix("use B") { return done("Used B") }
        let r = TaskLink.shared.call("task_ask", ["kind": "question", "reason": "Which way?", "questions": [["text": "A or B?", "options": ["A", "B"]]]], context: context)
        askReply = ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return .success("I need your decision.")
    }
    func settle(_ until: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline && (!until() || chat.anyRunning) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }
    func say(_ text: String) { chat.draft = text; chat.send() }
    scheduler.start()
    let item = try! store.add(title: "chatty", project: project, projectName: "C")
    store.startDrafts()
    settle { store.current.item(item.id)?.state == .needsYou }
    let room = store.current.item(item.id)!.room!
    expect(askReply.contains("on the TODO card or in this chat"), "task_ask says where the user answers: \(askReply)")
    chat.open(room)
    expect(chat.currentID == room, "the TODO's chat is open")

    // needsYou: the message is the answer, and the next attempt starts here at once with it first.
    var turns = chat.conversation(room).turns.count
    say("use B")
    var t = store.current.item(item.id)!
    expect(t.state == .running && t.question == nil && t.notes.last?.kind == .answer && t.notes.last?.text == "use B" && chat.draft.isEmpty, "the answer goes to the TODO: \(t.state)")
    expect(chat.conversation(room).turns.count == turns + 1 && chat.conversation(room).turns.last?.question.hasPrefix("use B") == true
           && chat.conversation(room).turns.last?.question.contains("TODO: chatty") == true, "one turn, the TODO's attempt, shows the message first")
    settle { store.current.item(item.id)?.state == .review }
    t = store.current.item(item.id)!
    expect(t.result == "Used B" && t.standIns == 0 && store.current.standInDue(t) == nil, "the attempt ends in review, and no stand-in is due: \(t.state)")
    expect(chat.conversation(room).turns.count == turns + 1, "no plain turn besides it")

    // review: a change request; a message sent while it runs waits and goes to the TODO too when the attempt ends.
    turns = chat.conversation(room).turns.count
    say("add tests")
    expect(store.current.item(item.id)?.state == .running && store.current.item(item.id)?.notes.last?.kind == .feedback, "a message on a result is a change request")
    say("and docs")
    expect(chat.conversation(room).queued?.count == 1, "sent while the TODO runs, it waits")
    settle { store.current.item(item.id)?.result == "Docs too" && store.current.item(item.id)?.state == .review }
    t = store.current.item(item.id)!
    expect(t.state == .review && t.result == "Docs too" && t.notes.last?.text == "and docs" && chat.conversation(room).queued == nil, "the queued message is the next change request: \(t.result ?? "-")")
    expect(chat.conversation(room).turns.count == turns + 2 && !asks.contains { $0.hasPrefix("and docs") && !$0.contains("TODO: chatty") }, "two attempts, no plain turn")

    // draft (or ready): a note, ready, started.
    try! store.change(item.id) { $0.state = .draft }
    say("add docs")
    settle { store.current.item(item.id)?.result == "Docs" }
    t = store.current.item(item.id)!
    expect(t.state == .review && t.notes.last?.kind == .feedback && t.notes.last?.text == "add docs", "a draft's chat message makes it ready and it runs: \(t.state)")

    // It may not start now (its list is paused): the message waits on the TODO, said in the message box, no turn.
    try! store.pause(lists: [t.listID])
    turns = chat.conversation(room).turns.count
    say("later please")
    t = store.current.item(item.id)!
    let waitTurn = chat.conversation(room).turns.last
    expect(t.state == .ready && t.notes.last?.text == "later please" && !chat.anyRunning && chat.conversation(room).turns.count == turns + 1
           && waitTurn?.question == "later please" && waitTurn?.final != nil && ChatStore.loadAll().first { $0.id == room }?.turns.last?.question == "later please",
           "a TODO that cannot start keeps the message, and the chat shows and saves it: \(t.state)")
    try! store.resume(lists: [t.listID])
    settle { store.current.item(item.id)?.result == "Later" }
    let later = chat.conversation(room).turns.last?.question ?? ""
    expect(store.current.item(item.id)?.state == .review && later.hasPrefix("TODO: chatty") && later.contains("later please"), "it starts once it may, the message in its notes, not shown twice")

    // Not saved (the TODO file cannot be written): the message stays in the box and nothing changes.
    try! store.change(item.id) { $0.state = .needsYou; $0.question = TodoQuestion(blocked: true, reason: "r") }
    let dir = store.url.deletingLastPathComponent()
    try! FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    say("lost?")
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    expect(chat.draft == "lost?" && chat.attachmentError != nil && store.current.item(item.id)?.state == .needsYou && !chat.anyRunning, "a failed save keeps the message: \(chat.draft)")
    chat.draft = ""; chat.attachmentError = nil
    try! store.change(item.id) { $0.state = .review; $0.question = nil }

    // done: a plain chat again.
    store.accept(item.id)
    turns = chat.conversation(room).turns.count
    say("thanks")
    settle { chat.conversation(room).turns.last?.final != nil }
    expect(store.current.item(item.id)?.state == .done && chat.conversation(room).turns.count == turns + 1 && chat.conversation(room).turns.last?.question == "thanks",
           "a done TODO's chat answers as a plain chat: \(store.current.item(item.id)?.state.rawValue ?? "-")")
    print("PASS: TODO chat messages (answer, change request, draft made ready, queued message, waits when it cannot start, done is plain)")
}

// The "Working" shortcuts under Search follow runningRooms: a chat shows when it starts answering (in start
// order, TODO chats marked, a meeting through its parent), goes when it ends, and a row opens its chat.
func testWorkingChats() {
    let project = ProjectBinding(root: "/tmp/work-repo", common: "/tmp/work-repo/.git", remote: "origin", remoteURL: "")
    let now = Date()
    func chat(_ title: String, asked minutes: Double, project: ProjectBinding? = nil) -> Conversation {
        var c = Conversation()
        c.title = title
        var turn = ChatTurn(question: "q")
        turn.askedAt = now.addingTimeInterval(minutes * 60)
        c.turns = [turn]
        c.updatedAt = now.addingTimeInterval(600 - minutes)   // newest updated is the last started: order must not follow it
        if let project { c.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], project: project) }
        return c
    }
    let first = chat("first", asked: 1), second = chat("second", asked: 2, project: project), todoChat = chat("TODO · fix", asked: 3, project: project)
    var meeting = chat("meeting", asked: 4)
    meeting.meetingOf = MeetingLink(room: first.id, turn: UUID())
    let idle = chat("idle", asked: 0)
    let store = TodoStore(url: todoStoreFile("working"))
    let fix = try! store.add(title: "fix", project: project, projectName: "Work repo")
    try! store.change(fix.id) { $0.room = todoChat.id; $0.state = .running }
    let all = [idle, todoChat, meeting, second, first]

    expect(WorkingChats.list(conversations: all, running: [], todo: store.current).isEmpty, "nothing answering: no section")
    let listed = WorkingChats.list(conversations: all, running: [first.id, second.id, todoChat.id, meeting.id], stopping: [second.id], todo: store.current)
    expect(listed.map(\.conversation.title) == ["first", "second", "TODO · fix"],
           "answering chats in start order, the meeting through its parent, idle chats out: \(listed.map(\.conversation.title))")
    expect(listed.map(\.todo) == [false, false, true] && listed.map(\.stopping) == [false, true, false]
           && listed.map(\.project) == [nil, "Work repo", "Work repo"], "TODO chat marked, stopping shown, project named")
    expect(WorkingChats.list(conversations: all, running: [second.id], todo: store.current, names: [project.common: "Mine"]).first?.project == "Mine",
           "the project's own name comes first")
    expect(WorkingChats.list(conversations: all, running: [UUID()], todo: store.current).isEmpty, "a chat not loaded is left out")

    // The chat window's title line: the project's sidebar id and name; a meeting or sub-room takes its chat's project.
    var projectMeeting = chat("project meeting", asked: 5)
    projectMeeting.meetingOf = MeetingLink(room: second.id, turn: UUID())
    var sub = chat("sub-room", asked: 6, project: ProjectBinding(root: "/tmp/work-tree", common: "/tmp/work-tree/.git", remote: "origin", remoteURL: ""))
    sub.subOf = SubRoomLink(room: second.id, split: "s1", n: 1)
    let titled = all + [projectMeeting, sub]
    func title(_ c: Conversation, _ names: [String: String] = [:]) -> String? {
        WorkingChats.titleProject(c, in: titled, todo: store.current, names: names).map { $0.id + "|" + $0.name }
    }
    expect(title(second) == SidebarProjects.key(project) + "|Work repo" && title(first) == nil && title(meeting) == nil,
           "a project chat names its project, a loose chat and its meeting none: \(title(second) ?? "nil")")
    expect(title(projectMeeting) == title(second) && title(sub) == title(second), "a meeting and a sub-room show their chat's project, not the work tree")
    expect(title(second, [project.common: "Mine"])?.hasSuffix("|Mine") == true, "the project's own name, as the sidebar shows it")

    // Through Discussion: starts → listed, opening a row moves currentID, ends → gone.
    let chats = Discussion(model: AppModel())
    chats.conversations = all; chats.currentID = idle.id
    func working() -> [UUID] { WorkingChats.list(conversations: chats.conversations, running: chats.runningRooms, todo: store.current).map(\.id) }
    chats.runningRooms = [second.id, first.id]
    expect(working() == [first.id, second.id], "two chats answering: both listed")
    chats.open(second.id)
    expect(chats.currentID == second.id, "a row opens its chat")
    chats.runningRooms.remove(first.id)
    expect(working() == [second.id], "a finished chat leaves the list")
    chats.runningRooms = []
    expect(working().isEmpty, "all finished: the section hides")
    print("PASS: working chats under Search (answering chats in start order, TODO and stopping marked, meeting through its parent, opens the chat, gone when done)")
}
