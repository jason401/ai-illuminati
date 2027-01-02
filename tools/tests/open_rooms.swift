import Foundation
import Combine
import AIAccounts
@testable import AIChat
import AIChatRecords
@testable import AIProjects
@testable import AIRuntime
import AILocalization
import AIWorkspace

// Blank rooms (docs/OPEN_ROOM_PLAN.md): the coordinator only orders, agents do exactly their order in rooms they share.

func testFreshCoordinatorSkill() {
    let fm = FileManager.default
    expect(!fm.fileExists(atPath: AccountStore.supportDir), "start without Application Support data")
    let path = "skills/coordinator/SKILL.md"
    let source = try! Data(contentsOf: URL(fileURLWithPath: "app/resources/" + path))
    let bundled = try! Data(contentsOf: WorkspaceInvocation.resources.appendingPathComponent(path))
    expect(bundled == source && Data(embeddedCoordinatorSkill.utf8) == source, "bundled and compiled skills match SKILL.md byte for byte")
    let skill = SkillDocument.parse(embeddedCoordinatorSkill)!
    let files = AccountStore.supportDir + "/chats/lead.work/files"
    let brief = OpenRoomBrief.coordinator(.init(), files: files)
    expect(skill.name == "coordinator" && !skill.body.isEmpty && brief.components(separatedBy: skill.body).count == 2,
           "the complete coordinator skill appears exactly once on a fresh install")
    expect(!fm.fileExists(atPath: AccountStore.supportDir), "the default skill needs no user files")

    let resources = URL(fileURLWithPath: AccountStore.home).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: resources) }
    let file = resources.appendingPathComponent(path)
    func prompt() -> String { OpenRoomBrief.coordinator(.init(), files: files, resources: resources) }
    expect(prompt() == brief, "missing skill uses the entire compiled fallback")
    try! fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    for bad in [Data(), Data([0xff, 0xfe, 0xff]), Data("---\nname: coordinator\ndescription: Empty\n---\n".utf8)] {
        try! bad.write(to: file)
        expect(prompt() == brief, "empty or unreadable skill keeps every rule")
    }
    let update = "\n- [L99] Updated bundle rule."
    try! (embeddedCoordinatorSkill + update).write(to: file, atomically: true, encoding: .utf8)
    expect(prompt() == brief + "\n" + update, "a new app's bundled rules take priority over the fallback")
    print("PASS: fresh coordinator skill, updated bundle and compiled fallback")
}

private func testReplyRecords() {
    let room = UUID(), second = ChatTurn.Entry(round: 1, speaker: "Two", text: "Only **this** part", failed: false)
    var first = ChatTurn(question: "Search?", final: "one", finalBy: "One", mode: 0, moreAnswers: [second], answeredAt: Date())
    let answer = first.source(second.id.uuidString, in: room)!
    let ref = answer.reply("this")!
    var next = ChatTurn(question: "And now?", mode: 0, modeVersion: 2)
    next.replyTo = ref
    let loaded = try! JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(next))
    expect(loaded.replyTo == ref && loaded.question == "And now?", "reply survives save without changing the typed question")
    let prompt = ChatText.transcript([loaded])
    expect(prompt.contains(answer.key) && prompt.contains("Two") && prompt.contains("this") && !prompt.contains("Only")
           && prompt.contains("reference data") && prompt.hasSuffix("And now?"), "stable ID, author and just the selected passage before the question")
    expect(answer.resolve(answer.remote.merging(["selection": "invented"]) { _, b in b }) == nil,
           "a phone cannot supply an invented excerpt")
    let chat = Conversation(id: room, turns: [first, next])
    expect(chat.quote(ref).turn == first.id && chat.quote(ref).text == "this" && ref.valid(chat.source(ref)), "reply resolves the correct parallel answer")
    first.moreAnswers?[0].text = "changed"
    expect(!ref.valid(first.source(second.id.uuidString, in: room)) && Conversation(id: room).quote(ref).turn == nil, "edited and deleted answers")
    first.cutOff = true
    expect(first.source("final", in: room) == nil, "unfinished replies are not targets")
    var order = RoomOrder(id: 31, room: UUID(), coordinator: room, text: "job", slots: [], state: .done, originRefs: [first.id])
    var wake = ChatTurn(question: CoordinatorBrief.wakeMark + " #31 done (AI)")
    wake.results = [OrderResult(order, turns: chat.turns)]
    expect(wake.wakeLine == L("✓ #31 끝남", "✓ #31 done") && wake.orderOrigins == [first.id], "compact wake inherits its source")
    order.id = 32
    wake.results?.append(OrderResult(order, turns: chat.turns))
    expect(wake.wakeLine == L("✓ 작업 2개 끝남", "✓ 2 tasks done") && wake.questions(in: chat.turns).count == 1, "two jobs, one question")
    order.id = 33; order.originRefs = [next.id]
    wake.results?.append(OrderResult(order, turns: chat.turns))
    expect(wake.orderOrigins.isEmpty && wake.questions(in: chat.turns).count == 2, "no guessed follow-up order for mixed origins")
    wake.answerReplyTo = [next.id]
    expect(wake.questions(in: chat.turns).map(\.turn) == [next.id], "explicit question overrides default")
    let plain = PendingInputs.Ready(question: "plain", mentioned: [], images: [])
    var quoted = plain; quoted.replyTo = ref
    expect(PendingInputs.batchSize([plain, quoted, plain]) == 1 && PendingInputs.batchSize([quoted, plain]) == 1, "quoted inputs never merge")
}

func testRoomLog() {
    testReplyRecords()
    let folder = coordinatorFolder("room-log")
    let log = RoomLog.at(folder)
    expect(RoomLog.at(folder) === log, "one record object per room")
    DispatchQueue.concurrentPerform(iterations: 100) { n in _ = try? log.add(RoomPost(kind: .answer, by: "AI \(n)", text: "line \(n)\nsecond")) }
    expect(log.posts.count == 100 && log.posts.map(\.id) == Array(1...100), "100 posts at the same time are all kept, numbered in order")
    let lines = (try! String(contentsOf: log.url, encoding: .utf8)).split(separator: "\n")
    expect(lines.count == 100, "one line each: \(lines.count)")
    // A crash in the middle of a line, then a restart (another folder path: a new object).
    let after = coordinatorFolder("room-log-cut")
    try! ((try! String(contentsOf: log.url, encoding: .utf8)) + "{\"id\":101,\"te").write(to: after.appendingPathComponent("room.jsonl"), atomically: true, encoding: .utf8)
    let cut = RoomLog.at(after)
    expect(cut.posts.count == 100, "the cut line is skipped")
    let next = try! cut.add(RoomPost(kind: .user, by: "You", text: "go on"))
    expect(next.id == 102 && cut.posts.last?.text == "go on", "the next post has its own line and number: \(next.id)")
}

// The coordinator chat's dock (OrderDockRows): every open order, running ones first, waiting ones after those they wait for,
// each titled by its room and STEP marker instead of the raw prompt. The iPhone gets the same rows as JSON.
func testOrderDockRows() {
    let coordinator = UUID(), now = Date(timeIntervalSince1970: 100_000)
    var chats: [Conversation] = [], orders: [RoomOrder] = []
    func room(_ n: Int, _ title: String) -> UUID {
        var c = Conversation(title: title); c.openRoom = OpenRoomLink(coordinator: coordinator, number: n); chats.append(c); return c.id
    }
    func seat(_ activity: String?, minutes: Double) -> UUID {
        var c = Conversation(title: "seat"); c.seatOf = SeatLink(room: UUID())
        var turn = ChatTurn(question: "order"); turn.activity = activity; turn.askedAt = now.addingTimeInterval(-minutes * 60 - 5)
        c.turns = [turn]; chats.append(c); return c.id
    }
    func order(_ id: Int, _ text: String, room: UUID, _ state: RoomOrder.State, after: [Int] = [], runs: [RoomOrder.Run] = []) {
        var o = RoomOrder(id: id, room: room, coordinator: coordinator, text: text, slots: [])
        o.state = state; o.after = after; o.runs = runs; orders.append(o)
    }
    let r9 = room(9, "Diff panel"), r14 = room(14, "Orders dock")
    var run = RoomOrder.Run(); run.name = "ChatGPT (개인)"; run.seat = seat("작업 중… (Bash)", minutes: 128)
    var other = RoomOrder.Run(); other.name = "Claude (학교)"; other.seat = seat(L("파일 쓰는 중…", "Writing files…"), minutes: 3)
    order(13, "STEP P2 (AI Illuminati): line comments\nDo this.", room: r9, .running, runs: [run])
    order(5, "Project: AI Illuminati. Read AGENTS.md first.", room: r14, .running, runs: [other])
    order(4, "an ended one", room: r9, .done)
    order(17, "STEP C: room view", room: r14, .waiting, after: [16, 14])
    order(16, "Step 3 of the plan", room: r14, .waiting, after: [14])
    order(14, "STEP B: iPhone orders", room: r14, .waiting, after: [5, 4])
    order(20, "The room is gone now\nsecond line", room: UUID(), .waiting)
    for n in 30..<38 { order(n, "filler \(n)", room: r9, .waiting) }   // 14 open orders in all
    let book = OrderBook(project: "p", orders: orders)
    let rows = OrderDockRows.rows(coordinator: coordinator, book: book, conversations: chats, now: now)
    expect(rows.count == 14 && !rows.contains { $0.id == 4 }, "every open order, none cut at 6: \(rows.map(\.id))")
    expect(rows.map(\.id) == [5, 13, 14, 16, 17, 20] + Array(30..<38), "running first, then each waiting one after what it waits for: \(rows.map(\.id))")
    let p2 = rows.first { $0.id == 13 }!
    expect(p2.room == "R9" && p2.roomTitle == "Diff panel" && p2.title == "Diff panel · STEP P2" && p2.state == .running, "room and STEP title: \(p2)")
    expect(p2.who == "ChatGPT (개인)" && p2.tool == "Bash" && p2.minutes == 128, "who, tool and minutes: \(p2)")
    expect(OrderDockRows.head(p2) == "Diff panel · STEP P2" && OrderDockRows.detail(p2) == "#13 · R9 · ChatGPT (개인) · Bash · " + L("128분", "128 min"),
           "running row: the title first, #13 · R9 on the line under it")
    let plain = rows.first { $0.id == 5 }!
    expect(plain.title == "Orders dock" && plain.tool == L("파일 쓰는 중", "Writing files") && plain.minutes == 3, "no STEP: the room title only: \(plain)")
    expect(rows.first { $0.id == 16 }!.title == "Orders dock · STEP 3", "a numbered step")
    let c = rows.first { $0.id == 17 }!
    expect(c.after == [16, 14] && c.who.isEmpty && c.tool == nil && c.minutes == nil, "a waiting row: what it waits for, nobody at work: \(c)")
    expect(OrderDockRows.head(c) == "Orders dock · STEP C" && OrderDockRows.detail(c) == "#17 · R14 · " + L("대기 · #16, #14 끝나면", "waiting · after #16, #14"),
           "waiting text: \(OrderDockRows.detail(c))")
    expect(rows.first { $0.id == 14 }!.after == [5], "an ended order is no longer waited for")
    let gone = rows.first { $0.id == 20 }!
    expect(gone.room.isEmpty && gone.title == "The room is gone now" && OrderDockRows.detail(gone) == "#20 · " + L("대기", "waiting"), "a deleted room: the order's first line")
    expect(OrderDockRows.summary(rows) == L("지시 14 · 실행 2 · 대기 12", "Orders 14 · running 2 · waiting 12"), "folded line: \(OrderDockRows.summary(rows))")
    expect(OrderDockRows.step("Fix STEPS in the doc") == nil && OrderDockRows.step("Do it\nSTEP A second line") == nil, "STEP only as a word of the first line")
    // A loop in `after` (never made by the app) still shows both.
    order(40, "a", room: r9, .waiting, after: [41]); order(41, "b", room: r9, .waiting, after: [40])
    expect(OrderDockRows.rows(Array(orders.suffix(2)), rooms: [:], seats: [:]).map(\.id) == [40, 41], "a loop: by number")
    // The same rows go to the iPhone.
    let data = try! JSONEncoder().encode(rows)
    expect(try! JSONDecoder().decode([OrderDockRow].self, from: data) == rows, "rows round-trip as JSON")
    let keys = Set(((try! JSONSerialization.jsonObject(with: JSONEncoder().encode(p2))) as! [String: Any]).keys)
    expect(keys == ["id", "tag", "room", "roomTag", "roomTitle", "title", "state", "who", "tool", "minutes", "after", "afterTags", "prompt"], "JSON keys: \(keys.sorted())")
    expect(String(data: try! JSONEncoder().encode(c), encoding: .utf8)!.contains("\"state\":\"waiting\""), "state as a word")

    // Finished orders in an active batch or unread by the coordinator appear on the dock card immediately with their result.
    let batch = UUID()
    var doneRun = RoomOrder.Run(); doneRun.name = "Lead"; doneRun.state = .done; doneRun.post = 1
    var failRun = RoomOrder.Run(); failRun.name = "Reviewer"; failRun.state = .failed; failRun.error = "Build failed"
    var finished = RoomOrder(id: 50, room: r9, coordinator: coordinator, text: "Check logs", slots: [], state: .done, runs: [doneRun], batch: batch, told: false)
    var sibling = RoomOrder(id: 51, room: r14, coordinator: coordinator, text: "Run tests", slots: [], state: .running, runs: [other], batch: batch, told: false)
    var failed = RoomOrder(id: 52, room: r9, coordinator: coordinator, text: "Build app", slots: [], state: .failed, runs: [failRun], batch: UUID(), told: false)
    let roomsMap: [UUID: OrderDockRows.Room] = [r9: .init(number: 9, title: "Diff panel"), r14: .init(number: 14, title: "Orders dock")]
    let previews: (RoomOrder) -> String = { o in
        OrderDockRows.resultPreview(o, posts: [RoomPost(id: 1, kind: .answer, by: "Lead", text: "Found root cause\nin parser", order: 50)])
    }
    let endedNow = OrderDockRows.ended([orders[2], finished, sibling, failed], rooms: roomsMap, preview: previews)
    expect(endedNow.map(\.id) == [50, 52] && endedNow[0].result == "Found root cause in parser" && endedNow[1].result == "Build failed"
           && endedNow[1].state == .failed, "active-batch and unread finished orders show their results immediately on the card: \(endedNow)")
    let openOne = OrderDockRows.rows([finished, sibling], rooms: roomsMap, seats: [:], now: now)
    expect(OrderDockRows.summary(openOne, ended: endedNow) == L("지시 1 · 실행 1 · 대기 0 · 완료 1 · 실패 1", "Orders 1 · running 1 · waiting 0 · done 1 · failed 1"),
           "card summary includes ended results: \(OrderDockRows.summary(openOne, ended: endedNow))")
    finished.told = true
    expect(OrderDockRows.ended([finished, sibling], rooms: roomsMap, preview: previews).map(\.id) == [50],
           "a told order stays on the card while a sibling in the same batch is still running")
    sibling.state = .done; sibling.told = true
    expect(OrderDockRows.ended([finished, sibling], rooms: roomsMap, preview: previews).isEmpty,
           "once the batch is all done and read, the card clears")
}

