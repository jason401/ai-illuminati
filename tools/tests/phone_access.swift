import Foundation
import AppKit
import CoreImage
import WebKit
import AIAccounts
import AIAssistant
import AIChatRecords
import AILocalization
import AIRemote
import AIWorkspace
@testable import AIRuntime
@testable import AIProjects
@testable import AIChat

private final class RemotePageProbe: NSObject, WKScriptMessageHandler {
    var results: [Bool]?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        results = message.body as? [Bool]
    }
}

private func exerciseRemotePage(_ html: String, _ exercise: String, width: CGFloat = 400, height: CGFloat = 820) -> [Bool]? {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let probe = RemotePageProbe()
    config.userContentController.add(probe, name: "testPage")
    config.userContentController.addUserScript(WKUserScript(source: """
        Object.defineProperty(window, 'localStorage', {value: {getItem: () => null, setItem: () => {}, removeItem: () => {}}});
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
    view.loadHTMLString(html.replacingOccurrences(of: "route();\n</script>", with: exercise + "\n</script>"), baseURL: nil)
    let deadline = Date().addingTimeInterval(8)
    while probe.results == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    return probe.results
}

// Exercise the phone's actual JSON, including a stale stored coordinator title and a worker
// with a real cancellation token. No model, project command or live network request runs.
private func testRemoteCoordinator(_ chat: Discussion, _ project: ProjectBinding, _ html: String,
                                   call: (String, String, [String: Any]?) -> (Int, [String: Any])) {
    typealias Row = [String: Any]
    let saved = chat.conversations, running = chat.runningRooms
    let folds = SidebarFold.shared, first = folds.firstPage, more = folds.morePage
    defer { chat.conversations = saved; chat.runningRooms = running; folds.firstPage = first; folds.morePage = more }
    folds.firstPage = 2; folds.morePage = 1
    let key = project.groupKey, center = CoordinatorCenter.shared, run = UUID()
    let workspace = WorkspaceBinding(roots: [], project: project)
    var parent = Conversation(title: "old question", updatedAt: .distantPast, workspace: workspace)
    parent.coordinatorOf = key
    let link = MeetingLink(room: parent.id, turn: UUID())
    var done = Conversation(title: "S12 Done", meetingOf: link), agent = Conversation(title: "S13 Test", meetingOf: link)
    done.coordinatorAgent = CoordinatorAgentLink(room: parent.id, step: "S12")
    agent.coordinatorAgent = CoordinatorAgentLink(room: parent.id, step: "S13")
    let meeting = Conversation(title: "Meeting", meetingOf: link)
    var sub = Conversation(title: "Sub-room", meetingOf: link)
    sub.subOf = SubRoomLink(room: parent.id, split: "split", n: 1)
    let others = (0..<4).map { Conversation(title: "Newer \($0)", workspace: workspace) }
    chat.conversations += others + [meeting, sub, parent, done, agent]
    let store = center.store(project: key)
    let report = "[report]\nstatus: done\ncommit: abc1234\nchanged: a.swift\ntests: quick pass\n[/report]"
    try! store.update(new: Ledger(project: key, room: parent.id)) { plan in
        plan.addItem(goal: "Old"); plan.archive(item: "W1", sha: "abcdef")
        plan.addItem(goal: "Ship <phone>")
        plan.steps = [LedgerStep(id: "S12", item: "W2", title: "Done", brief: "", scope: []),
                      LedgerStep(id: "S13", item: "W2", title: "Test", brief: "", scope: []),
                      LedgerStep(id: "S14", item: "W2", title: "Skip", brief: "", scope: [])]
        try plan.move("S12", to: .running); try plan.move("S12", to: .review); try plan.move("S12", to: .done)
        try plan.move("S13", to: .running); try plan.move("S14", to: .dropped)
        plan.steps[0].room = done.id; plan.steps[0].report = AgentReport.parse(report)
        plan.steps[1].room = agent.id; plan.steps[1].run = run
    }
    let worker = chat.scheduler.makeWorker(room: agent.id), token = DebateCancellation()
    worker.turn = TurnContext(room: agent.id, cancellation: token, models: worker.models)
    chat.scheduler.register(worker, room: agent.id)
    center.register(run: run, room: agent.id, step: "S13", project: key)
    defer {
        center.cancel(room: agent.id, run: run)
        _ = center.takeActed(room: parent.id)
        chat.scheduler.runFinished(agent.id, worker: worker)
    }
    func rows(_ data: Row, _ fold: String) -> [Row] {
        let sections = data["sections"] as? [Row] ?? []
        return sections.first { $0["fold"] as? String == fold }?["chats"] as? [Row] ?? []
    }
    func folder(_ data: Row) -> [Row] {
        let all = rows(data, "projects")
        return Array(all.drop { $0["project"] as? String != key }.dropFirst().prefix { $0["depth"] as? Int == 1 })
    }
    chat.runningRooms.insert(others[0].id)
    let short = call("GET", "/api/chats", nil).1
    for answering in [false, true] {
        if answering { chat.runningRooms.insert(parent.id) }
        let data = call("GET", "/api/chats", nil).1, listed = folder(data), work = rows(data, "working")
        let p = listed.first ?? [:], children = p["children"] as? [Row] ?? [], page = p["more"] as? Row
        expect(listed.count == 4 && p["id"] as? String == parent.id.uuidString && p["title"] as? String == Conversation.coordinatorTitle
               && p["working"] as? Bool == answering && p["progress"] as? String == "W2 1/2",
               "phone coordinator: first outside the page, answering=\(answering)")
        expect(Set(children.compactMap { $0["step"] as? String }) == ["S12", "S13"] && page?["hidden"] as? Int == 2 && page?["step"] as? Int == 1,
               "phone coordinator: two steps before newer meeting, separate child page")
        let pair = work.drop { $0["id"] as? String != parent.id.uuidString }
        expect((pair.first?["title"] as? String)?.hasPrefix(Conversation.coordinatorTitle + " · ") == true
               && pair.dropFirst().first?["id"] as? String == agent.id.uuidString, "phone coordinator: Working keeps the active child under its parent")
    }
    chat.runningRooms.remove(parent.id)
    let long = call("GET", "/api/chats?n.children.\(parent.id)=4", nil).1
    let expanded = folder(long).first?["children"] as? [Row] ?? []
    expect(Set(expanded.dropFirst(2).compactMap { $0["id"] as? String }) == [meeting.id.uuidString, sub.id.uuidString],
           "phone coordinator: show more reaches the meeting and sub-room")
    let path = "/api/chat/\(parent.id)", agentPath = "/api/chat/\(agent.id)"
    let coordinator = call("GET", path, nil).1, step = call("GET", agentPath, nil).1, finished = call("GET", "/api/chat/\(done.id)", nil).1
    let plan = (coordinator["plan"] as? [Row])?.first, steps = plan?["steps"] as? [Row]
    expect(plan?["goal"] as? String == "Ship <phone>" && steps?.count == 1 && steps?.last?["room"] as? String == agent.id.uuidString,
           "phone coordinator: active plan links to its agents")
    expect(call("POST", path + "/rename", ["title": "overwrite"]).0 == 409 && chat.conversation(parent.id).title == parent.title,
           "phone coordinator: cannot rename")
    expect(step["readOnly"] as? Bool == true && step["canStop"] as? Bool == true && step["config"] == nil
           && call("POST", agentPath + "/send", ["text": "x"]).0 == 409 && call("POST", agentPath + "/flush", [:]).0 == 409
           && call("POST", "/api/chat/\(meeting.id)/stop", [:]).0 == 409, "phone step: read and stop only, meetings stay read only")
    expect(call("POST", agentPath + "/stop", [:]).0 == 200 && token.isCancelled && store.load()?.step("S13")?.stopping == true
           && call("POST", agentPath + "/stop", [:]).0 == 200 && store.load()?.events.filter { $0.kind == .stop }.count == 1,
           "phone step: cancel the registered run once, leave running until settlement")
    try! store.update { plan in
        plan.addItem(goal: "Next")
        plan.events.append(LedgerEvent(kind: .gate, text: "not shipped W2: tests"))
    }
    let multi = call("GET", path, nil).1
    expect(folder(call("GET", "/api/chats", nil).1).first?["progress"] as? String == L("2개 일", "2 tasks"),
           "phone coordinator: multiple work items")
    let json = String(decoding: try! JSONSerialization.data(withJSONObject: [short, coordinator, step, finished, multi, long]), as: UTF8.self)
    let results = exerciseRemotePage(html, """
        (() => {
        const [listData, parent, agent, done, multi, expanded] = \(json);
        renderList(listData);
        const branch = $('list').querySelector('.branch'), toggle = branch.querySelector('[data-children]');
        const locked = !branch.querySelector('.ren') && branch.querySelector('.progressChip').textContent === 'W2 1/2';
        chatMenu(branch.querySelector('.swipe'));
        const menu = !$('sheetBody').querySelector('[data-menu="rename"]');
        sheetShow(false);
        toggle.click();
        const shown = !branch.querySelector('.family').classList.contains('hidden') && branch.querySelectorAll('.stepDot').length === 2
          && !!branch.querySelector('.more [data-more]');
        loadList = () => {};
        branch.querySelector('[data-more]').click();
        const page = listPath().includes('n.children.' + parent.id + '=3');
        renderList(expanded);
        const less = $('list').querySelector('.family:not(.hidden) [data-less]');
        if (less) less.click();
        const paged = page && !!less && !listPath().includes('n.children.');
        const draw = d => { current = chatId = d.id; cache[d.id] = d; renderChat(d, true); };
        draw(parent);
        const panel = $('plan'), card = panel.querySelector('details');
        const plan = card.open && card.querySelector('.goalLine').textContent === 'Ship <phone>' && card.querySelector('progress').value === 1
          && card.querySelector('a.running').hash === '#c=' + agent.id && panel.offsetHeight > 0 && panel.scrollWidth <= panel.clientWidth;
        card.querySelector('summary').click();
        const folded = !card.open && card.querySelector('summary').textContent.includes('W2 · 1/2 · S13');
        draw(multi);
        const several = panel.querySelectorAll('details').length === 2 && !!panel.querySelector('.warning');
        draw(agent);
        const onlyStop = !$('text').getClientRects().length && !!$('stepStop').getClientRects().length &&
          !$('stop').getClientRects().length && !$('sendNow').getClientRects().length && $('stepStop').textContent === S.stop;
        let target = '';
        switchChat = hash => { target = hash; };
        $('back').click();
        const header = $('backText').textContent === parent.title + ' · S13' && target === '#c=' + parent.id;
        let prompts = 0, stopped = 0;
        window.confirm = () => { prompts++; return true; };
        stopAction = what => { if (what === 'stop') stopped++; };
        $('stepStop').click();
        draw(done);
        const report = panel.textContent.includes('abc1234') && panel.textContent.includes('quick ✓') && !$('stepStop').getClientRects().length;
        draw(parent);
        const restored = !!$('text').getClientRects().length && $('backText').textContent === S.list;
        window.webkit.messageHandlers.testPage.postMessage([locked, menu, shown, paged, plan, folded, several, onlyStop, header, prompts === 1 && stopped === 1, report, restored]);
        })();
        """)
    expect(results == Array(repeating: true, count: 12), "phone coordinator: child fold, plan, step, stop, report, return: \(String(describing: results))")
}

// A step merged into main with plain git turns done when only the phone reads the plan (no Mac screen opened first).
private func testRemoteReconcile(_ chat: Discussion, call: (String, String, [String: Any]?) -> (Int, [String: Any])) {
    typealias Row = [String: Any]
    let repo = FileManager.default.temporaryDirectory.appendingPathComponent("phone-reconcile-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: repo) }
    func commit(_ name: String) -> String {
        try! name.write(toFile: repo + "/" + name, atomically: true, encoding: .utf8)
        _ = git(["add", "."]); _ = git(["commit", "-q", "-m", name]); return git(["rev-parse", "HEAD"])
    }
    _ = git(["init", "-q", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    let base = commit("README.md")
    _ = git(["switch", "-q", "-c", "sub/a/1"]); let merged = commit("a.txt")
    _ = git(["switch", "-q", "-c", "sub/b/1", "main"]); let open = commit("b.txt")
    _ = git(["switch", "-q", "main"]); _ = git(["merge", "-q", "--no-ff", "-m", "By hand", "sub/a/1"])

    let saved = chat.conversations
    let project = ProjectBinding(root: repo, common: repo + "/.git", remote: "", remoteURL: "")
    let key = project.groupKey, store = CoordinatorCenter.shared.store(project: key)
    var parent = Conversation(title: "Coordinator", workspace: WorkspaceBinding(roots: [], project: project))
    parent.coordinatorOf = key
    chat.conversations.append(parent)
    defer { chat.conversations = saved; try? FileManager.default.removeItem(at: store.url); try? FileManager.default.removeItem(atPath: repo) }
    try! store.update(new: Ledger(project: key, room: parent.id)) { plan in
        plan.addItem(goal: "Photo")
        for (id, sha, branch) in [("S25", merged, "sub/a/1"), ("S26", open, "sub/b/1")] {
            var step = LedgerStep(id: id, item: "W1", title: id, brief: "", scope: [])
            step.base = base; step.commit = sha; step.tree = SubWork.Tree(path: repo + "-" + id, branch: branch, base: base)
            plan.steps.append(step)
            try plan.move(id, to: .running); try plan.move(id, to: .review)
        }
    }
    func states() -> [String: String] {
        let steps = ((call("GET", "/api/chat/\(parent.id)", nil).1["plan"] as? [Row])?.first?["steps"] as? [Row]) ?? []
        return Dictionary(uniqueKeysWithValues: steps.compactMap { row in (row["id"] as? String).map { ($0, row["state"] as? String ?? "") } })
    }
    _ = states()   // the first read starts reconciliation off the main thread
    let end = Date().addingTimeInterval(5)
    while store.load()?.step("S25")?.state != .done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    let after = states()
    expect(after["S25"] == nil && after["S26"] == "review" && store.load()?.step("S25")?.merged == git(["rev-parse", "HEAD"]),
           "phone coordinator: merged step disappears, unmerged step stays in review: \(after)")
    try! store.update { try $0.move("S26", to: .done) }
    let final = call("GET", "/api/chat/\(parent.id)", nil).1
    let row = RemoteChats.list(chat).flatMap { $0["chats"] as? [Row] ?? [] }
        .first { $0["id"] as? String == parent.id.uuidString && $0["depth"] as? Int == 1 }
    expect((final["plan"] as? [Row])?.isEmpty == true && row != nil && row?["progress"] == nil,
           "phone coordinator: no card or badge after the last step finishes")
}

// Coordinator open orders and blank rooms on the phone (RemoteChats.chat "orders", RemoteChats.list "subtitle",
// RemoteChats.openRoom, RemoteOrders.swift): API JSON shape, subtitle, empty/truncated/unknown room API checks, collapsed bar,
// scrollable ~60vh orders sheet, tapping an order row -> Markdown room sheet (newest at bottom, polling refresh,
// no writing / no stop buttons), iPhone 15 Pro width.
private func testRemoteOrders(_ chat: Discussion, _ regularRoom: UUID, _ html: String,
                              call: (String, String, [String: Any]?) -> (Int, [String: Any])) {
    typealias Row = [String: Any]
    let saved = chat.conversations
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-orders-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let project = ProjectBinding(root: dir, common: dir + "/.git", remote: "", remoteURL: "")
    let key = project.groupKey
    let store = chat.openRooms.store(key)
    let r9ID = UUID(), r14ID = UUID()
    defer {
        try? store.update { $0.orders = [] }
        chat.conversations = saved
        for rid in [r9ID, r14ID] { try? FileManager.default.removeItem(at: ChatFolders.folder(rid).deletingLastPathComponent()) }
        let wait = Date().addingTimeInterval(0.5)
        while chat.openRooms.shownActivity.coordinators.values.contains(where: { $0.orders > 0 || $0.arrived > 0 }) && Date() < wait {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        try? FileManager.default.removeItem(atPath: dir)
    }

    let workspace = WorkspaceBinding(roots: [], project: project)
    var coordinator = Conversation(title: "Coordinator", workspace: workspace)
    coordinator.coordinatorOf = key
    coordinator.turns = [ChatTurn(question: "Coordinate")]
    func makeRoom(_ id: UUID, _ n: Int, _ title: String) -> Conversation {
        var c = Conversation(id: id, title: title, workspace: workspace)
        c.openRoom = OpenRoomLink(coordinator: coordinator.id, number: n)
        c.meetingOf = MeetingLink(room: coordinator.id, turn: UUID())
        return c
    }
    func makeSeat(_ activity: String?, minutes: Double) -> Conversation {
        var c = Conversation(title: "seat", workspace: workspace)
        c.seatOf = SeatLink(room: UUID())
        c.meetingOf = MeetingLink(room: coordinator.id, turn: UUID())
        var t = ChatTurn(question: "order")
        t.activity = activity; t.askedAt = Date().addingTimeInterval(-minutes * 60 - 5)
        c.turns = [t]
        return c
    }
    let r9 = makeRoom(r9ID, 9, "Diff panel"), r14 = makeRoom(r14ID, 14, "Orders dock")
    let s1 = makeSeat("작업 중… (Bash)", minutes: 128), s2 = makeSeat(L("파일 쓰는 중…", "Writing files…"), minutes: 4)
    // A retained, fully merged plan and its chats must not displace the current rooms.
    let link = MeetingLink(room: coordinator.id, turn: UUID())
    var step = Conversation(title: "S25 PhotoOverlay", meetingOf: link)
    step.coordinatorAgent = CoordinatorAgentLink(room: coordinator.id, step: "S25")
    var split = Conversation(title: "Goal of W6", meetingOf: link)
    split.subOf = SubRoomLink(room: coordinator.id, split: "old", n: 1)
    let ledger = CoordinatorCenter.shared.store(project: key)
    try! ledger.update(new: Ledger(project: key, room: coordinator.id)) { plan in
        for _ in 1...6 { let id = plan.addItem(goal: "Past"); plan.archive(item: id, sha: "abc1234") }
        let item = plan.addItem(goal: "PhotoOverlay")
        plan.steps = [LedgerStep(id: "S25", item: item, title: "PhotoOverlay", brief: "", scope: [])]
        try plan.move("S25", to: .running); try plan.move("S25", to: .review); try plan.move("S25", to: .done)
    }
    chat.conversations += [coordinator, r9, r14, s1, s2, step, split]

    func makeOrder(_ id: Int, _ text: String, room: UUID, _ state: RoomOrder.State, after: [Int] = [], runs: [RoomOrder.Run] = [], told: Bool = false) -> RoomOrder {
        var o = RoomOrder(id: id, room: room, coordinator: coordinator.id, text: text, slots: [])
        o.state = state; o.after = after; o.runs = runs; o.told = told
        if id == 12 { o.tier = .hard; o.runs[0].tier = .hard; o.runs[0].model = "opus"; o.runs[0].effort = "high" }
        return o
    }
    var run1 = RoomOrder.Run(); run1.name = "ChatGPT (개인)"; run1.seat = s1.id
    var run2 = RoomOrder.Run(); run2.name = "Claude (학교)"; run2.seat = s2.id
    let sixOrders: [RoomOrder] = [
        makeOrder(4, "Ended order with result", room: r9.id, .done, told: false),
        makeOrder(13, "STEP P2 (AI Illuminati): line comments\nCheck every diff hunk.", room: r9.id, .running, runs: [run1]),
        makeOrder(12, "Orders dock cleanup\nKeep scrolling smooth.", room: r14.id, .running, runs: [run2]),
        makeOrder(17, "STEP C: read-only room view on iPhone", room: r14.id, .waiting, after: [14, 16]),
        makeOrder(16, "STEP B2: follow-up tests", room: r14.id, .waiting, after: [14]),
        makeOrder(14, "STEP B: iPhone orders list", room: r14.id, .waiting, after: [12, 4]),
        makeOrder(15, "Extra waiting task", room: r9.id, .waiting, after: [13]),
    ]
    try! store.update { $0.orders = sixOrders }
    let deadline = Date().addingTimeInterval(2)
    while chat.openRooms.shownActivity.coordinators[coordinator.id]?.orders != 6 && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    // 1) Chat state API: `orders` present only for coordinator chats, with the exact OrderDockRow JSON shape.
    let regular = call("GET", "/api/chat/\(regularRoom.uuidString)", nil)
    expect(regular.0 == 200 && regular.1["orders"] == nil, "phone orders: non-coordinator chats omit orders")
    let coordResp = call("GET", "/api/chat/\(coordinator.id.uuidString)", nil)
    let orders = coordResp.1["orders"] as? [Row] ?? []
    expect(coordResp.0 == 200 && orders.count == 6, "phone orders: coordinator chat returns all 6 open orders: \(orders.count)")
    expect(orders.compactMap { $0["id"] as? Int } == [12, 13, 14, 15, 16, 17], "phone orders: running first, then waiting in dependency order: \(orders.compactMap { $0["id"] })")
    let p2 = orders.first { $0["id"] as? Int == 13 } ?? [:]
    expect(Set(p2.keys) == ["id", "tag", "room", "roomTag", "roomTitle", "title", "state", "who", "tool", "minutes", "after", "afterTags", "prompt"],
           "phone orders: running row JSON keys: \(p2.keys.sorted())")
    expect(p2["room"] as? String == "R9" && p2["roomTitle"] as? String == "Diff panel" && p2["title"] as? String == "Diff panel · STEP P2"
           && p2["state"] as? String == "running" && p2["who"] as? String == "ChatGPT (개인)" && p2["tool"] as? String == "Bash"
           && (p2["minutes"] as? Int) == 128 && (p2["after"] as? [Int]) == []
           && (p2["prompt"] as? String)?.contains("Check every diff hunk.") == true, "phone orders: running row values: \(p2)")
    let wait17 = orders.first { $0["id"] as? Int == 17 } ?? [:]
    expect(wait17["state"] as? String == "waiting" && (wait17["after"] as? [Int]) == [14, 16]
           && wait17["who"] as? String == "" && wait17["tool"] == nil && wait17["minutes"] == nil,
           "phone orders: waiting row values: \(wait17)")
    let wait14 = orders.first { $0["id"] as? Int == 14 } ?? [:]
    expect((wait14["after"] as? [Int]) == [12], "phone orders: ended dependencies are dropped from after: \(wait14)")

    // 2) Chat list API: coordinator row subtitle matches the Mac sidebar wording and values.
    let listData = call("GET", "/api/chats", nil).1
    let sections = listData["sections"] as? [Row] ?? []
    let projChats = sections.first { $0["fold"] as? String == "projects" }?["chats"] as? [Row] ?? []
    let coordRow = projChats.first { $0["id"] as? String == coordinator.id.uuidString } ?? [:]
    let children = coordRow["children"] as? [Row] ?? []
    expect(coordResp.1["plan"] == nil && coordRow["progress"] == nil && coordRow["childCount"] as? Int == 2
           && coordRow["history"] == nil && coordRow["more"] == nil
           && Set(children.compactMap { $0["title"] as? String }) == ["R9 Diff panel", "R14 Orders dock"]
           && children.allSatisfy { $0["roomParent"] as? String == coordinator.id.uuidString && $0["working"] as? Bool == true },
           "phone coordinator: only rooms count, no seats, old steps, badge or plan")
    let historyKey = "history." + coordinator.id.uuidString
    let withHistory = call("GET", "/api/chats?n.\(historyKey)=5", nil).1
    let old = (withHistory["sections"] as? [Row] ?? []).flatMap { $0["chats"] as? [Row] ?? [] }
        .first { $0["id"] as? String == coordinator.id.uuidString && $0["history"] != nil }
    let history = old?["history"] as? [Row] ?? []
    expect(Set(history.compactMap { $0["id"] as? String }) == [step.id.uuidString, split.id.uuidString]
           && call("GET", "/api/chat/\(step.id)", nil).1["readOnly"] as? Bool == true
           && ledger.load()?.step("S25")?.state == .done, "phone coordinator: history remains readable and intact")
    let wantSub = L("지시 6개 진행 중 · 결과 도착 1", "6 orders in progress · 1 result in")
    expect(coordRow["subtitle"] as? String == wantSub && coordRow["arrived"] as? Int == 1 && coordRow["working"] as? Bool == true,
           "phone orders: coordinator list subtitle matches Mac sidebar: \(coordRow)")

    // 3) Read-only blank room API (STEP C): empty room, last N posts, long post truncation, unknown room -> clean 404, no POST.
    let roomPath = "/api/chat/\(coordinator.id.uuidString)/room/"
    let emptyRoomResp = call("GET", roomPath + "R14", nil)
    expect(emptyRoomResp.0 == 200 && emptyRoomResp.1["room"] as? String == "R14" && emptyRoomResp.1["title"] as? String == "Orders dock"
           && emptyRoomResp.1["name"] as? String == "R14 Orders dock" && emptyRoomResp.1["working"] as? [String] == ["Claude (학교)"]
           && (emptyRoomResp.1["posts"] as? [Row])?.isEmpty == true && emptyRoomResp.1["total"] as? Int == 0 && emptyRoomResp.1["omitted"] as? Int == 0,
           "phone room: empty room returns title, active workers and empty posts: \(emptyRoomResp)")

    let r9Log = OpenRooms.log(r9.id)
    for i in 1...22 {
        _ = try! r9Log.add(RoomPost(kind: .note, by: "Coordinator", text: "Earlier update #\(i)", order: 13))
    }
    let exactLimit = String(repeating: "x", count: RemoteChats.openRoomPostLimit)
    let longText = "Header line\n" + String(repeating: "a", count: RemoteChats.openRoomPostLimit + 500) + "TAIL_MUST_BE_CUT"
    _ = try! r9Log.add(RoomPost(kind: .order, by: "Coordinator", text: "STEP P2: check diff hunks", order: 13, to: "ChatGPT (개인)"))
    _ = try! r9Log.add(RoomPost(kind: .answer, by: "Claude (학교)", text: exactLimit, order: 13))
    _ = try! r9Log.add(RoomPost(kind: .answer, by: "ChatGPT (개인)", text: longText, order: 13))
    _ = try! r9Log.add(RoomPost(kind: .answer, by: "Claude (학교)", text: "**Done** with `RoomLog`\n- item one\n```swift\nlet ok = true\n```", order: 13))

    let r9Resp = call("GET", roomPath + "R9", nil)
    let r9Posts = r9Resp.1["posts"] as? [Row] ?? []
    expect(r9Resp.0 == 200 && r9Resp.1["room"] as? String == "R9" && r9Resp.1["title"] as? String == "Diff panel"
           && r9Resp.1["working"] as? [String] == ["ChatGPT (개인)"] && r9Resp.1["total"] as? Int == 26
           && r9Resp.1["omitted"] as? Int == 6 && r9Posts.count == 20
           && (r9Posts.first?["id"] as? Int) == 7 && (r9Posts.last?["id"] as? Int) == 26,
           "phone room: returns last 20 posts in chronological order with omitted count: \(r9Resp.0), count=\(r9Posts.count)")
    let exactPost = r9Posts[r9Posts.count - 3]
    let cutPost = r9Posts[r9Posts.count - 2]
    let mdPost = r9Posts[r9Posts.count - 1]
    let full = RemoteChats.openRoom(chat, coordinator: coordinator.id, room: "R9", postID: 25)?["posts"] as? [Row]
    expect(full?.count == 1 && full?.first?["text"] as? String == longText, "fetch one full room post for a reply jump")
    let roomRef = mdPost["answer"] as? [String: String] ?? [:]
    let wrongRoom = call("POST", roomPath + r14.id.uuidString + "/send", ["text": "check", "to": "", "replyTo": roomRef])
    expect(!roomRef.isEmpty && wrongRoom.0 == 409, "a quote in a different room is refused")
    let cutText = cutPost["text"] as? String ?? ""
    expect(exactPost["more"] == nil && (exactPost["text"] as? String)?.count == RemoteChats.openRoomPostLimit,
           "phone room: post at exact limit is not truncated")
    expect(cutPost["more"] as? Bool == true && !cutText.contains("TAIL_MUST_BE_CUT")
           && cutText.hasPrefix("Header line\n") && (cutText.contains("더 있음") || cutText.contains("more")),
           "phone room: long post is cut with a more marker: len=\(cutText.count), more=\(String(describing: cutPost["more"]))")
    expect(mdPost["more"] == nil && (mdPost["text"] as? String)?.contains("**Done**") == true && mdPost["color"] is [String],
           "phone room: newest post at bottom with AI color")
    let shortSlice = call("GET", roomPath + "R9?last=3", nil)
    expect(shortSlice.0 == 200 && (shortSlice.1["posts"] as? [Row])?.count == 3 && shortSlice.1["omitted"] as? Int == 23,
           "phone room: ?last=N limits the returned posts")
    let byUUID = call("GET", roomPath + r9.id.uuidString, nil)
    expect(byUUID.0 == 200 && byUUID.1["room"] as? String == "R9", "phone room: lookup also accepts room UUID")

    // Unknown room / non-coordinator / non-blank room / write attempts -> clean 404 error.
    let badRoom = call("GET", roomPath + "R99", nil)
    let badUUID = call("GET", roomPath + UUID().uuidString, nil)
    let regularTarget = call("GET", roomPath + regularRoom.uuidString, nil)
    let nonCoord = call("GET", "/api/chat/\(regularRoom.uuidString)/room/R9", nil)
    let badCoord = call("GET", "/api/chat/not-a-uuid/room/R9", nil)
    let postWrite = call("POST", roomPath + "R9", ["text": "must not write"])
    expect(badRoom.0 == 404 && (badRoom.1["error"] as? String)?.isEmpty == false
           && badUUID.0 == 404 && (badUUID.1["error"] as? String)?.isEmpty == false
           && regularTarget.0 == 404 && nonCoord.0 == 404 && badCoord.0 == 404 && postWrite.0 == 404,
           "phone room: unknown rooms, non-coordinator chats and POST writes return clean 404 errors: \(badRoom)")

    // Updated room payload for polling refresh check: one new post arrives and working clears.
    _ = try! r9Log.add(RoomPost(kind: .answer, by: "ChatGPT (개인)", text: "Polled **new** reply", order: 13))
    try! store.update { book in
        if let idx = book.orders.firstIndex(where: { $0.id == 13 }) { book.orders[idx].state = .done }
    }
    let r9Updated = call("GET", roomPath + "R9", nil).1
    expect((r9Updated["working"] as? [String])?.isEmpty == true && (r9Updated["total"] as? Int) == 27,
           "phone room: updated snapshot reflects new post and cleared working status")
    try! store.update { $0.orders = sixOrders }

    // 12 orders payload to verify bottom sheet scroll inside ~60% viewport height.
    var manyOrders = sixOrders
    for n in 20..<26 { manyOrders.append(makeOrder(n, "STEP W\(n): long order description to verify scrolling and wrapping on iPhone 15 Pro width", room: r9.id, .waiting, after: [17])) }
    try! store.update { $0.orders = manyOrders }
    let manyResp = call("GET", "/api/chat/\(coordinator.id.uuidString)", nil).1
    expect((manyResp["orders"] as? [Row])?.count == 12, "phone orders: 12 open orders are not truncated")

    // Empty orders for coordinator returns [].
    try! store.update { $0.orders = [] }
    let emptyResp = call("GET", "/api/chat/\(coordinator.id.uuidString)", nil).1
    expect((emptyResp["orders"] as? [Row])?.isEmpty == true, "phone orders: coordinator with no open orders returns []")

    // Another project can reuse the same order numbers. Its response and cached sheet belong to its own chat.
    let otherProject = ProjectBinding(root: "", common: "", remote: "", remoteURL: "", kind: "folderless", id: ProjectBinding.newID())
    var other = Conversation(title: "Cats", workspace: WorkspaceBinding(roots: [], project: otherProject))
    other.coordinatorOf = otherProject.groupKey
    chat.conversations.append(other)
    let otherStore = chat.openRooms.store(otherProject.groupKey)
    defer { try? otherStore.update { $0.orders = [] } }
    let cat = RoomOrder(id: 13, room: UUID(), coordinator: other.id, text: "Cat animation", slots: [], state: .running)
    try! otherStore.update { $0.orders = [cat] }
    let otherResp = call("GET", "/api/chat/\(other.id.uuidString)", nil).1
    expect((otherResp["orders"] as? [Row])?.compactMap { $0["prompt"] as? String } == [cat.text], "phone orders: separate project")

    // 4) RemotePage smoke test at iPhone 15 Pro dimensions (393x852).
    let payload = String(decoding: try! JSONSerialization.data(withJSONObject: [
        listData, regular.1, coordResp.1, manyResp, emptyResp, emptyRoomResp.1, r9Resp.1, r9Updated, badRoom.1, otherResp, withHistory,
    ]), as: UTF8.self)
    let wantSubJSON = String(decoding: try! JSONEncoder().encode(wantSub), as: UTF8.self)
    let results = exerciseRemotePage(html, """
        (async () => {
        const [listData, regularData, sixData, manyData, emptyData, emptyRoomData, r9Data, r9NextData, badRoomData, cats, withHistory] = \(payload);
        let r9Calls = 0, roomCalls = [];
        api = async path => {
          roomCalls.push(path);
          if (path === '/api/chat/' + sixData.id + '/room/R9') { r9Calls++; return r9Calls === 1 ? r9Data : r9NextData; }
          if (path === '/api/chat/' + sixData.id + '/room/R14' || path === '/api/chat/' + sixData.id + '/room/' + emptyRoomData.id) return emptyRoomData;
          if (path === '/api/chat/' + sixData.id + '/room/R99') { const e = new Error(badRoomData.error); e.status = 404; throw e; }
          if (path.startsWith('/api/chat/' + sixData.id)) return sixData;
          if (path.startsWith('/api/chat/' + cats.id)) return cats;
          return {};
        };
        const wait = () => new Promise(r => setTimeout(r, 20));

        renderList(listData);
        const listRow = $('list').querySelector('a.row[data-id="' + sixData.id + '"]');
        const listSub = !!listRow && listRow.querySelector('.sub')?.textContent === \(wantSubJSON)
          && !listRow.querySelector('.badge.arrived') && listRow.scrollWidth <= listRow.clientWidth;

        const draw = d => { current = chatId = d.id; cache[d.id] = d; renderChat(d, true); };
        draw(regularData);
        const hiddenForRegular = !!$('ordersBar') && $('ordersBar').classList.contains('hidden') && !sheetOpen;

        draw(sixData);
        const bar = $('ordersBar');
        const wantBar = ORDER_S.summary.replace('{t}', 6).replace('{r}', 2).replace('{w}', 4);
        const barShown = !bar.classList.contains('hidden') && !sheetOpen && bar.parentElement === $('footer')
          && !!(bar.compareDocumentPosition($('box')) & Node.DOCUMENT_POSITION_FOLLOWING)
          && bar.textContent.includes(wantBar) && bar.textContent.includes('▾') && bar.scrollWidth <= bar.clientWidth;

        bar.click();
        const sheet = $('sheet');
        const rows = [...$('sheetBody').querySelectorAll('.osheet .orow')];
        const wantWait17 = '#17 · R14 · ' + ORDER_S.waitingAfter.replace('{after}', '#14, #16');
        const wantMin128 = ORDER_S.minutes.replace('{m}', 128);
        const sheetOk = sheetOpen && rows.length === 6 && rows[0].classList.contains('o-running') && rows[1].classList.contains('o-running')
          && rows[0].textContent.includes('T3 · opus · high') && rows[2].classList.contains('o-waiting') && rows[1].querySelector('.otitle')?.textContent === 'Diff panel · STEP P2'
          && rows[1].textContent.includes('#13 · R9 · ChatGPT (개인) · Bash · ' + wantMin128)
          && rows[5].textContent.includes(wantWait17)
          && rows.every(r => r.tagName === 'BUTTON' && !!r.dataset.openRoom);

        // Deleted-room order row stays non-tappable.
        const deletedHtml = orderRowHtml(Object.assign({}, sixData.orders[0], { room: '' }));
        const deletedNonTappable = deletedHtml.startsWith('<div ') && !deletedHtml.includes('data-open-room');

        // With 12 orders, the sheet stays capped around 60% of the viewport height and scrolls inside .olist.
        draw(manyData);
        const manyList = $('sheetBody').querySelector('.osheet .olist');
        const max60 = Math.ceil(window.innerHeight * 0.60) + 2;
        const capped = sheetOpen && sheet.offsetHeight <= max60 && manyList.scrollHeight > manyList.clientHeight
          && manyList.scrollWidth <= manyList.clientWidth && sheet.scrollWidth <= sheet.clientWidth;
        manyList.scrollTop = 60;
        const refreshedData = Object.assign({}, manyData, { orders: manyData.orders.map((o, i) => i === 0 ? Object.assign({}, o, { minutes: 5 }) : o) });
        draw(refreshedData);
        const keptScroll = $('sheetBody').querySelector('.osheet .olist').scrollTop === 60;

        // Tapping an order row opens the Markdown room sheet for R9, newest at bottom, a text composer without stop or approval controls.
        draw(sixData);
        const r9Row = $('sheetBody').querySelector('button.orow[data-open-room="R9"]');
        r9Row.click();
        await wait();
        const rsheet = $('sheetBody').querySelector('.rsheet'), rlist = rsheet?.querySelector('.rlist');
        const rposts = [...(rsheet?.querySelectorAll('.rpost') || [])];
        const lastPost = rposts[rposts.length - 1];
        const roomOpened = sheetOpen && !!rsheet && rsheet.querySelector('.rtitle')?.textContent === 'R9 Diff panel'
          && rsheet.querySelector('.rsub')?.textContent.includes('ChatGPT (개인)')
          && !!rsheet.querySelector('.romit') && rposts.length === 20
          && !!lastPost?.querySelector('.md b') && lastPost.querySelector('.md b').textContent === 'Done'
          && !!lastPost.querySelector('.md code') && !!lastPost.querySelector('.md .code')
          && !!rsheet.querySelector('.rmore')
          && rlist.scrollHeight > rlist.clientHeight
          && Math.abs((rlist.scrollHeight - rlist.clientHeight) - rlist.scrollTop) < 4
          && rlist.scrollWidth <= rlist.clientWidth && sheet.scrollWidth <= sheet.clientWidth;
        const roomComposer = !!rsheet.querySelector('.rinput textarea') && !!rsheet.querySelector('.rinput select') &&
          !!lastPost.querySelector('.replyStart') && !rsheet.querySelector('#stepStop, [data-stop], .allow, .deny');

        // Polling cycle (loadChat) refreshes the open room sheet and brings in the new post at the bottom.
        await loadChat();
        await wait();
        const afterPollPosts = [...rsheet.querySelectorAll('.rpost')];
        const pollRefreshed = r9Calls >= 2 && afterPollPosts.length === 20
          && afterPollPosts[afterPollPosts.length - 1].querySelector('.md b')?.textContent === 'new'
          && !rsheet.querySelector('.rwork')
          && Math.abs((rlist.scrollHeight - rlist.clientHeight) - rlist.scrollTop) < 4;

        // Back button returns to the orders sheet; tapping R14 shows the empty room cleanly.
        rsheet.querySelector('[data-room-back]').click();
        const backToOrders = sheetOpen && !!$('sheetBody').querySelector('.osheet');
        $('sheetBody').querySelector('button.orow[data-open-room="R14"]').click();
        await wait();
        const emptyRoomOk = sheetOpen && !!$('sheetBody').querySelector('.rsheet .rnote')
          && $('sheetBody').querySelector('.rsheet .rnote').textContent === ORDER_S.emptyRoom
          && $('sheetBody').querySelector('.rsheet .rsub').textContent.includes('Claude (학교)');

        // Unknown room shows a clean error in the sheet.
        openRoomSheet('R99', 'R99');
        await wait();
        const errRoomOk = sheetOpen && $('sheetBody').querySelector('.rsheet .rnote.rerr')?.textContent === badRoomData.error;

        // Closing the sheet resets roomOpen; emptying orders closes the orders sheet and hides the bar.
        $('sheetBody').querySelector('[data-room-close]').click();
        const closedRoom = !sheetOpen && roomOpen === null;
        bar.click();
        draw(emptyData);
        const closedOnEmpty = !sheetOpen && bar.classList.contains('hidden');

        draw(sixData);
        bar.click();
        cache[cats.id] = cats;
        location.hash = '#c=' + cats.id;
        route();
        const switched = !sheetOpen && bar.textContent.includes(ordersSummary(cats.orders));
        bar.click();
        const catRows = $('sheetBody').querySelectorAll('.osheet .orow');
        const catsOnly = catRows.length === 1 && catRows[0].textContent.includes('Cat animation');

        sheetShow(false);
        const toggle = $('list').querySelector('[data-children="' + sixData.id + '"]');
        toggle.click();
        const branch = toggle.closest('.branch'), family = branch.querySelector('.family');
        const clean = !family.classList.contains('hidden') && !branch.querySelector('.progressChip, .stepDot')
          && family.querySelectorAll('.nested').length === 2 && family.querySelector('[data-more]').textContent === S.olderChats;
        loadList = () => {};
        family.querySelector('[data-more]').click();
        const requested = listPath().includes('n.history.' + sixData.id + '=5');
        renderList(withHistory);
        const expanded = $('list').querySelector('[data-children="' + sixData.id + '"]').closest('.branch');
        const historyOK = requested && !!expanded.querySelector('.stepDot.done') && expanded.textContent.includes('Goal of W6');
        expanded.querySelector('[data-less]').click();
        renderList(listData);
        $('list').querySelector('[data-id="' + emptyRoomData.id + '"]').click();
        await wait();
        const fromList = chatId === sixData.id && roomOpen?.room === emptyRoomData.id && $('plan').classList.contains('hidden')
          && !!$('sheetBody').querySelector('.rsheet .rinput textarea') && !!$('sheetBody').querySelector('.rnote');
        window.webkit.messageHandlers.testPage.postMessage([
          clean, historyOK && !listPath().includes('n.history.'), fromList, listSub, hiddenForRegular, barShown, sheetOk && deletedNonTappable, capped, keptScroll,
          roomOpened, roomComposer, pollRefreshed, backToOrders && emptyRoomOk, errRoomOk, closedRoom && closedOnEmpty, switched && catsOnly
        ]);
        })();
        """, width: 393, height: 852)
    expect(results == Array(repeating: true, count: 16),
           "phone orders/room page: room list, history, open from list, list subtitle, hidden, bar, rows, 60vh scroll, keep scroll, room md+bottom, composer, poll refresh, back+empty, 404 error, close, project switch: \(String(describing: results))")
}

private func testRemoteComposerKeys(_ html: String) {
    let results = exerciseRemotePage(html, """
        const box = $('text'), send = $('send');
        let clicks = 0;
        send.disabled = false;
        send.addEventListener('click', e => { clicks++; e.stopImmediatePropagation(); }, true);
        const press = (extra = {}) => {
          const event = new KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true, ...extra});
          box.dispatchEvent(event);
          return event.defaultPrevented;
        };
        const sent = press() && clicks === 1;
        const newline = !press({shiftKey: true}) && clicks === 1;
        const combining = !press({isComposing: true}) && clicks === 1;
        send.disabled = true;
        const disabled = press() && clicks === 1;
        window.webkit.messageHandlers.testPage.postMessage([sent, newline, combining, disabled]);
        """)
    expect(results == [true, true, true, true], "Mac panel composer: Enter sends, Shift+Enter and IME keep their defaults, disabled Send stays disabled: \(String(describing: results))")
}

private func testRemoteDigest(_ chat: Discussion, _ room: UUID, _ html: String) {
    guard let at = chat.conversations.firstIndex(where: { $0.id == room }) else { fatalError("missing phone chat") }
    let saved = chat.conversations[at].turns
    defer { chat.conversations[at].turns = saved }
    var turn = ChatTurn(question: "Which one?\nWhy?", final: "**Second**", finalBy: "Gemini", mode: 0,
                        moreAnswers: [.init(round: 1, speaker: "Other", text: "Unavailable", failed: true),
                                      .init(round: 1, speaker: "Renamed", text: "**First**", failed: false, accountID: "a")],
                        answerOrder: ["a", "b", "c", "d"], answerNames: ["Claude", "Gemini", "Other", "Absent"], finalAccountID: "b")
    func snapshot() -> [[String: Any]] {
        chat.conversations[at].turns = [turn]
        return RemoteChats.chat(chat, room, opened: false)?["turns"] as? [[String: Any]] ?? []
    }
    let plain = snapshot()
    let ref = plain.last?["answer"] as? [String: String]
    expect(ref?["key"] == turn.id.uuidString + "." + turn.moreAnswers![1].id.uuidString && plain[2]["answer"] == nil,
           "phone targets completed answers by stable entry ID, never failed rows")
    var forged = ref ?? [:]; forged["selection"] = "not in the answer"
    expect(RemoteChats.send(chat, room: room, text: "ask", photos: [], replyTo: forged) != nil, "reject fabricated phone selection")
    expect(plain.count == 4 && plain.allSatisfy { $0["digest"] == nil }, "phone: no digest keeps separate answers")
    turn.digest = "**Summary**"; turn.digestBy = "Claude"; turn.digestModel = "Writer"
    turn.digestStances = ["Claude": "Yes <ok>", "Other": "No"]
    turn.error = "Turn error"; turn.status = "Finishing"; turn.waitingApproval = true; turn.askedAt = Date()
    let wasRunning = chat.runningRooms.contains(room)
    chat.runningRooms.insert(room)
    let grouped = snapshot(), row = grouped.last ?? [:]
    if !wasRunning { chat.runningRooms.remove(room) }
    let digest = row["digest"] as? [String: Any] ?? [:], answers = row["answers"] as? [[String: Any]] ?? []
    expect(grouped.count == 2 && digest["name"] as? String == turn.digestBy && digest["text"] as? String == turn.digest
           && digest["model"] as? String == turn.digestModel && digest["stances"] as? [String: String] == turn.digestStances
           && answers.compactMap { $0["text"] as? String } == ["**Second**", "Unavailable", "**First**"],
           "phone: the summary includes its writer, model, stances and all answers")
    expect(row["error"] as? String == turn.error && row["status"] != nil && row["approval"] as? Bool == true && row["since"] != nil
           && answers.last?["error"] is NSNull, "phone: turn status and error stay on the summary, not the last speaker")
    turn.mode = 1
    expect(snapshot().allSatisfy { $0["digest"] == nil }, "phone: only Opinion has a digest")
    turn.mode = 0; turn.answerOrder = ["a"]
    expect(snapshot().allSatisfy { $0["digest"] == nil }, "phone: a single AI has no digest")

    let json = String(decoding: try! JSONSerialization.data(withJSONObject: [plain, grouped]), as: UTF8.self)
    let results = exerciseRemotePage(html, """
        const [plainRows, digestRows] = \(json), list = $('turns'), panel = $('sheetBody');
        const drawRows = turns => renderChat({turns, title: 'Test', approvals: []}, false);
        drawRows(plainRows);
        const flat = list.querySelectorAll('.md').length === 3;
        drawRows(digestRows);
        const chips = list.querySelectorAll('.opinionChip');
        const summary = list.querySelector('.md b')?.textContent === 'Summary' && !list.textContent.includes('First')
          && list.querySelector('.who').textContent.includes('Claude · ' + S.opinionSummary);
        const labels = chips.length === 4 && chips[0].textContent.includes('Yes <ok>') && chips[1].textContent.trim() === 'Gemini'
          && chips[2].textContent.includes(S.opinionFailed) && chips[3].textContent.trim() === 'Absent';
        chips[1]?.click();
        const answerOpened = sheetOpen && panel.querySelector('.md b')?.textContent === 'Second'
          && panel.querySelector('.opinionQuestion')?.textContent.includes('Which one?');
        panel.querySelector('[data-answer-tab="0"]')?.click();
        const switched = panel.querySelector('.md b')?.textContent === 'First';
        const selected = panel.querySelector('.turn')._answer;
        const exactTarget = selected?.key === plainRows[3].answer.key && !!panel.querySelector('.replyStart');
        digestRows[1].answers[2].text += ' More text.'.repeat(1000);
        drawRows(digestRows);
        $('sheet').scrollTop = 120;
        digestRows[1].digest.stances.Claude = 'Changed';
        drawRows(digestRows);
        const refreshed = $('sheet').scrollTop === 120 && list.textContent.includes('Changed');
        panel.querySelector('[data-answer-tab="2"]')?.click();
        const failedReply = panel.querySelector('.error')?.textContent === 'Unavailable';
        panel.querySelector('.opinionClose')?.click();
        window.webkit.messageHandlers.testPage.postMessage([flat, summary, labels, !!answerOpened, switched && exactTarget, failedReply, !sheetOpen, refreshed]);
        """)
    expect(results == Array(repeating: true, count: 8), "phone: flat → summary, chips, answer sheet, tabs, failure, close, stance refresh: \(String(describing: results))")
}

// The goal on the phone (GoalDock.remote, RemoteChats.steps): the card's items with the lines the Mac's help shows, what still
// runs as its start (so two polls give the same body and ETag), what ended as a fixed time; nothing for a finished goal. The
// page draws the strip above the queue bar, the sheet with every item's notes on a tap, and the steps line that stays unfolded.
private func testRemoteGoal(_ chat: Discussion, _ room: UUID, _ html: String) {
    guard let at = chat.conversations.firstIndex(where: { $0.id == room }) else { fatalError("missing phone chat") }
    let saved = chat.conversations[at]
    defer { chat.conversations[at] = saved }
    let start = Date(timeIntervalSince1970: 1_800_000_000), epoch = Int(start.timeIntervalSince1970)
    var goal = ChatGoal(title: "Phone goal", items: [.init(id: 1, text: "Done item"), .init(id: 2, text: "A long item in progress", doneWhen: "tests pass"),
                                                     .init(id: 3, text: "Needs you")])
    goal.items[0].state = .done; goal.items[0].evidence = "abc123"; goal.items[0].started = start; goal.items[0].ended = start.addingTimeInterval(130)
    goal.items[1].state = .doing; goal.items[1].started = start.addingTimeInterval(130)
    goal.items[2].state = .blocked; goal.items[2].reason = "Try it on the iPhone"; goal.items[2].started = start; goal.items[2].ended = start.addingTimeInterval(5)
    var read = WorkStep(text: "Read code", status: .done); read.started = start; read.ended = start.addingTimeInterval(65)
    var run = WorkStep(text: "Run tests", status: .doing); run.started = start.addingTimeInterval(65); run.sub = "[2/5] swift"; run.subStarted = start.addingTimeInterval(70)
    var turn = ChatTurn(question: "Go", status: "Working", final: "So far", finalBy: "Claude", plan: [read, run, WorkStep(text: "Commit", status: .todo)])
    func body() -> [String: Any] {
        chat.conversations[at].goal = goal; chat.conversations[at].turns = [turn]
        return RemoteChats.chat(chat, room, opened: false) ?? [:]
    }
    func answer(_ data: [String: Any]) -> [String: Any] { (data["turns"] as? [[String: Any]] ?? []).first { $0["mine"] as? Bool == false } ?? [:] }
    let first = body(), g = first["goal"] as? [String: Any] ?? [:], items = g["items"] as? [[String: Any]] ?? []
    expect(g["title"] as? String == "Phone goal" && g["done"] as? Int == 1 && g["total"] as? Int == 3 && g["phase"] as? String == "running"
           && g["state"] == nil && g["todo"] as? Bool == false, "phone goal: the card's title, count and phase: \(g)")
    let notes = items.map { $0["notes"] as? [String] ?? [] }
    expect(items.count == 3 && items[0]["time"] as? String == "2:10" && items[0]["since"] == nil && items[1]["since"] as? Int == epoch + 130
           && items[1]["time"] == nil && items[2]["time"] as? String == "0:05" && notes[0].contains { $0.contains("abc123") }
           && notes[1].contains { $0.contains("tests pass") } && notes[2].first?.contains("Try it on the iPhone") == true,
           "phone goal: ended items as times, the running one as its start, the help's lines: \(items)")
    let sub = g["sub"] as? [String: Any] ?? [:]
    expect(sub["text"] as? String == "[2/5] swift" && sub["since"] as? Int == epoch + 70, "phone goal: what runs now in the item: \(sub)")
    let row = answer(first), plan = row["plan"] as? [[String: Any]] ?? []
    expect(plan.count == 3 && plan[0]["time"] as? String == "1:05" && plan[1]["since"] as? Int == epoch + 65 && plan[1]["sub"] as? String == "[2/5] swift"
           && plan[1]["subSince"] as? Int == epoch + 70 && plan[2]["time"] == nil && row["live"] as? Bool == true && row["goalNote"] == nil,
           "phone steps: the answer's steps, the running one as its start: \(row)")
    let json = { (v: Any) in String(decoding: try! JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]), as: UTF8.self) }
    let again = body()
    expect(json([first["goal"] ?? NSNull(), first["turns"] ?? NSNull()]) == json([again["goal"] ?? NSNull(), again["turns"] ?? NSNull()]),
           "phone goal: the same chat gives the same body on the next poll (no time counting in it)")
    turn.status = ""; turn.goalNote = "#1 done"
    let idle = body(), idleGoal = idle["goal"] as? [String: Any] ?? [:], idleRow = answer(idle)
    let idleItems = idleGoal["items"] as? [[String: Any]] ?? [], idlePlan = idleRow["plan"] as? [[String: Any]] ?? []
    expect(idleItems.count == 3 && idleItems[1]["since"] == nil && idleGoal["sub"] == nil && idlePlan.count == 3 && idlePlan[1]["since"] == nil
           && idlePlan[1]["sub"] == nil && idleRow["live"] == nil && idleRow["goalNote"] as? String == "#1 done",
           "phone goal: nothing counts up once the turn ended; a Goal turn sends its line")
    goal.finishedAt = Date()
    expect(body()["goal"] == nil, "phone goal: a finished goal has no strip")
    goal.finishedAt = nil; turn.status = "Working"; turn.goalNote = nil

    let results = exerciseRemotePage(html, """
        const [data, gone] = \(json([first, idle])), panel = $('sheetBody');
        const draw = d => renderChat(Object.assign({}, d, {approvals: []}), false);
        draw(data);
        const bar = $('goalBar');
        const strip = !!bar && !bar.classList.contains('hidden') && bar.textContent.includes('1/3') && bar.textContent.includes('#2 A long item in progress')
          && bar.nextElementSibling === $('queueBar');
        bar.click();
        const sheet = sheetOpen && panel.querySelectorAll('.gsheet .grow').length === 3 && panel.textContent.includes('Try it on the iPhone')
          && panel.textContent.includes('abc123') && panel.textContent.includes('tests pass') && panel.textContent.includes('[2/5] swift');
        goalTick();
        const clocks = [...document.querySelectorAll('[data-clock]')], counted = clocks.length >= 2 && clocks.every(e => /^\\d+:\\d\\d/.test(e.textContent));
        sheetShow(false);
        const steps = () => $('turns').querySelector('.steps');
        const line = !!steps() && !steps().classList.contains('open') && steps().querySelector('.stext').textContent
          === GOAL_S.steps.replace('{d}', 1).replace('{n}', 3) + ' · Run tests · [2/5] swift';
        const t = data.turns.find(t => t.plan), both = stepsHtml(Object.assign({}, t, {plan: t.plan.map((s, i) => i ? s : Object.assign({}, s, {status: 'doing'}))}));
        const last = both.includes(' · Run tests · [2/5] swift</span>');
        steps().querySelector('.shead').click();
        data.turns[data.turns.length - 1].text += ' more';
        draw(data);
        const kept = steps().classList.contains('open') && steps().querySelectorAll('.grow').length === 3;
        bar.click();
        draw(Object.assign({}, gone, {goal: null}));
        const closed = !sheetOpen && $('goalBar').classList.contains('hidden') && steps().querySelector('.stext').textContent.startsWith(GOAL_S.thisTurn + '#1 done');
        window.webkit.messageHandlers.testPage.postMessage([strip, !!sheet, counted, line && last, kept, closed]);
        """)
    expect(results == Array(repeating: true, count: 6), "phone goal page: strip, sheet, clocks, steps line, kept unfolded, gone: \(String(describing: results))")
}

// The page's markdown() on the Mac's copy-card inputs (ChatCodeCards.cases): per card its classes, label, what Copy takes and
// whether Copy is on; a reply still being written (writing) keeps an unclosed card's buttons off.
private final class RemoteCardProbe: NSObject, WKScriptMessageHandler {
    var results: [[[String]]]?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        results = message.body as? [[[String]]]
    }
}

private func testRemoteCodeCards(_ html: String) {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let probe = RemoteCardProbe()
    config.userContentController.add(probe, name: "testCards")
    config.userContentController.addUserScript(WKUserScript(source: """
        Object.defineProperty(window, 'localStorage', {value: {getItem: () => null, removeItem: () => {}}});
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let inputs = ChatCodeCards.cases.map(\.0) + ["```python\nprint(1)", "```\n## not a heading\n| a | b |\n|---|---|\n```\n# Title #",
                                                 "- step\n  ```zsh\n  ls\n  ```"]
    let json = String(decoding: try! JSONSerialization.data(withJSONObject: inputs), as: UTF8.self)
    let exercise = """
        const inputs = \(json);
        const read = (text, writing) => { const d = document.createElement('div'); d.innerHTML = markdown(text, {}, writing);
          return [...d.querySelectorAll('.code')].map(c => [c.className, c.querySelector('.chead span').textContent, c.dataset.copy,
            c.querySelector('.ccopy').disabled ? 'off' : 'on', String(d.querySelectorAll('h1').length)]); };
        window.webkit.messageHandlers.testCards.postMessage(inputs.map((t, i) => read(t, i === 4)));
        """
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 820), configuration: config)
    view.loadHTMLString(html.replacingOccurrences(of: "route();\n</script>", with: exercise + "\n</script>"), baseURL: nil)
    let deadline = Date().addingTimeInterval(8)
    while probe.results == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let want: [[[String]]] = [
        [["code text", "Email body", "Hi Wendy,\n\n**not bold** | # kept", "on", "0"]],
        [["code", "zsh", "zsh run.sh\n```", "on", "0"]],
        [["code", "README part", "```\ninner\n```", "on", "0"]],
        [["code text", L("텍스트", "Text"), "\n  indented", "on", "0"]],
        [["code", "python", "print(1)", "off", "0"]],
        [["code text", "Note", "ok", "on", "0"]],
        [["code", "python", "print(1)", "on", "0"]],
        [["code", L("코드", "Code"), "## not a heading\n| a | b |\n|---|---|", "on", "1"]],
        [["code", "zsh", "  ls", "on", "0"]],
    ]
    expect(probe.results == want, "phone page: copy cards read like the Mac's: \(String(describing: probe.results))")
}

