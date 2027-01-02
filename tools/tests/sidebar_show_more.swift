import Foundation
import AIChatRecords
import AIWorkspace
@testable import AIProjects
@testable import AIChat

func testSidebarShowMore() {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let folds = SidebarFold(defaults: UserDefaults(suiteName: folder.path + "/defaults")!)
    let parent = UUID(), key = "children." + parent.uuidString
    var ledger = Ledger(project: "repo", room: parent, goal: "Plan")
    func child(_ time: Int) -> Conversation {
        Conversation(title: "Goal of the plan: …", createdAt: Date(timeIntervalSince1970: Double(100 - time)),
                     updatedAt: Date(timeIntervalSince1970: Double(time)), meetingOf: MeetingLink(room: parent, turn: UUID()))
    }
    func step(_ id: String, _ time: Int, _ states: [StepState]) -> Conversation {
        var room = child(time)
        room.coordinatorAgent = CoordinatorAgentLink(room: parent, step: id)
        ledger.steps.append(LedgerStep(id: id, title: "Sidebar", brief: "brief", scope: ["app/"]))
        for state in states { try! ledger.move(id, to: state) }
        return room
    }
    let done = step("S1", 10, [.running, .review, .done])
    let dropped = step("S2", 3, [.dropped])
    let running = step("S13", 2, [.running]), review = step("S14", 1, [.running, .review])
    let meeting = child(9)
    var sub = child(7), agent = child(8), room = child(6)
    sub.subOf = SubRoomLink(room: parent, split: "split", n: 1)
    agent.agentOf = AgentRoomLink(room: parent, turn: UUID(), toolUseID: "a", description: "task", type: "Explore")
    room.openRoom = OpenRoomLink(coordinator: parent, number: 1)
    let children = [sub, done, meeting, agent, dropped, running, room, review]
    func page(_ working: Set<UUID> = [], open: UUID? = nil) -> [SidebarChild] {
        SidebarChild.listed(children, ledger: ledger, working: working, limit: folds.limit(key), open: open)
    }
    expect(page().map(\.id) == [running.id, review.id, done.id], "running and review above newer done steps on one page")
    expect(page().first?.title == "S13 · Sidebar" && SidebarChild(running, ledger: nil, working: false).title == running.title,
           "ledger step id and title, falling back to the full chat title")
    expect(page([sub.id, room.id]).map(\.id) == [sub.id, room.id, running.id], "working children sort together by activity")
    expect(page(open: dropped.id).last?.id == dropped.id && page(open: dropped.id).count == 4, "the open child stays in view")
    folds.showMore(key)
    expect(page().map(\.id) == [running, review, done, meeting, agent, sub, room, dropped].map(\.id),
           "one Show more reveals the next five across kinds by updatedAt, not createdAt")
    expect(folds.limit("children." + UUID().uuidString) == 3, "another parent has its own limit")
    folds.showLess(key)
    expect(page().count == 3, "Show less restores the first child page")
    ledger.archive(item: "W1", sha: nil, removedTrees: [])
    let archived = SidebarChild(done, ledger: ledger, working: false)
    expect(archived.title == "S1 · Sidebar" && archived.state == .done, "archived titles and states stay available")

    let chats = (0..<12).map { n -> Conversation in
        let root = folder.appendingPathComponent("project-\(n)").path
        let project = ProjectBinding(root: root, common: root + "/.git", remote: "origin", remoteURL: "")
        return Conversation(title: "chat \(n)", updatedAt: Date(timeIntervalSince1970: Double(20 - n)),
                            workspace: WorkspaceBinding(roots: [], project: project), pinned: true)
    }
    let ids = chats.map { $0.workspace!.project!.groupKey }
    let grouped = SidebarProjects.group(chats, todo: TodoData(), pinned: [ids[8]])
    expect(folds.listedProjects(grouped.projects, open: chats[11].id).map(\.id) == [ids[8], ids[0], ids[1], ids[11]],
           "pinned project first, newest next and the open project even beyond the page")
    expect(folds.listedProjects(grouped.projects, open: chats[0].id).map(\.id) == [ids[8], ids[0], ids[1], ids[2]],
           "even an early open project does not consume a place")
    let pins = SidebarProjects.pinned(grouped)
    func pinned() -> [UUID] { SidebarFold.listedChats(pins, limit: folds.limit("pinned"), open: nil).rows.map(\.id) }
    expect(pinned() == chats.prefix(3).map(\.id), "Pinned starts with three")
    folds.showMore("pinned")
    expect(pinned().count == 8 && folds.limit("unread") == 3, "Pinned adds five independently of Unread")
    folds.showLess("pinned")
    expect(pinned().count == 3, "Pinned shrinks again")

    let projectKey = SidebarFold.projectChatsPrefix + ids[0]
    func project(_ count: Int) -> [UUID] {
        folds.projectChats(projectKey, running: Array(chats.prefix(count)), rest: Array(chats.dropFirst(count)), open: nil).map(\.id)
    }
    expect(project(2) == chats.prefix(3).map(\.id), "two answering chats leave one place")
    expect(project(4) == chats.prefix(4).map(\.id), "all four answering chats stay visible without extra idle rows")
    folds.showMore(projectKey)
    expect(project(4).count == 9, "five more even after the answering chats overflowed the first page")
    folds.showLess(projectKey)
    expect(project(2).count == 3, "Show less counts answering chats again")

    // A correct row count alone would miss an inner scrolling box around those rows.
    let source = try! String(contentsOfFile: "app/modules/AIChat/ChatSidebar.swift", encoding: .utf8)
    for name in ["func pinnedChats(", "var unreadChats:"] {
        let body = source.components(separatedBy: name).last?.components(separatedBy: "\n    }").first ?? ""
        expect(body.contains("moreRow(") && !body.contains("fixedSidebarRows") && !body.contains("CappedSidebarRows")
               && !body.contains("ScrollView"), "\(name) pages in the sidebar without an inner scroll box")
    }

    // Blank rooms: running, waiting or unseen-result rooms stay on top, the rest fold into one row, newest first.
    func blank(_ n: Int, _ time: Int) -> Conversation {
        var c = child(time); c.meetingOf = nil; c.openRoom = OpenRoomLink(coordinator: parent, number: n); return c
    }
    func order(_ id: Int, _ room: Conversation, _ state: RoomOrder.State, told: Bool = false) -> RoomOrder {
        var o = RoomOrder(id: id, room: room.id, coordinator: parent, text: "x", slots: [])
        o.state = state; o.told = told; return o
    }
    let r1 = blank(1, 1), r2 = blank(2, 5), r3 = blank(3, 3), r4 = blank(4, 2), r5 = blank(5, 9)
    var book = OrderBook(project: "p")
    book.orders = [order(1, r1, .done, told: true), order(2, r2, .done, told: true), order(3, r3, .running),
                   order(4, r4, .waiting), order(5, r5, .done), order(6, r1, .done, told: true)]
    let all = [r1, r2, r3, r4, r5]
    var active = SidebarRooms.active(["p": book], opened: [])
    expect(active == [r3.id, r4.id, r5.id], "running, waiting and unread-result rooms are active; told ones are not")
    expect(SidebarRooms.active(["p": book], opened: ["p#5"]) == [r3.id, r4.id], "a result the user opened is read")
    var parts = SidebarRooms.split(all, active: active, open: nil)
    expect(parts.top.map(\.id) == [r3.id, r4.id, r5.id] && parts.finished.map(\.id) == [r2.id, r1.id], "finished rooms newest first")
    expect(SidebarRooms.split(all, active: active, open: r2.id).finished.map(\.id) == [r1.id], "the open room stays on top")
    book.orders.append(order(7, r1, .waiting))   // a new order to a finished room
    active = SidebarRooms.active(["p": book], opened: [])
    parts = SidebarRooms.split(all, active: active, open: nil)
    expect(parts.top.map(\.id).contains(r1.id) && parts.finished.map(\.id) == [r2.id], "a new order moves its room back to the top")
    let rest = SidebarRooms.split(children + [r1], active: [], open: nil)
    expect(rest.top.count == children.count - 1 && Set(rest.finished.map(\.id)) == [room.id, r1.id], "only blank rooms fold")
    let fold = SidebarRooms.foldKey(parent)
    expect(!folds.isOpened(fold), "finished rooms start closed")
    folds.toggle(fold)
    let again = SidebarFold(defaults: UserDefaults(suiteName: folder.path + "/defaults")!)
    expect(again.isOpened(fold) && !again.isOpened(SidebarRooms.foldKey(UUID())), "open state is kept per chat")
    print("PASS: sidebar pages, active rows and coordinator titles")
}