// Daily numbers (order-room-reset-plan.md): once a day, while the project is idle, orders and rooms count from #1 / R1 again;
// an order's id is YYYYMMDD * 10_000 + its count, and older plain numbers keep working.
func testOpenRoomDailyReset() {
    let r = RoomsFixture("rooms-daily")
    let saved = (OpenRooms.dailyNumbers, RoomOrder.now)
    var clock = Date()
    OpenRooms.dailyNumbers = true
    RoomOrder.now = { clock }
    defer { (OpenRooms.dailyNumbers, RoomOrder.now) = saved; r.done() }
    func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date { Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour))! }
    let project = r.f.project.groupKey, store = r.rooms.store(project), lead = r.f.room
    func plain(_ id: Int, room: UUID, _ state: RoomOrder.State = .done, told: Bool = true, made: Date) -> RoomOrder {
        var o = RoomOrder(id: id, room: room, coordinator: lead, text: "order \(id)", slots: []); o.state = state; o.told = told; o.at = made; return o
    }

    // 6) A rooms.json and a room from before: no resetDay, plain #166, a room with no day. They read and keep their numbers.
    let old = OrderBook(project: project, nextOrder: 167, nextRoom: 79, orders: [plain(166, room: UUID(), made: at(2026, 12, 31, 20))])
    let oldJSON = String(decoding: try! JSONEncoder().encode(old), as: UTF8.self)
    let readBack = try! JSONDecoder().decode(OrderBook.self, from: Data(oldJSON.utf8))
    let oldLink = try! JSONDecoder().decode(OpenRoomLink.self, from: Data(#"{"coordinator":"\#(lead.uuidString)","number":78}"#.utf8))
    expect(!oldJSON.contains("resetDay") && readBack == old && readBack.resetDay == nil && oldLink.dayKey == nil && oldLink.tag() == "R78"
           && oldLink.name() == "R78" && readBack.orders[0].displayTag(today: "20270101") == "#166"
           && OpenRooms.resolveOrderID(166, in: readBack, today: "20270101") == 166, "older books, orders and rooms read as before")
    try! store.update { $0 = old }
    var legacyRoom = Conversation(title: "Old room", workspace: r.chat.conversation(lead).workspace); legacyRoom.openRoom = oldLink
    legacyRoom.createdAt = at(2026, 12, 31, 20)
    r.chat.conversations.append(legacyRoom)

    // 1) A new day and nothing at work: the counts go back to 1, the first order is YYYYMMDD0001 and the first room R1.
    clock = at(2027, 1, 1, 3)
    expect(r.rooms.isProjectIdle(project) && r.rooms.tryDailyResetIfIdle(project), "idle on a new day: reset")
    expect(store.book.resetDay == "20270101" && store.book.nextOrder == 1 && store.book.nextRoom == 1 && store.book.order(166) != nil,
           "reset keeps the orders and starts the counts at 1: \(store.book.resetDay ?? "nil") \(store.book.nextOrder) \(store.book.nextRoom)")
    let room1 = try! r.rooms.openRoom(coordinator: lead, title: "Day one")
    expect(r.chat.conversation(room1).openRoom == OpenRoomLink(coordinator: lead, number: 1, dayKey: "20270101"), "the day's first room is R1")
    let first = try! r.rooms.order(OpenRooms.Ask(text: "First of the day"), room: room1, coordinator: lead)
    expect(first.id == 202_701_010_001 && first.displayTag() == "#1" && store.book.nextOrder == 2, "the day's first order: \(first.id)")
    r.quiet()

    // 3) The same day again, idle or not: no second reset.
    expect(!r.rooms.tryDailyResetIfIdle(project) && store.book.nextOrder == 2 && store.book.nextRoom == 2, "once a day only")
    clock = at(2027, 1, 1, 23)
    expect(!r.rooms.tryDailyResetIfIdle(project) && store.book.nextOrder == 2, "still once later that day")

    // 2) The next day while something is at work or unread: no reset, the counts go on.
    clock = at(2027, 1, 2, 3)
    let busy = RoomOrder.encodeOrderID(day: "20270101", seq: 2)
    for (state, told) in [(RoomOrder.State.running, false), (.waiting, false), (.done, false)] {
        try! store.update { $0.orders.removeAll { $0.id == busy }; $0.orders.append(plain(busy, room: room1, state, told: told, made: at(2027, 1, 1, 22))) }
        expect(!r.rooms.isProjectIdle(project) && !r.rooms.tryDailyResetIfIdle(project) && store.book.resetDay == "20270101" && store.book.nextOrder == 2,
               "\(state) (told: \(told)) holds the reset back")
    }
    try! store.update { $0.orders.removeAll { $0.id == busy }; $0.orders.append(plain(busy, room: room1, made: at(2027, 1, 1, 22))) }
    r.rooms.begin("/tmp/daily-merge", project: project, coordinator: lead)
    expect(!r.rooms.tryDailyResetIfIdle(project) && store.book.nextOrder == 2, "an auto merge in line holds it back")
    r.rooms.end("/tmp/daily-merge")
    expect(r.rooms.tryDailyResetIfIdle(project) && store.book.resetDay == "20270102" && store.book.nextOrder == 1, "idle again: the day's one reset")

    // 4) Yesterday's R1 and today's R1: the short name is today's, the dated key yesterday's.
    let room2 = try! r.rooms.openRoom(coordinator: lead, title: "Day two")
    expect(r.chat.conversation(room2).openRoom?.number == 1 && r.chat.conversation(room2).openRoom?.dayKey == "20270102", "today's first room is R1 again")
    expect(r.rooms.room("R1", coordinator: lead)?.id == room2 && r.rooms.room("1", coordinator: lead)?.id == room2
           && r.rooms.room("20270101-R1", coordinator: lead)?.id == room1 && r.rooms.room("R78", coordinator: lead)?.id == legacyRoom.id,
           "R1 is today's, 20270101-R1 yesterday's, an older room keeps its number")
    expect(OpenRooms.rowLabel(r.chat.conversation(room1)) == L("방 ", "Room ") + "R1 · 01/01 Day one" && OpenRooms.rowLabel(r.chat.conversation(room2)) == L("방 ", "Room ") + "R1 Day two"
           && OpenRooms.name(r.chat.conversation(room1)) == "20270101-R1 Day one", "another day's room: a quiet date for the user, its key for agents")

    // 5) 1 is today's #1; a full id is that day's order; an older plain number still finds its order.
    let today1 = RoomOrder.encodeOrderID(day: "20270102", seq: 1)
    try! store.update { $0.orders.append(plain(today1, room: room2, made: at(2027, 1, 2, 4))); $0.nextOrder = 2 }
    let book = store.book
    expect(OpenRooms.resolveOrderID(1, in: book) == today1 && OpenRooms.resolveOrderID(202_701_010_001, in: book) == 202_701_010_001
           && OpenRooms.resolveOrderID(166, in: book) == 166 && OpenRooms.resolveOrderID(9, in: book) == nil, "order numbers resolve by day")
    expect(RoomOrder.tag(today1) == "#1" && RoomOrder.tag(202_701_010_001) == "01/01 #1" && RoomOrder.tag(202_612_310_001) == "26/12/31 #1"
           && RoomOrder.briefTag(202_701_010_001) == "01/01 #1 (id 202701010001)" && RoomOrder.toolNumber(today1) == 1,
           "today plain, another day dated, another year with the year")
    let rows = OrderDockRows.rows(coordinator: lead, book: OrderBook(project: project, orders: [plain(busy, room: room1, .running, told: false, made: clock),
                                                                                                plain(today1 + 1, room: room2, .waiting, told: false, made: clock)]),
                                  conversations: r.chat.conversations)
    expect(rows.map(\.tag) == ["01/01 #2", "#2"] && rows.map(\.roomTag) == ["R1 · 01/01", "R1"] && rows.map(\.room) == ["20270101-R1", "R1"],
           "the dock: dated tags for yesterday's order and room only: \(rows.map(\.tag)) \(rows.map(\.roomTag))")

    // Something numbered today already (a busy night that ended after midnight): no reset until tomorrow.
    clock = at(2027, 1, 3, 9)
    try! store.update { $0.orders.append(plain(RoomOrder.encodeOrderID(day: "20270103", seq: 2), room: room2, made: clock)) }
    expect(r.rooms.isProjectIdle(project) && !r.rooms.tryDailyResetIfIdle(project) && store.book.resetDay == "20270102", "made today: no reset")
}

// Short waits and the fake AIs (blank rooms are always on): what each agent does by its order's number, what the coordinator does by its turn.
// Also used by the TODO tests (todoSeatLock).
final class RoomsFixture {
    let f: CoordinatorFixture
    private let lock = NSLock()
    private var agentPrompts: [(order: Int, account: String, prompt: String)] = []
    var orders: [Int: (Account, String, ToolContext, URL) -> String] = [:]
    var lead: ((String) -> String)?
    var leadPrompts: [String] = [], tools: [String: Set<String>] = [:], reviews = 0, leadHasProjectTools = false
    var leadGitTools: Set<String> = [], leadDelegateTools: Set<String> = []
    var agentError: ((Int, Account, String) -> String?)?
    var leadError: String?   // the coordinator's turns fail with it
    private let saved = (OpenRooms.gatherDelay, OpenRooms.retryDelay)
    var chat: Discussion { f.chat }
    var rooms: OpenRooms { f.chat.openRooms }
    var book: OrderBook { rooms.store(f.project.groupKey).book }

    init(_ name: String) {
        f = CoordinatorFixture(name)
        OpenRooms.gatherDelay = 0.05; OpenRooms.retryDelay = 0.2
        // weak: a turn the chat started may still ask after its test ended and the fixture is gone.
        f.chat.fakeModels.onWorkspace = { [weak self] account, prompt, binding, _, _ in
            guard let self else { return .failure(.failed("test ended")) }
            if prompt.hasPrefix("[REVIEW]") { self.lock.lock(); self.reviews += 1; self.lock.unlock(); return .success("No issues") }
            if prompt.contains("[Blank room]") {
                let found = DispatchQueue.main.sync { self.chat.conversations.filter { $0.seatOf != nil }.compactMap { c in SeatRuns.shared.run(seat: c.id).map { (c.id, $0) } } }
                guard let (seat, run) = found.first(where: { $0.1.allowed.contains(account.id) && ProjectWork.run(for: ToolContext(room: $0.0, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)) != nil }) else { return .failure(.failed("no seat")) }
                let context = ToolContext(room: seat, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
                self.lock.lock(); self.agentPrompts.append((run.order, account.id, prompt)); let act = self.orders[run.order]; self.lock.unlock()
                if let error = self.agentError?(run.order, account, prompt) { return .failure(.failed(error)) }
                return .success(act?(account, prompt, context, URL(fileURLWithPath: binding.project?.root ?? "/")) ?? "done \(run.order) by \(account.name)")
            }
            guard prompt.contains("[Project coordinator]") else { return .success("ok") }
            if binding.project != nil && binding.projectRunID != nil && binding.level == .execute {
                self.leadHasProjectTools = true
                let ctx = ToolContext(room: self.f.room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration, asker: account)
                self.leadGitTools.formUnion(GitLink.shared.tools(context: ctx).compactMap { $0["name"] as? String })
                self.leadDelegateTools.formUnion(DelegateLink.shared.tools(context: ctx).compactMap { $0["name"] as? String })
            }
            self.lock.lock(); self.leadPrompts.append(prompt); let error = self.leadError; self.lock.unlock()
            if let error { return .failure(.failed(error)) }
            return .success(self.lead?(prompt) ?? "ok")
        }
    }
    func call(_ name: String, _ arguments: [String: Any] = [:]) -> [String: Any] { OpenRoomTools.shared.call(name, arguments, context: f.context()) }
    func prompts(_ order: Int) -> [(order: Int, account: String, prompt: String)] { lock.lock(); defer { lock.unlock() }; return agentPrompts.filter { $0.order == order } }
    func posts(_ room: UUID) -> [RoomPost] { OpenRooms.log(room).posts }
    func ended(_ ids: Int...) -> Bool { ids.allSatisfy { book.order($0)?.state.ended == true } }
    @discardableResult func wait(_ seconds: TimeInterval = 30, _ done: () -> Bool) -> Bool { coordinatorSpin(seconds, until: done) }
    func quiet() { wait { chat.runningRooms.isEmpty && !book.orders.contains { !$0.state.ended } }; coordinatorSpin(0.4) { false }; wait { chat.runningRooms.isEmpty } }
    func done() {
        chat.fakeModels.onWorkspace = nil
        (OpenRooms.gatherDelay, OpenRooms.retryDelay) = saved
    }
}

// The coordinator's order carries the user's own words since its previous order: at most 3, cut to 400, oldest first, as
// reference. The app's own orders and a chat without user messages get none.
func testOpenRoomRelatedConversation() {
    let r = RoomsFixture("rooms-related")
    defer { r.done() }
    let long = String(repeating: "가", count: 600)
    var ordered = 0, current = ""
    r.lead = { prompt in
        // Only the user's turn orders; the wakes after an order's end do not.
        if prompt.contains("[Project coordinator]"), !prompt.contains("Order #"), current == "first" || current == "fifth" {
            ordered += 1; let now = current; current = ""
            _ = r.call("order", now == "first" ? ["new_room": "Talk", "text": "Do it.", "to": ["Lead"]] : ["room": "R1", "text": "Do more.", "to": ["Lead"]])
        }
        return "ok"
    }
    func say(_ word: String, _ text: String) {
        current = word
        expect(r.chat.startTurn(room: r.f.room, question: text) == nil, "message starts the coordinator")
        r.wait { r.leadPrompts.contains { $0.contains(text) } }; r.quiet()
    }
    say("first", "first ask " + long)
    let first = r.book.order(1)?.related
    expect(first?.count == 1 && first?[0].text.hasPrefix("first ask") == true && (first?[0].text.count ?? 0) <= 401 && first?[0].at != nil,
           "first order: the one user message, cut to 400: \(String(describing: first))")
    expect(r.prompts(1).first?.prompt.contains("[Related conversation / 관련 대화 — the user's words to the coordinator; reference only, the order above decides what to do]") == true,
           "the agent reads the labeled section")
    say("second", "second ask"); say("third", "third ask"); say("fourth", "fourth ask"); say("fifth", "fifth ask")
    let next = r.book.order(2)?.related ?? []
    expect(ordered == 2 && next.count == 3 && next.map(\.text) == ["third ask", "fourth ask", "fifth ask"]
           && next[0].at! <= next[1].at! && next[1].at! <= next[2].at!, "at most 3, oldest first, none from before order 1: \(next.map(\.text))")
    let shown = (r.prompts(2).first?.prompt ?? "").components(separatedBy: "[Order #2").last ?? ""
    expect(shown.contains("- ") && shown.contains("third ask") && !shown.contains("second ask") && shown.range(of: "Do more.")!.lowerBound < shown.range(of: "Related conversation")!.lowerBound,
           "section sits under the order text: \(shown)")
    var fix = OpenRooms.Ask()
    fix.text = "Fix the conflict."; fix.to = ["Lead"]
    let app = try! r.rooms.order(fix, room: r.book.order(1)!.room, coordinator: r.f.room, byApp: true)
    let hand = try! r.rooms.order(fix, room: r.book.order(1)!.room, coordinator: r.f.room, byUser: true)
    expect(app.related == nil && hand.related == nil, "app-made and hand-written orders get no section")
    r.quiet()
    expect(!(r.prompts(app.id).first?.prompt.contains("Related conversation") ?? false), "no section in an app-made order's prompt")
}

// A whole round from the user's message: the coordinator orders an edit only, reads it, has another AI check, and answers once.
func testOpenRoomRound() {
    let r = RoomsFixture("rooms-round")
    defer { r.done() }
    let head = r.f.git(["rev-parse", "HEAD"])
    var seen = Set<String>(), seatTools = Set<String>(), gitTools = Set<String>(), orderToolDesc = "", replies: [String] = [], turn = 0
    r.orders[1] = { _, _, context, root in
        seatTools = Set(OpenRoomTools.shared.tools(context: context).compactMap { $0["name"] as? String })
        gitTools = Set(GitLink.shared.tools(context: context).compactMap { $0["name"] as? String })
        try! "edited\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        return "Edited a.txt."
    }
    r.orders[2] = { _, _, _, _ in "Looks right." }
    r.lead = { prompt in
        turn += 1
        let leadList = OpenRoomTools.shared.tools(context: r.f.context())
        seen.formUnion(leadList.compactMap { $0["name"] as? String })
        if let desc = leadList.first(where: { $0["name"] as? String == "order" })?["description"] as? String { orderToolDesc = desc }
        if turn == 1 { replies.append(coordinatorText(r.call("order", ["new_room": "Edit", "text": "Edit a.txt only.", "to": ["Lead"]]))); return "Ordered." }
        if turn == 2 { replies.append(coordinatorText(r.call("order", ["room": "R1", "text": "Check order 1.", "except": ["Lead"]]))); return "Checking." }
        return "a.txt is edited and checked."
    }
    expect(r.chat.startTurn(room: r.f.room, question: "Please edit a.txt") == nil, "the user's message starts the coordinator")
    r.wait { turn == 3 }; r.quiet()
    let saved = r.chat.conversation(r.f.room).turns
    expect(saved.count == 3 && r.book.order(1)?.originRefs == [saved[0].id] && r.book.order(2)?.originRefs == [saved[0].id]
           && saved[2].questions(in: saved).first?.text == "Please edit a.txt", "follow-up order from a wake keeps the user's turn")
    let rows = RemoteChats.chat(r.chat, r.f.room, opened: false)?["turns"] as? [[String: Any]] ?? []
    expect(rows.contains { $0["wake"] as? String == L("✓ #1 끝남", "✓ #1 done") }
           && rows.last?["quotes"] != nil && rows.last?["answer"] != nil, "phone gets wake, quote and answer reference")
    expect(seen == OpenRoomTools.lead, "the coordinator's tools: \(seen)")
    expect(orderToolDesc.contains("as each order ends") && !orderToolDesc.contains("once when all orders of this answer have ended"),
           "order tool description reflects per-order wake: \(orderToolDesc)")
    expect(CoordinatorLink.shared.tools(context: r.f.context()).isEmpty, "the old ledger's tools are off")
    expect(r.leadHasProjectTools && ["git_status", "git_diff", "git_commit", "project_run"].allSatisfy(r.leadGitTools.contains)
           && r.leadDelegateTools.isEmpty,
           "the coordinator gets full project/Git tools without legacy delegate_plan: git=\(r.leadGitTools), delegate=\(r.leadDelegateTools)")
    expect(turn == 3 && r.ended(1, 2), "one wake for each batch, none more: \(turn) turns, \(replies)")
    expect(r.leadPrompts.count == 3 && r.leadPrompts[1].contains("Edited a.txt.") && r.leadPrompts[2].contains("Looks right."), "it reads the answers in its next turn")
    let brief = r.leadPrompts.first ?? ""
    let skill = SkillDocument.parse(embeddedCoordinatorSkill)!
    expect(r.leadPrompts.allSatisfy { $0.contains(skill.body) }, "every coordinator turn includes the complete skill")
    let destination = "Coordinator chat files: " + ChatFolders.folder(r.f.room).path
    expect(r.leadPrompts.allSatisfy { $0.contains(destination) } && (r.prompts(1) + r.prompts(2)).allSatisfy { $0.prompt.contains(destination) },
           "the coordinator and both agents get the coordinator's absolute destination without it in the order")
    expect(["room_diff. When a copy order ends, the app itself", "Never have an agent merge into main", "have an agent push it", "before AGENTS.md", "split by file name", "main's last commit"].allSatisfy(brief.contains),
           "the coordinator's brief suggests the usual order: copy, test, commit, room_diff, the app's merge, push")
    expect(r.prompts(1).count == 1 && r.prompts(2).count == 1 && r.reviews == 0, "each agent ran once and the app added no review")
    expect(r.prompts(1).first?.account == "co-lead" && r.prompts(2).first?.account == "co-reviewer", "named, then anyone but Lead")
    expect(r.prompts(1).first?.prompt.contains("Edit a.txt only.") == true && r.prompts(1).first?.prompt.contains("Run relevant tests") == false, "only the order, not the app's work rules")
    expect(r.prompts(2).first?.prompt.contains("Edited a.txt.") == true, "a later agent gets the room's record")
    let userOnly: Set<String> = ["merge", "discard", "git_merge_sub", "request_changes", "view_changes", "compare_from_here"]
    expect(userOnly.isDisjoint(with: seen.union(seatTools).union(gitTools)), "review card actions are absent from AI tools")
    expect(seatTools == OpenRoomTools.agent && !gitTools.contains("git_push"), "the agent's tools: \(seatTools), \(gitTools)")
    expect(r.f.git(["rev-parse", "HEAD"]) == head && r.f.git(["status", "--porcelain"]).contains("a.txt"), "edit only: nothing was committed")
    expect(r.f.git(["rev-parse", "refs/heads/main"], at: r.f.origin) == head, "nothing was pushed")
    let room = r.rooms.rooms(r.f.room)[0]
    expect(r.posts(room.id).map(\.kind) == [.order, .answer, .order, .answer], "the room keeps orders and answers: \(r.posts(room.id).map(\.kind))")
    expect(r.chat.conversation(r.f.room).turns.count == 3, "no other turn in the coordinator chat")
    let diff = r.f.openTurn("look"); _ = diff
    let patch = coordinatorText(r.call("room_diff", ["order": 1]))
    expect(patch.contains("a.txt") && patch.contains("+edited"), "room_diff shows untracked file content")
    let stat = coordinatorText(r.call("room_diff", ["order": 1, "mode": "stat"]))
    expect(stat.contains("a.txt") && stat.contains("+1") && !stat.contains("+edited"), "room_diff stat uses the same untracked files")
    try! String(repeating: "x", count: 21_000).write(to: r.f.root.appendingPathComponent("large.txt"), atomically: true, encoding: .utf8)
    let limited = coordinatorText(r.call("room_diff", ["order": 1, "paths": ["large.txt"]]))
    expect(!limited.contains("+edited") && limited.hasSuffix("\n… (cut; give paths to see the rest)")
           && limited.prefix(20_000).last == "x", "room_diff filters paths and cuts long output")
    r.f.closeTurn()
}

// Two agents at the same time, each in its own copy with the main folder dirty; a user review before merging, and push by order.
func testOpenRoomParallelAndMerge() {
    let r = RoomsFixture("rooms-merge")
    defer { r.done() }
    try! "mine\n".write(to: r.f.root.appendingPathComponent("user.txt"), atomically: true, encoding: .utf8)
    let gate = DispatchSemaphore(value: 0), lock = NSLock()
    var together = 0, most = 0
    let files = ChatFolders.folder(r.f.room), main = r.f.root.path
    r.orders[1] = { account, _, context, root in
        guard context.roots.contains(WorkspaceRoot(path: files.path, directory: true, writable: true)),
              !context.roots.contains(where: { $0.path == main && $0.writable == true }) else { return "wrong copy permissions" }
        lock.lock(); together += 1; most = max(most, together); if together == 2 { gate.signal(); gate.signal() }; lock.unlock()
        _ = gate.wait(timeout: .now() + 20)
        try! "report".write(to: files.appendingPathComponent(account.id + ".md"), atomically: true, encoding: .utf8)
        let file = account.id + ".txt"
        try! "x\n".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        let commit = GitLink.shared.call("git_commit", ["paths": [file], "message": file], context: context)
        lock.lock(); together -= 1; lock.unlock()
        return coordinatorFailed(commit) ? coordinatorText(commit) : "committed in \(root.path == r.f.root.path ? "main" : "a copy")"
    }
    var refused = false, pushed = "", read = ""
    r.orders[2] = { _, _, context, _ in
        refused = coordinatorFailed(OpenRoomTools.shared.call("merge", ["order": 1], context: context))
        return "waiting for the user"
    }
    r.orders[4] = { _, _, context, _ in
        pushed = coordinatorText(OpenRoomTools.shared.call("push", [:], context: context))
        return "pushed"
    }
    var commit = "", ran = ""
    r.orders[3] = { _, _, context, root in
        read = coordinatorText(OpenRoomTools.shared.call("room_read", [:], context: context))
        try! "own\n".write(to: root.appendingPathComponent("own.txt"), atomically: true, encoding: .utf8)
        commit = coordinatorText(GitLink.shared.call("git_commit", ["paths": ["own.txt"], "message": "own"], context: context))
        ran = coordinatorText(GitLink.shared.call("git_status", [:], context: context))
        return "own"
    }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Both")
    var ask = OpenRooms.Ask(); ask.to = ["auto", "auto"]; ask.text = "Add your file and commit."; ask.place = .copy
    try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    var second = OpenRooms.Ask(); second.text = "Check both."; second.after = [1]
    try! r.rooms.order(second, room: room, coordinator: r.f.room)
    expect(r.book.order(2)?.state == .waiting, "it waits for order 1")
    r.quiet()
    expect(most == 2 && Set(r.book.order(1)!.runs.compactMap(\.account)).count == 2, "both worked at the same time, two different AIs: \(most)")
    expect(r.book.order(1)!.runs.compactMap(\.account).allSatisfy { FileManager.default.fileExists(atPath: files.appendingPathComponent($0 + ".md").path) },
           "both copies deliver to the same user-visible chat")
    expect(r.posts(room).filter { $0.order == 1 && $0.kind == .answer }.allSatisfy { $0.text == "committed in a copy" }, "each in its own copy: \(r.posts(room).map(\.text))")
    expect(refused && r.f.git(["status", "--porcelain"]).contains("user.txt"), "the seat cannot merge and the user's file is untouched")
    var own = OpenRooms.Ask(); own.text = "Your own opinion."; own.see = .order
    try! r.rooms.order(own, room: room, coordinator: r.f.room)
    r.quiet()
    expect(r.f.git(["log", "-1", "--format=%s"]) == "own" && ran.contains("user.txt"), "an agent commits in the main folder when told: \(commit)")
    expect(r.prompts(3).first?.prompt.contains("committed in a copy") == false && read.contains("without reading the room"), "see order: neither given nor readable: \(read)")
    _ = r.f.git(["add", "user.txt"]); _ = r.f.git(["commit", "-qm", "user"])
    for run in r.book.order(1)!.runs {
        let tree = r.chat.conversation(run.seat!).seatOf!.tree!
        let ref = DiffTarget.Order(coordinator: r.f.room, id: 1, run: run.id)
        let target = DiffTarget(root: tree.path, source: .orderRun(base: run.base!), order: ref)
        let merged = try! SubWork.mergeReviewed(r.f.project, tree, review: SubWork.review(r.f.project, tree), owned: [])
        try! CopyReviewRecord(discussion: r.chat).record(.merged(merged.merged!), for: target)
        expect(r.book.order(1)?.runs.first(where: { $0.id == run.id })?.review == .merged(merged.merged!), "the matching order card stores the SHA")
    }
    expect(["co-lead.txt", "co-reviewer.txt"].allSatisfy { FileManager.default.fileExists(atPath: r.f.root.appendingPathComponent($0).path) }, "both copies landed")
    var push = OpenRooms.Ask(); push.text = "Push."
    try! r.rooms.order(push, room: room, coordinator: r.f.room)
    r.quiet()
    expect(r.f.git(["rev-parse", "refs/heads/main"], at: r.f.origin) == r.f.git(["rev-parse", "HEAD"]), "pushed by order: \(pushed)")
    // Merged on the cards, then pushed by an order: both copies go after their backup refs, and their seats get no new order.
    let seats = r.book.order(1)!.runs.compactMap(\.seat), copies = seats.compactMap { r.chat.conversation($0).seatOf?.tree }
    r.wait { copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } && seats.allSatisfy { r.chat.conversation($0).seatOf?.discarded == true } }
    expect(copies.count == 2 && copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) && r.f.git(["for-each-ref", "refs/heads/" + $0.branch]).isEmpty }
           && r.f.git(["for-each-ref", "refs/ai-illuminati/tidy/"]).split(separator: "\n").count == 2, "merged copies tidied after the push")
}