/// iPhone access (PhoneAccess.swift): `tailscale status`/`serve status` JSON read the way the window shows it; only iOS
/// peers count as phones, an iPhone named "localhost" takes its DNS name, and nothing served means no web access.
func testPhoneAccess() {
    let status = """
    {"BackendState":"Running","CertDomains":["mac.tail1.ts.net"],
     "Self":{"DNSName":"mac.tail1.ts.net.","OS":"macOS"},
     "Peer":{"k1":{"ID":"1","HostName":"localhost","DNSName":"iphone-15-pro.tail1.ts.net.","OS":"iOS","Online":true,"LastSeen":"0001-01-01T00:00:00Z"},
             "k2":{"ID":"2","HostName":"old-phone","DNSName":"","OS":"iOS","Online":false,"LastSeen":"2026-11-15T10:00:00.5Z"},
             "k3":{"ID":"3","HostName":"mini","DNSName":"mini.tail1.ts.net.","OS":"macOS","Online":true}}}
    """
    let serve = """
    {"TCP":{"443":{"HTTPS":true}},"Web":{"mac.tail1.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8787"}}}}}
    """
    let s = TailnetStatus.parse(status: Data(status.utf8), serve: Data(serve.utf8))
    expect(s.state == .running && s.host == "mac.tail1.ts.net" && s.https, "phone access: host and HTTPS")
    expect(s.url?.absoluteString == "https://mac.tail1.ts.net/", "phone access: the QR's address")
    expect(s.served == "http://127.0.0.1:8787", "phone access: what serve sends the address to")
    expect(s.phones.map(\.name) == ["iphone-15-pro", "old-phone"], "phone access: only iPhones, online first, named by DNS")
    expect(s.phones[0].online && s.phones[0].lastSeen == nil, "phone access: an online phone has no last seen")
    expect(!s.phones[1].online && s.phones[1].lastSeen != nil, "phone access: an offline phone's last seen")
    expect(s.macs == ["mini.tail1.ts.net": true], "phone access: the other Macs on the tailnet, by DNS name, with Online")
    let idle = TailnetStatus.parse(status: Data(#"{"BackendState":"Stopped","Self":{"DNSName":"mac.tail1.ts.net."}}"#.utf8), serve: Data("{}".utf8))
    expect(idle.state == .stopped && idle.served == nil && !idle.https && idle.phones.isEmpty, "phone access: stopped, nothing served")
    expect(TailnetStatus.parse(status: nil, serve: nil).state == .missing, "phone access: no CLI output means not installed")
    expect(TailnetStatus.qr("https://mac.tail1.ts.net/") != nil, "phone access: the QR is drawn")

    // iPhone alerts: at this Mac an approval card still waiting is looked at again (not dropped), other items are not;
    // once away everything still in the inbox goes, and an item already gone never does.
    let at = PhoneServer.pushPlan(["card", "todo", "gone"], still: ["card", "todo"], away: false, approvals: ["card", "gone"])
    expect(at.now.isEmpty && at.again == ["card"], "phone push: at the Mac only the waiting approval card is kept for later: \(at)")
    let left = PhoneServer.pushPlan(["card", "todo", "gone"], still: ["card", "todo"], away: true, approvals: ["card"])
    expect(left.now == ["card", "todo"] && left.again.isEmpty, "phone push: away, what is still there goes now: \(left)")
    let ended = PhoneServer.pushPlan(["card"], still: ["card"], away: true, approvals: [], recheck: true)
    expect(ended.now.isEmpty && ended.again.isEmpty, "phone push: a held card that timed out (its note keeps the id) is not sent once away: \(ended)")
    let waiting = PhoneServer.pushPlan(["card"], still: ["card"], away: true, approvals: ["card"], recheck: true)
    expect(waiting.now == ["card"], "phone push: a held card still waiting goes once away")
    let server = PhoneServer(enabled: false), savedIdle = server.idleSeconds
    server.idleSeconds = { 10 }; server.screenLocked = { true }
    expect(server.away, "phone push: a locked screen counts as away even right after input")
    server.screenLocked = { false }
    expect(!server.away, "phone push: recent input and an unlocked screen is at the Mac")
    server.idleSeconds = { PhoneServer.atMac }
    expect(server.away, "phone push: no input for atMac is away")
    server.idleSeconds = savedIdle
}

/// The phone page's /api/ (PhoneServer.handle → Discussion.remote*): a message with a photo sent from the phone starts a
/// turn like the message box, the chat and its picture come back, the list has it, and an approval decided on the phone
/// leaves ProjectCenter (so the Mac's card goes too); a second decision and unknown chats are refused.
func testPhoneServer() {
    let model = AppModel()
    model.accounts = [Account(id: "phone-claude", provider: .claude, name: "Phone Claude")]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.soloAccountID = "phone-claude" }
    chat.fakeModels.onWorkspace = { _, _, _, _, _ in .success("phone answer") }
    chat.fakeModels.onAnswer = { _, _, _, _, _ in .success("phone answer") }
    let server = PhoneServer.shared
    let saved = server.discussion
    server.discussion = chat
    defer { server.discussion = saved }
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> (Int, [String: Any]) {
        let data = body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let parts = path.split(separator: "?", maxSplits: 1)
        let query = parts.count > 1 ? Dictionary(uniqueKeysWithValues: parts[1].split(separator: "&").map { item -> (String, String) in
            let kv = item.split(separator: "="); return (String(kv[0]), kv.count > 1 ? String(kv[1]) : "") }) : [:]
        let response = server.handle(RemoteRequest(method: method, path: String(parts[0]), query: query, body: data))
        return (response.status, ((try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]) ?? ["raw": response.body])
    }
    let assistant = AssistantCenter.shared
    expect(call("GET", "/api/assistant").1["enabled"] as? Bool == false &&
           call("POST", "/api/assistant/send", ["text": "must not be saved"]).0 == 409,
           "phone server: the disabled assistant is absent and rejects writes")
    let originalPersona = assistant.persona
    assistant.persona = AssistantPersona(name: "Phone assistant", setupDone: true)
    assistant.enabled = true
    expect(call("POST", "/api/assistant/send", ["text": "in the assistant lane"]).0 == 200,
           "phone server: send to the singleton assistant")
    let lane = call("GET", "/api/assistant").1
    let laneMessages = lane["messages"] as? [[String: Any]] ?? []
    let phoneMessage = laneMessages.first { $0["text"] as? String == "in the assistant lane" }
    expect(lane["name"] as? String == "Phone assistant" && phoneMessage?["device"] as? String == "iPhone",
           "phone server: assistant lane keeps its persona and the iPhone message")
    if let id = phoneMessage?["id"] as? String {
        expect(call("POST", "/api/assistant/forget/" + id, [:]).0 == 200, "phone server: forget the local message")
    }
    assistant.enabled = false
    assistant.persona = originalPersona
    func settle() {
        let deadline = Date().addingTimeInterval(5)
        while !chat.runningRooms.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    let room = chat.currentID
    let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
    let sent = call("POST", "/api/chat/\(room.uuidString)/send", ["text": "from the phone", "images": [png.base64EncodedString()]])
    expect(sent.0 == 200, "phone server: the message is sent \(sent.1)")
    settle()
    expect(chat.conversation(room).turns.count == 1 && chat.conversation(room).turns[0].question == "from the phone"
           && chat.conversation(room).turns[0].images?.count == 1 && chat.conversation(room).turns[0].final == "phone answer",
           "phone server: one turn with the photo, answered")
    expect(chat.draft.isEmpty, "phone server: the Mac's message box is left alone")
    let opened = call("GET", "/api/chat/\(room.uuidString)?open=1")
    let turns = opened.1["turns"] as? [[String: Any]] ?? []
    expect(opened.0 == 200 && turns.count == 2 && turns[0]["mine"] as? Bool == true && turns[1]["text"] as? String == "phone answer"
           && turns[1]["name"] as? String != nil, "phone server: the chat reads as my message, then the answer")
    let link = (turns[0]["images"] as? [String])?.first ?? ""
    let picture = server.handle(RemoteRequest(method: "GET", path: link))
    expect(picture.status == 200 && picture.type == "image/png" && !picture.body.isEmpty, "phone server: the photo is served")
    // AI pictures go where the answer put them, as on the Mac: a [Picture N] line gets its picture ("places"), a marker
    // inside a sentence and a picture with no marker are listed under the answer ("images").
    if let at = chat.conversations.firstIndex(where: { $0.id == room }) {
        let drawn = (1...3).compactMap { try? ImageStore.importImage(png, name: "picture-\($0).png", conversationID: room) }
        chat.conversations[at].turns[0].final = "Before\n\n[Picture 1]\n\nThe second, [Picture 2], is named in a sentence.\n\nAfter"
        chat.conversations[at].turns[0].finalImages = drawn
        let answer = (call("GET", "/api/chat/\(room.uuidString)").1["turns"] as? [[String: Any]] ?? []).last ?? [:]
        let places = answer["places"] as? [String: String] ?? [:], loose = answer["images"] as? [String] ?? []
        let url = { (image: ChatImage) in "/api/image/\(room.uuidString)/\(image.id.uuidString)" }
        expect(drawn.count == 3 && places == ["1": url(drawn[0])] && loose == [url(drawn[1]), url(drawn[2])],
               "phone server: a picture's place in the answer comes with it: \(places) \(loose)")
        chat.conversations[at].turns[0].final = "phone answer"
        chat.conversations[at].turns[0].finalImages = nil
    }
    let markdown = String(decoding: RemotePage.html(), as: UTF8.self)
    testRemoteComposerKeys(markdown)
    testRemoteDigest(chat, room, markdown)
    testRemoteGoal(chat, room, markdown)
    testRemoteCodeCards(markdown)
    expect(markdown.contains("function pictureLine(l, places, made)") && markdown.contains("markdown(t.text, t.places, !!t.waiting, t.made)") && markdown.contains("PICS.test(l)"),
           "phone page: [Picture N] lines are drawn as their pictures, in place")
    // A local picture the Mac could not show is a card on the page too; its "Load again" has the Mac look again and
    // save what it finds (both devices then show it). The big view has a Save button.
    expect(markdown.contains("(m = missingLine(l))") && markdown.contains("'/pictures', { turn }") && markdown.contains("id=\"viewerSave\"")
           && markdown.contains("navigator.canShare"), "phone page: missing-picture cards with Load again, Save in the big view")
    // Over a slow link: the chat asks for the Mac's small JPEG (?w=), a cut-off picture loads again twice by itself and then
    // waits for a tap, and the big view and Save take the original.
    expect(markdown.contains("function picSrc(url)") && markdown.contains("'w=768'") && !markdown.contains("esc(withKey(f.link))")
           && markdown.contains("function picRetry(i, again)") && markdown.contains("picRetry(img, true)") && markdown.contains("big.dataset.full = full")
           && markdown.contains("querySelector('img').dataset.full"), "phone page: small pictures in the chat, retry, originals in the big view")
    if let at = chat.conversations.firstIndex(where: { $0.id == room }) {
        let folder = ChatFolders.folder(room)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        chat.conversations[at].turns[0].final = "Preview:\n\n![p](<\(folder.path)/later.png> \"no such file\")"
        let turnID = chat.conversations[at].turns[0].id
        expect(call("POST", "/api/chat/\(room.uuidString)/pictures", ["turn": UUID().uuidString]).0 == 404, "phone server: load again needs a turn of the chat")
        try? png.write(to: folder.appendingPathComponent("later.png"))
        expect(call("POST", "/api/chat/\(room.uuidString)/pictures", ["turn": turnID.uuidString]).0 == 200, "phone server: load again is accepted")
        let deadline = Date().addingTimeInterval(5)
        while chat.conversation(room).turns[0].finalImages == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let loaded = (call("GET", "/api/chat/\(room.uuidString)").1["turns"] as? [[String: Any]] ?? []).last ?? [:]
        expect(chat.conversation(room).turns[0].final == "Preview:\n\n" + L("[그림 1]", "[Picture 1]") && (loaded["places"] as? [String: String])?["1"] != nil,
               "phone server: the picture found again is in place on the page \(String(describing: chat.conversation(room).turns[0].final))")
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("later.png"))
        if let at = chat.conversations.firstIndex(where: { $0.id == room }) {
            chat.conversations[at].turns[0].final = "phone answer"; chat.conversations[at].turns[0].finalImages = nil
        }
    }
    // Which Mac the page is: its nickname comes with the list and with each chat, and the page shows it after the title.
    let savedName = server.deviceName
    server.deviceName = { "Pro" }
    expect(call("GET", "/api/chats").1["device"] as? String == "Pro" && call("GET", "/api/chat/\(room.uuidString)").1["device"] as? String == "Pro",
           "phone server: the Mac's nickname comes with the list and the chat")
    server.deviceName = savedName
    let titled = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(titled.contains("<b>AI Illuminati</b><small class=\"mac\"></small>") && titled.contains("<h1>AI Illuminati</h1>") && titled.contains("showMac(data.device)") && titled.contains("chatSub(data.project"),
           "phone page: the nickname in the list's bar and in the chat's small line")
    // The Mac message box's @ and "/" lists: they come with the chat (a plain chat offers no work or one) and, for a new
    // chat, from GET /api/chat/new; none in a meeting record. An account picked from the page's @ list answers the
    // message and its "@name" leaves the question; an id the chat cannot call is dropped.
    model.accounts.append(Account(id: "phone-codex", provider: .codex, name: "Phone GPT"))
    let picks = call("GET", "/api/chat/\(room.uuidString)").1
    let offered = picks["mentions"] as? [[String: Any]] ?? [], ways = picks["routes"] as? [[String: Any]] ?? []
    expect(offered.compactMap { $0["id"] as? String } == ["phone-claude", "phone-codex"] && (offered.last?["names"] as? [String])?.contains("지피") == true
           && offered.allSatisfy { $0["usage"] is String && ($0["keys"] as? [String])?.isEmpty == false && ($0["color"] as? [String])?.count == 2 },
           "phone server: the @ list's accounts with the words that find them, usage and colors \(offered)")
    expect(ways.compactMap { $0["word"] as? String } == ["all", "meet"] && (ways.first?["words"] as? [String])?.contains("모두") == true,
           "phone server: a plain chat's / list is all and meet \(ways)")
    let blank = call("GET", "/api/chat/new").1
    expect((blank["mentions"] as? [Any])?.count == 2 && (blank["routes"] as? [[String: Any]])?.compactMap { $0["word"] as? String } == ["all", "meet"],
           "phone server: a new chat's message box gets the lists too \(blank)")
    let record = RemoteChats.picks(chat, plain: false, project: true, lock: nil)
    expect((record["mentions"] as? [Any])?.isEmpty == true && (record["routes"] as? [Any])?.isEmpty == true, "phone server: no lists where the Mac shows none")
    let gpt = chat.label(model.accounts[1])
    let mentioned = call("POST", "/api/chat/\(room.uuidString)/send", ["text": "@\(gpt) which one?", "images": [], "mentions": ["phone-codex", "nobody"]])
    settle()
    expect(mentioned.0 == 200 && chat.conversation(room).turns.last?.question == "which one?",
           "phone server: the account picked on the page is called \(String(describing: chat.conversation(room).turns.last?.question))")
    model.accounts.removeLast()
    if let at = chat.conversations.firstIndex(where: { $0.id == room }), chat.conversation(room).turns.count > 1 { chat.conversations[at].turns.removeLast() }
    let page = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(page.contains("id=\"picker\"") && page.contains("function menuFind()") && page.contains("setPicks(data)") && page.contains("{ text, images, mentions, replyTo:replyPayload(ref) }")
           && page.contains("function loadComposer(key, refreshModels)"), "phone page: the @ and / lists above the message box, picks sent with the message")
    // "/draw": the Mac's parser reads the phone's line (a phone dash counts as "--"), the panel and the line under a picture.
    let check = call("POST", "/api/draw/check", ["text": "/draw 16:9 a cat —steps 80", "room": room.uuidString])
    expect(check.0 == 200 && ((check.1["errors"] as? [String])?.count ?? 0) == 1 && check.1["preview"] != nil,
           "phone server: /draw check says why a line would not draw: \(check.1)")
    expect(page.contains("function drawPanel()") && page.contains("/api/draw/check") && page.contains("function madeLine(made, link)"),
           "phone page: the /draw option panel and the settings line under a picture")
    // The message box's chips (the Mac's account, model and thinking pickers): they come with a plain chat, a pick on the
    // phone is saved in the chat (so the Mac's chips show it), and what the chat cannot take is refused.
    func chips() -> [String: Any] { call("GET", "/api/chat/\(room.uuidString)").1["config"] as? [String: Any] ?? [:] }
    func configure(_ body: [String: Any], _ to: UUID? = nil) -> Int { call("POST", "/api/chat/\((to ?? room).uuidString)/configure", body).0 }
    let opus = ClaudeCLI.models[1].id
    expect(chips()["account"] as? String == "phone-claude" && chips()["modelOff"] as? Bool == false
           && (chips()["models"] as? [[String: Any]])?.count == ClaudeCLI.models.count && (chips()["efforts"] as? [[String: Any]])?.count == 5,
           "phone server: the chips come with the chat, with its one account's models and levels \(chips())")
    expect(configure(["model": opus]) == 200 && configure(["effort": "high"]) == 200 && chat.configuration(of: room).model == opus
           && chat.configuration(of: room).effort == "high" && chips()["model"] as? String == opus && chips()["effortTitle"] as? String == CloudEffort.title("high"),
           "phone server: a model and thinking picked on the phone are the chat's")
    expect(configure(["model": "no-such-model"]) == 409 && configure(["effort": "ultra"]) == 409 && configure(["account": "nobody"]) == 409
           && configure([:]) == 409 && configure(["effort": "low"], UUID()) == 409, "phone server: a model, level or account the chat cannot take is refused")
    chat.runningRooms.insert(room)
    expect(configure(["effort": "low"]) == 409 && chat.configuration(of: room).effort == "high", "phone server: nothing changes while the chat answers")
    chat.runningRooms.remove(room)
    expect(configure(["account": ""]) == 200 && chat.configuration(of: room).model == nil && chat.configuration(of: room).soloAccountID == nil
           && chips()["modelOff"] as? Bool == true && (chips()["members"] as? [String])?.isEmpty == true && configure(["model": opus]) == 409,
           "phone server: Auto takes the model back to Auto, and no model is picked without one account")
    expect(configure(["account": "phone-claude"]) == 200 && chat.picks.memberIDs(room: room) == ["phone-claude"] && chat.configuration(of: room).soloAccountID == "phone-claude",
           "phone server: one account picked on the phone answers alone")
    chat.configure(room: room) { $0.effort = nil }
    let fresh = call("GET", "/api/chat/new?account=phone-claude&model=\(opus)&effort=max").1["config"] as? [String: Any] ?? [:]
    let unknown = call("GET", "/api/chat/new?account=nobody&model=\(opus)").1["config"] as? [String: Any] ?? [:]
    expect(fresh["account"] as? String == "phone-claude" && fresh["model"] as? String == opus && fresh["effort"] as? String == "max"
           && unknown["account"] == nil && unknown["model"] is NSNull, "phone server: a new chat's chips as the page picked them, what it cannot take as Auto")
    expect(page.contains("id=\"chips\"") && page.contains("'/configure', pick") && page.contains("config: newPicks[key]")
           && page.contains("data-refresh-models"),
           "phone page: the chips, saved in the chat, a new chat's going with its first message")
    let catalogAccount = Account(id: "phone-model-catalog", provider: .codex, name: "Catalog")
    let catalog = CloudModelCatalog(load: { _, _ in
        .success([.init(id: "future-phone-model", title: "Future Phone Model", efforts: ["high"])])
    })
    catalog.refresh(catalogAccount, force: true)
    let until = Date().addingTimeInterval(3)
    while catalog.read(catalogAccount).ticket != nil, Date() < until { Thread.sleep(forTimeInterval: 0.005) }
    model.accounts.append(catalogAccount)
    expect(configure(["account": catalogAccount.id]) == 200 && chips()["canRefreshModels"] as? Bool == true
           && (chips()["models"] as? [[String: String]])?.first?["id"] == "future-phone-model",
           "phone publishes the same account catalog as the Mac picker")
    expect(configure(["model": "future-phone-model", "modelAccount": "phone-claude"]) == 409
           && configure(["model": "future-phone-model", "modelAccount": catalogAccount.id]) == 200
           && (chips()["efforts"] as? [[String: String]])?.map { $0["id"] } == ["high"],
           "the phone validates models and effort against the current account")
    chat.configure(room: room) { $0.model = "retired-phone-model" }
    expect(chips()["modelMissing"] is String && chat.configuration(of: room).model == "retired-phone-model",
           "a saved model missing from the catalog remains selected")
    let refreshed = call("POST", "/api/chat/new/configure", ["account": catalogAccount.id, "refreshModels": false])
    expect(refreshed.0 == 200 && (refreshed.1["config"] as? [String: Any])?["account"] as? String == catalogAccount.id,
           "a phone draft can request the account catalog independently")
    _ = configure(["account": "phone-claude"])
    model.accounts.removeLast()
    let list = call("GET", "/api/chats").1["sections"] as? [[String: Any]] ?? []
    expect(list.contains { ($0["chats"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == room.uuidString } }, "phone server: the list has the chat")
    // Folding on the phone is the Mac sidebar's (SidebarFold): sections carry its key and state, POST /api/fold changes
    // it (the Mac's sidebar too), and only the keys the list gives are taken.
    func recents() -> [String: Any]? { (call("GET", "/api/chats").1["sections"] as? [[String: Any]] ?? []).first { $0["fold"] as? String == "recents" } }
    let wasFolded = SidebarFold.shared.isFolded("recents")
    expect(recents()?["folded"] as? Bool == wasFolded, "phone server: Recents comes with its fold key and the Mac's state")
    expect(call("POST", "/api/fold", ["key": "recents", "folded": true]).0 == 200 && SidebarFold.shared.isFolded("recents")
           && recents()?["folded"] as? Bool == true, "phone server: folding Recents on the phone folds it on the Mac")
    expect(call("POST", "/api/fold", ["key": "recents", "folded": false]).0 == 200 && !SidebarFold.shared.isFolded("recents")
           && recents()?["folded"] as? Bool == false, "phone server: and unfolds it")
    expect(call("POST", "/api/fold", ["key": "devices", "folded": true]).0 == 400 && call("POST", "/api/fold", ["key": "recents"]).0 == 400,
           "phone server: other keys and a missing state are refused")
    if wasFolded { _ = RemoteChats.fold("recents", folded: true) }
    // The chat's sticky notes: a page of an older version still sends one text (the first note, or a new 메모); the list comes
    // with the chat and on its own, one note opens with its lines and history, the phone edits (into the Mac's open note),
    // makes, finishes and undoes; unknown chats, notes and bodies are refused.
    let notesPath = "/api/chat/\(room.uuidString)/notes"
    expect(call("POST", notesPath, ["text": "from the phone\n- one"]).0 == 200
           && ChatNotes.load(room) == "from the phone\n- one" && call("GET", "/api/chat/\(room.uuidString)").1["notes"] as? String == "from the phone\n- one",
           "phone server: the old single notes text becomes the first note and comes back with the chat")
    let listed = call("GET", notesPath).1["notes"] as? [[String: Any]] ?? []
    let withChat = call("GET", "/api/chat/\(room.uuidString)").1["noteList"] as? [[String: Any]] ?? []
    let firstID = listed.first?["id"] as? Int ?? 0
    expect(listed.count == 1 && withChat.count == 1 && listed.first?["title"] as? String == L("메모", "Memo") && listed.first?["preview"] as? String == "from the phone\n- one"
           && listed.first?["ai"] as? Bool == false, "phone server: the notes list, on its own and with the chat")
    let madeNote = call("POST", notesPath + "/new", ["title": "할 일", "text": "- iPhone 확인"])
    let madeID = madeNote.1["id"] as? Int ?? 0
    expect(madeNote.0 == 200 && madeID > firstID && NoteStore.load(room)?.note(madeID)?.title == "할 일", "phone server: a new note from the phone")
    ChatNotes.shared.open(room); ChatNotes.shared.show(madeID)
    expect(call("POST", notesPath + "/\(madeID)", ["text": "- iPhone 확인\n- 되돌리기"]).0 == 200 && ChatNotes.shared.text == "- iPhone 확인\n- 되돌리기",
           "phone server: an edit while the Mac shows that note goes into the Mac's panel too")
    ChatNotes.shared.text = "typed on the Mac"
    let openedNote = call("GET", notesPath + "/\(madeID)").1
    let history = openedNote["history"] as? [[String: Any]] ?? []
    expect(openedNote["text"] as? String == "typed on the Mac" && (openedNote["lines"] as? [[String: Any]])?.count == 1 && history.count == 2
           && history.first?["ai"] as? Bool == false, "phone server: an opened note has the Mac's typing, its lines and its history, newest first")
    let change = history.first?["id"] as? Int ?? 0
    expect(call("POST", notesPath + "/\(madeID)/undo", ["undo": change]).0 == 200 && NoteStore.load(room)?.note(madeID)?.text == "- iPhone 확인"
           && ChatNotes.shared.text == "- iPhone 확인", "phone server: undo from the phone puts the note back, on the Mac's panel too")
    expect(call("POST", notesPath + "/\(madeID)", ["status": "done"]).0 == 200 && NoteStore.load(room)?.note(madeID)?.status == .done,
           "phone server: a note marked done from the phone")
    ChatNotes.shared.open(UUID())   // the panel off this chat again
    expect(call("POST", "/api/chat/\(UUID().uuidString)/notes", ["text": "x"]).0 == 409 && call("POST", notesPath, [:]).0 == 400
           && call("GET", notesPath + "/999").0 == 404 && call("POST", notesPath + "/999", ["text": "x"]).0 == 409
           && call("POST", notesPath + "/abc", ["text": "x"]).0 == 400 && call("POST", notesPath + "/\(madeID)/undo", [:]).0 == 400
           && call("GET", "/api/chat/\(UUID().uuidString)/notes").0 == 404, "phone server: unknown chats or notes and bad bodies are refused")
    let notesPage = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(notesPage.contains("id=\"notesTool\"") && notesPage.contains("<aside id=\"notes\"") && notesPage.contains("notesFrom(data)")
           && notesPage.contains("id=\"notesList\"") && notesPage.contains("'/notes/' + ") && notesPage.contains("'/undo'")
           && !notesPage.contains("drag.notes") && !notesPage.contains("wheel > 140"),
           "phone page: the notes button, the list and an open note with undo; no swipe-left or trackpad-wheel opening")
    expect(notesPage.contains("const ICON_REPLY = '<svg") && notesPage.contains("'>' + ICON_REPLY + ' <b>' + esc(q.title)")
           && notesPage.contains("class=\"replyStart\">' + ICON_REPLY") && notesPage.contains("<b>' + ICON_REPLY + '<i>")
           && !notesPage.contains("↩") && notesPage.contains(".replyDrag:before {content:\"\";position:absolute;right:-44px;top:50%")
           && notesPage.contains("width:34px;height:34px;border-radius:50%"), "phone page: Reply uses the ICON_REPLY svg in all four places, no ↩ character")
    expect(notesPage.contains(".turn,.rpost {position:relative}") && notesPage.contains("dx < 0 && -dx > Math.abs(dy) * 1.4")
           && notesPage.contains("g.dx = Math.max(0, -dx)") && notesPage.contains("'translateX(-' + Math.min(74, g.dx)")
           && notesPage.contains("g.dx > 36") && notesPage.contains("g.dx >= 58") && notesPage.contains("t.clientX > innerWidth - 24"),
           "phone page: swipe to Reply goes right to left (thresholds 36 and 58, right edge 24 px skipped)")
    // A project's info, only to read (GET /api/project?id=): what the Mac's Project info tab shows, the remote without its
    // password, the rules file by name (its text stays on the Mac), the ★ work folder, links, how many memory notes are in use and the TODOs left.
    let repo = FileManager.default.temporaryDirectory.appendingPathComponent("phone-info-\(UUID().uuidString)").path
    try? FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
    try? "rule one for the AIs".write(toFile: repo + "/AGENTS.md", atomically: true, encoding: .utf8)
    let infoRoom = chat.addProjectChat(ProjectBinding(root: repo, common: repo + "/.git", remote: "origin", remoteURL: "https://me:secret@github.com/me/repo.git"),
                                       title: "info chat", open: false)
    if let at = chat.conversations.firstIndex(where: { $0.id == infoRoom }) { chat.conversations[at].turns = [ChatTurn(question: "q")] }
    let key = chat.conversation(infoRoom).workspace?.project.map(SidebarProjects.key) ?? ""
    _ = try? ProjectInfoStore.shared.addLink(title: "Design doc", url: "https://example.com/doc", to: key)
    _ = ProjectMemoryStore.shared.add(ProjectMemoryNote(kind: .decision, text: "Phones only read project info"), project: key, by: "Claude")
    let shownInfo = call("GET", "/api/project?id=" + key)   // call() passes the query as it is (the server's parser decodes it)
    let infoRules = shownInfo.1["rules"] as? [[String: Any]] ?? [], infoFolders = shownInfo.1["folders"] as? [[String: Any]] ?? []
    let remote = (shownInfo.1["repository"] as? [[String: Any]])?.first?["remote"] as? String ?? ""
    let memory = (shownInfo.1["memory"] as? [[String: Any]] ?? []).first { $0["kind"] as? String == "decision" }
    let firstRule = infoRules.first ?? [:], links = shownInfo.1["links"] as? [[String: String]] ?? []
    expect(shownInfo.0 == 200 && shownInfo.1["chats"] as? Int == 1 && shownInfo.1["todos"] is [Any], "phone server: a project's info to read \(shownInfo.1)")
    expect(remote.contains("github.com/me/repo.git") && !remote.contains("secret"), "phone server: the remote without its password: \(remote)")
    expect(firstRule["name"] as? String == "AGENTS.md" && firstRule["text"] == nil, "phone server: the rules file by name only, not its text")
    expect(infoFolders.first?["kind"] as? String == "work" && links.first?["title"] == "Design doc", "phone server: the ★ work folder and the links")
    expect(memory?["total"] as? Int == 1 && memory?["notes"] == nil, "phone server: how many project memory notes are in use, not their text")
    expect(call("GET", "/api/project?id=nowhere").0 == 404 && call("POST", "/api/project?id=" + key, ["name": "x"]).0 == 404,
           "phone server: an unknown project, and nothing to change through it")
    // Lists start at the Mac's firstPage, also when a browser still requests a shorter limit; "more" carries morePage as its step.
    let folds = SidebarFold.shared
    let savedFirst = folds.firstPage, savedMore = folds.morePage, savedUnread = chat.unreadRooms
    defer { folds.firstPage = savedFirst; folds.morePage = savedMore }
    expect(savedFirst == 3 && savedMore == 5, "phone server: missing settings default to three and five")
    let base = Date()
    let projectChats = (0..<24).map { i -> Conversation in
        var c = Conversation()
        c.title = "Project chat \(i)"
        c.workspace = chat.conversation(infoRoom).workspace
        c.updatedAt = base.addingTimeInterval(-Double(i))
        c.pinned = i == 1 || i == 4
        if i == 23 { c.turns = [ChatTurn(question: "paginationsearchfixture")] }
        return c
    }
    chat.conversations.removeAll { $0.id == infoRoom }
    chat.conversations += projectChats.reversed()
    let folderKey = "project." + key
    func sections(_ path: String) -> [[String: Any]] { call("GET", path).1["sections"] as? [[String: Any]] ?? [] }
    func projectRows(_ path: String) -> (rows: [String], page: Int?, step: Int?, hidden: Int?, folded: Bool?, oldPinInPinned: Bool) {
        let sections = sections(path)
        let projects = sections.first { $0["fold"] as? String == "projects" }?["chats"] as? [[String: Any]] ?? []
        let pins = sections.first { $0["fold"] as? String == "pinned" }?["chats"] as? [[String: Any]] ?? []
        guard let folder = projects.firstIndex(where: { $0["id"] as? String == folderKey }) else { return ([], nil, nil, nil, nil, false) }
        let rows = projects.dropFirst(folder + 1).prefix { $0["depth"] as? Int == 1 }
        let more = projects[folder]["more"] as? [String: Any]
        return (rows.compactMap { $0["id"] as? String }, more?["page"] as? Int, more?["step"] as? Int, more?["hidden"] as? Int, projects[folder]["folded"] as? Bool,
                pins.contains { $0["id"] as? String == projectChats[4].id.uuidString })
    }
    let projectIDs = projectChats.map { $0.id.uuidString }
    func expectProject(_ path: String, count: Int, page: Int, step: Int = 5) {
        let listed = projectRows(path)
        expect(listed.rows == Array(projectIDs.prefix(count)) && listed.page == page && listed.step == step
               && listed.hidden == projectIDs.count - count && listed.oldPinInPinned,
               "phone server: \(path) returns \(count) rows in recency order, the page, step and hidden count, with the older pin still in Pinned")
    }
    coordinatorLedger(true)
    testRemoteCoordinator(chat, projectChats[0].workspace!.project!, markdown, call: call)
    testRemoteReconcile(chat, call: call)
    coordinatorLedger(false)
    testRemoteOrders(chat, room, markdown, call: call)
    expectProject("/api/chats", count: 3, page: 3)
    expectProject("/api/chats?n.\(folderKey)=8", count: 8, page: 3)
    folds.firstPage = 1; folds.morePage = 2
    expectProject("/api/chats", count: 1, page: 1, step: 2)
    folds.firstPage = 20
    expectProject("/api/chats?n.\(folderKey)=6", count: 20, page: 20, step: 2)
    expectProject("/api/chats?n.\(folderKey)=40", count: 24, page: 20, step: 2)
    expectProject("/api/chats", count: 20, page: 20, step: 2)
    folds.firstPage = 3; folds.morePage = 5
    expect(call("POST", "/api/fold", ["key": folderKey, "folded": true]).0 == 200
           && folds.isFolded(folderKey) && projectRows("/api/chats").folded == true, "phone server: folding a project updates the Mac")
    folds.toggle(folderKey)
    expect(projectRows("/api/chats").folded == false, "phone server: reopening the Mac project reaches the phone")
    let foundOlder = call("GET", "/api/search?q=paginationsearchfixture").1["results"] as? [[String: Any]] ?? []
    expect(foundOlder.first?["id"] as? String == projectIDs.last, "phone server: search reaches beyond the project page")
    for (i, projectChat) in projectChats.prefix(7).enumerated() { chat.unreadRooms[projectChat.id] = base.addingTimeInterval(-Double(i)) }
    func unreadRows(_ path: String) -> Int { (sections(path).first { $0["fold"] as? String == "unread" }?["chats"] as? [[String: Any]])?.count ?? 0 }
    let unreadPage = sections("/api/chats").first { $0["fold"] as? String == "unread" }, unreadMore = unreadPage?["more"] as? [String: Any]
    let unreadAll = unreadRows("/api/chats?n.unread=1000")
    expect(unreadRows("/api/chats") == 3 && unreadMore?["page"] as? Int == 3 && unreadMore?["step"] as? Int == 5
           && unreadMore?["hidden"] as? Int == unreadAll - 3, "phone server: Unread follows the same rule: three first, five per Show more \(String(describing: unreadMore)), all \(unreadAll)")
    expect(unreadAll >= 7 && unreadRows("/api/chats?n.unread=8") == min(unreadAll, 8), "phone server: Show more on Unread reaches its older chats")
    chat.unreadRooms = savedUnread
    let projectChatIDs = Set(projectChats.map(\.id))
    chat.conversations.removeAll { projectChatIDs.contains($0.id) }
    let infoPage = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(infoPage.contains("data-info=") && infoPage.contains("function renderInfo(d)") && infoPage.contains("'/api/project?id='")
           && !infoPage.contains("api('/api/project', {"), "phone page: an info button on each project folder opens its info, only to read")
    let foldPage = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(foldPage.contains("data-step=") && foldPage.contains("+ step;"), "phone page: Show more adds the Mac's step, not the first page")
    expect(foldPage.contains("data-fold=") && foldPage.contains("'/api/fold'") && foldPage.contains("isFolded(s.fold, s.folded)")
           && !foldPage.contains("localStorage.setItem('folded'"), "phone page: sections and folders fold through the Mac, not this browser")

    let request = ProjectApproval(room: room, run: UUID(), title: "git_push", detail: "origin main")
    ProjectCenter.shared.requests.append(request)
    let card = (call("GET", "/api/chat/\(room.uuidString)").1["approvals"] as? [[String: Any]])?.first
    expect(card?["id"] as? String == request.id.uuidString && card?["detail"] as? String == "origin main", "phone server: the approval card with its details")
    // The inbox atop the list (the Mac panel's 🔴/🟡): the chat's approval with its detail and chat, an outside tool counting down
    // with its buttons (Always Allow too) and no chat, a timed-out approval with Ask again, a failed answer with Try again,
    // and a chat waiting on the user's reply.
    var alwaysSet = false
    let outside = ProjectApproval(room: UUID(), run: UUID(), title: "fake__echo", detail: "{}", deadline: Date().addingTimeInterval(42), alwaysAllow: { alwaysSet = true })
    let late = ProjectApproval(room: room, run: UUID(), title: "git_push", detail: "origin main")
    ProjectCenter.shared.requests.append(outside)
    ProjectCenter.shared.expired.append(late)
    var waiting = Conversation(); waiting.title = "Needs a branch"; waiting.turns = [ChatTurn(question: "Continue")]
    waiting.turns[0].inputRequest = "Which branch?"; waiting.turns[0].answeredAt = Date()
    var failed = Conversation(); failed.title = "Failed"; failed.turns = [ChatTurn(question: "Work")]
    failed.turns[0].error = "Network error"
    chat.conversations += [waiting, failed]
    chat.unreadRooms[failed.id] = Date()
    let data = call("GET", "/api/chats").1
    let inbox = data["inbox"] as? [[String: Any]] ?? []
    let mine = inbox.first { $0["id"] as? String == request.id.uuidString }, tool = inbox.first { $0["id"] as? String == outside.id.uuidString }
    let ran = inbox.first { $0["id"] as? String == late.id.uuidString }
    expect(mine?["level"] as? String == "red" && mine?["approval"] as? String == request.id.uuidString && mine?["detail"] as? String == "origin main"
           && mine?["room"] as? String == room.uuidString, "phone server: the inbox has the chat's approval with its detail and chat \(inbox)")
    expect(tool?["kind"] as? String == "outside" && tool?["approval"] as? String == outside.id.uuidString && tool?["always"] as? String != nil
           && tool?["room"] == nil && (tool?["time"] as? String)?.contains("4") == true,
           "phone server: an outside tool counts down in seconds and can be allowed always from the phone")
    func actions(_ row: [String: Any]?) -> [String] { (row?["actions"] as? [[String: Any]] ?? []).compactMap { $0["do"] as? String } }
    expect(ran?["kind"] as? String == "expired" && ran?["room"] as? String == room.uuidString && actions(ran) == ["dismiss", "again"],
           "phone server: a timed-out approval waits with Dismiss and Ask again")
    let broke = inbox.first { $0["id"] as? String == failed.id.uuidString }
    expect(broke?["kind"] as? String == "failed" && (broke?["line"] as? String)?.contains("Network error") == true && actions(broke) == ["dismiss", "retry"],
           "phone server: an unread failed answer waits in the inbox with Try again")
    let input = inbox.first { $0["kind"] as? String == "request" }
    expect(input?["room"] as? String == waiting.id.uuidString && input?["line"] as? String == "Which branch?",
           "phone server: an explicit request links to the exact chat")
    let unreadSection = (data["sections"] as? [[String: Any]])?.first { $0["fold"] as? String == "unread" }
    let unread = unreadSection?["chats"] as? [[String: Any]] ?? []
    expect(!unread.contains { $0["id"] as? String == failed.id.uuidString } && !unread.contains { $0["id"] as? String == waiting.id.uuidString },
           "phone server: a failed answer and a request are in the inbox, not in Unread")
    expect(call("GET", "/api/chat/\(failed.id.uuidString)?open=1").0 == 200 && chat.unreadRooms[failed.id] == nil
           && !RemoteChats.inbox(chat).contains { $0["id"] as? String == failed.id.uuidString },
           "phone server: opening the failed chat marks it read and it leaves the inbox")
    expect(call("POST", "/api/inbox/\(late.id.uuidString)/retry").0 == 409 && call("POST", "/api/inbox/\(late.id.uuidString)/dismiss").0 == 200
           && !ProjectCenter.shared.expired.contains { $0.id == late.id }, "phone server: an item takes only its own buttons; Dismiss closes a timed-out approval")
    expect(call("POST", "/api/approval/\(outside.id.uuidString)", ["allow": true, "always": true]).0 == 200 && alwaysSet
           && !ProjectCenter.shared.requests.contains { $0.id == outside.id }, "phone server: Always Allow sets the tool's rule and allows")
    expect(call("GET", "/api/chat/\(waiting.id.uuidString)?open=1").0 == 200
           && RemoteChats.inbox(chat).contains { $0["room"] as? String == waiting.id.uuidString },
           "phone server: opening a request leaves it waiting in Inbox")
    // Swiped out on the phone (the Mac panel's ✓): only an AI's request leaves without a reply; Undo brings it back once.
    func waits() -> Bool { RemoteChats.inbox(chat).contains { $0["room"] as? String == waiting.id.uuidString && $0["kind"] as? String == "request" } }
    expect(input?["dismiss"] as? Bool == true && mine?["dismiss"] == nil && tool?["dismiss"] == nil, "phone server: only an AI's request can be swiped out")
    expect(call("POST", "/api/inbox/\(request.id.uuidString)/dismiss").0 == 409 && call("POST", "/api/inbox/\(UUID().uuidString)/dismiss").0 == 409
           && ProjectCenter.shared.requests.contains { $0.id == request.id }, "phone server: an approval or an unknown chat is not taken out")
    expect(call("POST", "/api/inbox/\(waiting.id.uuidString)/dismiss").0 == 200 && !waits() && chat.conversation(waiting.id).turns[0].inputRequest == nil
           && chat.conversation(waiting.id).turns.count == 1, "phone server: the request leaves the inbox, the chat stays as it was")
    expect(call("POST", "/api/inbox/\(waiting.id.uuidString)/dismiss").0 == 409, "phone server: a request goes once")
    expect(call("POST", "/api/inbox/\(waiting.id.uuidString)/restore").0 == 200 && waits() && call("POST", "/api/inbox/\(waiting.id.uuidString)/restore").0 == 409,
           "phone server: Undo brings it back once")
    let swipePage = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(swipePage.contains("data-dismiss=") && swipePage.contains("'/dismiss', {}") && swipePage.contains("'/restore', {}") && swipePage.contains("swBusy()"),
           "phone page: an AI's request swipes out of the inbox, with Undo")
    expect(swipePage.contains("data-act=") && swipePage.contains("data-always=") && swipePage.contains("data-split=") && swipePage.contains("function todoBody")
           && swipePage.contains("'#inbox'"), "phone page: inbox items carry their buttons, TODO questions and the other Allow buttons")
    // The inbox is one line per item (the card in the sheet, three items before "Show more", folding on this phone only).
    expect(swipePage.contains("class=\"row inrow\"") && swipePage.contains("function inboxSheet(") && swipePage.contains("INBOX_PAGE = 3")
           && swipePage.contains("data-inbox-fold") && swipePage.contains("localStorage.setItem('inboxFolded'") && !swipePage.contains("inboxcard"),
           "phone page: inbox items are short rows whose cards open in a sheet, folding on the phone")
    // A chat row's swipe: Rename, Pin, Delete without a window on the Mac.
    var named = Conversation(); named.title = "Swipe me"; named.turns = [ChatTurn(question: "Hi")]
    chat.conversations.append(named); ChatStore.save(named)
    expect(call("POST", "/api/chat/\(named.id.uuidString)/rename", ["title": "  Renamed  "]).0 == 200 && chat.conversation(named.id).title == "Renamed",
           "phone server: rename from a chat row's swipe")
    expect(call("POST", "/api/chat/\(named.id.uuidString)/rename", ["title": "  "]).0 == 409 && chat.conversation(named.id).title == "Renamed"
           && call("POST", "/api/chat/\(named.id.uuidString)/rename").0 == 400, "phone server: an empty name keeps the old one")
    expect(call("POST", "/api/chat/\(named.id.uuidString)/pin", ["pinned": true]).0 == 200 && chat.conversation(named.id).pinned == true
           && call("POST", "/api/chat/\(named.id.uuidString)/pin", ["pinned": true]).0 == 200 && chat.conversation(named.id).pinned == true
           && call("POST", "/api/chat/\(named.id.uuidString)/pin", ["pinned": false]).0 == 200 && chat.conversation(named.id).pinned == nil,
           "phone server: pin sets the state the phone shows, so a second tap does not undo the first")
    // Renaming and pinning are not new activity (ConversationStore): the chat keeps its time and place in the list.
    let order = chat.conversations.map(\.id), stamp = chat.conversation(named.id).updatedAt
    func onDisk() -> Conversation? { ChatStore.loadAll().first { $0.id == named.id } }
    expect(chat.rename(named.id, to: "Kept place") && onDisk()?.title == "Kept place"
           && chat.setPinned(named.id, true) && onDisk()?.pinned == true && chat.setPinned(named.id, false) && onDisk()?.pinned == nil
           && chat.conversations.map(\.id) == order && chat.conversation(named.id).updatedAt == stamp,
           "rename and pin are each saved and keep the order and updatedAt")
    var meetingRoom = Conversation(); meetingRoom.turns = [ChatTurn(question: "Held")]; meetingRoom.meetingOf = MeetingLink(room: named.id, turn: named.turns[0].id)
    chat.conversations.append(meetingRoom)
    expect(!chat.rename(named.id, to: " \n ") && chat.conversation(named.id).title == "Kept place" && !chat.setPinned(meetingRoom.id, true)
           && chat.conversation(meetingRoom.id).pinned == nil && !chat.setPinned(UUID(), true) && !chat.rename(UUID(), to: "x"),
           "an empty name, a meeting's chat and a chat that is gone are refused")
    chat.conversations.removeAll { $0.id == meetingRoom.id }
    chat.runningRooms.insert(named.id)
    expect(call("POST", "/api/chat/\(named.id.uuidString)/delete").0 == 409 && chat.conversations.contains { $0.id == named.id },
           "phone server: a chat answering is not deleted")
    chat.runningRooms.remove(named.id)
    expect(call("POST", "/api/chat/\(named.id.uuidString)/delete").0 == 200 && !chat.conversations.contains { $0.id == named.id }
           && call("POST", "/api/chat/\(named.id.uuidString)/delete").0 == 409 && call("POST", "/api/chat/nope/delete").0 == 400,
           "phone server: delete from the phone, once")
    expect(swipePage.contains("class=\"swipe chat\"") && swipePage.contains("data-do=\"delete\"") && swipePage.contains("'/rename', { title: name }")
           && swipePage.contains("function chatMenu(") && swipePage.contains("confirm(S.deleteAsk"), "phone page: chat rows swipe to Rename, Pin and Delete")
    // Dismiss and Undo saved these chats: gone from the test home too, so a later Discussion (testProjectHandoff's
    // Inbox) does not load them.
    for leftover in [waiting.id, failed.id] { try? ChatStore.delete(chat.conversation(leftover)) }
    chat.conversations.removeAll { $0.id == waiting.id || $0.id == failed.id }
    ProjectCenter.shared.requests.removeAll { $0.id == outside.id }
    ProjectCenter.shared.expired.removeAll { $0.id == late.id }
    expect(call("POST", "/api/approval/\(request.id.uuidString)", ["allow": false]).0 == 200
           && !ProjectCenter.shared.requests.contains { $0.id == request.id }, "phone server: denied from the phone, gone everywhere")
    expect(!(call("GET", "/api/chats").1["inbox"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == request.id.uuidString },
           "phone server: a decided approval leaves the inbox")
    expect(call("POST", "/api/approval/\(request.id.uuidString)", ["allow": true]).0 == 409, "phone server: decided once only")
    expect(call("POST", "/api/chat/\(UUID().uuidString)/send", ["text": "x"]).0 == 409, "phone server: an unknown chat is refused")
    expect(call("POST", "/api/chat/\(room.uuidString)/send", ["text": "  "]).0 == 409, "phone server: nothing to send is refused")
    expect(call("GET", "/api/nothing").0 == 404, "phone server: unknown paths")
    // Stop and "Send now" from the phone, as the Mac's message box has them: Stop leaves the queue waiting, Send now sends it.
    let gate = DispatchSemaphore(value: 0), keptWorkspace = chat.fakeModels.onWorkspace
    chat.fakeModels.onWorkspace = { _, _, _, _, _ in _ = gate.wait(timeout: .now() + 5); return .success("held answer") }
    func running() -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !chat.runningRooms.contains(room) && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return chat.runningRooms.contains(room)
    }
    let stopBase = chat.conversation(room).turns.count, stopPath = "/api/chat/\(room.uuidString)/"
    expect(call("POST", stopPath + "send", ["text": "a long answer"]).0 == 200 && running()
           && call("POST", stopPath + "send", ["text": "next one"]).0 == 200 && chat.conversation(room).queued?.count == 1,
           "phone stop: an answer runs and a second message waits")
    expect(call("POST", stopPath + "stop", [:]).0 == 200 && chat.stoppingRooms.contains(room) && chat.runToken(room)?.isCancelled == true,
           "phone stop: Stop cancels the chat's run like the Mac's button")
    let stoppingNow = call("GET", stopPath.dropLast().description).1
    expect(stoppingNow["stopping"] as? Bool == true && stoppingNow["queued"] as? Int == 1 && call("POST", stopPath + "stop", [:]).0 == 200,
           "phone stop: the chat reads as stopping with one waiting, and a second tap is no error")
    gate.signal(); settle()
    expect(!chat.runningRooms.contains(room) && chat.conversation(room).queued?.count == 1 && call("POST", stopPath + "stop", [:]).0 == 200,
           "phone stop: after Stop the queue waits, and Stop of a finished chat is no error")
    gate.signal(); expect(call("POST", stopPath + "flush", [:]).0 == 200, "phone stop: Send now"); settle()
    expect(chat.conversation(room).queued == nil && chat.conversation(room).turns.count == stopBase + 2
           && chat.conversation(room).turns.last?.question == "next one", "phone stop: Send now sends the waiting message")
    expect(call("POST", stopPath + "send", ["text": "again long"]).0 == 200 && running()
           && call("POST", stopPath + "flush", [:]).0 == 200 && !chat.stoppingRooms.contains(room),
           "phone stop: Send now with nothing waiting leaves the answer alone")
    expect(call("POST", stopPath + "send", ["text": "right after"]).0 == 200 && call("POST", stopPath + "flush", [:]).0 == 200
           && chat.stoppingRooms.contains(room), "phone stop: Send now while answering stops the answer")
    gate.signal(); gate.signal(); settle(); settle()
    expect(chat.conversation(room).queued == nil && chat.conversation(room).turns.last?.question == "right after",
           "phone stop: the stopped answer's queue goes at once")
    expect(call("POST", "/api/chat/\(UUID().uuidString)/stop", [:]).0 == 409 && call("POST", "/api/chat/nope/flush", [:]).0 == 400,
           "phone stop: an unknown chat is refused")
    chat.fakeModels.onWorkspace = keptWorkspace
    // The search below expects the chat's first turn as its best match: take these turns out again.
    if let at = chat.conversations.firstIndex(where: { $0.id == room }) { chat.conversations[at].turns.removeSubrange(stopBase...) }
    let stopPage = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(stopPage.contains("id=\"stop\"") && stopPage.contains("id=\"sendNow\"") && stopPage.contains("stopAction('flush')")
           && stopPage.contains(".scroll::before") && !stopPage.contains("overscroll-behavior-y:contain;\n  padding:"),
           "phone page: Stop and Send now in the message box; the room under the bar is a spacer, so code heads stick right under it")
    expect(turns.allSatisfy { ($0["key"] as? String).map { !$0.isEmpty } ?? false } && Set(turns.compactMap { $0["key"] as? String }).count == turns.count,
           "phone server: every message has its own key, so the page redraws only what changed")
    expect(turns[0]["time"] as? String != nil && turns[0]["day"] as? String != nil, "phone server: my message has its time and the day line")

    // Search finds a chat by words in its messages; a new chat is made only with its first message, and the Mac's open chat stays open.
    let found = call("GET", "/api/search?q=phone").1["results"] as? [[String: Any]] ?? []
    expect(found.first?["id"] as? String == room.uuidString && found.first?["turn"] as? String == chat.conversation(room).turns[0].id.uuidString,
           "phone server: search finds the chat and the turn")
    expect((call("GET", "/api/search?q=").1["results"] as? [Any])?.isEmpty == true, "phone server: an empty search finds nothing")
    let before = chat.conversations.count, open = chat.currentID
    expect(call("POST", "/api/chat/new", ["text": " "]).0 == 409 && chat.conversations.count == before, "phone server: an empty new chat is not made")
    expect(call("POST", "/api/chat/new", ["text": "x", "project": "nowhere"]).0 == 409 && chat.conversations.count == before,
           "phone server: an unknown project is refused")
    let made = call("POST", "/api/chat/new", ["text": "a new chat from the phone"])
    let newRoom = (made.1["id"] as? String).flatMap(UUID.init(uuidString:))
    expect(made.0 == 200 && newRoom != nil && newRoom != room, "phone server: a new chat \(made.1)")
    settle()
    if let newRoom {
        expect(chat.conversation(newRoom).turns.first?.question == "a new chat from the phone" && chat.conversation(newRoom).turns.first?.final == "phone answer",
               "phone server: the new chat got the message and its answer")
        expect(chat.currentID == open, "phone server: the Mac's open chat is left as it was")
        let newList = call("GET", "/api/chats").1["sections"] as? [[String: Any]] ?? []
        expect(newList.contains { ($0["chats"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == newRoom.uuidString } }, "phone server: the list has the new chat")
    }
    // A new chat's chips go with its first message, so its answer already uses them; one it cannot take makes no chat.
    let count = chat.conversations.count
    expect(call("POST", "/api/chat/new", ["text": "x", "config": ["account": "phone-claude", "model": "no-such-model"]]).0 == 409
           && chat.conversations.count == count, "phone server: a new chat with a pick it cannot take is not made")
    let picked = call("POST", "/api/chat/new", ["text": "with picks", "config": ["account": "phone-claude", "model": "opus", "effort": "low"]])
    settle()
    let pickedRoom = (picked.1["id"] as? String).flatMap(UUID.init(uuidString:))
    expect(picked.0 == 200 && pickedRoom.map { chat.configuration(of: $0).soloAccountID == "phone-claude" && chat.configuration(of: $0).model == "opus"
                                                && chat.configuration(of: $0).effort == "low" && chat.conversation($0).turns.count == 1 } == true,
           "phone server: a new chat starts with the chips picked on the phone \(picked.1)")

    // Recents starts at the sidebar's firstPage, with pins first. "Show more" (?n.<key>=) lengthens it.
    for i in 0..<14 { var c = Conversation(); c.title = "older \(i)"; c.turns = [ChatTurn(question: "q")]; chat.conversations.append(c) }
    var pinned = Conversation(); pinned.title = "pinned"; pinned.turns = [ChatTurn(question: "q")]; pinned.pinned = true
    chat.conversations.append(pinned)
    func recents(_ path: String) -> (rows: Int, more: [String: Any]?, pinned: Bool) {
        let sections = call("GET", path).1["sections"] as? [[String: Any]] ?? []
        let section = sections.first { $0["title"] as? String == L("최근", "Recents") }
        let pins = sections.contains { ($0["chats"] as? [[String: Any]] ?? []).contains { $0["id"] as? String == pinned.id.uuidString } }
        return ((section?["chats"] as? [Any])?.count ?? 0, section?["more"] as? [String: Any], pins)
    }
    // Recents holds loose chats only: project chats other tests left in a shared test home (a serial run) are in Projects.
    let total = chat.listedConversations.filter { $0.hasContent && $0.workspace?.project == nil }.count
    let short = recents("/api/chats"), long = recents("/api/chats?n.recents=20"), all = recents("/api/chats?n.recents=1000")
    let first = SidebarFold.shared.firstPage
    expect(total > 15 && first == 3 && short.rows == first && short.more?["hidden"] as? Int == total - first && short.more?["step"] as? Int == 5
           && short.more?["key"] as? String == "recents" && short.pinned, "phone server: recents start at one page, the rest counted, pinned kept \(short), listed \(total)")
    expect(long.rows == min(total, 20) && long.more?["hidden"] as? Int == total - min(total, 20), "phone server: show more lengthens the list \(long)")
    expect(all.rows == total && all.more?["hidden"] as? Int == 0, "phone server: everything shown, show less still offered \(all)")
    expect(recents("/api/chats?n.recents=1").rows == first, "phone server: never shorter than the first rows")
}

func testPhoneUsage() {
    final class FakeUsage: PhoneUsage {
        var snapshot: PhoneUsageSnapshot
        var refreshes = 0
        init(_ snapshot: PhoneUsageSnapshot) { self.snapshot = snapshot }
        func phoneUsageSnapshot() -> PhoneUsageSnapshot { snapshot }
        func phoneRefreshUsage() {
            refreshes += 1
            // Replace immediately to prove POST returns the snapshot that was already available.
            snapshot = PhoneUsageSnapshot(device: snapshot.device, accounts: [], readings: [:], colors: [:])
        }
    }

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = Account(id: "personal", provider: .codex, name: "Personal")
    let second = Account(id: "school", provider: .claude, name: "School school@example.test")
    let third = Account(id: "work", provider: .codex, name: "Work")
    let local = Account(id: "local", provider: .ollama, name: "Local")
    var personal = AIUsage(name: first.name, account: first)
    personal.fiveHour = UsageWindow(usedPercent: 90, resetsAt: now.addingTimeInterval(-1))
    personal.weekly = UsageWindow(usedPercent: 79, resetsAt: now.addingTimeInterval(3600))
    personal.detail = "private@example.test · plus"
    personal.checkedAt = now.addingTimeInterval(-30)
    var school = AIUsage(name: second.name, account: second)
    school.detail = "school@example.test"
    school.note = "Sign in as school@example.test to continue"
    school.extras = ["Extra limit", "Account: school@example.test"]
    school.needsLogin = true
    school.checkedAt = now.addingTimeInterval(-120)
    var ollama = AIUsage(name: local.name, account: local)
    ollama.fiveHour = UsageWindow(usedPercent: 0, resetsAt: nil)
    ollama.weekly = ollama.fiveHour
    var removed = AIUsage(name: "Removed")
    removed.checkedAt = now.addingTimeInterval(-600)
    let fake = FakeUsage(PhoneUsageSnapshot(device: "Mini", accounts: [first, second, third, local],
                                            readings: [first.id: personal, second.id: school, local.id: ollama, "removed": removed],
                                            colors: [.codex: ["#008850", "#00bb80"]]))
    let server = PhoneServer(enabled: false)
    func call(_ method: String, _ path: String, uptime: TimeInterval = 100) -> RemoteResponse {
        server.handle(RemoteRequest(method: method, path: path), now: now, uptime: uptime)
    }
    func object(_ response: RemoteResponse) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
    }
    expect(call("GET", "/api/usage").status == 404, "phone usage: no provider, not ready")
    server.usage = fake

    let initial = call("GET", "/api/usage"), data = object(initial)
    let groups = data["groups"] as? [[String: Any]] ?? []
    let codex = groups.first?["accounts"] as? [[String: Any]] ?? []
    let personalRow = codex.first ?? [:]
    let schoolRows = groups.first { $0["provider"] as? String == "claude" }?["accounts"] as? [[String: Any]] ?? []
    let schoolRow = schoolRows.first ?? [:]
    let localRows = groups.last?["accounts"] as? [[String: Any]] ?? []
    let localRow = localRows.first ?? [:]
    let five = personalRow["fiveHour"] as? [String: Any]
    let week = personalRow["weekly"] as? [String: Any]
    expect(initial.status == 200 && data["device"] as? String == "Mini"
           && data["checkedAt"] as? Double == (now.timeIntervalSince1970 - 120) * 1000,
           "phone usage: oldest reading for a current account, ignoring removed accounts")
    expect(groups.compactMap { $0["provider"] as? String } == ["codex", "claude", "ollama"]
           && groups.first?["color"] as? [String] == ["#008850", "#00bb80"]
           && codex.compactMap { $0["name"] as? String } == ["Personal", "Work"],
           "phone usage: groups ordered by first appearance, accounts in settings order")
    expect(personalRow["plan"] as? String == "plus"
           && personalRow["checkedAt"] as? Double == (now.timeIntervalSince1970 - 30) * 1000
           && five?["left"] as? Double == 100
           && five?["resetsAt"] as? Double == (now.timeIntervalSince1970 - 1) * 1000
           && week?["left"] as? Double == 21 && week?["resetsAt"] as? Double == (now.timeIntervalSince1970 + 3600) * 1000,
           "phone usage: plan and raw reset dates, expired limits display 100%")
    expect(schoolRow["fiveHour"] is NSNull && schoolRow["weekly"] is NSNull && schoolRow["plan"] is NSNull
           && schoolRow["needsLogin"] as? Bool == true
           && schoolRow["note"] as? String == "Sign in as … to continue"
           && schoolRow["extras"] as? [String] == ["Extra limit", "Account: …"]
           && schoolRow["checkedAt"] as? Double == data["checkedAt"] as? Double
           && codex.last?["weekly"] is NSNull && codex.last?["checkedAt"] is NSNull,
           "phone usage: checked accounts without limits are distinct from accounts without a reading")
    expect(localRow["fiveHour"] is NSNull && localRow["weekly"] is NSNull
           && localRow["extras"] as? [String] == [L("한도 없음", "No limit")],
           "phone usage: Ollama has no limits even when the status icon uses synthetic full bars")
    expect(!String(decoding: initial.body, as: UTF8.self).contains("@"), "phone usage: no email anywhere in the response")
    expect(call("GET", "/api/usage/refresh").status == 404 && call("POST", "/api/usage").status == 404 && fake.refreshes == 0,
           "phone usage: only POST refresh can start a measurement")
    let started = call("POST", "/api/usage/refresh"), startedData = object(started)
    expect(started.status == 200 && startedData["refreshStarted"] as? Bool == true
           && startedData["checkedAt"] as? Double == data["checkedAt"] as? Double && fake.refreshes == 1,
           "phone usage: the first refresh confirms it started and returns the cached snapshot immediately")
    let throttled = call("POST", "/api/usage/refresh", uptime: 159.99), throttledData = object(throttled)
    expect(throttled.status == 200 && throttledData["refreshStarted"] as? Bool == false
           && throttledData["checkedAt"] is NSNull && fake.refreshes == 1,
           "phone usage: an early repeat returns the latest snapshot and says it did not start")
    let allowed = call("POST", "/api/usage/refresh", uptime: 160)
    expect(allowed.status == 200 && object(allowed)["refreshStarted"] as? Bool == true && fake.refreshes == 2,
           "phone usage: refresh is accepted at the 60-second boundary")
    expect(data["refreshStarted"] == nil, "phone usage: a GET does not report a refresh decision")

    let page = String(decoding: RemotePage.html(), as: UTF8.self)
    expect(page.contains("id=\"usagePanel\"") && page.contains("'/api/usage/refresh'") && page.contains("45000"),
           "phone usage: the page has the usage panel, refresh route and polling timer")
    expect(page.contains("class=\"usageCols\"") && page.contains("class=\"usageRow\"") && page.contains("function usageShort(")
           && page.contains("aria-expanded") && !page.contains("function usageLimit("),
           "phone usage: like the menu bar, one row per account under a 5h/Week header, tapped open for details")
    expect(page.contains("$('box').classList.remove('hidden');\n    grow();"),
           "phone page: the message box is sized after it shows again, so leaving the update screen does not shrink it to nothing")
    // Photos: picked, dropped anywhere on the chat screen or pasted all take one way in (thumbnails, sent only with Send);
    // a drop elsewhere never opens the file in place of the page. (Checked by hand in a WKWebView with synthetic events.)
    expect(page.contains("id=\"dropZone\"") && page.contains("$('chatView').addEventListener('drop'")
           && page.contains("document.addEventListener('paste'") && page.contains("for (const type of ['dragover', 'drop'])")
           && page.components(separatedBy: "addPhotos(").count >= 4 && !page.contains("photos.push(await shrink(f))"),
           "phone page: photos dropped on the whole chat screen or pasted go where + puts them")
}

/// Updating this Mac from the phone page: /api/update needs the key (401), shows the updater's state, refuses a second
/// start while one runs (409); a remote install's new app acknowledges only once the phone page answers, and never
/// after its deadline, so install_app.py puts the old app back (tools/tests/test_install_app.py covers that side).
func testPhoneUpdates() {
    final class FakeUpdates: PhoneUpdates {
        var busy = false, checks = 0, installs = 0
        func phoneState(at now: Date) -> [String: Any] {
            ["current": "abc1234aaaa", "available": "def5678bbbb", "channel": "stable", "busy": busy, "waiting": false, "work": 2, "status": busy ? "testing" : "available"]
        }
        func phoneCheck() -> String? { if busy { return "busy" }; checks += 1; return nil }
        func phoneInstall() -> String? { if busy { return "busy" }; installs += 1; busy = true; return nil }
    }
    let fake = FakeUpdates(), server = PhoneServer.shared, saved = server.updates
    server.updates = fake
    defer { server.updates = saved }
    let key = RemoteHTTP.newKey()
    var port: UInt16 = 0
    var remote: RemoteServer?
    for candidate in UInt16(47430)...UInt16(47460) {
        let s = RemoteServer(port: candidate, key: key, page: { Data() }) { server.handle($0) }
        if (try? s.start()) != nil { remote = s; port = candidate; break }
    }
    defer { remote?.stop() }
    func call(_ method: String, _ path: String, key: String?) -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if let key { request.setValue(key, forHTTPHeaderField: "X-Remote-Key") }
        if method == "POST" { request.httpBody = Data("{}".utf8) }
        var result: (Int, [String: Any])?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            result = ((response as? HTTPURLResponse)?.statusCode ?? 0, (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:])
        }.resume()
        let deadline = Date().addingTimeInterval(10)
        while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result ?? (0, [:])
    }
    var first = call("GET", "/api/update", key: key)
    for _ in 0..<20 where first.0 == 0 { first = call("GET", "/api/update", key: key) }
    expect(first.0 == 200 && first.1["current"] as? String == "abc1234aaaa" && first.1["available"] as? String == "def5678bbbb"
           && first.1["work"] as? Int == 2 && first.1["busy"] as? Bool == false, "phone updates: the state \(first)")
    expect(call("GET", "/api/update", key: nil).0 == 401 && call("POST", "/api/update/install", key: "wrong").0 == 401 && fake.installs == 0,
           "phone updates: no key, no state and no install")
    expect(call("POST", "/api/update/check", key: key).0 == 200 && fake.checks == 1, "phone updates: a check")
    let started = call("POST", "/api/update/install", key: key)
    expect(started.0 == 200 && started.1["busy"] as? Bool == true && fake.installs == 1, "phone updates: the install starts and says so")
    expect(call("POST", "/api/update/install", key: key).0 == 409 && call("POST", "/api/update/check", key: key).0 == 409 && fake.installs == 1,
           "phone updates: a second start while one runs is 409")
    expect(call("GET", "/api/update/elsewhere", key: key).0 == 404 && call("GET", "/api/update/install", key: key).0 == 404,
           "phone updates: unknown update paths; install only by POST")
    server.updates = nil
    expect(call("GET", "/api/update", key: key).0 == 404, "phone updates: no updater, not ready")
    server.updates = fake

    // The new app's readiness check: a 200 from the page with its key; not with a wrong key, not with nothing listening.
    func probe(_ port: UInt16, _ key: String) -> Bool? {
        var ok: Bool?
        PhoneServer.probe(port: port, key: key, timeout: 3) { ok = $0 }
        let deadline = Date().addingTimeInterval(5)
        while ok == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return ok
    }
    expect(probe(port, key) == true, "phone updates: the page answers its key")
    expect(probe(port, "wrong") == false, "phone updates: a wrong key is not ready")
    remote?.stop()
    expect(probe(port, key) == false, "phone updates: no listener is not ready")

    // Acknowledging: right away once ready; never while the page does not come up, nor after the deadline.
    let updates = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("phone-updates-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: updates, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: updates) }
    let record: [String: Any] = ["phase": "starting", "target": "/Applications/X.app", "revision": "r1", "token": UUID().uuidString, "remote": true]
    expect(InstallAck.token(record, app: "/Applications/X.app", revision: "r1") != nil
           && InstallAck.token(record, app: "/Applications/Y.app", revision: "r1") == nil
           && InstallAck.token(record.merging(["phase": "failed"]) { $1 }, app: "/Applications/X.app", revision: "r1") == nil,
           "phone updates: only the launch the transaction started acknowledges")
    func waitAck(_ answers: [Bool], seconds: TimeInterval) -> (acked: Bool, asked: Int) {
        let token = UUID().uuidString
        var asked = 0, acked = false
        InstallAck.whenReady({ done in
            asked += 1
            DispatchQueue.main.async { done(answers[min(asked - 1, answers.count - 1)]) }
        }, every: 0.05, until: Date().addingTimeInterval(seconds)) {
            InstallAck.write(token: token, revision: "r1", in: updates); acked = true
        }
        let end = Date().addingTimeInterval(seconds + 0.3)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let file = updates.appendingPathComponent(token + ".ack")
        let written = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expect(acked == (written?["revision"] as? String == "r1"), "phone updates: the ack file is the acknowledgement")
        return (acked, asked)
    }
    let never = waitAck([false], seconds: 0.4)
    expect(!never.acked && never.asked >= 3, "phone updates: a page that never comes up is never acknowledged (\(never.asked) asks)")
    let later = waitAck([false, false, true], seconds: 1)
    expect(later.acked && later.asked == 3, "phone updates: acknowledged once the page answers")
    let late = waitAck([false], seconds: 0)
    expect(!late.acked, "phone updates: nothing after the deadline")

    let page = String(data: RemotePage.html(), encoding: .utf8) ?? ""
    expect(page.contains("'/api/update/'") && page.contains("#update") && page.contains("updTrack"), "phone updates: the page has the update screen")

    // The real updater: only a version a check found is installed from the phone; a rollback reads as one.
    let updater = Updater()
    if updater.available == nil { expect(updater.phoneInstall() != nil, "phone updates: no new version, no install") }
    let state = updater.phoneState()
    expect(state["current"] is String && state["busy"] as? Bool == false && state["channel"] as? String != nil, "phone updates: the updater's state")
    expect(Updater.describe(["status": "failed", "detail": "x", "lastResult": "rolled-back", "lastDetail": "x"]).contains(L("되돌렸어요", "went back")),
           "phone updates: a rollback says so")
}