// Finished copies merged by hand (docs/WORKTREES.md "Cleanup"): recorded as already in main, kept until main is pushed, then
// removed with a backup; a failed copy with real changes left stays, first in the dock's list and marked.
func testOpenRoomCopyTidy() {
    let r = RoomsFixture("rooms-tidy")
    defer { r.done() }
    r.orders[1] = { _, _, context, root in
        try! "hand\n".write(to: root.appendingPathComponent("hand.txt"), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": ["hand.txt"], "message": "hand"], context: context))
    }
    r.orders[2] = { _, _, _, root in
        try! "left\n".write(to: root.appendingPathComponent("left.txt"), atomically: true, encoding: .utf8)
        return "left a file"
    }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Copies")
    for text in ["Commit hand.txt.", "Leave a file."] {
        var ask = OpenRooms.Ask(); ask.text = text; ask.place = .copy
        try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    }
    r.quiet()
    let one = r.book.order(1)!.runs[0], two = r.book.order(2)!.runs[0]
    guard let first = one.root, let second = two.root, let branch = one.branch, first != r.f.root.path, second != r.f.root.path else { return expect(false, "two copies: \(r.book.orders)") }
    _ = r.f.git(["merge", "-q", "--no-edit", branch])
    let tip = r.f.git(["rev-parse", branch])
    let key = r.f.project.groupKey
    try! r.rooms.store(key).update { b in if let i = b.orders.firstIndex(where: { $0.id == 2 }) { b.orders[i].state = .failed; b.orders[i].runs[0].state = .failed } }
    r.rooms.tidyCopies(coordinator: r.f.room)
    r.wait { r.book.order(1)?.runs[0].review == .alreadyInMain && r.rooms.openCopies.contains(second) }
    expect(r.book.order(1)?.runs[0].review == .alreadyInMain && r.book.order(2)?.runs[0].review == nil, "merged by hand: recorded, the other not: \(r.book.orders.map { $0.runs.map(\.review) })")
    expect(FileManager.default.fileExists(atPath: first), "in main but not pushed: the copy stays")
    let lists = OpenRoomDock.copyLists(r.book.orders, open: r.rooms.openCopies)
    expect(lists.copies.map(\.id) == [2] && OpenRoomDock.failedWithWork(lists.copies[0], open: r.rooms.openCopies) && lists.record.map(\.id) == [1],
           "the decided one folds into the record, the failed one with work left is marked: \(lists.copies.map(\.id)) / \(lists.record.map(\.id))")
    r.rooms.tidyCopies(coordinator: r.f.room)   // within tidyGap: skipped
    _ = r.f.git(["push", "-q", "origin", "main"])
    NotificationCenter.default.post(name: .projectPushed, object: nil, userInfo: ["project": r.f.project])
    r.wait { !FileManager.default.fileExists(atPath: first) && r.chat.conversation(one.seat!).seatOf?.discarded == true }
    expect(!FileManager.default.fileExists(atPath: first) && r.f.git(["for-each-ref", "refs/heads/" + branch]).isEmpty
           && r.f.git(["for-each-ref", "--format=%(objectname)", "refs/ai-illuminati/tidy/"]) == tip,
           "pushed: the copy and branch went, the backup ref at its tip")
    expect(FileManager.default.fileExists(atPath: second + "/left.txt") && r.rooms.openCopies.contains(second), "the failed copy with real changes stays")
    expect(r.chat.conversation(one.seat!).seatOf?.discarded == true && r.chat.conversation(two.seat!).seatOf?.discarded != true, "only the tidied copy's seat is retired")
    // A ghost: a failed run whose folder and branch are both gone is recorded as decided, leaves the open set and the marks.
    r.orders[3] = { _, _, context, root in   // a commit main does not have: the branch alone keeps the copy open
        try! "ghost\n".write(to: root.appendingPathComponent("ghost.txt"), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": ["ghost.txt"], "message": "ghost"], context: context))
    }
    var ghost = OpenRooms.Ask(); ghost.text = "Ghost."; ghost.place = .copy
    try! r.rooms.order(ghost, room: room, coordinator: r.f.room)
    r.quiet()
    let three = r.book.order(3)!.runs[0]
    guard let gRoot = three.root, let gBranch = three.branch else { return expect(false, "third copy: \(r.book.orders)") }
    try! r.rooms.store(key).update { b in
        if let i = b.orders.firstIndex(where: { $0.id == 3 }) { b.orders[i].state = .failed; b.orders[i].runs[0].state = .failed; b.orders[i].runs[0].error = "git failed (128): fatal: Needed a single revision" }
    }
    // Only the folder goes while the branch stays: still open, as before (never delete or decide on a doubt).
    _ = r.f.git(["worktree", "remove", "--force", gRoot])
    r.rooms.tidyCopies(r.f.project, now: true)
    r.wait { r.rooms.openCopies.contains(gRoot) }
    expect(r.book.order(3)?.runs[0].review?.finished != true && !OpenRoomDock.failedWithWork(r.book.order(3)!, open: r.rooms.openCopies),
           "folder gone, branch kept: not decided, and not marked as having changes left")
    _ = r.f.git(["branch", "-D", gBranch])
    r.rooms.tidyCopies(r.f.project, now: true)
    r.wait { r.book.order(3)?.runs[0].review?.finished == true }
    expect(r.book.order(3)?.runs[0].review == .discarded && !r.rooms.openCopies.contains(gRoot), "folder and branch gone: recorded as decided, not open: \(String(describing: r.book.order(3)?.runs[0].review))")
    let after = OpenRoomDock.copyLists(r.book.orders, open: r.rooms.openCopies)
    expect(!after.copies.contains { $0.id == 3 } && after.record.contains { $0.id == 3 }, "the ghost moved to the record")
}

// The live progress of an auto merge (MergeProgress, MergeLog): the log keeps 200 lines and bumps only while a view is attached,
// the time left comes from stage medians and never goes negative, jobs in line move up, and steps() reports its phases and the
// test's lines (its time recorded under main's root). Only counts reach the sidebar's Shown.
func testMergeProgress() {
    // MergeLog: ring buffer, cleaning, coalescing.
    let log = MergeLog()
    for i in 0..<500 { log.append("line \(i)") }
    log.append("\u{1B}[31mred\u{1B}[0m \(NSHomeDirectory())/file " + String(repeating: "y", count: 400))
    log.append("two\nlines")
    let tail = log.tail
    expect(tail.count == 200 && tail.first == "line 303" && tail.last == "lines" && tail[197].hasPrefix("red ~/file ") && tail[197].count == 300 && !tail[197].contains("\u{1B}"),
           "200 lines of 300 characters, ANSI removed, home as ~: \(tail.count) \(tail.first ?? "")")
    let quietLog = MergeLog()
    var revisions = 0
    let watch = quietLog.$revision.dropFirst().sink { _ in revisions += 1 }
    quietLog.append("a"); coordinatorSpin(0.7) { false }
    expect(revisions == 0 && !quietLog.isTicking, "nobody attached: no timer, no revision")
    quietLog.attach(); quietLog.attach()
    for i in 0..<300 { quietLog.append("burst \(i)") }
    coordinatorSpin(1.3) { false }
    expect(quietLog.isTicking && revisions >= 1 && revisions <= 3, "a burst while attached is coalesced: \(revisions) revisions")
    let settled = revisions
    coordinatorSpin(1.1) { false }
    expect(revisions == settled, "no new lines: no new revision")
    quietLog.detach()
    expect(quietLog.isTicking, "one viewer left: still ticking")
    quietLog.detach()
    quietLog.append("late"); coordinatorSpin(0.7) { false }
    expect(!quietLog.isTicking && revisions == settled, "detached: the timer is gone and lines make no revision")

    // Weighted progress and time left.
    let estimate = RunTimings.Estimate(stages: [.init(name: "a", seconds: 10), .init(name: "b", seconds: 20), .init(name: "c", seconds: 30)], p50: 60, p90: 90, samples: 3)
    let second = MergeProgress.Stage(n: 2, total: 3, name: "b")
    let mid = MergeProgress.forecast(estimate, stage: second, stageElapsed: 10, testElapsed: 25)
    expect(mid.map { abs($0.fraction - 20.0 / 60) < 1e-9 && abs($0.remaining - 40) < 1e-9 && !$0.overdue } == true, "inside stage 2: weighted by medians: \(String(describing: mid))")
    let over = MergeProgress.forecast(estimate, stage: second, stageElapsed: 500, testElapsed: 600)
    expect(over.map { $0.fraction <= 0.99 && $0.fraction > 0.4 && $0.remaining >= 0 && $0.remaining <= 31 && $0.overdue } == true, "an overrunning stage stops at 99% of itself: \(String(describing: over))")
    let blind = MergeProgress.forecast(estimate, stage: nil, stageElapsed: nil, testElapsed: 1000)
    expect(blind.map { $0.fraction == 0.99 && $0.remaining >= 0 && $0.overdue } == true, "no stage yet, past the total: 99%, never negative: \(String(describing: blind))")
    expect(MergeProgress.forecast(estimate, stage: .init(n: 1, total: 9, name: "x"), stageElapsed: 1, testElapsed: 1)?.fraction == 1.0 / 60, "another stage count: the whole test against its median")
    expect(MergeProgress.forecast(.init(stages: [], p50: 0, p90: 0, samples: 1), stage: nil, stageElapsed: nil, testElapsed: 5) == nil, "no time in the estimate: indeterminate")
    let now = Date(), part = SubRoomLink(room: UUID(), split: "Q", n: 1)
    let job = MergeProgress(path: "/x", project: "p", source: .part(part), phase: .queued(position: 1), estimate: estimate, now: now)
    expect(job.forecast(now: now) == nil, "not testing: no forecast")
    job.set(.testing, now: now); job.apply(.stage(n: 1, total: 3, name: "a"), now: now)
    expect(job.testStarted == now && job.stage?.name == "a" && job.forecast(now: now.addingTimeInterval(5))?.remaining == 55, "testing: stage and time left")
    job.apply(.current("testX")); job.apply(.line("noise"))
    expect(job.current == "testX", "a current test is kept, a plain line changes nothing")
    let none = MergeProgress(path: "/y", project: "p", source: .part(part), phase: .testing, estimate: nil)
    expect(none.forecast() == nil, "no samples: indeterminate")

    // OpenRooms: the line moves up; only counts reach Shown.
    let r = RoomsFixture("rooms-mergeprogress")
    defer { r.done() }
    var published = 0
    let sink = r.rooms.objectWillChange.sink { published += 1 }
    func link(_ n: Int) -> CopyAutoMerge.Source { .part(SubRoomLink(room: r.f.room, split: "Q", n: n)) }
    let one = r.rooms.begin("/c/1", project: "p", source: link(1), root: r.f.root.path)
    let two = r.rooms.begin("/c/2", project: "p", source: link(2), root: r.f.root.path)
    let three = r.rooms.begin("/c/3", project: "p", source: link(3), root: r.f.root.path)
    expect(one.phase == .queued(position: 1) && two.phase == .queued(position: 2) && three.phase == .queued(position: 3) && r.rooms.mergeCount == 3, "jobs in line are numbered")
    coordinatorSpin(0.3) { false }
    let shown = r.rooms.shownActivity
    expect(shown.projects["p"]?.merges == 3, "each job counts for the update hold: \(String(describing: shown.projects["p"]))")
    published = 0
    r.rooms.report("/c/1", .phase(.checking)); r.rooms.report("/c/1", .phase(.testing))
    r.rooms.report("/c/1", .test(.stage(n: 2, total: 3, name: "b"))); r.rooms.report("/c/1", .test(.current("t")))
    coordinatorSpin(0.3) { false }
    expect(one.phase == .testing && one.stage?.n == 2 && one.current == "t" && two.phase == .queued(position: 1) && three.phase == .queued(position: 2), "the line moves up when one starts")
    expect(published == 0 && r.rooms.shownActivity == shown, "phase, stage and current test do not touch OpenRooms or Shown (sidebar): \(published)")
    r.rooms.end("/c/1")
    expect(two.phase == .queued(position: 1) && r.rooms.merging == ["/c/2", "/c/3"], "ended: gone from merging, the rest stay in line")
    r.rooms.end("/c/2"); r.rooms.end("/c/3")
    coordinatorSpin(0.3) { false }
    expect(r.rooms.mergeCount == 0 && r.rooms.shownActivity.projects["p"] == nil, "all ended: nothing held")
    _ = sink

    // steps(): its phases and the test's lines, its time under main's root.
    let main = r.f.root.path
    let config: [String: Any] = ["version": 1, "commands": ["test": ["executable": "/bin/sh", "args": ["-c",
        "echo '[1/2] Compile'; echo '▶ one'; printf '\\033[31mred\\033[0m\\n'; echo 'still running after 60.0 s: shard 1 ▶ two'; echo '[2/2] Run'"]]]]
    try! JSONSerialization.data(withJSONObject: config).write(to: URL(fileURLWithPath: main + "/.ai-illuminati.json"))
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Streaming test"]); _ = r.f.git(["push", "-q", "origin", "main"])
    let copy = try! SubWork.create(r.f.project, split: "Q", n: 9)
    try! "q\n".write(toFile: copy.path + "/q.txt", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "q.txt"], at: URL(fileURLWithPath: copy.path)); _ = r.f.git(["commit", "-qm", "Q"], at: URL(fileURLWithPath: copy.path))
    let lock = NSLock(); var seen: [MergeProgress.Update] = []
    let source = CopyAutoMerge.Source.part(SubRoomLink(room: r.f.room, split: "Q", n: 9))
    let outcome = CopyAutoMerge.steps(CopyAutoMerge.Job(source: source, project: r.f.project, tree: copy, owned: [], retried: false)) { update in lock.lock(); seen.append(update); lock.unlock() }
    lock.lock(); let got = seen; lock.unlock()
    var merged = false; if case .merged = outcome { merged = true }
    expect(merged, "the copy merged: \(outcome)")
    let phases: [MergeProgress.Phase] = got.compactMap { if case .phase(let p) = $0 { return p }; return nil }
    let events: [CopyTestEvent] = got.compactMap { if case .test(let e) = $0 { return e }; return nil }
    expect(phases == [.checking, .takingMain, .testing, .merging], "phases in order: \(got)")
    expect(events == [.stage(n: 1, total: 2, name: "Compile"), .current("one"), .line("red"), .current("shard 1 ▶ two"), .stage(n: 2, total: 2, name: "Run")],
           "the test's lines as events, in order: \(got)")
    let next = RunTimings.estimate(root: main, command: "test")
    expect(next?.samples == 1 && next?.stages.map(\.name) == ["Compile", "Run"] && RunTimings.estimate(root: copy.path, command: "test") == nil, "the run is recorded under main's root, not the copy's: \(String(describing: next))")
    print("PASS: merge progress (log ring buffer and coalescing, weighted time left, queue positions, steps phases and test events)")
}

// The auto merge's views (MergeProgressViews): the dock shows a coordinator's merge jobs even with no order open (only its own
// jobs, the running one first), a copy's review card gets the job (its buttons wait), the six steps and the line, and the
// time ahead of a job in line.
func testMergeViews() {
    let r = RoomsFixture("rooms-mergeviews")
    defer { r.done() }
    let lead = r.f.room, key = r.f.project.groupKey
    expect(!OpenRoomDock.visible(hasOpen: false, ended: 0, copies: 0, recent: false, jobs: 0) && OpenRoomDock.visible(hasOpen: false, ended: 0, copies: 0, recent: false, jobs: 1)
           && OpenRoomDock.visible(hasOpen: true, ended: 0, copies: 0, recent: false, jobs: 0), "the dock shows for a merge job alone, and not for nothing")
    let first = r.rooms.begin("/v/1", project: key, source: .order(coordinator: lead, id: 1, run: UUID()), root: r.f.root.path)
    let third = r.rooms.begin("/v/3", project: key, source: .order(coordinator: lead, id: 3, run: UUID()), root: r.f.root.path)
    _ = r.rooms.begin("/v/2", project: key, source: .order(coordinator: UUID(), id: 2, run: UUID()), root: r.f.root.path)
    _ = r.rooms.begin("/v/4", project: key, source: .part(SubRoomLink(room: lead, split: "V", n: 1)), root: r.f.root.path)
    r.rooms.report("/v/3", .phase(.testing))
    expect(OpenRoomDock.mergeJobs(r.rooms.mergeJobs, coordinator: lead).map(\.path) == ["/v/3", "/v/1"], "only this coordinator's jobs, the running one first")
    expect(first.isQueued && third.phase == .testing && OpenRoomDock.mergeJobs(r.rooms.mergeJobs, coordinator: UUID()).isEmpty, "a coordinator with no jobs shows none")

    // Steps and the one line.
    expect(MergeProgress.Phase.steps.count == 6 && MergeProgress.Phase.queued(position: 2).step == 0 && MergeProgress.Phase.testing.step == 3
           && MergeProgress.Phase.sentBack.step == 2 && MergeProgress.Phase.held.step == 5, "six steps; a conflict sent back sits at taking main in")
    let now = Date()
    third.apply(.stage(n: 3, total: 12, name: "Run app tests"), now: now)
    expect(third.line(now.addingTimeInterval(252)) == [MergeProgress.Phase.testing.label, "[3/12] Run app tests", "4:12"].joined(separator: " · "), "the line: phase, stage, time: \(third.line(now.addingTimeInterval(252)))")
    expect(MergeProgress.clock(3725) == "1:02:05" && MergeProgress.clock(-3) == "0:00", "clock")

    // Time ahead: the running job's time left and each queued job before it, by p50.
    let estimate = RunTimings.Estimate(stages: [.init(name: "a", seconds: 60)], p50: 60, p90: 90, samples: 3)
    let link = SubRoomLink(room: lead, split: "V", n: 9)
    func job(_ path: String, _ phase: MergeProgress.Phase, _ estimate: RunTimings.Estimate?) -> MergeProgress {
        MergeProgress(path: path, project: key, source: .part(link), phase: phase, estimate: estimate, now: now)
    }
    let running = job("/w/a", .testing, estimate), one = job("/w/b", .queued(position: 1), estimate), two = job("/w/c", .queued(position: 2), estimate)
    expect(MergeProgress.wait(before: two, in: [running, one, two], now: now) == 120 && MergeProgress.wait(before: one, in: [running, one, two], now: now) == 60
           && MergeProgress.wait(before: running, in: [running, one, two], now: now) == nil, "time ahead: running p50 + queued before")
    expect(MergeProgress.wait(before: job("/w/d", .queued(position: 1), nil), in: [job("/w/e", .testing, nil)], now: now) == nil, "no estimate: no time ahead")

    // The review card gets the job: its buttons wait.
    let copy = try! SubWork.create(r.f.project, split: "V", n: 1)
    let target = DiffTarget.copy(copy, sub: SubRoomLink(room: lead, split: "V", n: 1))
    let waiting = CopyReview(discussion: r.chat, project: r.f.project, tree: copy, target: target, decision: nil, running: false, merging: first)
    let idle = CopyReview(discussion: r.chat, project: r.f.project, tree: copy, target: target, decision: nil, running: false)
    expect(waiting.merging?.path == "/v/1" && idle.merging == nil, "CopyReview takes the job, not a flag")
    for path in ["/v/1", "/v/2", "/v/3", "/v/4"] { r.rooms.end(path) }
    expect(r.rooms.mergeJobs.isEmpty && OpenRoomDock.mergeJobs(r.rooms.mergeJobs, coordinator: lead).isEmpty, "ended: the dock has none")

    // A conflict that cannot be sent back ends as held, not as "sent back".
    let stuck = r.rooms.begin("/v/5", project: key, source: .order(coordinator: lead, id: 5, run: UUID()), root: r.f.root.path)
    r.rooms.report("/v/5", .phase(.sentBack))
    stuck.set(.held)
    expect(stuck.phase == .held && stuck.phase.label != MergeProgress.Phase.sentBack.label, "held replaces sent back")
    r.rooms.end("/v/5")
    print("PASS: merge views (dock visibility, jobs of one coordinator, steps and line, time ahead, review card job, held after a failed send back)")
}

// The phone gets a copy's merge as phase, stage, start and one line, never its log (RemoteChats.mergeStatus, the coordinator's row).
func testRemoteMergeStatus() {
    let r = RoomsFixture("rooms-remotemerge")
    defer { r.done() }
    let lead = r.f.room
    let job = r.rooms.begin("/p/1", project: r.f.project.groupKey, source: .order(coordinator: lead, id: 1, run: UUID()), root: r.f.root.path)
    job.log.append("SECRET-TOKEN-123 \(NSHomeDirectory())/private.txt")
    r.rooms.report("/p/1", .phase(.testing)); r.rooms.report("/p/1", .test(.stage(n: 2, total: 3, name: "Run")))
    job.feed(.line("SECRET-LINE-456"))
    coordinatorSpin(0.3) { false }
    func json(_ value: Any) -> String { String(data: try! JSONSerialization.data(withJSONObject: value), encoding: .utf8) ?? "" }
    let status = RemoteChats.mergeStatus([job])
    expect(status.map { Set($0.keys) } == ["phase", "stage", "startedAt", "line"] && status?["phase"] as? String == "testing" && status?["stage"] as? String == "[2/3] Run"
           && (status?["startedAt"] as? Double).map { abs($0 - Date().timeIntervalSince1970) < 60 } == true && (status?["line"] as? String)?.contains("[2/3] Run") == true,
           "phase, stage, start and a line: \(String(describing: status))")
    expect(!json(status ?? [:]).contains("SECRET") && !json(status ?? [:]).contains(NSHomeDirectory()), "no log in the status")
    expect(RemoteChats.mergeStatus([]) == nil, "no job: no status")
    let queued = MergeProgress(path: "/p/q", project: "p", source: .order(coordinator: lead, id: 2, run: UUID()), phase: .queued(position: 1), estimate: nil)
    expect(RemoteChats.mergeStatus([queued, job])?["phase"] as? String == "testing", "the running job before the one in line")

    let sections = RemoteChats.list(r.chat)
    let rows = sections.flatMap { $0["chats"] as? [[String: Any]] ?? [] }
    let row = rows.first { $0["id"] as? String == lead.uuidString }
    expect((row?["merge"] as? [String: Any])?["phase"] as? String == "testing" && row?["working"] as? Bool == true, "the coordinator's row carries the merge: \(String(describing: row))")
    expect(!json(sections).contains("SECRET"), "no log line anywhere in the phone's list")
    r.rooms.end("/p/1")
    coordinatorSpin(0.3) { false }
    let after = RemoteChats.list(r.chat).flatMap { $0["chats"] as? [[String: Any]] ?? [] }.first { $0["id"] as? String == lead.uuidString }
    expect(after?["merge"] == nil, "ended: no merge on the row")
    print("PASS: remote merge status (phase, stage, start; no log; coordinator row)")
}

// Copies the app merges by itself (docs/WORKTREES.md "Auto merge"): a clean copy merges after its test passes and the
// coordinator hears it; a failing test, main with uncommitted changes, no test command and the switch off leave the card
// (the inbox's Merge, also on the phone); conflicts go back to the same AI and merge after its fix; Undo is a revert commit.
func testCopyAutoMerge() {
    let r = RoomsFixture("rooms-automerge")
    defer { r.done(); r.f.model.autoMergeCopies = true }
    let main = r.f.root.path
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    func commit(_ name: String, _ text: String, _ context: ToolContext, _ root: URL) -> String {
        try! text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func merged(_ id: Int) -> String? { if case .autoMerged(let sha) = run(id)?.review { return sha }; return nil }
    func settled(_ id: Int) -> Bool { r.rooms.merging.isEmpty && (run(id)?.review != nil || run(id)?.held != nil) }
    try! #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","test ! -e fail.txt"]}}}"#.write(toFile: main + "/.ai-illuminati.json", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test command"]); _ = r.f.git(["push", "-q", "origin", "main"])
    // A sub-room's part (CopyAutoMerge.steps): files outside its part refused before anything is touched; inside, merged.
    let part = try! SubWork.create(r.f.project, split: "P1", n: 1)
    try! "p\n".write(toFile: part.path + "/p.txt", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "p.txt"], at: URL(fileURLWithPath: part.path)); _ = r.f.git(["commit", "-qm", "Part"], at: URL(fileURLWithPath: part.path))
    var job = CopyAutoMerge.Job(source: .part(SubRoomLink(room: r.f.room, split: "P1", n: 1)), project: r.f.project, tree: part, owned: ["other/"], retried: false)
    if case .held(let why) = CopyAutoMerge.steps(job) { expect(why.contains("p.txt") && !file("p.txt"), "outside its part: held, nothing merged") } else { expect(false, "outside its part: held") }
    job.owned = ["p.txt"]
    if case .merged(let sha) = CopyAutoMerge.steps(job) { expect(file("p.txt") && r.f.git(["rev-parse", "HEAD"]) == sha, "inside its part: merged") } else { expect(false, "inside its part: merged") }

    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Auto")
    func order(_ text: String, tier: OrderTier? = nil) { var ask = OpenRooms.Ask(tier: tier); ask.text = text; ask.place = .copy; try! r.rooms.order(ask, room: room, coordinator: r.f.room) }

    // Clean copy, passing test: merged into main, the coordinator told, the card keeps Undo.
    r.orders[1] = { _, _, context, root in commit("one.txt", "one\n", context, root) }
    order("Add one.txt and commit.")
    r.quiet(); r.wait(60) { settled(1) }
    expect(merged(1) != nil && file("one.txt") && r.f.git(["rev-list", "--parents", "-n", "1", "HEAD"]).split(separator: " ").count == 3,
           "a clean copy merged after its test: \(String(describing: run(1)))")
    r.wait { r.leadPrompts.contains { $0.contains("the app merged this copy into main") } }
    expect(r.leadPrompts.contains { $0.contains("the app merged this copy into main") }, "the coordinator hears the merge with the order's result")
    r.quiet()

    // A failing test with no send-back left (fixLimit 0; testCopyAutoMergeKinds sends it back): no merge, the user's card with
    // the reason; Merge from the inbox (Mac panel and phone) still works.
    CopyAutoMerge.fixLimit = 0
    r.orders[2] = { _, _, context, root in commit("fail.txt", "fail\n", context, root) }
    order("Add fail.txt and commit.")
    r.quiet(); r.wait(60) { settled(2) }
    CopyAutoMerge.fixLimit = 2
    expect(run(2)?.held?.kind == .user, "no send-back left: the user decides: \(String(describing: run(2)?.held))")
    expect(run(2)?.review == nil && run(2)?.held != nil && !file("fail.txt"), "test failed: not merged, held: \(String(describing: run(2)?.held))")
    // Only this coordinator's: chats of earlier tests in this process may have their own.
    let waiting = Inbox.of(r.chat).check.compactMap { if case .copy(let c) = $0, c.room == r.f.room { return c }; return nil }
    let phone = RemoteChats.inbox(r.chat).first { $0["kind"] as? String == "copy" && $0["room"] as? String == r.f.room.uuidString }
    let phoneDo = (phone?["actions"] as? [[String: Any]])?.compactMap { $0["do"] as? String } ?? []
    expect(waiting.count == 1 && phoneDo == ["dismiss", "mergeUntested", "retry"], "in the inbox with Retry, Merge without test and Remove, also on the phone: \(phoneDo) \(waiting.map(\.name)) / \(RemoteChats.inbox(r.chat).map { $0["kind"] ?? "" })")
    // Uncommitted changes in the copy: the pressed Merge says why at once (Mac panel and phone), nothing merged.
    let copyDirty = (run(2)?.root ?? "") + "/uncommitted.txt"
    try! "u\n".write(toFile: copyDirty, atomically: true, encoding: .utf8)
    let refused = RemoteChats.inboxAction(r.chat, id: waiting[0].id, do: "mergeUntested")
    expect(refused?.contains(L("커밋하지 않은 변경", "uncommitted changes")) == true && !file("fail.txt"),
           "dirty copy: Merge refused with its reason: \(String(describing: refused))")
    try! FileManager.default.removeItem(atPath: copyDirty)
    expect(RemoteChats.inboxAction(r.chat, id: waiting[0].id, do: "mergeUntested") == nil, "Merge without test from the inbox starts")
    let locked = RemoteChats.inbox(r.chat).first { $0["kind"] as? String == "copy" && $0["room"] as? String == r.f.room.uuidString }
    expect(locked == nil || (locked?["state"] as? String == "merging" && (locked?["actions"] as? [Any])?.isEmpty == true), "while it merges the phone row is locked: \(String(describing: locked))")
    r.wait { if case .merged = run(2)?.review { return true }; return false }
    expect(InboxDetails.shared.merged?.name == waiting[0].name, "the panel says it merged (with Undo)")
    InboxDetails.shared.merged = nil
    expect(file("fail.txt") && Inbox.of(r.chat).check.allSatisfy { if case .copy(let c) = $0 { return c.room != r.f.room }; return true }, "merged by hand, out of the inbox")
    _ = r.f.git(["rm", "-q", "fail.txt"]); _ = r.f.git(["commit", "-qm", "No fail"])
    r.quiet()

    // Conflicts with main: back to the same AI in the same copy (an order by the app), merged after its fix.
    r.orders[3] = { _, _, context, root in
        try! "main\n".write(toFile: main + "/c.txt", atomically: true, encoding: .utf8)
        _ = try! ProjectProcess.git(["add", "c.txt"], root: main); _ = try! ProjectProcess.git(["commit", "-qm", "Main c"], root: main)
        return commit("c.txt", "copy\n", context, root)
    }
    r.orders[4] = { _, _, context, root in commit("c.txt", "resolved\n", context, root) }
    order("Add c.txt and commit.", tier: .light)
    r.quiet(); r.wait(60) { merged(4) != nil && r.rooms.merging.isEmpty }
    expect(OrderTierTable.current.enabled && r.book.order(4)?.tier == .light && run(4)?.tier == .light && run(4)?.model != nil
           && run(4)?.model == run(3)?.model && run(4)?.effort == run(3)?.effort,
           "the app's conflict fix keeps the fixed order's tier, model and effort: \(String(describing: run(3)?.tierLine)) → \(String(describing: run(4)?.tierLine))")
    expect(run(3)?.sentBack == true && r.book.order(4)?.byApp == true && r.book.order(4)?.place == .of(3) && run(4)?.account == run(3)?.account
           && r.posts(room).contains { $0.order == 4 && $0.kind == .order && $0.by == "AI Illuminati" }, "conflicts went back to the same AI: \(r.book.orders.map(\.id))")
    expect(merged(4) != nil && (try? String(contentsOfFile: main + "/c.txt", encoding: .utf8)) == "resolved\n", "merged after the fix")
    r.quiet()

    // Main with uncommitted changes: the card stays.
    try! "x\n".write(toFile: main + "/dirty.txt", atomically: true, encoding: .utf8)
    r.orders[5] = { _, _, context, root in commit("five.txt", "five\n", context, root) }
    order("Add five.txt and commit.")
    r.quiet(); r.wait(60) { settled(5) }
    expect(run(5)?.review == nil && run(5)?.held?.kind == .fix && run(5)?.held?.attempts == 1 && !file("five.txt"),
           "dirty main: held for the coordinator to fix (main's side, not sent back): \(String(describing: run(5)?.held))")
    expect(r.rooms.mergeCount == 0 && r.chat.mergeCount == 0 && ProjectActivity.all(in: r.chat)[r.f.project.groupKey]?.merges ?? 0 == 0,
           "begin and end pair up also when the run ends held: nothing counted as merging")
    try! FileManager.default.removeItem(atPath: main + "/dirty.txt")

    // No test command: never merged untested.
    _ = r.f.git(["rm", "-q", ".ai-illuminati.json"]); _ = r.f.git(["commit", "-qm", "No test"])
    r.orders[6] = { _, _, context, root in commit("six.txt", "six\n", context, root) }
    order("Add six.txt and commit.")
    r.quiet(); r.wait(60) { settled(6) }
    expect(run(6)?.held == CopyHold(.user, SubWork.untestable(r.f.project) ?? "") && run(6)?.review == nil && !file("six.txt"), "no test command: held")

    // The switch off: the card as before, nothing recorded.
    r.f.model.autoMergeCopies = false
    r.orders[7] = { _, _, context, root in commit("seven.txt", "seven\n", context, root) }
    order("Add seven.txt and commit.")
    r.quiet(); coordinatorSpin(0.5) { false }
    expect(run(7)?.review == nil && run(7)?.held == nil && r.rooms.merging.isEmpty && !file("seven.txt"), "switch off: nothing merged or held")

    // Undo: a revert commit on top of main, the card says reverted.
    let before = r.f.git(["rev-parse", "HEAD"])
    var undone: String? = "waiting"
    r.rooms.merges.undo(.order(coordinator: r.f.room, id: 1, run: run(1)!.id), merge: merged(1)!) { undone = $0 }
    r.wait { undone != "waiting" }
    expect(undone == nil && !file("one.txt") && r.f.git(["rev-parse", "HEAD^"]) == before && r.f.git(["log", "-1", "--format=%s"]).hasPrefix("Revert"),
           "Undo made a revert commit: \(String(describing: undone))")
    if case .reverted = run(1)?.review {} else { expect(false, "the card says reverted: \(String(describing: run(1)?.review))") }
    // Failed tests rerun alone (CopyAutoMerge.rerun): a fake test that fails first and passes when AI_ILLUMINATI_TEST_ONLY names it
    // merges and is noted flaky; one that fails again, and a failure that names no test, keep the card.
    // `tests`: the runTest names the copy's tools/tests/mode2.swift lists (the source of the full list); nil: no such file.
    func testCommand(_ script: String, tests: [String]? = nil) {
        let list = main + "/tools/tests/mode2.swift"
        try? FileManager.default.createDirectory(atPath: main + "/tools/tests", withIntermediateDirectories: true)
        if let tests { try! (tests.map { "runTest(\"\($0)\", \($0))" }.joined(separator: "\n") + "\n// runTest(\"testCommented\", x)\n").write(toFile: list, atomically: true, encoding: .utf8) }
        else { try? FileManager.default.removeItem(atPath: list) }
        let config: [String: Any] = ["version": 1, "commands": ["test": ["executable": "/bin/sh", "args": ["-c", script]]]]
        try! JSONSerialization.data(withJSONObject: config).write(to: URL(fileURLWithPath: main + "/.ai-illuminati.json"))
        _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Fake test"]); _ = r.f.git(["push", "-q", "origin", "main"])
    }
    func rerunJob(_ n: Int, _ name: String) -> CopyAutoMerge.Job {
        let tree = try! SubWork.create(r.f.project, split: "R\(n)", n: n)
        try! "r\n".write(toFile: tree.path + "/" + name, atomically: true, encoding: .utf8)
        _ = r.f.git(["add", name], at: URL(fileURLWithPath: tree.path)); _ = r.f.git(["commit", "-qm", name], at: URL(fileURLWithPath: tree.path))
        return CopyAutoMerge.Job(source: .part(SubRoomLink(room: r.f.room, split: "R\(n)", n: n)), project: r.f.project, tree: tree, owned: [], retried: false)
    }
    let noted = NSLock(); var flaky: [String] = []
    let savedRecorder = CopyAutoMerge.flakyRecorder
    CopyAutoMerge.flakyRecorder = { _, test, why in noted.lock(); flaky.append(test + ": " + why); noted.unlock() }
    defer { CopyAutoMerge.flakyRecorder = savedRecorder }
    func stages(_ seen: [MergeProgress.Update]) -> [String] { seen.compactMap { if case .test(.stage(_, _, let name)) = $0 { return name }; return nil } }
    testCommand("echo '▶ testFlaky'; if [ \"$AI_ILLUMINATI_TEST_ONLY\" = testFlaky ]; then [ \"$AI_ILLUMINATI_TEST_JOBS\" = 1 ] && echo '  testFlaky: 0.1 s'; exit $?; fi; exit 1", tests: ["testFlaky"])
    var seen: [MergeProgress.Update] = []
    let flakyJob = rerunJob(1, "flaky.txt")
    if case .merged = CopyAutoMerge.steps(flakyJob, report: { seen.append($0) }) {
        expect(file("flaky.txt") && flaky == ["testFlaky: passed on automatic rerun"] && stages(seen).contains(L("실패한 테스트 다시 실행", "Rerunning failed tests")),
               "a flaky failure passed on the rerun alone (jobs 1, only its name): merged, noted flaky, shown as a stage: \(flaky) \(seen)")
    } else { expect(false, "a flaky failure merges after the rerun") }
    testCommand("echo '▶ testReal'; exit 1", tests: ["testReal"])
    flaky = []; seen = []
    if case .held(let why) = CopyAutoMerge.steps(rerunJob(2, "real.txt"), report: { seen.append($0) }) {
        expect(why.contains("testReal") && !file("real.txt") && flaky.isEmpty && stages(seen).count == 1, "a real failure fails again: held, not merged, not noted flaky: \(why)")
    } else { expect(false, "a real failure stays held") }
    testCommand("echo 'compile error'; exit 1")
    flaky = []; seen = []
    if case .held = CopyAutoMerge.steps(rerunJob(3, "none.txt"), report: { seen.append($0) }) {
        expect(!file("none.txt") && flaky.isEmpty && stages(seen).isEmpty, "no test name in the output: no rerun, held as before")
    } else { expect(false, "a failure naming no test stays held") }
    // A sharded failure stops the other shards: shard 2 passed testDone and was stopped inside testOpen; testLast was never claimed. The failed
    // testFlaky passes alone, then the rest (not finished, not the failed one) run in one more run, named by the list in mode2.swift.
    let runs = NSTemporaryDirectory() + "rest-\(UUID().uuidString).log"
    defer { try? FileManager.default.removeItem(atPath: runs) }
    func shardedCommand(bad: String) -> String {
        "case \"$AI_ILLUMINATI_TEST_ONLY\" in testFlaky|testOpen,testLast) ;; *) echo '  shard 1:'; echo '▶ testFlaky'; echo '  shard 2 (its checks outside runTest as in shard 1):'; echo '▶ testDone'; echo '  testDone: 0.1 s'; echo '▶ testOpen'; echo 'FAIL: shard 1 (exit 1); alone: x'; exit 1;; esac; "
        + "echo \"$AI_ILLUMINATI_TEST_JOBS $AI_ILLUMINATI_TEST_ONLY\" >> \(runs); for n in $(echo \"$AI_ILLUMINATI_TEST_ONLY\" | tr , ' '); do echo \"▶ $n\"; [ \"$n\" = \(bad) ] && exit 1; echo \"  $n: 0.1 s\"; done; exit 0"
    }
    func runLog() -> [String] { ((try? String(contentsOfFile: runs, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    testCommand(shardedCommand(bad: "-"), tests: ["testDone", "testFlaky", "testOpen", "testLast"])
    flaky = []; seen = []
    if case .merged = CopyAutoMerge.steps(rerunJob(4, "rest-ok.txt"), report: { seen.append($0) }) {
        expect(file("rest-ok.txt") && flaky == ["testFlaky: passed on automatic rerun"] && runLog() == ["1 testFlaky", "1 testOpen,testLast"] && stages(seen).count == 2,
               "sharded failure, the failed test and the unfinished ones pass: merged after exactly one extra run of testOpen,testLast (not testDone, not the comment): \(runLog()) \(stages(seen))")
    } else { expect(false, "sharded failure whose rerun and remaining tests pass merges") }
    try? FileManager.default.removeItem(atPath: runs)
    testCommand(shardedCommand(bad: "testLast"), tests: ["testDone", "testFlaky", "testOpen", "testLast"])
    flaky = []; seen = []
    if case .held(let why) = CopyAutoMerge.steps(rerunJob(5, "rest-bad.txt"), report: { seen.append($0) }) {
        expect(!file("rest-bad.txt") && why.contains("testLast") && !why.contains("testOpen") && runLog() == ["1 testFlaky", "1 testOpen,testLast"],
               "a remaining test fails: held, the card names it, one extra run: \(why) \(runLog())")
    } else { expect(false, "a failing remaining test stays held") }
    try? FileManager.default.removeItem(atPath: runs)
    testCommand(shardedCommand(bad: "-"), tests: nil)
    flaky = []; seen = []
    if case .held(let why) = CopyAutoMerge.steps(rerunJob(6, "rest-nolist.txt"), report: { seen.append($0) }) {
        expect(!file("rest-nolist.txt") && runLog() == ["1 testFlaky"] && !why.isEmpty, "no test list: held, the remaining tests are not run: \(why) \(runLog())")
    } else { expect(false, "an unknown test list stays held") }
    let trace = CopyAutoMerge.TestTrace()
    for event in [CopyTestEvent.current("testA"), .line("testA: 1.0 s"), .current("testB"), .current("shard 1 testB"), .line("shard 1:"), .current("testC"), .line("testC: 1.0 s"),
                  .line("shard 2 (its checks outside runTest as in shard 1):"), .current("testD"), .line("FAIL: shard 1 (exit 1); alone: x")] { trace.feed(event) }
    expect(trace.failed == nil && trace.started == ["testA", "testB", "testC", "testD"] && trace.passed == ["testA", "testC"], "a sharded run with no open test in its failed shard is not parseable")
    print("PASS: copy auto merge (clean copy merged after its test and the coordinator told, failing test / dirty main / no test command / switch off keep the card, inbox and phone Merge, conflicts back to the same AI then merged, Undo as a revert, failed tests rerun alone: flaky merges and is noted, real failure held, tests the failure left unfinished run once more)")
    copyChainChecks()
    mergePlanReplay()
    mergeBatchChecks()
    batchCulpritChecks()
    closedBatchChecks()
}

// Serial copy orders (OpenRooms.continuation): B after A goes on in A's copy, tested and merged once after B; B failing lets
// A's copy merge alone; two orders after A, or one after several, each get a new copy as before.
private func copyChainChecks() {
    let r = RoomsFixture("rooms-chain")
    let estimate = MergePlan.estimate
    defer { r.done(); MergePlan.estimate = estimate }
    r.f.model.autoMergeCopies = true
    MergePlan.estimate = { _, _ in 1800 }   // 30 minutes each: an order after another ends too late to share its batch
    let main = r.f.root.path, tests = NSTemporaryDirectory() + "chain-tests-\(UUID().uuidString).log"
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    func ran() -> Int { ((try? String(contentsOfFile: tests, encoding: .utf8)) ?? "").split(separator: "\n").count }
    func commit(_ name: String, _ context: ToolContext, _ root: URL) -> String {
        try! "\(name)\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func merged(_ id: Int) -> String? { if case .autoMerged(let sha) = run(id)?.review { return sha }; return nil }
    let command = #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","echo x >> '"# + tests + #"'; test ! -e fail.txt"]}}}"#
    try! command.write(toFile: main + "/.ai-illuminati.json", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test command"]); _ = r.f.git(["push", "-q", "origin", "main"])
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Chain")
    let batch = UUID()   // one answer's orders: the dock lists an ended one while the others run
    func order(_ text: String, after: [Int] = []) { var ask = OpenRooms.Ask(); ask.text = text; ask.place = .copy; ask.after = after; try! r.rooms.order(ask, room: room, coordinator: r.f.room, batch: batch) }

    // A → B: B in A's copy, A waits in no line and says so, one test, one merge for both.
    var during: (merging: Bool, next: Int?, result: String) = (true, nil, "")
    r.orders[1] = { _, _, context, root in commit("a.txt", context, root) }
    r.orders[2] = { _, _, context, root in
        during = DispatchQueue.main.sync {
            let book = r.book, a = book.order(1)!
            let shown = OrderDockRows.ended(book.orders, rooms: [:]).first { $0.id == 1 }?.result ?? ""
            return (r.rooms.merging.contains(a.runs[0].root ?? ""), OrderDockRows.continuedBy(a, in: book.orders), shown)
        }
        return commit("b.txt", context, root)
    }
    order("Add a.txt and commit.")
    order("Add b.txt and commit.", after: [1])
    r.quiet(); r.wait(60) { merged(2) != nil && r.rooms.merging.isEmpty }
    expect(r.book.order(2)?.continues == 1 && run(2)?.root == run(1)?.root && run(2)?.branch == run(1)?.branch, "B went on in A's copy: \(String(describing: run(2)?.root))")
    expect(!during.merging && during.next == 2 && during.result.hasPrefix(OrderDockRows.continuing(2)), "while B works, A's copy is not in line and says B continues: \(during)")
    expect(r.prompts(2).first?.prompt.contains("holds order #1's commits") == true, "B is told it goes on from A's commits")
    expect(merged(1) != nil && merged(1) == merged(2) && file("a.txt") && file("b.txt") && ran() == 1, "one test, one merge for A and B: \(ran()) tests")
    r.quiet()

    // A → B, B fails: A's copy is merged alone after B's end.
    r.orders[3] = { _, _, context, root in commit("c.txt", context, root) }
    r.agentError = { id, _, _ in id == 4 ? "broke" : nil }
    order("Add c.txt and commit.")
    order("Add d.txt and commit.", after: [3])
    r.quiet(); r.wait(60) { merged(3) != nil && r.rooms.merging.isEmpty }
    r.agentError = nil
    expect(r.book.order(4)?.state == .failed && r.book.order(4)?.continues == 3 && run(4)?.root == run(3)?.root, "B failed in A's copy")
    expect(merged(3) != nil && file("c.txt") && !file("d.txt") && ran() == 2, "A merged alone after B failed: \(ran()) tests")
    r.quiet()

    // Two orders after A (one of them after several): as before, each in a new copy, each merged by itself.
    r.orders[5] = { _, _, context, root in commit("e.txt", context, root) }
    r.orders[6] = { _, _, context, root in commit("f.txt", context, root) }
    r.orders[7] = { _, _, context, root in commit("g.txt", context, root) }
    order("Add e.txt and commit.")
    order("Add f.txt and commit.", after: [5])
    order("Add g.txt and commit.", after: [5, 6])
    r.quiet(); r.wait(90) { [5, 6, 7].allSatisfy { merged($0) != nil } && r.rooms.merging.isEmpty }
    expect([6, 7].allSatisfy { r.book.order($0)?.continues == nil } && Set([5, 6, 7].compactMap { run($0)?.root }).count == 3, "two followers / several after: new copies")
    expect([5, 6, 7].allSatisfy { merged($0) != nil } && ["e.txt", "f.txt", "g.txt"].allSatisfy(file) && ran() == 5, "each merged by itself: \(ran()) tests")
    try? FileManager.default.removeItem(atPath: tests)
    print("PASS: copy chain (B after A in A's copy with one test and merge, A alone after B failed, two followers or several after as before)")
}

// The test-flow plan's worked example (MergePlan, 4b), minute by minute: A, B and C after B at the start, E and F after A 15
// minutes in. C goes on in B's copy, E joins batch 1 (+5 min), F goes on in A's copy; F runs long, so A→F moves to batch 2
// and batch 1 (B→C, E) is tested first: one full test per batch. The plan survives a restart, which fails a cut test.
private func mergePlanReplay() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), room = UUID(), lead = UUID()
    func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }
    let minutes: [Int: Double] = [1: 25, 2: 20, 3: 10, 4: 20, 5: 10]
    var book = OrderBook(project: "replay"), plan = MergePlan(), tests = 0
    func add(_ id: Int, _ m: Double, after: [Int] = []) {
        var o = RoomOrder(id: id, room: room, coordinator: lead, text: "#\(id)", slots: [.init()])
        o.place = .copy; o.after = after; o.at = at(m); o.state = after.isEmpty ? .running : .waiting
        book.orders.append(o)
    }
    func change(_ id: Int, _ edit: (inout RoomOrder) -> Void) { if let i = book.orders.firstIndex(where: { $0.id == id }) { edit(&book.orders[i]) } }
    // As CopyAutoMerge.advance: the plan again, chains whose last order ended are ready, a batch all ready closes for its test.
    func step(_ m: Double, ending: Int? = nil) {
        plan.sync(book, now: at(m), ending: ending) { o, _ in minutes[o.id]! * 60 }
        for b in plan.batches where b.state == .open { for chain in b.chains where book.order(chain.last!)?.state == .done { plan.ready(chain[0]) } }
        for b in plan.batches where plan.closable(b) { plan.close(b.id, branch: nil, now: at(m)); tests += 1 }
    }
    func end(_ id: Int, _ m: Double, then next: Int? = nil) {
        change(id) { $0.state = .done; $0.ended = at(m) }
        if let next { change(next) { $0.state = .running; $0.continues = id } }   // OpenRooms.continuation
        step(m, ending: id)
    }
    func shape() -> [String] { plan.batches.map { "\($0.id) \($0.state.rawValue) " + $0.chains.map(MergePlan.label).joined(separator: ",") } }
    add(1, 0); add(2, 0); add(3, 0, after: [2]); step(0)
    add(4, 15); add(5, 15, after: [1]); step(15)
    expect(shape() == ["1 open #1→#5,#2→#3,#4"], "15 min: everything in batch 1: \(shape())")
    end(2, 20, then: 3); end(1, 25, then: 5); end(3, 30); end(4, 35)
    step(40)
    expect(shape() == ["1 open #1→#5,#2→#3,#4"] && tests == 0, "40 min: F is 10 min late, still batch 1: \(shape())")
    step(42)
    expect(shape() == ["1 testing #2→#3,#4", "2 open #1→#5"] && tests == 1, "42 min: A→F moved to batch 2, batch 1 tested: \(shape())")
    end(5, 50)
    expect(shape() == ["1 testing #2→#3,#4", "2 testing #1→#5"] && tests == 2, "50 min: batch 2 tested, two full tests for five orders: \(shape())")
    let lines = [L("묶음1 새로 엶: #1", "batch 1 opened: #1"), L("#2 묶음1에 합류 (+0분)", "#2 joined batch 1 (+0 min)"),
                 L("#3 #2 사본에서 이어서 · 묶음1 (+5분)", "#3 goes on in #2's copy · batch 1 (+5 min)"),
                 L("#4 묶음1에 합류 (+5분)", "#4 joined batch 1 (+5 min)"), L("#5 #1 사본에서 이어서 · 묶음1 (+0분)", "#5 goes on in #1's copy · batch 1 (+0 min)"),
                 L("#1→#5 묶음2로 분리 · 묶음1이 12분 늦어져서 나머지 먼저 테스트", "#1→#5 moved to batch 2: batch 1 would end 12 min later, the rest is tested first"),
                 L("묶음1 닫힘 · 전체 테스트 1회: #2→#3, #4", "batch 1 closed · one full test: #2→#3, #4"),
                 L("묶음2 닫힘 · 전체 테스트 1회: #1→#5", "batch 2 closed · one full test: #1→#5")]
    expect(plan.revisions.map(\.text) == lines, "the plan's changes, one line each: \(plan.revisions.map(\.text))")
    expect(plan.revisions.map(\.time) == [0, 0, 0, 15, 15, 42, 42, 50].map(at), "each at its time: \(plan.revisions.map { $0.time.timeIntervalSince(t0) / 60 })")
    // Saved and read again (a restart): the same plan; the tests that were running were cut, so those batches failed.
    let folder = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("merge-plan-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    MergePlanStore(folder: folder).update { $0 = plan }
    let read = MergePlanStore(folder: folder)
    expect(read.plan == plan, "the plan survives a restart")
    read.update { $0.restarted(now: at(60)) }
    expect(read.plan.batches.map(\.state) == [.failed, .failed] && read.plan.revisions.count == lines.count + 2, "a cut test fails its batch: \(read.plan.revisions.suffix(2).map(\.text))")
    // A fifth copy never joins a full batch.
    var full = MergePlan(), many = OrderBook(project: "full")
    for id in 1...5 { var o = RoomOrder(id: id, room: room, coordinator: lead, text: "", slots: [.init()]); o.place = .copy; o.state = .running; o.at = t0; many.orders.append(o) }
    full.sync(many, now: t0) { _, _ in 600 }
    expect(full.batches.map { $0.chains.count } == [4, 1], "at most 4 copies a batch: \(full.batches.map(\.chains))")
    print("PASS: merge plan replay (parallel orders join batch 1, C and F go on in B's and A's copies, F late moves A→F to batch 2, one full test per batch, one line per change, saved across a restart, 4 copies a batch)")
}

// The merge plan with real copies (CopyAutoMerge.startBatch): A (held back), B, C after B, E and F after A. B→C and E finish
// and wait for A→F; once A runs late, A→F goes to batch 2 and batch 1 is merged into a temporary copy of main and tested
// once; each card keeps its own merge commit, which Undo takes back alone. Batch 2 (A→F, one copy) merges as before.
private func mergeBatchChecks() {
    let r = RoomsFixture("rooms-batch")
    let saved = (MergePlan.estimate, CopyAutoMerge.clock, CopyAutoMerge.watchGap)
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal(); r.done(); (MergePlan.estimate, CopyAutoMerge.clock, CopyAutoMerge.watchGap) = saved }
    r.f.model.autoMergeCopies = true
    let minutes: [Int: Double] = [1: 25, 2: 20, 3: 10, 4: 20, 5: 8]
    var late: TimeInterval = 0
    MergePlan.estimate = { o, _ in (minutes[o.id] ?? 20) * 60 }
    CopyAutoMerge.clock = { Date().addingTimeInterval(late) }
    CopyAutoMerge.watchGap = 0.2
    let main = r.f.root.path, tests = NSTemporaryDirectory() + "batch-tests-\(UUID().uuidString).log"
    defer { try? FileManager.default.removeItem(atPath: tests) }
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    func ran() -> Int { ((try? String(contentsOfFile: tests, encoding: .utf8)) ?? "").split(separator: "\n").count }
    func commit(_ name: String, _ context: ToolContext, _ root: URL) -> String {
        try! "\(name)\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func merged(_ id: Int) -> String? { if case .autoMerged(let sha) = run(id)?.review { return sha }; return nil }
    func plan() -> MergePlan { r.rooms.merges.plan(r.rooms.store(r.f.project.groupKey)).plan }
    func shape() -> [String] { plan().batches.map { "\($0.id) \($0.state.rawValue) " + $0.chains.map(MergePlan.label).joined(separator: ",") } }
    func inMain(_ sha: String?) -> Bool { sha.map { (try? ProjectProcess.git(["merge-base", "--is-ancestor", $0, "HEAD"], root: main)) != nil } ?? false }
    let command = #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","echo x >> '"# + tests + #"'; test ! -e fail.txt"]}}}"#
    try! command.write(toFile: main + "/.ai-illuminati.json", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test command"]); _ = r.f.git(["push", "-q", "origin", "main"])
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Batch")
    func order(_ text: String, after: [Int] = []) { var ask = OpenRooms.Ask(); ask.text = text; ask.place = .copy; ask.after = after; try! r.rooms.order(ask, room: room, coordinator: r.f.room) }
    r.orders[1] = { _, _, context, root in _ = gate.wait(timeout: .now() + 90); return commit("a.txt", context, root) }
    for (id, name) in [2: "b.txt", 3: "c.txt", 4: "e.txt", 5: "f.txt"] { r.orders[id] = { _, _, context, root in commit(name, context, root) } }
    order("A"); order("B"); order("C", after: [2]); order("E"); order("F", after: [1])
    r.wait(60) { r.ended(2, 3, 4) && plan().batches.first?.ready.count == 2 }
    coordinatorSpin(0.6) { false }
    expect(shape() == ["1 open #1→#5,#2→#3,#4"] && ran() == 0 && !file("b.txt") && r.book.order(3)?.continues == 2,
           "B→C and E wait in batch 1 for A→F: \(shape()), \(ran()) tests")
    late = 3600   // A now runs an hour past its estimate
    r.wait(90) { merged(3) != nil && merged(4) != nil && r.rooms.merging.isEmpty }
    expect(shape() == ["1 merged #2→#3,#4", "2 open #1→#5"] && ran() == 1 && ["b.txt", "c.txt", "e.txt"].allSatisfy(file) && !file("a.txt"),
           "A→F moved to batch 2; batch 1 tested once and merged: \(shape()), \(ran()) tests")
    expect(merged(3) != merged(4) && inMain(merged(3)) && inMain(merged(4)) && r.f.git(["rev-list", "--parents", "-n", "1", merged(4)!]).split(separator: " ").count == 3,
           "each card has its own merge commit in main")
    expect(plan().batches.first?.tempBranch?.hasPrefix("sub/batch1-") == true, "tested in a temporary copy: \(String(describing: plan().batches.first?.tempBranch))")
    gate.signal()
    r.wait(90) { merged(5) != nil && r.rooms.merging.isEmpty }
    expect(r.book.order(5)?.continues == 1 && shape() == ["1 merged #2→#3,#4", "2 merged #1→#5"] && ran() == 2 && file("a.txt") && file("f.txt"),
           "batch 2 (A→F in A's copy) merged as one copy: \(shape()), \(ran()) tests")
    let texts = plan().revisions.map(\.text)
    expect(texts.contains(L("#4 묶음1에 합류 (+0분)", "#4 joined batch 1 (+0 min)")) && texts.contains { $0.hasPrefix(L("#1→#5 묶음2로 분리", "#1→#5 moved to batch 2")) }
           && texts.contains(L("묶음1 닫힘 · 전체 테스트 1회: #2→#3, #4", "batch 1 closed · one full test: #2→#3, #4")) && texts.contains { $0.hasPrefix(L("묶음1 main에 들어감", "batch 1 landed in main")) }
           && texts.contains(L("묶음2 닫힘 · 전체 테스트 1회: #1→#5", "batch 2 closed · one full test: #1→#5")), "the plan's lines: \(texts)")
    // Undo on E's card takes back E alone.
    var undone: String? = "waiting"
    r.rooms.merges.undo(.order(coordinator: r.f.room, id: 4, run: run(4)!.id), merge: merged(4)!) { undone = $0 }
    r.wait { undone != "waiting" }
    expect(undone == nil && !file("e.txt") && ["a.txt", "b.txt", "c.txt", "f.txt"].allSatisfy(file), "Undo on one card reverts only its copy: \(String(describing: undone))")
    print("PASS: merge batches (B→C and E wait for A→F, A late moves A→F to batch 2, batch 1 merged in a temporary copy with one test, own merge commits and Undo per card, batch 2 as one copy)")
}

// The three kinds of "not merged" (CopyAutoMerge, CopyHold): a legacy string hold reads as the user's; a busy main folder is
// waited out (up to mainWait, then the user's); a failed test goes back to the same AI in the same copy fixLimit times, then
// the user decides; nothing new is recorded as already in main, never held; a merge in line when the app quit goes in line
// again at launch and is tested from the start; copy_retry runs the app's sequence again after the fix.
func testCopyAutoMergeKinds() {
    let r = RoomsFixture("rooms-automerge-kinds")
    let saved = (CopyAutoMerge.mainWait, CopyAutoMerge.lockGap, CopyAutoMerge.waitGap, CopyAutoMerge.fixLimit)
    defer { r.done(); (CopyAutoMerge.mainWait, CopyAutoMerge.lockGap, CopyAutoMerge.waitGap, CopyAutoMerge.fixLimit) = saved; r.f.model.autoMergeCopies = true }
    r.f.model.autoMergeCopies = true
    CopyAutoMerge.lockGap = 0.05; CopyAutoMerge.waitGap = 0.1
    let main = r.f.root.path, allow = NSTemporaryDirectory() + "kinds-allow-\(UUID().uuidString)"
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    func commit(_ name: String, _ text: String, _ context: ToolContext, _ root: URL) -> String {
        try! text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func merged(_ id: Int) -> String? { if case .autoMerged(let sha) = run(id)?.review { return sha }; return nil }

    // Records: a string from before the kinds is the user's; the new form round-trips; a kind not known is the user's.
    struct Saved: Codable { var held: CopyHold? }
    let legacy = try? JSONDecoder().decode(Saved.self, from: Data(#"{"held":"The test failed."}"#.utf8))
    let round = try? JSONDecoder().decode(Saved.self, from: JSONEncoder().encode(Saved(held: CopyHold(.fix, "x", attempts: 2))))
    let newer = try? JSONDecoder().decode(Saved.self, from: Data(#"{"held":{"kind":"Z","why":"later"}}"#.utf8))
    expect(legacy?.held == CopyHold(.user, "The test failed.") && round?.held == CopyHold(.fix, "x", attempts: 2) && newer?.held == CopyHold(.user, "later"),
           "legacy string hold decodes as the user's, the new form round-trips: \(String(describing: legacy)) \(String(describing: round)) \(String(describing: newer))")
    expect(CopyHold.kind("Another job is writing the main folder.") == .wait && CopyHold.kind("다른 작업이 main 폴더를 쓰고 있어요.") == .wait
           && CopyHold.kind("Main moved again while the copy was tested.") == .wait && CopyHold.kind("fatal: Unable to create '/x/.git/index.lock': File exists.") == .wait
           && CopyHold.kind("The test failed.\nAnother job is writing the main folder.") == .fix && CopyHold.kind("The copy has uncommitted changes.") == .fix
           && CopyHold.kind("The main work tree has uncommitted changes; commit them before merging.") == .fix
           && CopyHold.kind(CopyAutoMerge.notFullAuto) == .user && CopyHold.kind("The copy changed .ai-illuminati.json, so it was not tested automatically.") == .user
           && CopyHold.kind("The main folder stayed busy for 30 min, so the copy was not merged.") == .user && CopyHold.kind("something new") == .user,
           "kinds by reason (first line only; anything not known is the user's)")

    let gate = "test ! -e fail.txt || test -e '\(allow)'"
    try! #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","\#(gate)"]}}}"#.write(toFile: main + "/.ai-illuminati.json", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test command"]); _ = r.f.git(["push", "-q", "origin", "main"])

    // A: main busy while the copy merges. Held past mainWait: the user's, with its own reason; freed in time: merged.
    let copy = try! SubWork.create(r.f.project, split: "K1", n: 1)
    try! "k\n".write(toFile: copy.path + "/k.txt", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "k.txt"], at: URL(fileURLWithPath: copy.path)); _ = r.f.git(["commit", "-qm", "K"], at: URL(fileURLWithPath: copy.path))
    let job = CopyAutoMerge.Job(source: .part(SubRoomLink(room: r.f.room, split: "K1", n: 1)), project: r.f.project, tree: copy, owned: [], retried: false)
    let lock = WorkspaceBinding(roots: r.f.project.linkedRoots, level: .execute)
    let busy = try! ProjectWork.acquire(lock)
    CopyAutoMerge.mainWait = 0.6
    var seen: [MergeProgress.Update] = [], outcome: CopyAutoMerge.Outcome?
    DispatchQueue.global().async { let o = CopyAutoMerge.steps(job, report: { u in DispatchQueue.main.async { seen.append(u) } }); DispatchQueue.main.async { outcome = o } }
    r.wait(30) { outcome != nil }
    if case .held(let why) = outcome { expect(CopyHold.kind(why) == .user && why.contains(L("계속 바빠서", "stayed busy")) && !file("k.txt"), "busy past the cap: the user's: \(why)") }
    else { expect(false, "busy past the cap: held, not \(String(describing: outcome))") }
    expect(seen.contains(.waiting(L("main이 비면 합칠게요", "Will merge when main is free"))), "it said it waits for main, without a card")
    CopyAutoMerge.mainWait = 20; outcome = nil
    DispatchQueue.global().async { let o = CopyAutoMerge.steps(job); DispatchQueue.main.async { outcome = o } }
    coordinatorSpin(0.5) { false }
    ProjectWork.release(busy)
    r.wait(30) { outcome != nil }
    if case .merged = outcome { expect(file("k.txt"), "main freed while it waited: merged") } else { expect(false, "main freed: merged, not \(String(describing: outcome))") }

    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Kinds")
    func order(_ text: String) { var ask = OpenRooms.Ask(); ask.text = text; ask.place = .copy; try! r.rooms.order(ask, room: room, coordinator: r.f.room) }

    // Nothing new: recorded as already in main, no hold, no card.
    order("Look only; change nothing.")
    r.quiet(); r.wait(60) { run(1)?.review != nil && r.rooms.merging.isEmpty }
    expect(run(1)?.review == .alreadyInMain && run(1)?.held == nil && r.rooms.merges.waiting().allSatisfy { $0.room != r.f.room },
           "nothing to merge: already in main, not held: \(String(describing: run(1)))")

    // B: a failing test goes back to the same AI in the same copy (#3, #4; their AIs change nothing), then the user decides.
    r.orders[2] = { _, _, context, root in commit("fail.txt", "fail\n", context, root) }
    order("Add fail.txt and commit.")
    r.quiet(); r.wait(90) { run(4)?.held != nil && r.rooms.merging.isEmpty }
    expect(r.book.order(3)?.byApp == true && r.book.order(3)?.place == .of(2) && r.book.order(4)?.byApp == true && r.book.order(4)?.place == .of(3)
           && run(3)?.account == run(2)?.account && r.prompts(3).first?.prompt.contains(L("테스트가 실패했어요", "The test failed")) == true,
           "a failed test went back to the same AI twice: \(r.book.orders.map { "#\($0.id) \($0.place)" })")
    expect(run(4)?.held?.kind == .user && run(4)?.held?.attempts == 2 && r.book.order(5) == nil && merged(4) == nil && !file("fail.txt"),
           "after \(CopyAutoMerge.fixLimit) fixes the user decides: \(String(describing: run(4)?.held))")
    let waiting = r.rooms.merges.waiting().filter { $0.room == r.f.room }
    expect(waiting.count == 1, "only the user's hold is in the inbox: \(waiting.map(\.name))")
    r.wait { r.leadPrompts.contains { $0.contains("only the user decides") } && r.leadPrompts.contains { $0.contains("sent this copy back to the same AI as order #3") } }
    expect(r.leadPrompts.contains { $0.contains("only the user decides") } && r.leadPrompts.contains { $0.contains("sent this copy back to the same AI as order #3") },
           "the coordinator hears the send-back and that the user decides")

    // copy_retry after the fix (here: the gate allows it): every hold in that copy cleared, tested and merged by the app.
    FileManager.default.createFile(atPath: allow, contents: Data())
    defer { try? FileManager.default.removeItem(atPath: allow) }
    let store = r.rooms.store(r.f.project.groupKey)
    expect(r.rooms.merges.retry(store, 2) == nil, "copy_retry starts the app's sequence")
    expect(r.rooms.merges.retry(store, 2) != nil, "a second retry while it is in line is refused")
    r.wait(60) { merged(4) != nil && r.rooms.merging.isEmpty }
    expect(merged(4) != nil && merged(2) == merged(4) && file("fail.txt") && [2, 3, 4].allSatisfy { run($0)?.held == nil },
           "retried: merged, every run of the copy decided and no hold left: \(r.book.orders.map { String(describing: $0.runs.first?.held) })")
    expect(r.rooms.merges.retry(store, 2)?.contains(L("이미 정해졌어요", "decided already")) == true, "a decided copy is not retried")
    r.quiet()

    // Restart: a copy in line when the app quit (inLine) goes in line again at launch, tested from the start; news waits for it.
    r.f.model.autoMergeCopies = false
    r.orders[5] = { _, _, context, root in commit("five.txt", "five\n", context, root) }
    order("Add five.txt and commit.")
    r.quiet()
    let cut = run(5)!.id
    try! store.update { b in if let i = b.orders.firstIndex(where: { $0.id == 5 }) { b.orders[i].told = false; b.orders[i].runs[0].inLine = Date() } }
    expect(!r.rooms.ended(r.f.room).contains { $0.id == 5 }, "an order whose merge was in line is not news as plain done")
    r.f.model.autoMergeCopies = true
    r.rooms.recover()
    r.wait(60) { merged(5) != nil && r.rooms.merging.isEmpty }
    expect(merged(5) != nil && file("five.txt") && run(5)?.id == cut && run(5)?.restarted == true && run(5)?.inLine == nil,
           "in line again after the restart and merged: \(String(describing: run(5)))")
    r.wait { r.leadPrompts.contains { $0.contains("cut by an app restart and ran again") } }
    expect(r.leadPrompts.contains { $0.contains("cut by an app restart and ran again") }, "the coordinator hears it was cut and retried")
    print("PASS: copy auto merge kinds (legacy hold, busy main waited out or the user's after the cap, failed test back to its AI twice then the user, nothing new in main, copy_retry, restart back in line)")
}

// The inbox's copy cards (CopyAutoMerge.waiting): one per copy, only the user's (C) and not dismissed, hidden while an order works in
// the copy or the app has it in line; Remove from inbox keeps the copy and its hold; Retry is the app's tested sequence (the card
// stays locked with its stage, then goes), Merge without test is its own call; InboxWatch tells only what is in that list.
func testCopyInboxCards() {
    let r = RoomsFixture("rooms-inbox-cards")
    defer { r.done(); r.f.model.autoMergeCopies = true }
    r.f.model.autoMergeCopies = false   // the orders end without the app's sequence: the holds below are set by hand
    let main = r.f.root.path
    try! #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","true"]}}}"#.write(toFile: main + "/.ai-illuminati.json", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test command"]); _ = r.f.git(["push", "-q", "origin", "main"])
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    func commit(_ name: String, _ text: String, _ context: ToolContext, _ root: URL) -> String {
        try! text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func mine() -> [CopyWaiting] { r.rooms.merges.waiting().filter { $0.room == r.f.room } }
    func hold(_ id: Int, _ held: CopyHold?) { try! r.rooms.store(r.f.project.groupKey).update { b in if let i = b.orders.firstIndex(where: { $0.id == id }) { b.orders[i].runs[0].held = held } } }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Cards")
    func order(_ text: String, place: RoomOrder.Place = .copy) { var ask = OpenRooms.Ask(); ask.text = text; ask.place = place; try! r.rooms.order(ask, room: room, coordinator: r.f.room) }
    r.orders[1] = { _, _, context, root in commit("one.txt", "one\n", context, root) }
    order("Add one.txt and commit.")
    r.quiet()

    // A, B and a dismissed C are not in the inbox; C is, once.
    hold(1, CopyHold(.wait, "Another job is writing the main folder."))
    expect(mine().isEmpty, "a passing block (A) is no card")
    hold(1, CopyHold(.fix, "The test failed.", attempts: 1))
    expect(mine().isEmpty, "what an AI fixes (B) is no card")
    hold(1, CopyHold(.user, "The test failed."))
    expect(mine().count == 1 && mine()[0].why == "The test failed.", "C is a card: \(mine().map(\.name))")

    // One card per copy: a later order in the same copy replaces the earlier one's card.
    r.orders[2] = { _, _, context, root in commit("two.txt", "two\n", context, root) }
    order("Add two.txt in the same copy.", place: .of(1))
    r.quiet()
    hold(2, CopyHold(.user, "Second reason."))
    let cards = mine()
    expect(cards.count == 1 && cards[0].why == "Second reason." && cards[0].name.contains("#2"), "one card per copy, its latest state: \(cards.map { $0.name + ":" + $0.why })")

    // Hidden while an order works in the copy.
    let open = r.book.order(2)!.id
    try! r.rooms.store(r.f.project.groupKey).update { b in if let i = b.orders.firstIndex(where: { $0.id == open }) { b.orders[i].state = .running } }
    expect(mine().isEmpty, "an order still working in the copy hides its card")
    try! r.rooms.store(r.f.project.groupKey).update { b in if let i = b.orders.firstIndex(where: { $0.id == open }) { b.orders[i].state = .done } }

    // Remove from inbox: the card goes, the copy and its hold stay; a new hold shows again.
    let item = mine()[0]
    r.rooms.merges.dismiss(item)
    expect(mine().isEmpty && run(2)?.held?.dismissed == true && run(2)?.held?.kind == .user && FileManager.default.fileExists(atPath: run(2)?.root ?? ""),
           "dismissed: off the inbox, the copy and the hold kept: \(String(describing: run(2)?.held))")
    struct Saved: Codable { var held: CopyHold? }
    let back = try? JSONDecoder().decode(Saved.self, from: JSONEncoder().encode(Saved(held: run(2)?.held)))
    expect(back?.held?.dismissed == true, "the dismissal survives a save")
    hold(2, CopyHold(.user, "Again."))
    expect(mine().count == 1, "a new hold is a new card")

    // InboxWatch tells only what the list has: not the dismissed, not a copy the app works on.
    let ids = Set(RemoteChats.inbox(r.chat).compactMap { $0["id"] as? String })
    expect(ids.contains(mine()[0].id.uuidString), "the user's card reaches the notification list")
    r.rooms.merges.dismiss(mine()[0])
    expect(!Set(RemoteChats.inbox(r.chat).compactMap { $0["id"] as? String }).contains(item.id.uuidString), "a dismissed card is not in the notification list")

    // Retry (test & merge): locked with a stage at once, then gone when it merged; nothing is left held.
    hold(2, CopyHold(.user, "Again."))
    r.f.model.autoMergeCopies = true
    let card = mine()[0]
    expect(r.rooms.merges.retry(card: card) == nil, "Retry starts the app's sequence")
    let locked = mine().first
    expect(locked?.busy != nil, "the card is locked with a stage while the app works: \(String(describing: locked?.busy))")
    let lockedRow = RemoteChats.inbox(r.chat).first { $0["kind"] as? String == "copy" && $0["room"] as? String == r.f.room.uuidString }
    expect(lockedRow?["state"] as? String == "merging" && (lockedRow?["actions"] as? [Any])?.isEmpty == true, "the phone row says it merges and has no buttons")
    expect(r.rooms.merges.retry(card: card) != nil, "a second press is refused")
    r.wait(60) { r.rooms.merging.isEmpty && { if case .autoMerged = run(2)?.review { return true }; return false }() }
    expect(file("two.txt") && mine().isEmpty && [1, 2].allSatisfy { run($0)?.held == nil }, "retried: merged, the card is gone")
    expect(InboxDetails.shared.merged != nil, "and the panel says it merged")
    InboxDetails.shared.merged = nil
    print("PASS: inbox copy cards (A/B hidden, one per copy, hidden while working, dismiss keeps the copy, locked Retry then gone)")
}

// A failed batch finds the copy that broke it (CopyAutoMerge.batchSteps, test-flow plan 4c). Three parallel copies, one commits a
// broken marked.txt: (a) only its changed files match the failed test in tools/test_map.txt, so it is left out and the other two
// land after one more full test, while it keeps its card and goes back to its AI; (b) no file is in the map, so halves on main
// run only the failed test until it is found; (c) a flaky failure that passes on its rerun lands all three.
private func batchCulpritChecks() {
    let r = RoomsFixture("rooms-culprit")
    let saved = (MergePlan.estimate, CopyAutoMerge.flakyRecorder)
    defer { r.done(); (MergePlan.estimate, CopyAutoMerge.flakyRecorder) = saved }
    r.f.model.autoMergeCopies = true
    MergePlan.estimate = { _, _ in 600 }
    CopyAutoMerge.flakyRecorder = { _, _, _ in }
    let main = r.f.root.path, tests = NSTemporaryDirectory() + "culprit-tests-\(UUID().uuidString).log", flag = tests + ".flaky"
    defer { try? FileManager.default.removeItem(atPath: tests); try? FileManager.default.removeItem(atPath: flag) }
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    // Each test run: `full`, or the test AI_ILLUMINATI_TEST_ONLY named (the outer test run sets it too: only the fake's own name counts).
    func ran() -> [String] { ((try? String(contentsOfFile: tests, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    func commit(_ name: String, _ text: String, _ context: ToolContext, _ root: URL) -> String {
        try! text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func merged(_ id: Int) -> String? { if case .autoMerged(let sha) = run(id)?.review { return sha }; return nil }
    func inMain(_ sha: String?) -> Bool { sha.map { (try? ProjectProcess.git(["merge-base", "--is-ancestor", $0, "HEAD"], root: main)) != nil } ?? false }
    func lines() -> [String] { r.rooms.merges.plan(r.rooms.store(r.f.project.groupKey)).plan.revisions.map(\.text) }
    // `script`: the test (its runs go to `tests`); `map`: main's tools/test_map.txt; its only runTest is `test` (the full list).
    func setUp(_ script: String, map: String, test: String = "testBroken") {
        try? FileManager.default.createDirectory(atPath: main + "/tools/tests", withIntermediateDirectories: true)
        try! "runTest(\"\(test)\", \(test))\n".write(toFile: main + "/tools/tests/mode2.swift", atomically: true, encoding: .utf8)
        try! map.write(toFile: main + "/tools/test_map.txt", atomically: true, encoding: .utf8)
        let config: [String: Any] = ["version": 1, "commands": ["test": ["executable": "/bin/sh", "args": ["-c", "case \"$AI_ILLUMINATI_TEST_ONLY\" in \(test)) echo \(test);; *) echo full;; esac >> '\(tests)'; " + script]]]]
        try! JSONSerialization.data(withJSONObject: config).write(to: URL(fileURLWithPath: main + "/.ai-illuminati.json"))
        _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test setup"]); _ = r.f.git(["push", "-q", "origin", "main"])
        try? FileManager.default.removeItem(atPath: tests)
    }
    let broken = "echo '▶ testBroken'; grep -qs broken marked.txt && exit 1; echo '  testBroken: 0.1 s'; exit 0"
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Culprit")
    func order(_ text: String) { var ask = OpenRooms.Ask(); ask.text = text; ask.place = .copy; try! r.rooms.order(ask, room: room, coordinator: r.f.room) }
    // Three copies (ids first…first+2); the middle one (a) or the last one (b) breaks testBroken; the app's fix order after them fixes it.
    func batch(_ first: Int, bad: Int) {
        for id in first...first + 2 { r.orders[id] = { _, _, context, root in id == bad ? commit("marked.txt", "broken\n", context, root) : commit("f\(id).txt", "\(id)\n", context, root) } }
        r.orders[first + 3] = { _, _, context, root in commit("marked.txt", "fixed\n", context, root) }
        for id in first...first + 2 { order("Copy \(id)") }
    }

    // (a) The changed files name the culprit: one extra full test, the other two land with their own merge commits.
    setUp(broken, map: "f1.txt\ttestOther\nmarked.txt\ttestBroken\nf3.txt\ttestOther\n")
    batch(1, bad: 2)
    r.wait(90) { merged(1) != nil && merged(3) != nil && merged(4) != nil && r.rooms.merging.isEmpty }
    expect(inMain(merged(1)) && inMain(merged(3)) && merged(1) != merged(3) && file("f1.txt") && file("f3.txt"), "file match: #1 and #3 landed, each with its own merge commit")
    expect(run(2)?.held == nil && run(2)?.sentBack == true && run(2)?.fixCount == 1 && merged(2) == merged(4) && merged(2) != merged(1),
           "the culprit went back to its AI (its hold cleared as the fix went in line), and lands only with its fix: \(String(describing: run(2)?.held)) \(String(describing: run(2)?.review))")
    expect(r.book.order(4)?.byApp == true && r.book.order(4)?.place == .of(2) && run(4)?.account == run(2)?.account && run(4)?.tier == run(2)?.tier
           && r.prompts(4).first?.prompt.contains("testBroken") == true, "sent back to the same AI in its copy at its tier, with the test's name")
    expect(ran() == ["full", "testBroken", "full", "full"], "batch test, rerun, one full test without #2, then #2's fix alone: \(ran())")
    let a = [L("실패 testBroken · 재실행 중", "failed testBroken · rerunning"), L("testBroken 재실행도 실패 · 범인 찾는 중", "testBroken failed again · looking for the culprit"),
             L("범인 추정 #2 (변경 파일 일치)", "culprit guess #2 (changed files match)"), L("#2 빼고 merge · 전체 테스트 1회: #1, #3", "merging without #2 · one full test: #1, #3")]
    let after = lines().drop { $0 != a[0] }
    expect(Array(after.prefix(4)) == a && after.dropFirst(4).first?.hasPrefix(L("묶음1 #2 빼고 main에 들어감", "batch 1 landed in main without #2")) == true
           && after.contains(L("#2 카드로 남음 · 같은 AI에게 수정 주문 (testBroken)", "#2 keeps its card · sent back to its AI (testBroken)")), "the plan's lines for (a): \(lines())")
    r.quiet()

    // (b) No changed file is in the map (all match): halves on main find it, the half not run is inferred: 2 runs of the failed test.
    setUp(broken, map: "# nothing listed\n")
    batch(5, bad: 7)
    r.wait(90) { merged(5) != nil && merged(6) != nil && merged(8) != nil && r.rooms.merging.isEmpty }
    expect(inMain(merged(5)) && inMain(merged(6)) && run(7)?.sentBack == true && run(7)?.held == nil && merged(7) == merged(8) && r.book.order(8)?.place == .of(7),
           "split: #5 and #6 landed, #7 keeps its card and was sent back")
    expect(ran() == ["full", "testBroken", "testBroken", "testBroken", "full", "full"], "batch test, rerun, two halves (failed test only), one full test, the fix: \(ran())")
    let b = lines().drop { $0 != L("범인 추정 #2 (변경 파일 일치)", "culprit guess #2 (changed files match)") }
    expect(b.contains(L("변경 파일 일치 3개: #5, #6, #7 · 나눠서 테스트", "changed files match 3: #5, #6, #7 · splitting"))
           && b.contains(L("#5만 넣고 testBroken 통과", "testBroken passed with only #5")) && b.contains(L("#6만 넣고 testBroken 통과", "testBroken passed with only #6"))
           && b.contains(L("범인 #7 (나눠서 2회 실행)", "culprit #7 (split, 2 runs)")) && b.contains { $0.hasPrefix(L("묶음2 #7 빼고 main에 들어감", "batch 2 landed in main without #7")) },
           "the plan's lines for (b): \(Array(b))")
    r.quiet()

    // (c) Flaky: the batch's test fails once, its rerun passes, all three land as one batch.
    setUp("echo '▶ testFlaky'; if [ \"$AI_ILLUMINATI_TEST_ONLY\" != testFlaky ] && [ ! -e '\(flag)' ]; then touch '\(flag)'; exit 1; fi; echo '  testFlaky: 0.1 s'; exit 0", map: "# nothing listed\n", test: "testFlaky")
    for id in 9...11 { r.orders[id] = { _, _, context, root in commit("f\(id).txt", "\(id)\n", context, root) } }
    for id in 9...11 { order("Copy \(id)") }
    r.wait(90) { [9, 10, 11].allSatisfy { merged($0) != nil } && r.rooms.merging.isEmpty }
    expect([9, 10, 11].allSatisfy { inMain(merged($0)) && file("f\($0).txt") } && ran() == ["full", "testFlaky"] && r.book.orders.count == 11,
           "flaky: rerun passed, all three landed, no hunt and no send-back: \(ran())")
    expect(lines().suffix(3) == [L("실패 testFlaky · 재실행 중", "failed testFlaky · rerunning"), L("testFlaky 재실행 통과 · flaky로 기록", "testFlaky passed on rerun · noted flaky")]
           + [lines().last ?? ""] && lines().last?.hasPrefix(L("묶음3 main에 들어감", "batch 3 landed in main")) == true, "the plan's lines for (c): \(lines().suffix(4))")
    print("PASS: batch culprit (file match leaves only the broken copy out after one more full test, split finds it with two failed-test runs, the culprit keeps its card and goes back to its AI, a flaky failure lands everything)")
}

// Rule 4 of the test-flow plan: an order after X whose batch is already being tested cannot go on in X's copy. (a) Default: it
// waits until that batch landed, then starts from a new copy of the latest main, which has X. (b) Urgent: it starts at once
// on a copy of the batch's temporary copy and lands after the batch. (c) Urgent, and the batch fails: its card stays, nothing lands.
private func closedBatchChecks() {
    let r = RoomsFixture("rooms-closed")
    let saved = (MergePlan.estimate, CopyAutoMerge.clock)
    defer { r.done(); (MergePlan.estimate, CopyAutoMerge.clock) = saved }
    r.f.model.autoMergeCopies = true
    MergePlan.estimate = { _, _ in 600 }
    let main = r.f.root.path, hold = NSTemporaryDirectory() + "closed-hold-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: hold) }
    func file(_ name: String) -> Bool { FileManager.default.fileExists(atPath: main + "/" + name) }
    func commit(_ name: String, _ context: ToolContext, _ root: URL) -> String {
        try! "\(name)\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return coordinatorText(GitLink.shared.call("git_commit", ["paths": [name], "message": name], context: context))
    }
    func run(_ id: Int) -> RoomOrder.Run? { r.book.order(id)?.runs.first }
    func merged(_ id: Int) -> String? { if case .autoMerged(let sha) = run(id)?.review { return sha }; return nil }
    func plan() -> MergePlan { r.rooms.merges.plan(r.rooms.store(r.f.project.groupKey)).plan }
    func lines() -> [String] { plan().revisions.map(\.text) }
    // The batch's full test blocks while `hold` exists, so the test can order while it is being tested.
    let command = #"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","while [ -e '"# + hold + #"' ]; do sleep 0.1; done; test ! -e fail.txt"]}}}"#
    try! command.write(toFile: main + "/.ai-illuminati.json", atomically: true, encoding: .utf8)
    _ = r.f.git(["add", "-A"]); _ = r.f.git(["commit", "-qm", "Test command"]); _ = r.f.git(["push", "-q", "origin", "main"])
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Closed")
    func order(_ text: String, after: [Int] = [], urgent: Bool = false) {
        var ask = OpenRooms.Ask(); ask.text = text; ask.place = .copy; ask.after = after; ask.urgent = urgent
        try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    }
    // Two parallel copies of the batch `n`, held in their test; `n`'s orders are x and x + 1 (the fix of the second: fail.txt).
    var sees: [Int: [String]] = [:]
    @discardableResult func twoInTest(_ x: Int, breaking: Bool = false) -> Int? {
        FileManager.default.createFile(atPath: hold, contents: Data())
        r.orders[x] = { _, _, context, root in commit("f\(x).txt", context, root) }
        r.orders[x + 1] = { _, _, context, root in commit(breaking ? "fail.txt" : "f\(x + 1).txt", context, root) }
        order("Copy \(x)"); order("Copy \(x + 1)")
        r.wait(60) { plan().batches.last?.state == .testing }
        return plan().batches.last?.id
    }
    func follower(_ y: Int, _ x: Int) {
        r.orders[y] = { _, _, context, root in
            sees[y] = ["f\(x).txt", "f\(x + 1).txt"].filter { FileManager.default.fileExists(atPath: root.path + "/" + $0) }
            return commit("g\(y).txt", context, root)
        }
    }

    // (a) Default: waits for the batch, then a new copy of the latest main that has X.
    twoInTest(1); follower(3, 1)
    order("After 1", after: [1])
    coordinatorSpin(1.0) { false }
    expect(r.book.order(3)?.state == .waiting && r.book.order(3)?.continues == nil && sees[3] == nil, "closed batch: #3 waits while #1's batch is tested: \(String(describing: r.book.order(3)?.state))")
    try? FileManager.default.removeItem(atPath: hold)
    r.wait(90) { merged(3) != nil && merged(1) != nil && r.rooms.merging.isEmpty }
    expect(sees[3]?.contains("f1.txt") == true && run(3)?.root != run(1)?.root && file("f1.txt") && file("g3.txt"), "then a new copy of main that has #1: \(String(describing: sees[3]))")
    expect(lines().contains(L("#3: #1 묶음이 닫혀 merge 후 새 사본에서 시작", "#3: #1's batch is closed; starts from a new copy after it merges")), "the plan's line: \(lines())")
    r.quiet()

    // (b) Urgent: starts at once on the batch's temporary copy (X's work is in it, main has none of it yet), lands after the batch.
    let second = twoInTest(4); follower(6, 4)
    order("Urgent after 4", after: [4], urgent: true)
    r.wait(60) { r.book.order(6)?.state.ended == true }
    expect(sees[6]?.contains("f4.txt") == true && !file("f4.txt") && r.book.order(6)?.urgentOn == second && merged(6) == nil,
           "urgent: #6 ran at once on the temporary copy with #4's work, while main lacks it: \(String(describing: sees[6])) \(String(describing: r.book.order(6)?.state)) \(String(describing: run(6)?.error))")
    expect(lines().contains { $0.hasPrefix(L("#6: 급함", "#6: urgent")) } && run(6)?.held == nil, "urgent line in the plan, and #6 waits for the batch: \(lines().suffix(3))")
    try? FileManager.default.removeItem(atPath: hold)
    r.wait(90) { merged(6) != nil && merged(4) != nil && r.rooms.merging.isEmpty }
    expect(file("f4.txt") && file("f5.txt") && file("g6.txt") && run(6)?.held == nil, "the batch landed whole, then urgent #6 landed too")
    r.quiet()

    // (c) Urgent, and the batch fails: #9's card stays with a clear reason, nothing of the batch or #9 lands.
    let third = twoInTest(7, breaking: true); follower(9, 7)
    order("Urgent after 7", after: [7], urgent: true)
    r.wait(60) { r.book.order(9)?.state.ended == true }
    try? FileManager.default.removeItem(atPath: hold)
    r.wait(90) { plan().batch(third ?? 0)?.state == .failed && run(9)?.held != nil && r.rooms.merging.isEmpty }
    expect(sees[9]?.contains("f7.txt") == true && merged(9) == nil && merged(7) == nil && !file("g9.txt") && !file("f7.txt") && !file("fail.txt"),
           "batch failed: nothing landed, #9 not merged")
    expect(run(9)?.held?.why.contains(MergePlan.name(third ?? 0)) == true && run(9)?.held?.kind == .user && lines().contains { $0.hasPrefix(L("#9 급한 주문", "#9 urgent")) }, "#9's card stays with the reason: \(String(describing: run(9)?.held))")
    print("PASS: closed batch (after X in a tested batch waits then starts from a new copy of main, urgent starts at once on the temporary copy and lands after the batch, urgent with a failed batch keeps its card)")
}

// Rounds, a word during work, stopping, a failed one before, and a named AI without usage.
private func orderTierChecks() {
    let saved = OrderTierTable.current, refusals = UserDefaults.app.object(forKey: OrderModelAccess.key)
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)
    defer { OrderTierTable.current = saved; UserDefaults.app.set(refusals, forKey: OrderModelAccess.key) }
    var table = OrderTierTable()
    let claude = Account(id: "t-claude", provider: .claude, name: "Claude")
    let codex = Account(id: "t-gpt", provider: .codex, name: "ChatGPT")
    let gemini = Account(id: "t-gem", provider: .gemini, name: "Gemini")
    expect(OrderTier.allCases.map { table[.claude, $0] } == [OrderChoice("haiku", "low"), OrderChoice("sonnet", "medium"), OrderChoice("opus", "medium"), OrderChoice("opus", "high")]
        && OrderTier.allCases.map { table[.codex, $0] } == [OrderChoice("gpt-6-luna", "low"), OrderChoice("gpt-6.2-sol", "medium"), OrderChoice("gpt-6.3-astra", "medium"), OrderChoice("gpt-6.3-astra", "high")]
        && OrderTier.allCases.map { table[.gemini, $0] } == ["gemini-helium-low", "gemini-helium-high", "gemini-4-neon-high", "gemini-4-neon-xhigh"].map { OrderChoice($0) }, "new tier defaults")
    let codexList = ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna"]
    let geminiList = ["gemini-4-carbon-high", "gemini-4-carbon-low", "gemini-4-neon-high", "gemini-4-neon-medium", "gemini-4-neon-xhigh",
                      "gemini-helium-high", "gemini-helium-low", "gemini-helium-medium", "gemini-helium-xhigh"]
    expect(OrderTier.allCases.map { table.resolve($0, account: codex, model: nil, effort: nil, listed: codexList) } == OrderTier.allCases.map { table[.codex, $0] }
        && OrderTier.allCases.map { table.resolve($0, account: gemini, model: nil, effort: nil, listed: geminiList) } == OrderTier.allCases.map { table[.gemini, $0] }
        && OrderTier.allCases.map { table.resolve($0, account: claude, model: nil, effort: nil, listed: []) } == OrderTier.allCases.map { table[.claude, $0] },
        "each tier resolves to its default from the catalogs")
    expect(table.resolve(.normal, account: codex, model: nil, effort: nil, listed: ["gpt-6-luna", "gpt-6.1-sol"]) == OrderChoice("gpt-6.1-sol", "medium"), "another Sol")
    expect(table.resolve(.hard, account: codex, model: nil, effort: nil, listed: ["gpt-6.2-sol", "gpt-6-luna"]) == OrderChoice("gpt-6.2-sol", "medium")
        && table.resolve(.highest, account: codex, model: nil, effort: nil, listed: ["gpt-6.2-sol", "gpt-6-luna"]) == nil, "T3 falls to Sol, T4 only Astra")
    expect(table.resolve(.highest, account: claude, model: nil, effort: nil, listed: ["fable", "opus", "sonnet"]) == OrderChoice("opus", "high")
        && table.resolve(.highest, account: claude, model: nil, effort: nil, listed: ["fable", "sonnet"]) == nil
        && table.resolve(.hard, account: claude, model: nil, effort: nil, listed: ["fable", "sonnet"]) == nil, "never Fable on its own")
    expect(table.resolve(.normal, account: gemini, model: nil, effort: nil, listed: ["gemini-4-carbon-high", "gemini-helium-medium"]) == OrderChoice("gemini-helium-medium"), "T2 Gemini stays Helium")
    expect(table.resolve(.hard, account: claude, model: nil, effort: nil, listed: ["haiku"]) == nil, "risky work held")
    expect(table.resolve(.hard, account: gemini, model: nil, effort: nil, listed: []) == OrderChoice("gemini-4-neon-high"), "no duplicate thinking flag")
    expect(table.resolve(.hard, account: claude, model: "sonnet", effort: "medium", listed: []) == OrderChoice("sonnet", "medium"), "explicit wins")
    expect(OrderTier.floor(.push) == .light && OrderTier.floor(.ship) == .light && OrderTier.floor(.merge) == .normal && OrderTier.floor(.review) == .normal
        && OrderTier.floor(.risk) == .highest && OrderTier.floor(nil) == .light && OrderTier.suggested() == .normal && OrderTier.suggested(.push) == .light, "kind floors, T2 default")
    expect(["permission denied", "429", "network error", "사용량 부족", "cancelled", "connection reset"].allSatisfy { !OrderTier.qualityFailure($0) }, "no environment escalation")
    let credits = "Model fable · Fable 5.1 requires usage credits. Switch to another model, or manage usage credits."
    let plan = "403: This model is not available on your current plan"
    expect([credits, "This model needs usage credits", "claude-fable-5-1 requires usage credits", plan,
            "model-not-available-on-this-plan", "Your plan does not support this model", "Opus is unavailable for your plan"]
        .allSatisfy { OrderTier.modelUnavailable($0) && !OrderTier.qualityFailure($0) }, "model errors never raise the tier")
    expect(["usage limit", "insufficient credits", "permission denied", "service unavailable", "Web search is unavailable on your plan",
            "Model fable · Web search requires usage credits", "failed assertion"]
        .allSatisfy { !OrderTier.modelUnavailable($0) }, "account limits and unrelated failures do not block a model")
    var source = RoomOrder(id: 1, room: UUID(), coordinator: UUID(), text: "", slots: []); source.tier = .highest
    expect(OrderTier.floor(.review, source: source) == .hard, "a review of T4 work stays at T3")
    source.tier = .light
    expect(OrderTier.floor(.review, source: source) == .normal, "a review is at least T2")
    expect(OrderTierTable.usageCap(left: 30) == nil && OrderTierTable.usageCap(left: 29)! == (.hard, "medium") && OrderTierTable.usageCap(left: 14)! == (.normal, nil), "usage caps")
    expect(OrderTierTable.raised(OrderChoice("opus", "medium"), account: claude, listed: []) == OrderChoice("opus", "high")
        && OrderTierTable.raised(OrderChoice("opus", "high"), account: claude, listed: []) == nil
        && OrderTierTable.raised(OrderChoice("gemini-helium-low"), account: gemini, listed: geminiList) == OrderChoice("gemini-helium-medium")
        && OrderTierTable.raised(OrderChoice("gemini-helium-high"), account: gemini, listed: geminiList) == nil, "a retry thinks more, up to high")
    let time = Date(timeIntervalSince1970: 10_000)
    OrderModelAccess.remember("fable", account: claude.id, now: time)
    expect(OrderModelAccess.refused(claude.id, now: time.addingTimeInterval(5 * 3600)) == ["fable"]
        && OrderModelAccess.refused("another-claude", now: time).isEmpty
        && OrderModelAccess.refused(claude.id, now: time.addingTimeInterval(6 * 3600)).isEmpty, "six hours, only this account")
    expect(OrderTierTable.lower(than: "gpt-6.3-astra", effort: "high", account: codex,
        listed: ["gpt-6-luna", "gpt-6.1-terra"], refused: []) == OrderChoice("gpt-6.1-terra", "high"), "next lower family")
    expect(OrderTierTable.lower(than: "gpt-6.3-astra", effort: "ultra", account: codex, listed: codexList, refused: []) == OrderChoice("gpt-6.2-sol", "high")
        && OrderTierTable.lower(than: "fable", effort: "max", account: claude, listed: [], refused: []) == OrderChoice("opus", "high"), "Astra falls to Sol, fallback thinking at most high")
    expect(OrderTierTable.lower(than: "gemini-4-neon-xhigh", effort: nil, account: gemini,
        listed: ["gemini-4-neon-high", "gemini-4-carbon-low", "gemini-4-carbon-high"], refused: []) == OrderChoice("gemini-4-carbon-high"), "closest thinking in lower family")
    let legacy = RoomOrder(id: 1, room: UUID(), coordinator: UUID(), text: "push", slots: [])
    expect((try! JSONDecoder().decode(RoomOrder.self, from: JSONEncoder().encode(legacy))).tier == nil, "no migration of older orders")
    table[.claude, .light] = OrderChoice("sonnet", "low"); OrderTierTable.current = table
    expect(OrderTierTable.current == table, "settings saved")
    var old = OrderTierTable(); old.version = nil
    old[.claude, .light] = OrderChoice("sonnet", "low"); old[.claude, .hard] = OrderChoice("opus", "high"); old[.claude, .highest] = OrderChoice("fable", "max")
    old[.codex, .normal] = OrderChoice("gpt-6.1-terra", "medium"); old[.gemini, .light] = OrderChoice("gemini-4-carbon-low")
    OrderTierTable.current = old
    let migrated = OrderTierTable.current
    expect(migrated[.claude, .light] == OrderChoice("sonnet", "low") && migrated[.claude, .hard] == OrderChoice("opus", "medium") && migrated[.claude, .highest] == OrderChoice("opus", "high")
        && migrated[.codex, .normal] == OrderChoice("gpt-6.2-sol", "medium") && migrated[.gemini, .light] == OrderChoice("gemini-helium-low") && migrated.overrides.count == 1,
        "old saved defaults give way to the new ones, own picks stay")
    var chosen = OrderTierTable(); chosen[.claude, .hard] = OrderChoice("opus", "high"); OrderTierTable.current = chosen
    expect(OrderTierTable.current[.claude, .hard] == OrderChoice("opus", "high"), "a pick saved after the change stays")
    OrderTierTable.current = OrderTierTable()
    let r = RoomsFixture("rooms-tiers")
    defer { r.done() }
    let lead = r.f.room, room = try! r.rooms.openRoom(coordinator: lead, title: "Tiers")
    r.agentError = { id, _, prompt in
        if id == 1 && !prompt.contains("[Retry once]") { return "failed assertion" }
        if id == 3 { return "permission denied" }
        if id == 4 { return "failed assertion" }
        return nil
    }
    let ask = OpenRooms.Ask(tier: .light, to: ["Lead"], text: "List paths")
    try! r.rooms.order(ask, room: room, coordinator: lead)
    var then = OpenRooms.Ask(tier: .light, to: ["Reviewer"], text: "ship", after: [1])
    try! r.rooms.order(then, room: room, coordinator: lead)
    expect(r.book.order(2)?.tier == .light && r.book.order(2)?.minimum == .light, "the word ship raises nothing")
    expect(RemoteChats.sendInRoom(r.chat, coordinator: lead, room: room, body: ["changeTier": 2, "tier": "T4"]) == nil, "phone changes waiting order")
    r.quiet()
    let first = r.book.order(1)?.runs.first
    expect(r.prompts(1).count == 2 && r.book.order(1)?.tier == .light && first?.model == "haiku" && first?.effort == "medium",
        "one retry with more thinking at the same tier: \(String(describing: first))")
    expect(r.prompts(2).count == 1 && r.book.order(2)?.tier == .highest, "dependent starts once after retry")
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    expect(r.prompts(3).count == 1 && r.book.order(3)?.state == .failed, "permission error stays put")
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    expect(r.prompts(4).count == 2 && r.book.order(4)?.state == .failed, "no second retry")
    var work = ask; work.tier = .hard; work.tierReason = "Design across modules"
    try! r.rooms.order(work, room: room, coordinator: lead); r.quiet()
    r.orders[6] = { _, _, _, _ in "Verified defect\n[REJECT #5]" }
    then.kind = .review; then.sourceOrder = 5; then.text = "Check result"; then.after = [5]
    try! r.rooms.order(then, room: room, coordinator: lead); r.quiet()
    expect(r.book.order(6)?.tier == .hard, "a review of T3 work is T3")
    expect(r.book.order(6)?.state == .failed && r.book.order(7)?.sourceOrder == 5 && r.book.order(7)?.tier == .hard && r.prompts(7).count == 1,
        "review rejection creates one linked correction at the same tier")
    let phone = RemoteChats.openRoom(r.chat, coordinator: lead, room: "R1")?["posts"] as? [[String: Any]]
    expect(phone?.contains { ($0["tierLabel"] as? String)?.hasPrefix("T3 · opus · medium") == true } == true, "phone shows resolved order")
    expect(r.book.order(5)?.tierDetails.contains("Design across modules") == true, "the card shows the tier reason")
    table.enabled = false; OrderTierTable.current = table
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    expect(r.book.order(8)?.tier == nil && r.book.order(8)?.runs.first?.model == nil, "disabled orders keep old defaults")
    OrderTierTable.current = OrderTierTable()
    r.f.model.autoMergeCopies = false
    defer { r.f.model.autoMergeCopies = true }
    work.place = .copy
    try! r.rooms.order(work, room: room, coordinator: lead); r.quiet()
    if let copy = r.book.order(9)?.runs.first {
        let ref = DiffTarget.Order(coordinator: lead, id: 9, run: copy.id)
        expect(try! r.rooms.correctCopy(ref, feedback: "Fix contrast"), "copy rejection")
        r.quiet()
        expect(r.book.order(10)?.tier == .hard && r.book.order(10)?.runs.first?.root == copy.root, "same copy at the same tier")
        expect(!(try! r.rooms.correctCopy(ref, feedback: "Twice")), "no duplicate correction")
    } else { expect(false, "copy did not start") }
    r.agentError = { id, account, _ in id == 11 && account.id == "co-lead" ? "usage limit" : nil }
    let automatic = OpenRooms.Ask(tier: .normal, text: "Research")
    try! r.rooms.order(automatic, room: room, coordinator: lead); r.quiet()
    let picked = r.book.order(11)?.runs.first
    expect(picked?.account == "co-reviewer" && picked?.tier == .normal && picked?.model == "gpt-6.2-sol", "usage fallback keeps tier and remaps model")
    r.agentError = { [unowned r] id, _, _ in
        if id == 12 && r.prompts(id).count == 1 { return "unknown model" }
        return id == 13 ? "failed assertion" : nil
    }
    var highest = ask; highest.tier = .highest; highest.tierReason = "The user asked for T4"
    try! r.rooms.order(highest, room: room, coordinator: lead); r.quiet()
    expect(r.book.order(12)?.tier == .highest && r.book.order(12)?.runs.first?.model == "sonnet" && r.book.order(12)?.runs.first?.effort == "high",
        "refused Opus stays at T4 with Sonnet high, never Fable: \(String(describing: r.book.order(12)?.runs.first))")
    try! r.rooms.order(highest, room: room, coordinator: lead); r.quiet()
    expect(r.prompts(13).count == 1 && r.book.order(13)?.state == .failed, "T4 stops after a quality failure")
    expect(r.book.order(13)?.runs.first?.model == "sonnet", "skip a previously refused model")

    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)
    let fresh = try! r.rooms.openRoom(coordinator: lead, title: "Plan")
    r.agentError = { [unowned r] id, _, _ in
        let attempt = r.prompts(id).count
        if id == 14 && attempt == 1 { return credits }
        if id == 16 { return attempt == 1 ? plan : attempt == 2 ? "failed assertion" : nil }
        if id == 17 { return plan }
        if id == 18 { return attempt == 1 ? "failed assertion" : attempt == 2 ? credits : nil }
        return nil
    }
    let auto = OpenRooms.Ask(tier: .highest, tierReason: "T3 failed twice", text: "Investigate")
    try! r.rooms.order(auto, room: fresh, coordinator: lead); r.quiet()
    let fallback = r.book.order(14)!, run = fallback.runs.first!
    expect(r.prompts(14).map(\.account) == ["co-lead", "co-lead"] && fallback.state == .done
        && run.tier == .highest && run.model == "sonnet" && run.effort == "high" && run.retried != true
        && run.modelRetried == true && fallback.tierLabel?.contains(L("opus 사용 불가 → sonnet", "opus unavailable → sonnet")) == true,
        "credits retry on the same auto-picked account, T4 and high, visible on the card: \(run)")
    try! r.rooms.order(highest, room: room, coordinator: lead); r.quiet()
    let skip = r.book.order(15)?.runs.first
    expect(r.prompts(15).count == 1 && skip?.model == "sonnet" && skip?.effort == "high"
        && skip?.unavailableModel == "opus" && skip?.modelRetried != true, "skip directly in another room")

    var normal = ask; normal.tier = .normal
    try! r.rooms.order(normal, room: room, coordinator: lead); r.quiet()
    let later = r.book.order(16)?.runs.first
    expect(r.prompts(16).count == 3 && later?.tier == .normal && later?.model == "haiku" && later?.effort == "high"
        && later?.modelRetried == true && later?.retried == true && later?.state == .done,
        "one more-thinking retry after substitution, same tier: \(r.prompts(16).map(\.account)), \(String(describing: later))")
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)
    var hide = ask; hide.tier = .hard; hide.tierReason = "Cause unknown"; hide.text = "Hide legacy rows. Do not delete data."
    try! r.rooms.order(hide, room: room, coordinator: lead); r.quiet()
    let refused = r.book.order(17)?.runs.first
    expect(r.prompts(17).count == 2 && refused?.tier == .hard && refused?.model == "sonnet"
        && refused?.effort == "medium" && refused?.retried != true && refused?.state == .failed
        && OrderModelAccess.refused("co-lead") == ["opus", "sonnet"], "second refusal stops: \(r.prompts(17).count), \(String(describing: refused))")
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)
    try! r.rooms.order(hide, room: room, coordinator: lead); r.quiet()
    let upgraded = r.book.order(18)?.runs.first
    expect(r.prompts(18).count == 3 && upgraded?.tier == .hard && upgraded?.model == "sonnet"
        && upgraded?.effort == "high" && upgraded?.state == .done && upgraded?.retried == true && upgraded?.modelRetried == true,
        "credits after the more-thinking retry substitute Sonnet at the same tier: \(String(describing: upgraded))")
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)

    // Words never raise a tier; only kind and an explicit tier (T3/T4 with a reason) do.
    r.agentError = { _, _, _ in nil }
    let words = OpenRooms.Ask(to: ["Lead"], text: "Fix testCopyAutoMerge after the auto-merge: data loss risk. Review, merge and push later.")
    let plain = try! r.rooms.order(words, room: room, coordinator: lead)
    expect(plain.tier == .normal && plain.minimum == .light, "no keyword tier bump, T2 default: \(String(describing: plain.tier))")
    let push = try! r.rooms.order(OpenRooms.Ask(kind: .push, to: ["Lead"], text: "git push main"), room: room, coordinator: lead)
    expect(push.tier == .light, "a plain push is T1")
    let bare = try! r.rooms.order(OpenRooms.Ask(tier: .highest, to: ["Lead"], text: "Look again"), room: room, coordinator: lead)
    expect(bare.tier == .normal && bare.tierReason?.contains("T4") == true, "T4 without tier_reason runs as T2")
    let mine = try! r.rooms.order(OpenRooms.Ask(tier: .highest, to: ["Lead"], text: "Look again"), room: room, coordinator: lead, byUser: true)
    expect(mine.tier == .highest, "the user's own T4 needs no reason")
    let review = try! r.rooms.order(OpenRooms.Ask(kind: .review, sourceOrder: 14, to: ["Reviewer"], text: "Check #14"), room: fresh, coordinator: lead)
    expect(review.tier == .hard && review.minimum == .hard, "a review of T4 work is capped at T3")
    r.quiet()

    // Little usage left lowers the ceiling of the coordinator's orders, never the user's.
    func usage(_ left: Double) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = UsageWindow(usedPercent: 100 - left, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - left, resetsAt: nil)
        return u
    }
    r.f.model.latestUsage["co-lead"] = usage(20)
    let saver = L("한도 절약", "Usage saver")
    let capped = try! r.rooms.order(highest, room: room, coordinator: lead); r.quiet()
    let low = r.book.order(capped.id)?.runs.first
    expect(low?.tier == .hard && low?.model == "opus" && low?.effort == "medium" && low?.reason?.contains(saver) == true, "15–30% left: T3, medium: \(String(describing: low))")
    r.f.model.latestUsage["co-lead"] = usage(12)
    let lower = try! r.rooms.order(hide, room: room, coordinator: lead); r.quiet()
    let two = r.book.order(lower.id)?.runs.first
    expect(two?.tier == .normal && two?.model == "sonnet" && two?.reason?.contains(saver) == true, "under 15% left: T2: \(String(describing: two))")
    let own = try! r.rooms.order(hide, room: room, coordinator: lead, byUser: true); r.quiet()
    let kept = r.book.order(own.id)?.runs.first
    expect(kept?.tier == .hard && kept?.model == "opus" && kept?.reason?.contains(saver) != true, "the user's pick is not capped")
    r.f.model.latestUsage["co-lead"] = nil
    print("PASS: order tiers, per-provider choices, waiting edit, retry, model refusal and review rejection")
}

// Order #76: a credit error is a usage limit that blocks the account for a while; an account the coordinator names keeps the
// 10% floor and hands over (its provider first); the user's own pick keeps today's behaviour.
private func namedOrderChecks() {
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)
    defer { UserDefaults.app.removeObject(forKey: OrderModelAccess.key) }
    let out = ["Your workspace is out of credits", "You're out of usage credits.", "Credit balance is too low",
               "insufficient credits", "This request requires usage credits. Add credits to your account to continue."]
    expect(out.allSatisfy { ModelFailures.outOfCredits($0) && ModelFailures.isOutOfUsage(.failed($0)) && !OrderTier.qualityFailure($0) && !OrderTier.modelUnavailable($0) },
           "balance errors are usage limits")
    let model = "Model fable · Fable 5.1 requires usage credits. Switch to another model, or manage usage credits."
    expect([model, "Model fable · Web search requires usage credits", "permission denied", "failed assertion"].allSatisfy { !ModelFailures.outOfCredits($0) }
           && !ModelFailures.isOutOfUsage(.failed(model)), "one model's or tool's credits are not the account's")

    let now = Date()
    OrderModelAccess.blockAccount("credit-x", now: now)
    expect(OrderModelAccess.blocked(now: now) == ["credit-x"] && OrderModelAccess.blocked(now: now.addingTimeInterval(4 * 3600)).isEmpty
           && OrderModelAccess.refused("credit-x", now: now).isEmpty, "a few hours, kept apart from model refusals")
    ModelFailures.noteCredits(.failed("Your workspace is out of credits"), account: "credit-y")
    ModelFailures.noteCredits(.failed("failed assertion"), account: "credit-z")
    let blocked = OrderModelAccess.blocked()
    expect(blocked.contains("credit-y") && !blocked.contains("credit-z"), "only a credit failure is remembered")
    let settings = AppModel()
    settings.accounts = [Account(id: "credit-y", provider: .claude, name: "Y"), Account(id: "credit-w", provider: .codex, name: "W")]
    expect(ChatPicks.autoOff(settings).contains("credit-y") && !ChatPicks.autoOff(settings).contains("credit-w"), "auto picks skip it")
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)

    func usage(_ left: Double) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = UsageWindow(usedPercent: 100 - left, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - left, resetsAt: nil)
        return u
    }
    let c1 = Account(id: "np-c1", provider: .claude, name: "C1"), c2 = Account(id: "np-c2", provider: .claude, name: "C2")
    let x1 = Account(id: "np-x1", provider: .codex, name: "X1")
    var u = [c1.id: usage(5), c2.id: usage(40), x1.id: usage(95)]
    expect(NamedPick.standIn(c1, among: [c2, x1], usage: u, blocked: [])?.id == c2.id, "under 10%: the same provider first, even with less left")
    expect(NamedPick.standIn(c1, among: [c2, x1], usage: u, blocked: [c2.id])?.id == x1.id, "then any provider")
    u[c1.id] = usage(80)
    expect(NamedPick.standIn(c1, among: [c2, x1], usage: u, blocked: []) == nil, "enough left: the named one")
    expect(NamedPick.standIn(c1, among: [c2, x1], usage: u, blocked: [c1.id])?.id == c2.id, "marked unavailable: a stand-in")
    u[c2.id] = usage(5)
    expect(NamedPick.standIn(c1, among: [c2], usage: u, blocked: [c1.id]) == nil, "nobody with enough: as named")
    expect(NamedPick.handOver([c2, x1], from: c1, usage: u).map(\.id) == [c2.id, x1.id], "hand-over: the same provider only with enough left")
    u[c2.id] = usage(40)
    expect(NamedPick.handOver([c2, x1], from: c1, usage: u).map(\.id) == [c2.id], "hand-over: its provider first")

    let r = RoomsFixture("rooms-named")
    defer { r.done() }
    let lead = r.f.room, room = try! r.rooms.openRoom(coordinator: lead, title: "Named")
    r.f.model.accounts.append(Account(id: "co-lead2", provider: .claude, name: "Lead Two"))
    r.f.model.latestUsage["co-lead"] = usage(5); r.f.model.latestUsage["co-lead2"] = usage(40); r.f.model.latestUsage["co-reviewer"] = usage(95)
    func name(_ id: String) -> String { r.chat.label(r.f.model.accounts.first { $0.id == id }!) }
    let ask = OpenRooms.Ask(tier: .normal, to: ["Lead"], text: "List paths")
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    let first = r.book.order(1)?.runs.first
    let line = NamedPick.note(name("co-lead"), name("co-lead2"), credits: false)
    expect(r.prompts(1).map(\.account) == ["co-lead2"] && first?.account == "co-lead2" && first?.reason?.hasPrefix(line) == true
           && r.book.order(1)?.tierDetails.contains(line) == true && r.posts(room).contains { $0.kind == .note && $0.order == 1 && $0.text == line },
           "named under 10%: the same provider stands in, said on the card: \(r.prompts(1).map(\.account)), \(String(describing: first))")
    try! r.rooms.order(ask, room: room, coordinator: lead, byUser: true); r.quiet()
    expect(r.prompts(2).map(\.account) == ["co-lead"] && !(r.book.order(2)?.runs.first?.reason ?? "").contains(L("대신 맡아요", "takes this order")), "the user's own pick runs as chosen")
    r.f.model.latestUsage["co-lead2"] = usage(5)
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    let other = r.book.order(3)?.runs.first
    expect(r.prompts(3).map(\.account) == ["co-reviewer"] && other?.model?.contains("gpt") == true && other?.reason?.hasPrefix(NamedPick.note(name("co-lead"), name("co-reviewer"), credits: false)) == true,
           "then another provider with its own model: \(String(describing: other))")

    // Mid-order: a credit error hands over like a limit, to the same provider first though another has a better pace.
    r.f.model.latestUsage["co-lead"] = usage(80); r.f.model.latestUsage["co-lead2"] = usage(40)
    r.agentError = { _, account, _ in account.id == "co-lead" ? "Your workspace is out of credits" : nil }
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    let handed = r.book.order(4)
    expect(r.prompts(4).map(\.account) == ["co-lead", "co-lead2"] && handed?.state == .done && handed?.runs.first?.account == "co-lead2"
           && OrderModelAccess.blocked().contains("co-lead"), "credit error mid-order: handed to the same provider: \(r.prompts(4).map(\.account))")
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    expect(r.prompts(5).map(\.account) == ["co-lead2"] && r.book.order(5)?.runs.first?.reason?.hasPrefix(NamedPick.note(name("co-lead"), name("co-lead2"), credits: true)) == true,
           "a blocked account is skipped at the start: \(r.prompts(5).map(\.account))")
    UserDefaults.app.removeObject(forKey: OrderModelAccess.key)
    r.agentError = { _, account, _ in account.id == "co-lead" ? "usage limit" : nil }
    try! r.rooms.order(ask, room: room, coordinator: lead, byUser: true); r.quiet()
    expect(r.prompts(6).map(\.account) == ["co-lead"] && r.book.order(6)?.state == .failed, "the user's own pick does not hand over")
    r.f.model.latestUsage["co-lead2"] = usage(5)
    try! r.rooms.order(ask, room: room, coordinator: lead); r.quiet()
    expect(r.prompts(7).map(\.account) == ["co-lead", "co-reviewer"] && r.book.order(7)?.state == .done,
           "limit mid-order, its provider low: another provider: \(r.prompts(7).map(\.account))")
    print("PASS: credit errors, named orders' 10% floor and hand-over")
}

func testOpenRoomSteering() {
    orderTierChecks()
    namedOrderChecks()
    let r = RoomsFixture("rooms-steer")
    defer { r.done() }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Talk")
    r.orders[1] = { _, prompt, _, _ in prompt.contains("[Round 2") ? OpenRoomBrief.nothing : "first view" }
    var talk = OpenRooms.Ask(); talk.to = ["Lead", "Reviewer"]; talk.text = "Discuss."; talk.rounds = 5
    try! r.rooms.order(talk, room: room, coordinator: r.f.room)
    r.quiet()
    expect(r.prompts(1).count == 4 && r.book.order(1)?.round == 2, "two rounds of two, ended early: \(r.prompts(1).count)")
    expect(r.prompts(1).last?.prompt.contains("first view") == true, "the second round has the other's answer")

    var hold = true
    r.orders[2] = { _, prompt, _, _ in
        if prompt.contains("Use blue") { return "blue then" }
        while hold { Thread.sleep(forTimeInterval: 0.02) }
        return "red"
    }
    var long = OpenRooms.Ask(); long.to = ["Reviewer"]; long.text = "Paint it."
    try! r.rooms.order(long, room: room, coordinator: r.f.room)
    r.wait { r.prompts(2).count == 1 }
    // The same open panel must switch recipients when the order ends.
    r.chat.open(room)
    let run = r.book.order(2)!.runs[0]
    let diff = DiffTarget(root: run.root!, source: .orderRun(base: run.base!),
                          order: .init(coordinator: r.f.room, id: 2, run: run.id))
    let delivery = ReviewDelivery(discussion: r.chat, room: room, diff: diff)
    func review(_ body: String) -> ReviewNote {
        ReviewNote(diff: diff, path: "paint", side: .new, lines: 4...4,
                   excerpt: "    color = red", body: body, target: .order)
    }
    let blue = review("Use blue"), follow = review("Check contrast")
    r.chat.change(room, save: true) { $0.reviewNotes = [blue] }
    expect(delivery.send(path: "paint") == nil && r.posts(room).last?.text == ReviewNote.message([blue]),
           "the order gets the exact excerpt as a tell")
    r.chat.change(room, save: true) { $0.reviewNotes?.append(follow) }
    expect(r.book.order(2)?.state == .running, "told without stopping")
    hold = false
    r.quiet()
    expect(r.prompts(2).count == 2 && r.posts(room).last?.text == "blue then" && r.book.order(2)?.state == .done, "what was said is taken up by the same order: \(r.posts(room).suffix(3).map(\.text))")
    expect(r.prompts(2).last?.prompt.contains(OpenRoomBrief.agentNote(files: ChatFolders.folder(r.f.room).path)) == true,
           "a queued follow-up keeps the delivery instructions")

    expect(delivery.destination == .coordinator && delivery.send(path: nil) == nil, "finished order targets its coordinator")
    r.quiet()
    let question = r.chat.conversation(r.f.room).turns.last?.question ?? ""
    let sent = r.chat.conversation(room).reviewNotes ?? []
    expect(question.contains(ReviewNote.message([follow])) && !question.contains(blue.body), "coordinator gets only the unsent review")
    expect(sent.map(\.target) == [.order, .coordinator] && sent.allSatisfy { $0.sentAt != nil }, "accepted reviews marked sent")

    hold = true
    r.orders[3] = { _, _, _, _ in while hold { Thread.sleep(forTimeInterval: 0.02) }; return "late" }
    try! r.rooms.order(long, room: room, coordinator: r.f.room)
    r.wait { r.prompts(3).count == 1 }
    var next = OpenRooms.Ask(); next.to = ["Reviewer"]; next.text = "Instead."; next.after = [3]
    try! r.rooms.order(next, room: room, coordinator: r.f.room)
    try! r.rooms.stop(3, coordinator: r.f.room)
    hold = false
    r.quiet()
    expect(r.book.order(3)?.state == .stopped && r.book.order(4)?.state == .done, "stopped, then the new order: \(r.book.orders.map(\.state))")

    var usage = AIUsage(name: "Reviewer"); usage.fiveHour = UsageWindow(usedPercent: 100, resetsAt: Date().addingTimeInterval(3600)); usage.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
    r.f.model.latestUsage["co-reviewer"] = usage
    // The user's own pick (a coordinator's is replaced: namedOrderChecks).
    try! r.rooms.order(long, room: room, coordinator: r.f.room, byUser: true)
    next.after = [5]
    try! r.rooms.order(next, room: room, coordinator: r.f.room)
    r.quiet()
    expect(r.book.order(5)?.state == .failed && r.prompts(5).isEmpty, "the user's named AI without usage is not replaced")
    expect(r.book.order(6)?.state == .failed && r.prompts(6).isEmpty, "what waited for it does not start")

    hold = true
    r.orders[7] = { _, _, _, _ in while hold { Thread.sleep(forTimeInterval: 0.02) }; return "late" }
    let turns = r.chat.conversation(r.f.room).turns.count
    var last = OpenRooms.Ask(); last.to = ["Lead"]; last.text = "Work."
    try! r.rooms.order(last, room: room, coordinator: r.f.room)
    r.wait { r.prompts(7).count == 1 }
    r.rooms.stopAll(coordinator: r.f.room)
    hold = false
    r.quiet()
    expect(r.book.order(7)?.state == .stopped && r.chat.conversation(r.f.room).turns.count == turns, "Stop ends the work and wakes nobody")
}

// What holds an update back over an order's whole life (ProjectActivity, Updater.held), seen each time the orders changed and
// the main queue is free again. In the gaps no chat answers, so the old rule (answering chats) let the app restart there.
private func openRoomActivity() {
    let r = RoomsFixture("rooms-activity")
    defer { r.done() }
    let key = r.f.project.groupKey
    func activity() -> ProjectActivity { ProjectActivity.all(in: r.chat)[key] ?? ProjectActivity() }
    func chats() -> Int { Updater.blockingWork(r.chat.runningRooms) { r.chat.conversation($0).meetingOf?.room } }
    func held() -> Int { Updater.held(chats: chats(), activity: activity()).count }
    var gaps: [(activity: ProjectActivity, round: Int)] = []   // seen while no chat answered
    let watch = r.rooms.$books.receive(on: DispatchQueue.main).sink { _ in
        if chats() == 0, !activity().isEmpty { gaps.append((activity(), r.book.order(3)?.round ?? 0)) }
    }
    defer { watch.cancel() }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Activity")
    var hold = true
    r.orders[1] = { _, _, _, _ in while hold { Thread.sleep(forTimeInterval: 0.02) }; return "one" }
    var copy = OpenRooms.Ask(); copy.to = ["Lead"]; copy.text = "Work in a copy."; copy.place = .copy
    try! r.rooms.order(copy, room: room, coordinator: r.f.room)
    // A: the copy is being made off the main thread (git worktree add); no chat answers yet.
    expect(chats() == 0 && activity().folders == 1 && activity().total == 1 && held() == 1, "A: a folder being made holds the update: \(activity())")
    var next = OpenRooms.Ask(); next.to = ["Reviewer"]; next.text = "Then this."; next.after = [1]
    try! r.rooms.order(next, room: room, coordinator: r.f.room)
    // C: an order waiting on `after`.
    expect(activity().waiting == 1 && held() == 2, "C: an order waiting on after holds the update: \(activity())")
    r.wait { r.prompts(1).count == 1 }
    expect(activity().agents == 1 && activity().waiting == 1 && activity().folders == 0, "the agent works in its seat: \(activity())")
    expect(!r.chat.runningRooms.contains(r.f.room) && held() == chats() + 1, "the coordinator is not made to look busy; the agent counts once: \(held())")
    hold = false
    r.quiet()
    // A between orders (#2's folder after #1 ended), B (the wake being gathered) and D (results not read yet), all with no chat answering.
    expect(gaps.contains { $0.activity.folders > 0 && $0.activity.agents == 0 }, "A: the next order's folder, between chats: \(gaps.map(\.activity))")
    expect(gaps.contains { $0.activity.wakes > 0 && $0.activity.results > 0 }, "B and D: the ended orders wait for the coordinator's wake: \(gaps.map(\.activity))")
    expect(activity().isEmpty && held() == 0 && r.book.orders.allSatisfy(\.told) && !r.leadPrompts.isEmpty, "the coordinator woke and read them: nothing holds the update: \(activity())")

    // C: the next round's preparation, after every agent of round 1 ended.
    r.orders[3] = { _, prompt, _, _ in prompt.contains("[Round 2") ? OpenRoomBrief.nothing : "a view" }
    var talk = OpenRooms.Ask(); talk.to = ["Lead", "Reviewer"]; talk.text = "Discuss."; talk.rounds = 2
    try! r.rooms.order(talk, room: room, coordinator: r.f.room)
    r.quiet()
    expect(r.book.order(3)?.round == 2 && gaps.contains { $0.round == 2 && $0.activity.folders == 2 }, "C: the next round's folders hold the update: \(gaps.map(\.activity))")
    expect(activity().isEmpty && held() == 0, "unblocked after the wake")

    // A coordinator whose wake fails twice waits for the user: its results are saved (recover wakes it after a restart) and
    // hold no update, so the app is not kept from updating for ever.
    let before = r.leadPrompts.count
    r.leadError = "boom"
    var one = OpenRooms.Ask(); one.to = ["Lead"]; one.text = "Once more."
    try! r.rooms.order(one, room: room, coordinator: r.f.room)
    r.wait { r.leadPrompts.count >= before + 2 && r.chat.runningRooms.isEmpty && activity().isEmpty }
    expect(r.book.order(4)?.told == false && activity().isEmpty && held() == 0, "a wake that gave up holds nothing back: \(activity()), \(r.leadPrompts.count - before) tries")
    r.leadError = nil

    // Auto merges hold the update (ProjectActivity.merges): the order ended done, so only the merge is left to count.
    let copy1 = "/tmp/illuminati-no-such-copy-1", copy2 = "/tmp/illuminati-no-such-copy-2"   // never touched: only the table is used
    r.rooms.begin(copy1, project: key, coordinator: r.f.room)
    r.quiet()
    expect(activity().merges == 1 && held() == 1 && (activity().summary.contains("자동 merge 1") || activity().summary.contains("Auto merge 1")),
           "a merge running holds the update after its order is done: \(activity())")
    expect((ProjectActivity.all(in: r.chat).values.reduce(ProjectActivity(), +)).merges == 1 && r.chat.mergeCount == 1 && r.rooms.merging == [copy1],
           "the App's sum and the quit warning see it")
    r.rooms.end(copy1)
    r.quiet()
    expect(activity().merges == 0 && held() == 0 && r.rooms.mergeCount == 0, "the merge ended: nothing holds the update: \(activity())")
    // A sub-room part has no order store and no coordinator: counted by project alone. Queued jobs count as running ones.
    r.rooms.begin(copy1, project: "no-orders-project", coordinator: nil)
    r.rooms.begin(copy2, project: "no-orders-project", coordinator: nil)
    let part = ProjectActivity.all(in: r.chat)["no-orders-project"]
    expect(part?.merges == 2 && Updater.held(chats: 0, activity: part ?? ProjectActivity()).count == 2 && r.rooms.shownActivity.coordinators[r.f.room]?.merges ?? 0 == 0,
           "a part's merge and a queued one hold the update, in no coordinator's line: \(String(describing: part))")
    r.rooms.end(copy1); r.rooms.end(copy2)
    expect(ProjectActivity.all(in: r.chat)["no-orders-project"] == nil, "ended: the project is gone from the table")
}

// What the sidebar and the phone show of blank-room work (OpenRooms.shownActivity, the same counts): a folded project and its
// coordinator show the agents in hidden seats, and "결과 도착" comes as each order ends, before its batch's wake. The
// coordinator's brief reads the main folder's git state from a snapshot made off the main thread.
private func openRoomDisplay() {
    let r = RoomsFixture("rooms-display")
    defer { r.done() }
    let key = r.f.project.groupKey, lead = r.f.room, root = r.f.root.path
    _ = r.f.openTurn("hello"); r.f.closeTurn()   // listed: a chat with content
    func mine() -> ProjectActivity { r.rooms.shownActivity.coordinators[lead] ?? ProjectActivity() }

    // The brief: the last snapshot, never git on main; the brief reads it again for the next turn.
    try! "1\n".write(to: r.f.root.appendingPathComponent("snap-one.txt"), atomically: true, encoding: .utf8)
    // Plain git status holds .git/index.lock while it runs (a commit in main then failed) and, after this changed
    // timestamp, writes the index: an unchanged index shows the status took no lock.
    try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: root + "/README.md")
    let index = r.f.root.appendingPathComponent(".git/index"), saved = try! Data(contentsOf: index)
    r.rooms.readMain(root)
    expect(r.wait { r.rooms.mainSnapshot(root)?.contains("snap-one.txt") == true }, "the main folder's state is read off the main thread")
    expect((try! Data(contentsOf: index)) == saved, "the coordinator's background status leaves the main index untouched")
    try! "2\n".write(to: r.f.root.appendingPathComponent("snap-two.txt"), atomically: true, encoding: .utf8)
    let first = r.rooms.brief(coordinator: lead, question: "hi")
    expect(first.contains("snap-one.txt") && !first.contains("snap-two.txt"), "the brief uses the snapshot, not git status run then")
    expect(r.wait { r.rooms.mainSnapshot(root)?.contains("snap-two.txt") == true } && r.rooms.brief(coordinator: lead, question: "hi").contains("snap-two.txt"),
           "and has it read again for the next turn")
    for name in ["snap-one.txt", "snap-two.txt"] { try? FileManager.default.removeItem(at: r.f.root.appendingPathComponent(name)) }

    // Two orders sent together: #1 ends at once, #2 works on.
    // Give enough gatherDelay to inspect the pre-wake state (sidebar/phone/card), then verify #1 wakes early while #2 still runs.
    let savedDelay = OpenRooms.gatherDelay
    OpenRooms.gatherDelay = 0.8
    defer { OpenRooms.gatherDelay = savedDelay }
    let a = try! r.rooms.openRoom(coordinator: lead, title: "A"), b = try! r.rooms.openRoom(coordinator: lead, title: "B")
    var hold = true
    r.orders[2] = { _, _, _, _ in while hold { Thread.sleep(forTimeInterval: 0.02) }; return "two" }
    let batch = UUID(), prompts = r.leadPrompts.count
    var quick = OpenRooms.Ask(); quick.to = ["Lead"]; quick.text = "Quick."
    var slow = OpenRooms.Ask(); slow.to = ["Reviewer"]; slow.text = "Slow."
    try! r.rooms.order(quick, room: a, coordinator: lead, batch: batch)
    try! r.rooms.order(slow, room: b, coordinator: lead, batch: batch)
    let folds = SidebarFold.shared, fold = "project." + key
    if !folds.isFolded(fold) { folds.toggle(fold) }
    defer { if folds.isFolded(fold) { folds.toggle(fold) } }
    r.wait { r.ended(1) && r.prompts(2).count == 1 && mine().arrived == 1 && mine().agents == 1 }
    let now = mine(), project = r.rooms.shownActivity.projects[key] ?? ProjectActivity()
    let cardEnded = OrderDockRows.ended(coordinator: lead, book: r.book, conversations: r.chat.conversations)
    expect(now.orders == 1 && now.agents == 1 && now.arrived == 1 && now.results == 1 && now.wakes == 1,
           "one order done: its result has arrived and a wake is queued while the other works: \(now)")
    expect(cardEnded.map(\.id) == [1] && cardEnded[0].result == "done 1 by Lead",
           "the finished order's result shows on its card immediately: \(cardEnded)")
    expect(project.agents == 1 && project.headline == L("Agent 1", "Agents 1") && now.line.hasPrefix(L("지시 1개 진행 중", "1 order in progress")),
           "the project says Agent 1, the coordinator its orders: \(project.summary), \(now.line)")
    // The phone's list, with the project folded: the same.
    let sections = RemoteChats.list(r.chat)
    let rows = sections.first { $0["fold"] as? String == "projects" }?["chats"] as? [[String: Any]] ?? []
    let folder = rows.first { $0["project"] as? String == key }, row = rows.first { $0["id"] as? String == lead.uuidString }
    expect(folder?["folded"] as? Bool == true && folder?["activity"] as? String == project.headline, "a folded project shows its agents: \(String(describing: folder))")
    expect(row?["working"] as? Bool == true && row?["activity"] as? String == now.line && row?["arrived"] as? Int == 1
           && row?["subtitle"] as? String == now.subtitle, "the coordinator's row: ring, orders, result in: \(String(describing: row))")
    let working = sections.first { $0["fold"] as? String == "working" }?["chats"] as? [[String: Any]] ?? []
    expect(working.contains { $0["id"] as? String == lead.uuidString }, "the coordinator is in Working while its orders go on")
    // Opening a room shows its results: B has none yet, A's goes.
    r.rooms.opened(room: b)
    expect(r.wait(0.25) { mine().arrived == 0 } == false, "opening another room leaves the mark")
    r.rooms.opened(room: a)
    expect(r.wait { mine().arrived == 0 }, "opening its room clears it")
    // #1 wakes the coordinator early while #2 is still running.
    expect(r.wait(5) { r.leadPrompts.count == prompts + 1 && r.book.order(1)?.told == true && !r.chat.runningRooms.contains(lead) },
           "the coordinator is woken early for #1 while #2 still runs: prompts=\(r.leadPrompts.count - prompts)")
    expect(r.book.order(2)?.state == .running && r.leadPrompts.last?.contains("done 1 by Lead") == true,
           "#1 was reported while #2 kept working")
    // #2 ends: the coordinator is woken for #2 and reads it.
    OpenRooms.gatherDelay = savedDelay
    hold = false
    expect(r.wait(5) { r.leadPrompts.count == prompts + 2 && r.book.orders.allSatisfy(\.told) && !r.chat.runningRooms.contains(lead) },
           "second wake delivers #2: \(r.leadPrompts.count - prompts)")
    r.quiet()
    expect(r.leadPrompts.count == prompts + 2 && r.book.orders.allSatisfy(\.told) && r.leadPrompts.last?.contains("two") == true,
           "second wake delivers #2: \(r.leadPrompts.count - prompts)")
    expect(r.wait { r.rooms.shownActivity.coordinators[lead] == nil && r.rooms.shownActivity.projects[key] == nil }, "the wake clears the rest: \(mine())")
}

// Early per-order wakes, grouping orders finishing close together, queueing while the coordinator is busy, and after-chains.
private func openRoomEarlyWakes() {
    let r = RoomsFixture("rooms-early")
    defer { r.done() }
    let lead = r.f.room
    let room = try! r.rooms.openRoom(coordinator: lead, title: "Early")

    // 1) Per-order wake in a batch: #1 ends quickly while #2 is still running -> #1 wakes the coordinator right away.
    var holdTwo = true
    r.orders[1] = { _, _, _, _ in "fast result 1" }
    r.orders[2] = { _, _, _, _ in while holdTwo { Thread.sleep(forTimeInterval: 0.02) }; return "slow result 2" }
    let batch1 = UUID()
    try! r.rooms.order(OpenRooms.Ask(to: ["Lead"], text: "Fast 1"), room: room, coordinator: lead, batch: batch1)
    try! r.rooms.order(OpenRooms.Ask(to: ["Reviewer"], text: "Slow 2"), room: room, coordinator: lead, batch: batch1)
    expect(r.wait(10) { r.leadPrompts.count == 1 && r.book.order(1)?.told == true && !r.chat.runningRooms.contains(lead) },
           "fast order #1 wakes coordinator while slow #2 is still running")
    expect(r.book.order(2)?.state == .running && r.leadPrompts[0].contains("fast result 1") && !r.leadPrompts[0].contains("slow result 2"),
           "early wake carries only #1 while #2 keeps running")
    // #1 stays visible on the card alongside running #2 until the batch ends.
    let cardMid = OrderDockRows.ended(coordinator: lead, book: r.book, conversations: r.chat.conversations)
    expect(cardMid.map(\.id) == [1] && cardMid[0].result == "fast result 1", "card keeps #1 result while #2 runs: \(cardMid)")
    holdTwo = false
    r.quiet()
    expect(r.leadPrompts.count == 2 && r.leadPrompts[1].contains("slow result 2") && !r.leadPrompts[1].contains("fast result 1")
           && r.book.order(2)?.told == true, "slow order #2 wakes coordinator once it ends")

    // 2) Grouping within gatherDelay: #3 and #4 both start first, then end ~0.05s apart inside a 1.0s gather window -> one grouped wake.
    let oldDelay = OpenRooms.gatherDelay
    OpenRooms.gatherDelay = 1.0
    let beforeGroup = r.leadPrompts.count
    var holdThree = true, holdFour = true
    r.orders[3] = { _, _, _, _ in while holdThree { Thread.sleep(forTimeInterval: 0.02) }; return "grouped result 3" }
    r.orders[4] = { _, _, _, _ in while holdFour { Thread.sleep(forTimeInterval: 0.02) }; return "grouped result 4" }
    let batch2 = UUID()
    try! r.rooms.order(OpenRooms.Ask(to: ["Lead"], text: "Group 3"), room: room, coordinator: lead, batch: batch2)
    try! r.rooms.order(OpenRooms.Ask(to: ["Reviewer"], text: "Group 4"), room: room, coordinator: lead, batch: batch2)
    expect(r.wait(15) { r.prompts(3).count == 1 && r.prompts(4).count == 1 }, "both orders started before timing the gather window")
    holdThree = false
    expect(r.wait(5) { r.ended(3) }, "#3 finishes first")
    holdFour = false
    expect(r.wait(10) { r.book.order(3)?.told == true && r.book.order(4)?.told == true && !r.chat.runningRooms.contains(lead) },
           "grouped wake runs for #3 and #4")
    OpenRooms.gatherDelay = oldDelay
    r.quiet()
    expect(r.leadPrompts.count == beforeGroup + 1
           && r.leadPrompts.last?.contains("grouped result 3") == true
           && r.leadPrompts.last?.contains("grouped result 4") == true
           && r.book.order(3)?.told == true && r.book.order(4)?.told == true,
           "orders ending within gatherDelay group into one wake: wakes=\(r.leadPrompts.count - beforeGroup)")

    // 3) Queueing while coordinator is busy: #5 finishes while the coordinator is answering -> queued, then woken right after.
    let beforeBusy = r.leadPrompts.count
    let busyGate = DispatchSemaphore(value: 0)
    var blockLead = true, entered = false
    r.lead = { _ in
        if blockLead {
            blockLead = false
            DispatchQueue.main.async { entered = true }
            _ = busyGate.wait(timeout: .now() + 30)
            return "Answered user while busy"
        }
        return "Handled queued wake"
    }
    r.orders[5] = { _, _, _, _ in "finished while busy 5" }
    expect(r.chat.startTurn(room: lead, question: "User question") == nil, "start coordinator turn")
    expect(r.wait(15) { entered }, "coordinator is actively answering")
    let batch3 = UUID()
    try! r.rooms.order(OpenRooms.Ask(to: ["Lead"], text: "While busy 5"), room: room, coordinator: lead, batch: batch3)
    expect(r.wait(15) { r.ended(5) }, "order #5 ends while coordinator is busy")
    // Immediately on its card, NOT concurrently waking coordinator.
    let cardBusy = OrderDockRows.ended(coordinator: lead, book: r.book, conversations: r.chat.conversations)
    expect(cardBusy.map(\.id) == [5] && cardBusy[0].result == "finished while busy 5", "card shows #5 immediately while coordinator is busy: \(cardBusy)")
    coordinatorSpin(0.2) { false }
    expect(r.leadPrompts.count == beforeBusy + 1 && r.book.order(5)?.told == false && r.chat.runningRooms.contains(lead),
           "no concurrent wake while coordinator is answering")
    busyGate.signal()
    expect(r.wait(10) { r.leadPrompts.count == beforeBusy + 2 && r.book.order(5)?.told == true && !r.chat.runningRooms.contains(lead) },
           "queued wake runs right after the busy turn finishes")
    r.quiet()
    r.lead = nil
    expect(r.leadPrompts.count == beforeBusy + 2 && r.leadPrompts.last?.contains("finished while busy 5") == true
           && r.book.order(5)?.told == true,
           "queued wake delivered #5: wakes=\(r.leadPrompts.count - beforeBusy)")

    // 4) after-chains and failure handling keep working with per-order wakes.
    let beforeChain = r.leadPrompts.count
    var holdSeven = true
    r.orders[6] = { _, _, _, _ in "chain step 6" }
    r.orders[7] = { _, _, _, _ in while holdSeven { Thread.sleep(forTimeInterval: 0.02) }; return "chain step 7" }
    let chainBatch = UUID()
    try! r.rooms.order(OpenRooms.Ask(to: ["Lead"], text: "Step 6"), room: room, coordinator: lead, batch: chainBatch)
    try! r.rooms.order(OpenRooms.Ask(to: ["Reviewer"], text: "Step 7", after: [6]), room: room, coordinator: lead, batch: chainBatch)
    expect(r.book.order(7)?.state == .waiting, "#7 waits for #6")
    expect(r.wait(15) { r.leadPrompts.count == beforeChain + 1 && r.book.order(6)?.told == true && r.prompts(7).count == 1 && !r.chat.runningRooms.contains(lead) },
           "#6 finishes, starts #7 and wakes coordinator early")
    holdSeven = false
    expect(r.wait(10) { r.leadPrompts.count == beforeChain + 2 && r.book.order(7)?.told == true && !r.chat.runningRooms.contains(lead) },
           "#7 finishes and wakes coordinator")
    r.quiet()
    expect(r.leadPrompts.count == beforeChain + 2 && r.book.order(7)?.state == .done && r.book.order(7)?.told == true,
           "#7 finished cleanly")

    let beforeFail = r.leadPrompts.count
    r.agentError = { id, _, _ in id == 8 ? "permission denied" : nil }
    let failBatch = UUID()
    try! r.rooms.order(OpenRooms.Ask(to: ["Lead"], text: "Fail 8"), room: room, coordinator: lead, batch: failBatch)
    try! r.rooms.order(OpenRooms.Ask(to: ["Reviewer"], text: "Blocked 9", after: [8]), room: room, coordinator: lead, batch: failBatch)
    r.quiet()
    r.agentError = nil
    expect(r.book.order(8)?.state == .failed && r.book.order(9)?.state == .failed && r.prompts(9).isEmpty
           && r.leadPrompts.count == beforeFail + 1
           && r.leadPrompts.last?.contains("Order #8 failed") == true
           && r.leadPrompts.last?.contains("Order #9 failed") == true,
           "failed #8 fails dependent #9 without starting it and groups both failures into one wake")
}

// After a restart: a finished answer is posted once, a cut one fails, and no order goes out again. Off: as before.
func testOpenRoomRestart() {
    openRoomActivity()
    openRoomDisplay()
    openRoomEarlyWakes()
    let r = RoomsFixture("rooms-restart")
    defer { r.done() }
    let room = try! r.rooms.openRoom(coordinator: r.f.room, title: "Restart")
    var ask = OpenRooms.Ask(); ask.to = ["Lead"]; ask.text = "One."
    try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    r.quiet()
    ask.to = ["Reviewer"]
    try! r.rooms.order(ask, room: room, coordinator: r.f.room)
    r.quiet()
    // As if the app had quit before the first end and in the middle of the second.
    let store = r.rooms.store(r.f.project.groupKey), answers = r.posts(room).count
    try! store.update { b in for i in b.orders.indices { b.orders[i].state = .running; b.orders[i].told = false; b.orders[i].runs[0].state = .running; b.orders[i].runs[0].post = nil } }
    let cut = store.book.order(2)!.runs[0].seat!
    r.chat.changeTurn(cut, r.chat.conversation(cut).turns.count - 1, save: true) { $0.answeredAt = nil; $0.final = nil }
    r.rooms.recover(); r.quiet()
    expect(r.book.order(1)?.state == .done && r.book.order(1)?.runs[0].post == 2, "the finished one is done, with its post: \(r.book.orders.map(\.state))")
    expect(r.book.order(2)?.state == .failed && r.posts(room).count == answers + 1, "the cut one failed; nothing was posted twice")
    expect(r.prompts(1).count == 1 && r.prompts(2).count == 1, "no order went out again")
    let read = OrderStore(project: store.project, folder: store.folder).book
    expect(read == store.book, "the orders read back from disk")

    UserDefaults.app.set(false, forKey: CoordinatorCenter.openRoomsKey)
    _ = r.f.openTurn("old switch")
    expect(Set(OpenRoomTools.shared.tools(context: r.f.context()).compactMap { $0["name"] as? String }) == OpenRoomTools.lead && CoordinatorLink.shared.tools(context: r.f.context()).isEmpty,
           "the old switch saved off is ignored: still rooms, no ledger tools")
    coordinatorLedger(true)
    expect(OpenRoomTools.shared.tools(context: r.f.context()).isEmpty && Set(CoordinatorLink.shared.tools(context: r.f.context()).compactMap { $0["name"] as? String }) == CoordinatorLink.names,
           "the tests-only ledger key: the coordinator has its old tools and no rooms")
    coordinatorLedger(false)
    r.f.closeTurn()
    UserDefaults.app.removeObject(forKey: CoordinatorCenter.openRoomsKey)
    // Only this coordinator's: other tests in the shard leave their own rooms in the shared home.
    let gone = r.chat.conversations.filter { $0.meetingOf?.room == r.f.room && ($0.openRoom != nil || $0.seatOf != nil) }.map(\.id)
    expect(gone.count == 3 && r.chat.removeChats([r.chat.conversation(r.f.room)]) == 0 && !r.chat.conversations.contains { gone.contains($0.id) },
           "deleting the coordinator chat deletes its room and both seats: \(gone.count)")
    expect(!FileManager.default.fileExists(atPath: OpenRooms.log(room).url.path), "with their records")
}
