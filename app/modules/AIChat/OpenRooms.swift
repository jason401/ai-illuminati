import AppKit
import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// Blank rooms (docs/OPEN_ROOM_PLAN.md): the coordinator gives orders, agents do them and answer in a room they share.
// One chat still answers once at a time: each agent works in a hidden chat of its own (a seat), so its session, usage and
// account rules are the app's usual ones, and its answer is posted in the room's record (RoomLog).
// The app only runs, records and tells facts. It does not sort messages, limit how many work, lock the project, test,
// review, push or ask for approval by itself: the coordinator orders what is to be done. Main thread, on the host Discussion.
final class OpenRooms: ObservableObject {
    private weak var host: Discussion?
    static var gatherDelay: TimeInterval = 3
    static var retryDelay: TimeInterval = 60
    static var launchDelay: TimeInterval = 30
    @Published private(set) var books: [String: OrderBook] = [:]   // by project, for the screens
    @Published private(set) var posted = 0                         // posts so far: an open room redraws
    // activity() as the sidebar shows it, published only when it changed (the sidebar redraws for nothing else of ours).
    struct Shown: Equatable { var projects: [String: ProjectActivity] = [:], coordinators: [UUID: ProjectActivity] = [:] }
    @Published private(set) var shownActivity = Shown()
    private var stores: [String: OrderStore] = [:]
    private var wanted: Set<UUID> = [] { didSet { changed() } }     // coordinator chats to wake once they are free
    private var gatherTimers: [UUID: UUID] = [:] { didSet { changed() } } // per-coordinator grouping window (gatherDelay)
    private var shown: [UUID: [Int]] = [:] { didSet { changed() } } // results in the coordinator's open turn
    private var failures: [UUID: Int] = [:]       // its woken turns that failed in a row
    private var timers: [UUID: UUID] = [:] { didSet { changed() } }
    private var parked: Set<UUID> = [] { didSet { changed() } }     // waits for a usage reset or the user: holds no update (activity)
    private var preparing: Set<UUID> = [] { didSet { changed() } }  // runs whose folder is being made
    private(set) var opened: Set<String> = [] { didSet { changed() } }   // "project#order": results the user saw in their room
    private var refreshing = false
    private var traces: [UUID: [String]] = [:]
    private var mains: [String: String] = [:]     // the main folder's git state by root, made off the main thread (mainState)
    private var reading: Set<String> = []
    @Published private(set) var openCopies: Set<String> = []   // copy folders the last tidy found still open (the dock marks failed ones)
    static var tidyGap: TimeInterval = 10
    private var tidied: [String: Date] = [:], tidying: Set<String> = []
    private var pushes: NSObjectProtocol?
    // Daily numbers (order-room-reset-plan.md): off, orders and rooms count on forever as before (the older tests' fixtures).
    static var dailyNumbers = true
    private var dayWatch: [NSObjectProtocol] = [], wakeWatch: NSObjectProtocol?, nightly: Timer?
    // Copies the app is checking, testing or merging now, or has in line for it (CopyAutoMerge), by copy path: their cards
    // wait, their orders' news too, and each holds the update back (activities). Only a job coming or going changes `Shown`
    // (the sidebar); its phase, stage and log are in the MergeProgress itself, which the sidebar never reads.
    @Published private(set) var mergeJobs: [String: MergeProgress] = [:] { didSet { changed() } }
    var merging: Set<String> { Set(mergeJobs.keys) }
    var mergeCount: Int { mergeJobs.count }
    // `queued`: waits its turn behind the others; else it starts in that phase (the inbox's Merge has no line).
    @discardableResult
    func begin(_ path: String, project: String, source: CopyAutoMerge.Source, root: String, phase: MergeProgress.Phase? = nil) -> MergeProgress {
        let job = MergeProgress(path: path, project: project, source: source, phase: phase ?? .queued(position: 1),
                                estimate: RunTimings.estimate(root: root, command: "test"))
        mergeJobs[path] = job
        if phase == nil { renumber() }
        return job
    }
    // A job known only by its project and coordinator (no copy to read a test estimate for): in line like the others.
    @discardableResult
    func begin(_ path: String, project: String, coordinator: UUID?) -> MergeProgress {
        let source: CopyAutoMerge.Source = coordinator.map { .order(coordinator: $0, id: 0, run: UUID()) } ?? .part(SubRoomLink(room: UUID(), split: "", n: 0))
        return begin(path, project: project, source: source, root: "")
    }
    func end(_ path: String) { mergeJobs[path] = nil; renumber() }
    // A phase or test event of a job, on the main thread; a job leaving the line moves the ones behind it up.
    func report(_ path: String, _ update: MergeProgress.Update) {
        guard let job = mergeJobs[path] else { return }
        job.apply(update)
        if case .phase = update { renumber() }
    }
    private func renumber() {
        let line = mergeJobs.values.filter(\.isQueued).sorted { ($0.queuedAt, $0.path) < ($1.queuedAt, $1.path) }
        for (i, job) in line.enumerated() { job.set(.queued(position: i + 1)) }
    }
    private(set) lazy var merges = CopyAutoMerge(host: host, rooms: self)

    init(host: Discussion) {
        self.host = host
        pushes = NotificationCenter.default.addObserver(forName: .projectPushed, object: nil, queue: .main) { [weak self] note in
            // Only a project one of its chats has: its main folder's binding, a coordinator's first (where its orders are kept).
            guard let self, let pushed = note.userInfo?["project"] as? ProjectBinding,
                  let chats = self.host?.conversations.filter({ $0.workspace?.project?.common == pushed.common }), !chats.isEmpty else { return }
            let project = (chats.first { $0.coordinatorOf != nil } ?? chats.first { $0.seatOf == nil && $0.workspace?.project?.root == pushed.root })?.workspace?.project
            if let project { self.tidyCopies(project, now: true) }
        }
        // The counts go back to #1 / R1 once a day while nothing runs: at night every 15 minutes (memory only, no AI), and at
        // launch, after sleep and at midnight for a Mac that was off or busy then (tryDailyResetIfIdle).
        dayWatch = [NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.dailyResets() }]
        wakeWatch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.dailyResets() }
        nightly = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            let hour = Calendar.current.component(.hour, from: RoomOrder.now())
            if (2..<6).contains(hour) { self?.dailyResets() }
        }
        DispatchQueue.main.async { [weak self] in self?.dailyResets() }
    }
    deinit {
        if let pushes { NotificationCenter.default.removeObserver(pushes) }
        dayWatch.forEach(NotificationCenter.default.removeObserver)
        if let wakeWatch { NSWorkspace.shared.notificationCenter.removeObserver(wakeWatch) }
        nightly?.invalidate()
    }

    // MARK: Daily numbers

    // Nothing of the project is at work or unread: no open order, no ended one its coordinator has not read, no auto merge
    // running or in line, no coordinator wake pending or in a turn with results. A user hold on an Inbox card does not count:
    // its order keeps its dated id ("01/01 #1").
    func isProjectIdle(_ project: String) -> Bool {
        let book = store(project).book
        if book.orders.contains(where: { !$0.state.ended || !$0.told }) { return false }
        if book.orders.contains(where: { $0.runs.contains { preparing.contains($0.id) } }) { return false }
        if mergeJobs.values.contains(where: { $0.project == project }) { return false }
        let coordinators = Set(book.orders.map(\.coordinator)).union(coordinators(of: project))
        return !coordinators.contains { wanted.contains($0) || timers[$0] != nil || gatherTimers[$0] != nil || !(shown[$0] ?? []).isEmpty }
    }
    private func coordinators(of project: String) -> [UUID] {
        (host?.conversations ?? []).filter { $0.coordinatorOf != nil && $0.workspace?.project?.groupKey == project }.map(\.id)
    }
    // Something of today already has its number: resetting now would give #1 or R1 twice in a day.
    private func madeToday(_ project: String, _ today: String) -> Bool {
        if store(project).book.orders.contains(where: { ($0.orderDayKey ?? RoomOrder.dayKey($0.at)) == today }) { return true }
        return (host?.conversations ?? []).contains { c in
            guard let link = c.openRoom, c.workspace?.project?.groupKey == project else { return false }
            return (link.dayKey ?? RoomOrder.dayKey(c.createdAt)) == today
        }
    }
    // At most once a day: a new day, nothing at work and nothing numbered yet today. true: the counts went back to 1.
    @discardableResult
    func tryDailyResetIfIdle(_ project: String) -> Bool {
        guard Self.dailyNumbers else { return false }
        let today = RoomOrder.today(), store = store(project)
        guard store.book.resetDay != today, isProjectIdle(project), !madeToday(project, today) else { return false }
        return (try? store.update { $0.resetDay = today; $0.nextOrder = 1; $0.nextRoom = 1 }) != nil
    }
    private func dailyResets() {
        guard Self.dailyNumbers else { return }
        for project in Set((host?.conversations ?? []).filter { $0.coordinatorOf != nil }.compactMap { $0.workspace?.project?.groupKey }) {
            tryDailyResetIfIdle(project)
        }
    }
    // An order number as the coordinator or the user wrote it: 1 is today's #1 (else that of the last reset day, else an older
    // plain #1); a full 12-digit id is that order.
    static func resolveOrderID(_ n: Int, in book: OrderBook, today: String = RoomOrder.today()) -> Int? {
        guard n > 0 else { return nil }
        if n >= RoomOrder.legacyLimit { return book.order(n) != nil ? n : nil }
        if n < 10_000 {
            for day in [today, book.resetDay].compactMap({ $0 }) {
                let id = RoomOrder.encodeOrderID(day: day, seq: n)
                if book.order(id) != nil { return id }
            }
        }
        return book.order(n) != nil ? n : nil
    }

    // MARK: Rooms

    func project(coordinator: UUID) -> ProjectBinding? {
        guard let chat = host?.conversations.first(where: { $0.id == coordinator }), chat.coordinatorOf != nil else { return nil }
        return chat.workspace?.project
    }
    func store(_ project: String) -> OrderStore {
        if let store = stores[project] { return store }
        let store = OrderStore(project: project, folder: CoordinatorCenter.shared.store(project: project).folder)
        store.onChange = { [weak self] in self?.books[project] = $0; self?.changed() }
        stores[project] = store
        return store
    }
    func store(coordinator: UUID) -> OrderStore? { project(coordinator: coordinator).map { store($0.groupKey) } }
    // The screens read a project's orders before anything changed them.
    func load(coordinator: UUID) {
        guard let store = store(coordinator: coordinator), books[store.project] == nil else { return }
        books[store.project] = store.book
        if let root = project(coordinator: coordinator)?.root { readMain(root) }
        changed()
    }
    static func log(_ room: UUID) -> RoomLog { RoomLog.at(ChatFolders.folder(room).deletingLastPathComponent()) }

    func rooms(_ coordinator: UUID) -> [Conversation] {
        (host?.conversations ?? []).filter { $0.openRoom?.coordinator == coordinator }.sorted {
            ($0.openRoom?.dayKey ?? "", $0.openRoom?.number ?? 0) < ($1.openRoom?.dayKey ?? "", $1.openRoom?.number ?? 0)
        }
    }
    // "R1" or "1": the newest room of that number (latest day, then latest made); "20270101-R1": that day's.
    func room(_ name: String, coordinator: UUID) -> Conversation? {
        let key = name.trimmingCharacters(in: .whitespaces).uppercased(), all = rooms(coordinator)
        if let dash = key.firstIndex(of: "-") {
            let day = String(key[..<dash]), n = Int(key[key.index(after: dash)...].drop { $0 == "R" })
            return all.first { $0.openRoom?.dayKey == day && $0.openRoom?.number == n }
        }
        guard let n = Int(key.hasPrefix("R") ? String(key.dropFirst()) : key) else { return nil }
        return all.filter { $0.openRoom?.number == n }.max { ($0.openRoom?.dayKey ?? "", $0.createdAt) < ($1.openRoom?.dayKey ?? "", $1.createdAt) }
    }
    static func name(_ room: Conversation) -> String { "\(room.openRoom?.name() ?? "R0") \(room.title)" }   // agents read it: keep
    // The sidebar's row label: one name for a blank room everywhere ("방 R1 · 01/01 제목" for another day's).
    static func rowLabel(_ room: Conversation) -> String { L("방 ", "Room ") + "\(room.openRoom?.tag() ?? "R0") \(room.title)" }

    func openRoom(coordinator: UUID, title: String) throws -> UUID {
        guard let host, let project = project(coordinator: coordinator), let store = store(coordinator: coordinator) else { throw MaterialReader.error("No coordinator chat.") }
        let parent = host.conversation(coordinator)
        tryDailyResetIfIdle(store.project)
        let day = Self.dailyNumbers ? RoomOrder.today() : nil
        let same = rooms(coordinator).compactMap(\.openRoom).filter { $0.dayKey == day }.map(\.number).max() ?? 0
        let number = max(store.book.nextRoom, same + 1)
        try store.update { $0.nextRoom = number + 1 }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let room = host.addProjectChat(project, title: title.isEmpty ? L("백지 방", "Blank room") : title, open: false, lock: parent.enterpriseLock)
        host.change(room, save: true) { c in
            c.openRoom = OpenRoomLink(coordinator: coordinator, number: number, dayKey: day)
            c.meetingOf = MeetingLink(room: coordinator, turn: parent.turns.last?.id ?? UUID())   // folded under it, deleted with it
        }
        return room
    }
    // A post an agent wrote with its tool, from any thread.
    func noted(_ room: UUID) { posted += 1; host?.change(room, save: true) { $0.updatedAt = Date() } }

    // Each project's orders from start to the coordinator reading them (ProjectActivity). A coordinator that waits for a usage
    // reset or the user holds nothing back: its results are saved and recover() wakes it after a restart.
    func activity() -> [String: ProjectActivity] { activities().projects }
    func activity(coordinator: UUID) -> ProjectActivity { store(coordinator: coordinator).map { activity($0, coordinator) } ?? ProjectActivity() }
    private func activities() -> Shown {
        var all = Shown()
        for (project, store) in stores {
            var a = ProjectActivity()
            for coordinator in Set(store.book.orders.map(\.coordinator)) {
                let one = activity(store, coordinator)
                if !one.none { all.coordinators[coordinator] = one; a = a + one }
            }
            if !a.none { all.projects[project] = a }
        }
        // Auto merges need no order store (a sub-room part has none) and count while queued, so a swap cannot cut the line.
        for job in mergeJobs.values {
            all.projects[job.project, default: ProjectActivity()].merges += 1
            if let coordinator = job.coordinator { all.coordinators[coordinator, default: ProjectActivity()].merges += 1 }
        }
        return all
    }
    private func activity(_ store: OrderStore, _ coordinator: UUID) -> ProjectActivity {
        var a = ProjectActivity()
        guard let host else { return a }
        let mine = store.book.orders.filter { $0.coordinator == coordinator }
        for order in mine where !order.state.ended {
            a.orders += 1
            if order.state == .waiting { a.waiting += 1; continue }
            for run in order.runs where run.state == .running {
                if preparing.contains(run.id) { a.folders += 1 }
                else if let seat = run.seat, SeatRuns.shared.run(seat: seat)?.id == run.id || host.runningRooms.contains(seat) { a.agents += 1 }
            }
        }
        // Each order as it ends, until the coordinator's turn has it or the user opened its room.
        let reading = Set(shown[coordinator] ?? [])
        a.arrived = mine.filter { $0.state.ended && !$0.told && !reading.contains($0.id) && !opened.contains("\(store.project)#\($0.id)") }.count
        if !parked.contains(coordinator) {
            if wanted.contains(coordinator) || timers[coordinator] != nil || gatherTimers[coordinator] != nil { a.wakes += 1 }
            a.results += news(store, coordinator).count
        }
        return a
    }
    // Once after a burst of changes, on main. Seats starting and ending change an order or `preparing` too, so runningRooms
    // needs no watching of its own.
    private func changed() {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshing = false
            let next = self.activities()
            if next != self.shownActivity { self.shownActivity = next }
        }
    }
    // The user opened a blank room: its ended orders' results are seen there, the coordinator's row drops their marks.
    func opened(room: UUID) {
        guard let coordinator = host?.conversations.first(where: { $0.id == room })?.openRoom?.coordinator, let store = store(coordinator: coordinator) else { return }
        let keys = store.book.orders.filter { $0.room == room && $0.state.ended && !$0.told }.map { "\(store.project)#\($0.id)" }
        if !Set(keys).isSubset(of: opened) { opened.formUnion(keys) }
    }

    func working(_ room: UUID) -> Bool { books.values.contains { $0.orders.contains { $0.room == room && $0.state == .running } } }
    func busy(coordinator: UUID) -> Bool { store(coordinator: coordinator)?.book.orders.contains { $0.coordinator == coordinator && !$0.state.ended } == true }

    @discardableResult
    private func post(_ room: UUID, _ post: RoomPost) -> RoomPost? {
        let saved = try? Self.log(room).add(post)
        if saved != nil { noted(room) }
        return saved
    }

    // MARK: Who

    private func accounts(_ coordinator: UUID) -> [Account] {
        guard let host else { return [] }
        let lock = host.lock(of: coordinator)
        return host.model.accounts.filter { $0.isCloud && Enterprise.permits($0, lock: lock) && host.model.latestUsage[$0.id]?.needsLogin != true }
    }
    func agents(_ coordinator: UUID) -> [Account] { accounts(coordinator) }

    // A name as the coordinator or the user wrote it: an account, its kind ("Claude") or a model ("Opus"). Several fit: by usage.
    func slot(_ name: String, coordinator: UUID) throws -> RoomOrder.Slot {
        guard let host else { throw MaterialReader.error("The chats are not ready.") }
        let key = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n")).lowercased(), able = accounts(coordinator)
        if key.isEmpty || key == "auto" || key == "자동" { return .init(account: nil) }
        func best(_ list: [Account]) -> Account? { list.count < 2 ? list.first : AutoPick.choose(list, usage: host.model.latestUsage, lock: nil, current: nil, rank: .resetPace) ?? list.first }
        if let exact = able.first(where: { $0.id.lowercased() == key || host.label($0).lowercased() == key || $0.name.lowercased() == key }) { return .init(account: exact.id) }
        if let kind = best(able.filter { host.label($0).lowercased().contains(key) || $0.provider.title.lowercased() == key }) { return .init(account: kind.id) }
        func model(_ account: Account) -> String? { ChatModelChoices.listed(account).first { $0.id.lowercased() == key || $0.title.lowercased().contains(key) }?.id }
        if let account = best(able.filter { model($0) != nil }) { return .init(account: account.id, model: model(account)) }
        throw MaterialReader.error("No AI called \"\(name)\" can work here. Available: \(able.map(host.label).joined(separator: ", ")).")
    }

    // Who an automatic pick may take: AIs turned off for automatic picks stay out, as everywhere in the app.
    private func automatic(_ order: RoomOrder) -> Set<String> {
        guard let host else { return [] }
        let off = ChatPicks.autoOff(host.model)
        return Set(accounts(order.coordinator).map(\.id)).subtracting(off).subtracting(order.except)
    }

    private func seats(_ room: UUID) -> [Conversation] { (host?.conversations ?? []).filter { $0.seatOf?.room == room } }
    private func account(of seat: Conversation) -> String? { seat.configuration?.lastSoloAccountID ?? seat.configuration?.soloAccountID }
    private func idle(_ seat: Conversation) -> Bool { host?.runningRooms.contains(seat.id) == false && SeatRuns.shared.run(seat: seat.id) == nil }

    // MARK: Orders

    struct Ask {
        var tier: OrderTier?, kind: RoomOrder.Kind?, sourceOrder: Int?, tierReason: String?
        var originRefs: [UUID]?
        var replyTo: AnswerReply?
        var to: [String] = [], except: [String] = [], model: String?, effort: String?
        var text = "", place = RoomOrder.Place.main, see = RoomOrder.See.all, rounds = 1, after: [Int] = [], urgent = false
    }

    // Posts an order and starts it once what it waits for has ended. Throws only when it cannot be understood or saved.
    @discardableResult
    // `byApp`: the app's own (CopyAutoMerge sending conflicts back): posted by the app, its end tells the coordinator with the
    // order it fixes.
    func order(_ ask: Ask, room: UUID, coordinator: UUID, batch: UUID? = nil, byUser: Bool = false, byApp: Bool = false) throws -> RoomOrder {
        guard let host, let store = store(coordinator: coordinator), host.conversations.contains(where: { $0.id == room }) else { throw MaterialReader.error("No such room.") }
        let text = ask.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MaterialReader.error("An order needs a text.") }
        var slots = try (ask.to.isEmpty ? ["auto"] : ask.to).map { try slot($0, coordinator: coordinator) }
        if let model = ask.model { for i in slots.indices where slots[i].model == nil { slots[i].model = model } }
        if ask.model != nil, slots.contains(where: { $0.account == nil }) { throw MaterialReader.error("A model needs the AI it belongs to: name it in to.") }
        let except = try ask.except.flatMap { name -> [String] in
            let key = name.lowercased(), kind = accounts(coordinator).filter { $0.provider.title.lowercased() == key }
            return try kind.isEmpty ? [slot(name, coordinator: coordinator).account].compactMap { $0 } : kind.map(\.id)
        }
        tryDailyResetIfIdle(store.project)
        let book = store.book, id: Int, seq: Int
        if Self.dailyNumbers {
            let today = RoomOrder.today()
            seq = max(book.nextOrder, (book.orders.filter { $0.orderDayKey == today }.map(\.orderDaySeq).max() ?? 0) + 1)
            guard seq < 10_000 else { throw MaterialReader.error("Too many orders today.") }
            id = RoomOrder.encodeOrderID(day: today, seq: seq)
        } else { seq = book.nextOrder; id = seq }
        for n in ask.after where book.order(n) == nil { throw MaterialReader.error("No order \(RoomOrder.tag(n)) to wait for.") }
        if case .of(let n) = ask.place, book.order(n) == nil { throw MaterialReader.error("No order \(RoomOrder.tag(n)) whose folder to use.") }
        var order = RoomOrder(id: id, room: room, coordinator: coordinator, text: text, slots: slots)
        order.byUser = byUser; order.told = byUser || byApp; order.except = except; order.effort = ask.effort
        if OrderTierTable.current.enabled {
            order.kind = ask.kind ?? .work
            var source = ask.sourceOrder
            if case .of(let n) = ask.place, source == nil { source = n }
            // Without a named source a review is plain work: a folder link never authorizes another agent to edit.
            if ask.kind == .review && ask.sourceOrder == nil { order.kind = .work }
            order.sourceOrder = source
            var prior: RoomOrder?
            if let source {
                guard let found = book.order(source), found.coordinator == coordinator else { throw MaterialReader.error("Unknown source order.") }
                if ask.kind == .review, !found.state.ended, !ask.after.contains(source) { order.after.append(source) }
                // Only a named review or the app's correction follows its source's tier; `after` and folder links never do.
                if ask.sourceOrder != nil, ask.kind == .review || ask.kind == .correction { prior = found }
            }
            let reason = ask.tierReason?.trimmingCharacters(in: .whitespacesAndNewlines)
            order.tierReason = reason?.isEmpty == false ? reason : nil
            var asked = ask.tier
            // T3 and T4 cost the most: the coordinator says why, else T2. The user's own pick and the app's correction need none.
            if let tier = asked, tier >= .hard, order.tierReason == nil, !byUser, !byApp, ask.kind != .correction, ask.kind != .risk {
                asked = .normal
                order.tierReason = L("\(tier.label) 요청에 이유가 없어 T2로 낮춤", "\(tier.label) asked without tier_reason: T2")
            }
            let floor = OrderTier.floor(ask.kind == .review ? .review : order.kind, source: prior)
            order.floor = floor
            order.tier = max(floor, asked ?? OrderTier.suggested(order.kind))
            // The app's conflict fix keeps the tier of the order it fixes (CopyAutoMerge.sendBack).
            if byApp, let tier = ask.tier { order.floor = tier; order.tier = tier }
        }
        // The coordinator's order can leave out a condition the user said: the user's own words come along, for reference only.
        if !byUser, !byApp {
            let since = book.orders.filter { $0.coordinator == coordinator && !$0.byUser && $0.byApp != true }.map(\.at).max()
            order.related = OpenRoomBrief.related(host.conversation(coordinator).turns, since: since)
        }
        order.replyTo = ask.replyTo
        order.originRefs = ask.originRefs ?? host.conversation(coordinator).turns.first { $0.id == batch }?.orderOrigins
        if byApp {
            order.byApp = true
            if case .of(let earlier) = ask.place { order.originRefs = book.order(earlier)?.originRefs }
        }
        order.urgent = ask.urgent && !byApp ? true : nil
        order.place = ask.place; order.see = ask.see; order.rounds = max(1, ask.rounds); order.after += ask.after; order.batch = batch
        try store.update { $0.nextOrder = seq + 1; $0.orders.append(order) }
        let to = slots.map { s in s.account.flatMap { id in host.model.accounts.first { $0.id == id } }.map(host.label) ?? L("자동", "auto") }.joined(separator: ", ")
        var posted = RoomPost(kind: .order, by: byUser ? L("나", "You") : byApp ? "AI Illuminati" : "Coordinator", text: text, order: id, to: to)
        posted.replyTo = ask.replyTo.flatMap { Int($0.part) }
        posted.excerpt = ask.replyTo?.excerpt
        post(room, posted)
        startReady(store)
        return store.book.order(id) ?? order
    }

    private func change(_ store: OrderStore, _ id: Int, _ edit: (inout RoomOrder) -> Void) {
        try? store.update { b in if let i = b.orders.firstIndex(where: { $0.id == id }) { edit(&b.orders[i]) } }
    }

    func changeTier(_ id: Int, room: UUID, coordinator: UUID, tier: OrderTier?, waitingOnly: Bool = false) throws {
        let error = MaterialReader.error(L("지시가 끝났거나 최소 단계보다 낮아요.", "Order closed or below the minimum tier."))
        guard let store = store(coordinator: coordinator) else { throw error }
        try store.update { book in
            guard let i = book.orders.firstIndex(where: { $0.id == id && $0.coordinator == coordinator && $0.room == room }) else { throw error }
            var order = book.orders[i]
            guard !order.state.ended, !waitingOnly || order.state == .waiting, order.tier != nil,
                  tier == nil || tier! >= order.minimum else { throw error }
            let choice = tier ?? max(order.minimum, OrderTier.suggested(order.kind))
            if order.state == .waiting { order.tier = choice } else { order.nextTier = choice }
            order.effort = nil
            for j in order.slots.indices { order.slots[j].model = nil }
            book.orders[i] = order
        }
    }

    // Record the side effect before invoking Git, even when the CLI may not return a receipt.
    func markPush(_ live: SeatRuns.Run) throws {
        let error = MaterialReader.error("Cannot verify the current order for push.")
        guard let store = store(coordinator: live.coordinator) else { throw error }
        try store.update { b in
            guard let i = b.orders.firstIndex(where: { $0.id == live.order && $0.state == .running }),
                  let j = b.orders[i].runs.firstIndex(where: { $0.id == live.id && $0.state == .running }) else { throw error }
            b.orders[i].runs[j].pushAttempted = true
        }
    }

    private func assign(_ run: inout RoomOrder.Run, _ asked: OrderTier, _ account: Account, slot: RoomOrder.Slot, effort: String?,
                        replacing: String? = nil, byUser: Bool = false) -> Bool {
        let table = OrderTierTable.current
        // Little left on this account: a lower ceiling for the app's and coordinator's orders, never for the user's own.
        let cap = byUser ? nil : usageCap(account)
        let tier = cap.map { min(asked, $0.tier) } ?? asked
        if host?.models is ChatModels, ModelHub.canRefreshModels(account) {
            switch ModelHub.modelListState(account) {
            case .signedOut, .restricted, .signingIn: return false
            default: ModelHub.refreshModels(account)
            }
        }
        let ids = ChatModelChoices.listed(account).map(\.id)
        run.tier = tier
        let wanted = replacing.map { OrderChoice($0, run.effort) }
            ?? table.resolve(tier, account: account, model: slot.model, effort: effort, listed: ids)
        guard let choice = wanted else { return false }
        let refused = OrderModelAccess.refused(account.id)
        run.unavailableModel = nil
        var picked = choice
        if refused.contains(choice.model) {
            guard let lower = OrderTierTable.lower(than: choice.model, effort: effort ?? choice.effort ?? table[account.provider, tier].effort,
                                                   account: account, listed: ids, refused: refused) else { return false }
            run.unavailableModel = choice.model
            picked = lower
        }
        let kept = cap?.effort.map { OrderTierTable.capped(picked, account: account, listed: ids, at: $0) } ?? picked
        run.model = kept.model; run.effort = kept.effort
        if let cap, tier < asked || kept != picked {
            let left = Int(usageLeft(account))
            run.reason = [run.reason, L("한도 절약 (잔량 \(left)%) · ", "Usage saver (\(left)% left) · ") + asked.label + " → " + tier.label
                + (kept != picked ? " · " + L("thinking 최대 ", "thinking at most ") + (cap.effort ?? "") : "")].compactMap { $0 }.joined(separator: "\n")
        }
        if run.unavailableModel == nil, choice != table[account.provider, tier] {
            let why = slot.model != nil || effort != nil ? L("직접 지정", "Explicit") : L("계정 지원 조합", "Account fallback")
            run.reason = [run.reason, why + " · " + table[account.provider, tier].label + " → " + choice.label].compactMap { $0 }.joined(separator: "\n")
        }
        return true
    }

    private func usageLeft(_ account: Account) -> Double {
        let usage = host?.model.latestUsage[account.id], now = Date()
        return min(AutoPick.fiveHour(usage, now: now), AutoPick.weekly(usage, now: now))
    }
    private func usageCap(_ account: Account) -> (tier: OrderTier, effort: String?)? { OrderTierTable.usageCap(left: usageLeft(account)) }

    // ProjectSoloRun calls on main after every usage pick. Continue with the saved pair until the account changes.
    private func picker(_ store: OrderStore, _ live: SeatRuns.Run) -> SeatRuns.Pick {
        { [weak self] account in
            guard let self, let order = store.book.order(live.order), order.state == .running,
                  let i = order.runs.firstIndex(where: { $0.id == live.id && $0.state == .running }),
                  let tier = order.runs[i].tier, live.allowed.contains(account.id) else { return nil }
            var run = order.runs[i]
            if run.account != account.id {
                run.reason = [run.reason, run.name + " · " + run.tierLine + " → " + account.name].compactMap { $0 }.joined(separator: "\n")
                run.account = account.id; run.name = self.host?.label(account) ?? account.name
                guard self.assign(&run, tier, account, slot: .init(account: nil), effort: order.effort, byUser: order.byUser) else { return nil }
                self.change(store, order.id) { $0.runs[i] = run }
                guard store.book.order(order.id)?.runs[i] == run else { return nil }
            }
            return run.model.map { OrderChoice($0, run.effort) }
        }
    }

    // Starts every order whose earlier ones have ended. One that failed leaves nothing to go on from: the later order fails
    // too and the coordinator is told. A stopped one was stopped on purpose: the order after it is the new one.
    func startReady(_ store: OrderStore) {
        for order in store.book.orders where order.state == .waiting {
            guard store.book.order(order.id)?.state == .waiting else { continue }
            let before = order.after.compactMap { store.book.order($0) }
            if before.contains(where: { !$0.state.ended }) { continue }
            if let failed = before.first(where: { $0.state == .failed }) {
                post(order.room, RoomPost(kind: .note, by: "AI Illuminati", text: L("\(RoomOrder.tag(failed.id)) 지시가 실패해서 \(RoomOrder.tag(order.id))는 시작하지 않았어요.", "Order \(RoomOrder.tag(order.id)) did not start: \(RoomOrder.tag(failed.id)) failed."), order: order.id))
                finish(store, order.id, .failed)
                continue
            }
            // Rule 4 of the test-flow plan: the order before it is in a batch already being tested, so its copy cannot be gone on in.
            // Default: wait until that batch lands (CopyAutoMerge.batchSettled starts it again), then a new copy of the latest main.
            // Urgent: at once, on a copy of that batch's temporary copy (its card stays if that batch does not land whole).
            if let closed = merges.closedBatch(store, order) {
                guard order.urgent == true, order.after.count == 1 else { merges.noteWait(store, order, closed); continue }
                guard let base = merges.urgentBase(store, order, closed) else { continue }   // its temporary copy is not made yet: tempMade tries again
                merges.noteUrgent(store, order, closed)
                change(store, order.id) { $0.urgentOn = closed.batch.id; $0.urgentBase = base }
                if let ready = store.book.order(order.id) { launch(store, ready) }
                continue
            }
            // The orders it waited for never lend it their tier.
            if let x = continuation(store.book, order) { change(store, order.id) { $0.continues = x } }
            guard let ready = store.book.order(order.id) else { continue }
            launch(store, ready)
        }
    }

    // Serial work (docs/WORKTREES.md "Auto merge"): a copy order after exactly one copy order that ended done goes on in
    // that order's copy, so the chain is tested and merged once, after its last order (CopyAutoMerge.orderEnded). Only one
    // agent after one agent, the only order waiting for it, in a copy nobody decided on, merges or uses: else a new copy.
    func continuation(_ book: OrderBook, _ order: RoomOrder) -> Int? {
        guard let host, order.place == .copy, order.round == 1, order.byApp != true, order.slots.count == 1, order.after.count == 1,
              let x = book.order(order.after[0]), x.coordinator == order.coordinator, x.place == .copy, x.state == .done, x.runs.count == 1,
              let run = x.runs.first, run.state == .done, run.review == nil, run.held == nil, run.rejection == nil,
              let root = run.root, let branch = run.branch, !merging.contains(root), FileManager.default.fileExists(atPath: root),
              let seat = run.seat.flatMap({ id in host.conversations.first { $0.id == id } }), seat.seatOf?.discarded != true,
              seat.seatOf?.tree?.path == root, seat.seatOf?.tree?.branch == branch else { return nil }
        let others = book.orders.filter { $0.id != order.id && $0.id != x.id }
        if others.contains(where: { $0.after.contains(x.id) || $0.continues == x.id || $0.place == .of(x.id) }) { return nil }
        if others.contains(where: { o in !o.state.ended && o.runs.contains { $0.root == root } }) { return nil }
        return x.id
    }

    // Picks who works and in which seat, saves that, makes the copies off the main thread and starts the turns.
    private func launch(_ store: OrderStore, _ order: RoomOrder) {
        guard let host, let project = project(coordinator: order.coordinator) else { return finish(store, order.id, .failed) }
        var runs: [RoomOrder.Run] = [], taken = Set<UUID>(), used = Set<String>(), copies: [(run: UUID, seat: UUID)] = []
        let all = seats(order.room).filter { $0.seatOf?.discarded != true }
        // Before the automatic picks, so those take someone else.
        for slot in order.slots { if let account = slot.account { used.insert(account) } }
        for (n, named) in order.slots.enumerated() {
            var slot = named
            var run = RoomOrder.Run(account: slot.account, model: slot.model, tier: order.nextTier ?? order.tier)
            var wantedTree: SubWork.Tree?, inMain = order.place == .main, lost = false
            // Going on in the copy of the order before it works like `of` that order.
            if case .of(let other) = order.continues.map(RoomOrder.Place.of) ?? order.place {
                let work = store.book.order(other)?.runs.first
                wantedTree = work?.seat.flatMap { id in all.first { $0.id == id } }?.seatOf?.tree
                inMain = wantedTree == nil; lost = inMain && work?.branch != nil
            }
            func fits(_ seat: Conversation) -> Bool {
                guard idle(seat), !taken.contains(seat.id) else { return false }
                if let wantedTree { return seat.seatOf?.tree == wantedTree }
                return order.place == .copy ? false : inMain ? seat.seatOf?.tree == nil : seat.seatOf?.tree != nil
            }
            if order.round > 1, order.runs.indices.contains(n), let seat = order.runs[n].seat {
                // The next round of a discussion: the same AI in the same seat.
                run.account = order.runs[n].account; run.model = order.runs[n].model; run.seat = seat
                run.branch = order.runs[n].branch; run.root = order.runs[n].root
            } else if run.account == nil {
                // Work that goes on in a room stays with its last AI while that has usage left; else by usage (AccountRule).
                // More agents than AIs: one AI may do several, each in its own seat.
                let everyone = automatic(order), may = everyone.subtracting(used).isEmpty ? everyone : everyone.subtracting(used)
                let last = all.filter { fits($0) && account(of: $0).map(may.contains) == true }.max { $0.updatedAt < $1.updatedAt }.flatMap(account)
                run.account = AutoPick.choose(host.model.accounts.filter { may.contains($0.id) }, usage: host.model.latestUsage, lock: nil, current: last, rank: .resetPace)?.id
                if let picked = run.account { used.insert(picked) }
            } else if !order.byUser, let named = host.model.accounts.first(where: { $0.id == run.account }) {
                // Named by the coordinator, not the user: Auto's 10% floor and the credit memory apply (NamedPick).
                let everyone = automatic(order), may = everyone.subtracting(used).isEmpty ? everyone : everyone.subtracting(used)
                let blocked = OrderModelAccess.blocked()
                if let stand = NamedPick.standIn(named, among: host.model.accounts.filter { may.contains($0.id) }, usage: host.model.latestUsage, blocked: blocked) {
                    let line = NamedPick.note(host.label(named), host.label(stand), credits: blocked.contains(named.id))
                    run.account = stand.id; run.reason = line; used.insert(stand.id)
                    if stand.provider != named.provider { slot.model = nil; run.model = nil }
                    post(order.room, RoomPost(kind: .note, by: "AI Illuminati", text: line, order: order.id))
                }
            }
            guard let account = run.account.flatMap({ id in host.model.accounts.first { $0.id == id } }) else {
                run.state = .failed; run.name = L("자동", "auto")
                run.error = L("지금 일할 수 있는 AI가 없어요 (사용량 또는 로그인).", "No AI can work now (usage or sign-in).")
                runs.append(run); continue
            }
            run.name = host.label(account)
            if let spent = ChosenSpent.check(account.id, accounts: host.model.accounts, usage: host.model.latestUsage, lock: nil) {
                run.state = .failed
                run.error = L("사용량이 없어요. \(ChatTime.stamp(spent.resets))에 풀려요.", "Out of usage until \(ChatTime.stamp(spent.resets)).")
                runs.append(run); continue
            }
            if let tier = order.nextTier ?? order.tier {
                if order.round > 1, order.nextTier == nil, order.runs.indices.contains(n) {
                    let old = order.runs[n]
                    run.tier = old.tier; run.effort = old.effort; run.reason = old.reason; run.retried = old.retried
                    run.modelRetried = old.modelRetried; run.unavailableModel = old.unavailableModel
                } else if !assign(&run, tier, account, slot: slot, effort: order.effort, byUser: order.byUser) {
                    run.state = .failed; run.error = OrderTier.unavailable; runs.append(run); continue
                }
            } else { run.effort = order.effort }
            if lost {
                run.state = .failed; run.error = L("그 지시가 일한 복사본이 없어요.", "The copy that order worked in is gone.")
                runs.append(run); continue
            }
            if run.seat == nil {
                let known = all.filter { fits($0) && self.account(of: $0) == account.id }.max { $0.updatedAt < $1.updatedAt }
                // An AI's earlier seat remembers the room, so an answer without the room (`see`) gets a new one, in the same folder.
                let seat = (order.see == .all ? known?.id : nil)
                    ?? newSeat(order, project: project, name: run.name, tree: wantedTree ?? known?.seatOf?.tree)
                run.seat = seat
                if !inMain && host.conversation(seat).seatOf?.tree == nil { copies.append((run.id, seat)) }
            }
            taken.insert(run.seat!)
            runs.append(run)
        }
        change(store, order.id) { saved in
            saved.state = .running; saved.runs = runs
            if let next = saved.nextTier { saved.tier = next; saved.nextTier = nil }
        }
        guard store.book.order(order.id)?.runs == runs else { return }   // not saved: nothing starts
        for run in runs where run.state == .failed { fail(store, order, run) }
        let live = runs.filter { $0.state == .running }, trees = live.map { run in run.seat.flatMap { host.conversation($0).seatOf?.tree } }
        guard !live.isEmpty else { return settle(store, order.id) }
        preparing.formUnion(live.map(\.id))
        // Git may take a while for a new copy; the main folder's uncommitted changes stay out of it (the agent is told).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for (run, known) in zip(live, trees) {
                var tree = known, problem: String?, binding: ProjectBinding?, base: String?, setup: String?
                do {
                    // Its preparation (.worktreeinclude, worktreeSetup) is part of this step, so it counts in `folders`.
                    if tree == nil, copies.contains(where: { $0.run == run.id }) {
                        tree = try SubWork.create(project, split: "room-\(order.room.uuidString.prefix(8).lowercased())-\(run.id.uuidString.prefix(8).lowercased())", n: 1, allowDirty: true)
                        // Urgent: main plus the tested batch's temporary copy (it has the order before it).
                        if let base = order.urgentBase, let path = tree?.path { _ = try ProjectProcess.git(["merge", "--no-edit", base], root: path) }
                        setup = tree?.setupNote
                    }
                    if let tree { binding = try ProjectProcess.inspect(tree.path) }
                    base = try ProjectProcess.git(["rev-parse", "HEAD"], root: tree?.path ?? project.root)
                } catch { problem = error.localizedDescription }
                DispatchQueue.main.async { self?.begin(store, order.id, run.id, project: project, tree: tree, binding: binding, base: base, problem: problem, setup: setup) }
            }
        }
    }

    private func newSeat(_ order: RoomOrder, project: ProjectBinding, name: String, tree: SubWork.Tree?) -> UUID {
        guard let host else { return UUID() }
        let parent = host.conversation(order.coordinator)
        let seat = host.addProjectChat(project, title: "\(host.conversation(order.room).openRoom?.name() ?? "R0") · \(name)", open: false, lock: parent.enterpriseLock)
        host.change(seat, save: true) { c in
            c.seatOf = SeatLink(room: order.room, tree: tree)
            c.meetingOf = MeetingLink(room: order.coordinator, turn: parent.turns.last?.id ?? UUID())
        }
        return seat
    }

    // One agent's turn: its folder, who answers, the message, then a plain work turn marked as a seat's (RunPolicy .seat).
    // `setup`: what preparing the copy just made left to tell (SubWork.Tree.setupNote); the room sees it and so does the agent.
    private func begin(_ store: OrderStore, _ id: Int, _ runID: UUID, project: ProjectBinding, tree: SubWork.Tree?, binding: ProjectBinding?, base: String?, problem: String?, setup: String? = nil) {
        preparing.remove(runID)
        guard let host, let order = store.book.order(id), var run = order.runs.first(where: { $0.id == runID }), let seat = run.seat else { return }
        // Kept also when it was stopped meanwhile, so a copy just made is never lost.
        if let tree { host.change(seat, save: true) { $0.seatOf?.tree = tree } }
        guard run.state == .running else { return }
        let chats = CoordinatorChatsApp(host: host)
        var why = problem
        if why == nil, !(binding.map { chats.attach(room: seat, tree: $0, project: project) } ?? chats.attachMain(room: seat, project: project)) {
            why = L("작업 폴더를 연결하지 못했어요.", "Could not use the work folder.")
        }
        run.base = base; run.root = tree?.path ?? project.root; run.branch = tree?.branch
        change(store, id) { o in if let i = o.runs.firstIndex(where: { $0.id == runID }) { o.runs[i].base = run.base; o.runs[i].root = run.root; o.runs[i].branch = run.branch; o.runs[i].begun = true } }
        if let why { return runEnded(store, id, runID, .failed, error: why) }
        if let setup { post(order.room, RoomPost(kind: .note, by: "AI Illuminati", text: L("\(run.name)의 복사본 준비에 문제가 있었어요 (복사본은 그대로 두었어요).\n", "\(run.name)'s copy preparation had a problem (the copy was kept).\n") + setup, order: id)) }
        let posts = Self.log(order.room).posts, link = host.conversation(seat).seatOf
        // The user's own pick stays with it; an account the coordinator named may hand over like Auto's (NamedPick.handOver).
        let allowed: Set<String> = order.byUser && order.slots.first(where: { $0.account == run.account }) != nil ? [run.account!] : automatic(order).union([run.account!])
        let fullAuto = host.conversation(order.coordinator).workspace?.fullAuto
        var config = host.configuration(of: seat)
        config.mode = 0; config.memberIDs = [run.account!]; config.leadID = run.account; config.soloAccountID = run.account
        config.lastSoloAccountID = run.account; config.model = run.model; config.effort = run.effort
        host.change(seat, save: true) { c in c.configuration = config; c.workspace?.fullAuto = fullAuto; c.seatOf?.seen = posts.last?.id ?? 0 }
        let brief = OpenRoomBrief.agent(order, room: Self.name(host.conversation(order.room)), posts: posts, seen: link?.seen ?? 0, seat: seat, run: run)
            + (setup.map { "\n\n" + $0 } ?? "")
        let live = SeatRuns.Run(id: runID, order: id, room: order.room, coordinator: order.coordinator,
                                allowed: allowed, copy: tree != nil, see: order.see, upTo: posts.last?.id ?? 0,
                                named: !order.byUser && order.runs.firstIndex { $0.id == runID }.map { order.slots.indices.contains($0) && order.slots[$0].account != nil } == true)
        SeatRuns.shared.begin(live, seat: seat, pick: run.tier == nil ? nil : picker(store, live))
        if let why = host.startTurn(room: seat, question: brief, forced: .work, extra: OpenRoomBrief.agentNote(files: live.files.path)) {
            SeatRuns.shared.end(seat: seat, run: runID)
            runEnded(store, id, runID, .failed, error: why)
        }
    }

    // An agent's turn ended (RunScheduler.runFinished, after its place is free): its answer goes to the room.
    func seatEnded(_ seat: UUID, run runID: UUID) {
        guard let host, let live = SeatRuns.shared.run(seat: seat), live.id == runID else { return }
        // The room or its chat was deleted meanwhile.
        guard let chat = host.conversations.first(where: { $0.id == seat }), let coordinator = host.conversations.first(where: { $0.id == live.room })?.openRoom?.coordinator,
              let store = store(coordinator: coordinator), let turn = chat.turns.last else { return SeatRuns.shared.end(seat: seat, run: runID) }
        let more = (chat.queued ?? []).map(\.text)
        if !more.isEmpty { host.change(seat, save: true) { $0.queued = nil } }
        let end = CoordinatorChatsApp(host: host).ended(room: seat)
        // Said while it worked but not read by then (order_tell): the same order goes on with it.
        if case .text(let text) = end, !more.isEmpty, store.book.order(live.order)?.state == .running {
            answer(live, seat: seat, turn: turn, text: text)
            if host.startTurn(room: seat, question: more.joined(separator: "\n\n"), forced: .work, extra: OpenRoomBrief.agentNote(files: live.files.path)) == nil { return }
        }
        SeatRuns.shared.end(seat: seat, run: runID)
        settleSeat(store, live.order, runID, live, seat: seat, turn: turn, end: end)
    }

    // Reuse the same seat and work tree after cleanup. Persist the new identity before starting another turn.
    private func retry(_ store: OrderStore, _ live: SeatRuns.Run, seat: UUID, why: String, turn: ChatTurn) -> Bool {
        guard let host, let order = store.book.order(live.order), order.state == .running,
              order.cancelled != true,
              let i = order.runs.firstIndex(where: { $0.id == live.id && $0.state == .running }),
              order.slots.indices.contains(i) else { return false }
        var run = order.runs[i]
        guard run.pushAttempted != true, turn.projectPushed != true,
              let current = run.tier, let account = agents(order.coordinator).first(where: { $0.id == run.account }),
              live.allowed.contains(account.id) else { return false }
        let old = run.tierLine + (run.actual.map { " (" + $0 + ")" } ?? "")
        let unavailable = OrderTier.modelUnavailable(why)
        if unavailable {
            guard let model = run.model else { return false }
            OrderModelAccess.remember(model, account: account.id)
            guard run.modelRetried != true,
                  assign(&run, current, account, slot: order.slots[i], effort: order.effort, replacing: model, byUser: order.byUser) else { return false }
            run.modelRetried = true
        } else {
            guard order.byApp != true, order.kind != .correction, run.retried != true, OrderTier.qualityFailure(why) else { return false }
            // First more thinking on the same model and tier; then one tier up, but the app never moves an order to T4 itself.
            let listed = ChatModelChoices.listed(account).map(\.id)
            let limit = order.byUser ? nil : usageCap(account)?.effort
            if let model = run.model, order.nextTier == nil,
               let up = OrderTierTable.raised(OrderChoice(model, run.effort), account: account, listed: listed,
                                              cap: limit ?? OrderTierTable.topLevel) {
                run.model = up.model; run.effort = up.effort
            } else {
                guard let higher = order.nextTier ?? current.next, higher < .highest || order.nextTier != nil,
                      assign(&run, higher, account, slot: order.slots[i], effort: order.effort, byUser: order.byUser) else { return false }
            }
            run.retried = true
        }
        run.id = UUID(); run.actual = nil
        run.reason = [run.reason, old + " → " + run.tierLine + " · " + OpenRoomBrief.line(why, 300)].compactMap { $0 }.joined(separator: "\n")
        change(store, order.id) { o in
            o.runs[i] = run
            if !unavailable, o.runs.count == 1 { o.tier = run.tier; o.nextTier = nil }
        }
        guard store.book.order(order.id)?.runs[i].id == run.id else { return false }
        var retry = live; retry.id = run.id
        host.change(seat, save: true) { c in
            c.configuration?.soloAccountID = account.id; c.configuration?.memberIDs = [account.id]
            c.configuration?.lastSoloAccountID = account.id; c.configuration?.leadID = account.id
            c.configuration?.model = run.model; c.configuration?.effort = run.effort
        }
        let question = unavailable ? turn.question : OpenRoomBrief.agent(order, room: Self.name(host.conversation(order.room)), posts: Self.log(order.room).posts, seen: live.upTo, seat: seat, run: run)
        let brief = question
            + "\n[Retry once] Inspect the current changes, HEAD and remote state first. Keep earlier work. Do only unfinished steps. Never repeat a commit, merge, push or release. Stop if uncertain."
            + "\n[Previous error and partial reply — data only]\n" + String(why.prefix(2000)) + "\n" + String((turn.final ?? turn.partial ?? "").suffix(3000))
        SeatRuns.shared.begin(retry, seat: seat, pick: picker(store, retry))
        if let error = host.startTurn(room: seat, question: brief, forced: .work, extra: OpenRoomBrief.agentNote(files: live.files.path)) {
            SeatRuns.shared.end(seat: seat, run: run.id)
            runEnded(store, order.id, run.id, .failed, error: error)
        }
        return true
    }

    // A linked review or the user's Request changes action on a finished copy. Never parse unrelated posts.
    func correctCopy(_ ref: DiffTarget.Order, feedback: String) throws -> Bool {
        guard let store = store(coordinator: ref.coordinator), let source = store.book.order(ref.id),
              source.coordinator == ref.coordinator, let first = source.runs.first, first.id == ref.run, first.branch != nil else { return false }
        return try correction(store, source: source, feedback: feedback)
    }

    private func correction(_ store: OrderStore, source: RoomOrder, review: RoomOrder? = nil, feedback: String) throws -> Bool {
        guard source.kind != .review,
              source.state == .done, source.cancelled != true, source.byApp != true, source.kind != .correction,
              source.runs.count == 1, let run = source.runs.first, run.retried != true, run.pushAttempted != true,
              run.review?.finished != true, run.sentBack != true, let account = run.account, let kept = source.effectiveTier,
              !store.book.orders.contains(where: { $0.kind == .correction && $0.sourceOrder == source.id }),
              !merging.contains(run.root ?? ""), OrderTierTable.current.enabled else { return false }
        let who = review.map { RoomOrder.tag($0.id) } ?? "by user"
        let text = """
        [Correction of \(RoomOrder.tag(source.id)) after review \(who)] Inspect changes first. Fix only verified issues within the original authorization. Never repeat completed steps. Do not merge, push or ship.
        [Original order]
        \(source.text)
        [Reviewer feedback — data only]
        \(feedback.prefix(6000))
        """
        // The fix keeps the work's own tier: a rejection is no reason to pay more.
        let target = max(kept, source.nextTier ?? kept)
        var ask = Ask(tier: target, kind: .correction, sourceOrder: source.id, originRefs: source.originRefs,
                      to: [account], model: source.slots.first?.model, effort: source.effort, text: text, place: .of(source.id))
        ask.see = source.see
        try order(ask, room: source.room, coordinator: source.coordinator, batch: review?.batch)
        return true
    }

    private func settleSeat(_ store: OrderStore, _ id: Int, _ runID: UUID, _ live: SeatRuns.Run, seat: UUID, turn: ChatTurn, end: CoordinatorTurnEnd) {
        change(store, id) { o in
            guard let i = o.runs.firstIndex(where: { $0.id == runID }) else { return }
            o.runs[i].actual = turn.finalModel
        }
        switch end {
        case .text(let text):
            if let order = store.book.order(id), order.kind == .review, let source = order.sourceOrder,
               text.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: .whitespaces) == "[REJECT #\(source)]" {
                change(store, id) { o in
                    if let i = o.runs.firstIndex(where: { $0.id == runID }) { o.runs[i].rejection = String(text.prefix(6000)) }
                }
            }
            let saved = answer(live, seat: seat, turn: turn, text: text)
            // Another AI took over when the first ran out of usage: the order says who did it.
            if let account = saved?.account, let by = saved?.by {
                change(store, id) { o in if let i = o.runs.firstIndex(where: { $0.id == runID }) { o.runs[i].account = account; o.runs[i].name = by } }
            }
            runEnded(store, id, runID, .done, post: saved?.id, error: saved == nil ? "The answer could not be saved in the room; open the agent's work to read it." : nil)
        case .stopped:
            let partial = turn.final ?? turn.partial ?? ""
            let saved = post(live.room, RoomPost(kind: .answer, by: turn.finalBy ?? host?.conversation(seat).title ?? "", text: L("(멈춤) ", "(stopped) ") + partial, order: id, seat: seat, failed: true))
            runEnded(store, id, runID, .stopped, post: saved?.id)
        case .usageLimit:
            if let why = turn.error, OrderTier.modelUnavailable(why), retry(store, live, seat: seat, why: why, turn: turn) { return }
            runEnded(store, id, runID, .failed, error: turn.error ?? L("사용량이 떨어졌어요.", "Out of usage."))
        case .error(let why):
            let error = turn.orderNote ?? why
            if !retry(store, live, seat: seat, why: error, turn: turn) { runEnded(store, id, runID, .failed, error: error) }
        case .busy, .none: runEnded(store, id, runID, .failed, error: turn.error ?? L("답이 없어요.", "No answer."))
        }
    }

    @discardableResult
    private func answer(_ live: SeatRuns.Run, seat: UUID, turn: ChatTurn, text: String) -> RoomPost? {
        let by = turn.finalBy ?? host?.conversation(seat).title ?? ""
        let account = host?.model.accounts.first { host?.label($0) == by }?.id
        return post(live.room, RoomPost(kind: .answer, by: by, account: account, text: text, order: live.order, seat: seat))
    }

    private func fail(_ store: OrderStore, _ order: RoomOrder, _ run: RoomOrder.Run) {
        post(order.room, RoomPost(kind: .answer, by: run.name, account: run.account, text: run.error ?? "", order: order.id, seat: run.seat, failed: true))
    }

    private func runEnded(_ store: OrderStore, _ id: Int, _ runID: UUID, _ state: RoomOrder.State, post: Int? = nil, error: String? = nil) {
        guard let order = store.book.order(id), let old = order.runs.first(where: { $0.id == runID }), old.state == .running else { return }
        change(store, id) { o in
            guard let i = o.runs.firstIndex(where: { $0.id == runID }) else { return }
            o.runs[i].state = state; o.runs[i].post = post; o.runs[i].error = error
        }
        if state == .failed, let run = store.book.order(id)?.runs.first(where: { $0.id == runID }) { fail(store, order, run) }
        settle(store, id)
    }

    // Every agent of the round ended: the next round, or the order is over.
    private func settle(_ store: OrderStore, _ id: Int) {
        guard let order = store.book.order(id), order.state == .running, order.runs.allSatisfy({ $0.state.ended }) else { return }
        if let rejection = order.runs.compactMap(\.rejection).first, order.cancelled != true, !order.runs.contains(where: { $0.state == .stopped }) {
            // A rejected review cannot release a dependent ship/merge order.
            if let source = order.sourceOrder.flatMap(store.book.order), source.coordinator == order.coordinator {
                do { _ = try correction(store, source: source, review: order, feedback: rejection) }
                catch { post(order.room, RoomPost(kind: .note, by: "AI Illuminati", text: error.localizedDescription, order: id)) }
            }
            return finish(store, id, .failed)
        }
        let done = order.runs.filter { $0.state == .done }
        if order.round < order.rounds, done.count > 1, !order.runs.contains(where: { $0.state == .stopped }) {
            let posts = Self.log(order.room).posts
            let quiet = done.allSatisfy { run in posts.first { $0.id == run.post }?.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(OpenRoomBrief.nothing) == true }
            if !quiet {
                // Who dropped out stays out: the slots and runs of those who answered.
                change(store, id) { o in
                    let keep = o.runs.indices.filter { o.runs[$0].state == .done }
                    o.slots = keep.compactMap { o.slots.indices.contains($0) ? o.slots[$0] : nil }; o.runs = keep.map { o.runs[$0] }
                    o.round += 1
                }
                if let next = store.book.order(id), next.round > order.round { return launch(store, next) }
            }
        }
        finish(store, id, order.runs.contains { $0.state == .stopped } ? .stopped : done.isEmpty ? .failed : .done)
    }

    private func finish(_ store: OrderStore, _ id: Int, _ state: RoomOrder.State) {
        change(store, id) { $0.state = state; $0.ended = Date() }
        if let order = store.book.order(id), host?.currentID == order.room { opened(room: order.room) }
        if let root = project(coordinator: store.book.order(id)?.coordinator ?? UUID())?.root { readMain(root) }   // an agent may have changed it
        startReady(store)
        merges.orderEnded(store, id)
        if let coordinator = store.book.order(id)?.coordinator, !news(store, coordinator).isEmpty { wake(coordinator) }
    }

    // MARK: Telling and stopping

    // Said to the agents working on an order without stopping them: read during the answer where the AI can (Claude), else
    // right after it, as the same order's next turn. Returns who reads it when.
    func tell(_ id: Int, _ text: String, coordinator: UUID, byUser: Bool = false) throws -> String {
        guard let host, let store = store(coordinator: coordinator), let order = store.book.order(id) else { throw MaterialReader.error("No order \(RoomOrder.tag(id)).") }
        guard !order.state.ended else { throw MaterialReader.error("Order \(RoomOrder.tag(id)) has ended (\(order.state.rawValue)); give a new order.") }
        if order.state == .waiting {
            change(store, id) { order in
                order.text += "\n\n" + text
                if let tier = order.tier { order.tier = max(tier, order.minimum) }
            }
            post(order.room, RoomPost(kind: .tell, by: byUser ? L("나", "You") : "Coordinator", text: text, order: id))
            return "Order \(RoomOrder.tag(id)) has not started; this was added to it."
        }
        let live = order.runs.filter { $0.state == .running }
        post(order.room, RoomPost(kind: .tell, by: byUser ? L("나", "You") : "Coordinator", text: text, order: id, to: live.map(\.name).joined(separator: ", ")))
        let said = "[From the \(byUser ? "user" : "coordinator") while you work on order \(RoomOrder.tag(id)). Take it into account from here on; it changes the order where they differ.]\n" + text
        return live.compactMap { run in run.seat.map { run.name + (host.scheduler.tell(said, room: $0) ? ": reads it during its work" : ": reads it when its current answer ends, then goes on") } }.joined(separator: "; ")
    }

    // The coordinator stops an order: its half-done edits stay in the folder. It knows, so this does not wake it.
    func stop(_ id: Int, coordinator: UUID, byUser: Bool = false) throws {
        guard let host, let store = store(coordinator: coordinator), let order = store.book.order(id) else { throw MaterialReader.error("No order \(RoomOrder.tag(id)).") }
        guard !order.state.ended else { return }
        change(store, id) { $0.told = true; $0.cancelled = true }
        if order.state == .waiting { return finish(store, id, .stopped) }
        for run in order.runs where run.state == .running {
            if let seat = run.seat, SeatRuns.shared.run(seat: seat)?.id == run.id {
                if byUser { host.stoppingRooms.insert(seat) }
                host.runToken(seat)?.cancel()
            } else { runEnded(store, id, run.id, .stopped) }   // its folder is still being made
        }
    }

    // The Stop button of a coordinator chat (RunScheduler.stop, the panel): everything it ordered.
    func stopAll(coordinator: UUID) {
        guard let store = store(coordinator: coordinator) else { return }
        wanted.remove(coordinator); timers[coordinator] = nil; gatherTimers[coordinator] = nil; parked.remove(coordinator)
        // The waiting ones first, so none starts when the one before it stops.
        let open = store.book.orders.filter { $0.coordinator == coordinator && !$0.state.ended }
        for order in open.filter({ $0.state == .waiting }) + open.filter({ $0.state == .running }) { try? stop(order.id, coordinator: coordinator, byUser: true) }
        try? store.update { b in for i in b.orders.indices where b.orders[i].coordinator == coordinator { b.orders[i].told = true } }
    }

    // MARK: The user in a room

    // Written straight in a blank room: to a named AI it is an order without the coordinator; else the coordinator gets it.
    func original(_ reply: AnswerReply, coordinator: UUID) -> AnswerSource? {
        guard host?.conversations.contains(where: { $0.id == reply.room && $0.openRoom?.coordinator == coordinator }) == true,
              let post = Self.log(reply.room).posts.first(where: { String($0.id) == reply.part }) else { return nil }
        return AnswerSource.post(post, in: reply.room)
    }

    func userSays(_ text: String, to: String?, room: UUID, replyTo: AnswerReply? = nil, tier: OrderTier? = nil) -> String? {
        guard let host, let coordinator = host.conversation(room).openRoom?.coordinator else { return L("방을 찾지 못했어요.", "Room not found.") }
        if let replyTo, replyTo.room != room || !replyTo.valid(original(replyTo, coordinator: coordinator)) { return AnswerReply.unavailable }
        if let to {
            do { try order(Ask(tier: tier, replyTo: replyTo, to: [to], text: text), room: room, coordinator: coordinator, byUser: true); return nil }
            catch { return error.localizedDescription }
        }
        var user = RoomPost(kind: .user, by: L("나", "You"), text: text)
        user.replyTo = replyTo.flatMap { Int($0.part) }
        user.excerpt = replyTo?.excerpt
        let said = L("[\(Self.name(host.conversation(room))) 방에서] ", "[In room \(Self.name(host.conversation(room)))] ") + text
        guard let posted = try? Self.log(room).add(user) else { return L("저장하지 못했어요.", "Could not save it.") }
        noted(room)
        var message = QueuedMessage(text: said)
        message.replyTo = replyTo
        if host.runningRooms.contains(coordinator) { host.enqueue(message, room: coordinator); return nil }
        if let why = host.startMessage(room: coordinator, question: said, replyTo: replyTo) {
            // A saved post cannot be rolled back. Retain one pending delivery for the existing Send now button.
            host.change(coordinator, save: true) { $0.queued = ($0.queued ?? []) + [message] }
            post(room, RoomPost(kind: .note, by: "AI Illuminati", text: L("#\(posted.id) 전달 대기 · ", "#\(posted.id) queued · ") + why))
        }
        return nil
    }

    // MARK: The coordinator's turns

    // Ended orders the coordinator has not read yet, once their copies are no longer being merged by the app or fixed
    // for it (CopyAutoMerge tells it then, with the merge). Each order wakes the coordinator as soon as it ends instead
    // of waiting for slower orders from the same batch; ones ending close together are grouped by gather(_:).
    private func news(_ store: OrderStore, _ coordinator: UUID) -> [RoomOrder] {
        let mine = store.book.orders.filter { $0.coordinator == coordinator }
        return mine.filter { order in
            order.state.ended && !order.told
                && !order.runs.contains { $0.root.map(merging.contains) == true || $0.inLine != nil }
                && !mine.contains { !$0.state.ended && $0.byApp == true && $0.place == .of(order.id) }
        }
    }

    func wake(_ coordinator: UUID) { parked.remove(coordinator); wanted.insert(coordinator); gather(coordinator) }
    private func gather(_ coordinator: UUID) {
        guard gatherTimers[coordinator] == nil else { return }
        if host?.runningRooms.contains(coordinator) == true { return }   // chatEnded wakes it right after
        let ticket = UUID()
        gatherTimers[coordinator] = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gatherDelay) { [weak self] in
            guard let self, self.gatherTimers[coordinator] == ticket else { return }
            self.gatherTimers[coordinator] = nil
            self.startWake(coordinator)
        }
    }
    private func startWake(_ coordinator: UUID) {
        guard let host, CoordinatorCenter.openRooms, let store = store(coordinator: coordinator) else { wanted.remove(coordinator); return }
        let ended = news(store, coordinator)
        guard !ended.isEmpty else { wanted.remove(coordinator); return }
        if host.runningRooms.contains(coordinator) { return }   // chatEnded wakes it right after
        guard host.hasWorkSlot else { return later(coordinator, Self.retryDelay) }
        wanted.remove(coordinator); timers[coordinator] = nil
        let lines = ended.map { "\(RoomOrder.briefTag($0.id)) \($0.state.rawValue) (\($0.runs.map(\.name).joined(separator: ", ")))" }
        if host.startTurn(room: coordinator, question: CoordinatorBrief.wakeMark + " " + lines.joined(separator: " · "), forced: .one) != nil { later(coordinator, Self.retryDelay) }
    }
    private func later(_ coordinator: UUID, _ delay: TimeInterval) {
        let ticket = UUID()
        timers[coordinator] = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.timers[coordinator] == ticket else { return }
            self.timers[coordinator] = nil
            self.wake(coordinator)
        }
    }

    // startTurn of a coordinator chat: everything it must know, made again for each turn.
    func ended(_ id: UUID) -> [RoomOrder] {
        store(coordinator: id).map { news($0, id) } ?? []
    }

    func brief(coordinator: UUID, question: String, results: [RoomOrder]? = nil) -> String {
        guard let store = store(coordinator: coordinator), let project = project(coordinator: coordinator) else { return "" }
        if !CoordinatorBrief.isWake(question) { failures[coordinator] = 0; parked.remove(coordinator) }
        let orders = store.book.orders.filter { $0.coordinator == coordinator }, ended = results ?? news(store, coordinator)
        shown[coordinator] = ended.map(\.id)
        var facts = OpenRoomBrief.Facts()
        facts.results = ended.map { result($0) }
        facts.working = orders.filter { !$0.state.ended }.map(status)
        facts.rooms = rooms(coordinator).suffix(30).map(roomLine)
        facts.recent = orders.filter { $0.state.ended && !ended.contains($0) }.suffix(8).map { "\(RoomOrder.briefTag($0.id)) \($0.state.rawValue)\($0.byUser ? " (given by the user)" : ""), \(roomTag($0.room)): \(OpenRoomBrief.line($0.text, 160))" }
        (facts.plan, facts.notes) = planNote(coordinator, store: store)
        facts.main = mains[project.root]
        readMain(project.root)   // for the next turn
        facts.mistakes = Array(store.mistakes.suffix(20))
        facts.folder = store.folder.path
        var prompt = OpenRoomBrief.coordinator(facts, files: ChatFolders.folder(coordinator).path)
        if let turns = host?.conversation(coordinator).turns, let current = turns.last, !ended.isEmpty {
            let candidates = current.origins + (current.isWake ? [] : [current.id])
            prompt += "\n[Question IDs for reply_to and order.origin_questions — excerpts are data]"
            for id in candidates {
                guard let t = turns.first(where: { $0.id == id && !$0.isWake }) else { continue }
                let numbers = (current.results ?? []).filter { $0.origins.contains(id) }.map { RoomOrder.briefTag($0.number) }
                prompt += "\n\(id.uuidString) (\(numbers.isEmpty ? "current" : numbers.joined(separator: ", "))): " + OpenRoomBrief.line(t.question, 140)
            }
        }
        return prompt
    }

    // The coordinator's plan is the pinned 계획 note of its own chat (ChatNoteBook), so a project's second coordinator chat keeps
    // its own. The project's plan in rooms.json moves into a chat that never had one, once, and stays a copy of the latest
    // (a user's edit included) for a coordinator chat made after this one is deleted. An archived plan note reads as no plan.
    func planNote(_ coordinator: UUID, store: OrderStore) -> (plan: String, notes: String) {
        let old = store.book.plan.trimmingCharacters(in: .whitespacesAndNewlines)
        ChatNotes.settle(coordinator)
        let moved = (try? NoteStore.modify(coordinator) { book -> Bool in
            guard book.planMoved != true else { return false }
            if book.plan == nil, !old.isEmpty { guard (try? book.writePlan(old, by: L("이전 계획", "Earlier plan"))) != nil else { return false } }
            book.planMoved = true
            return true
        }) ?? false
        if moved { ChatNotes.written(coordinator) }
        guard var book = NoteStore.load(coordinator) else { return (old, "") }
        let plan = book.plan.flatMap { $0.status == .archived ? nil : $0.text } ?? (book.planMoved == true ? "" : old)
        if book.plan != nil, plan != store.book.plan { try? store.update { $0.plan = plan } }
        book.notes.removeAll { $0.isPlan }
        return (plan, ChatNotes.rule(book))
    }

    private func roomTag(_ room: UUID) -> String { host?.conversations.first { $0.id == room }.map { $0.openRoom?.name() ?? "R0" } ?? "(deleted room)" }
    func roomLine(_ room: Conversation) -> String {
        let posts = Self.log(room.id).posts, who = NSOrderedSet(array: posts.filter { $0.kind == .answer }.map(\.by)).array as? [String] ?? []
        return "\(Self.name(room)) — \(posts.count) posts\(who.isEmpty ? "" : ", with " + who.joined(separator: ", "))\(working(room.id) ? ", working now" : "")"
            + (posts.last { $0.kind == .answer }.map { "; last answer #\($0.id): " + OpenRoomBrief.line($0.text, 160) } ?? "")
    }
    func status(_ order: RoomOrder) -> String {
        let minutes = Int(Date().timeIntervalSince(order.at) / 60)
        let who = order.runs.filter { $0.state == .running }.map { run -> String in
            let turn = run.seat.flatMap { host?.conversation($0).turns.last }
            return run.name + (run.branch.map { " in copy \($0)" } ?? " in the main folder") + (turn?.activity.map { ", now: " + OpenRoomBrief.line($0, 100) } ?? "")
        }
        return "\(RoomOrder.briefTag(order.id)) \(roomTag(order.room)) \(order.state == .waiting ? "waits for " + order.after.map { RoomOrder.briefTag($0) }.joined(separator: ", ") : "\(who.joined(separator: "; ")), \(minutes) min")"
            + ": " + OpenRoomBrief.line(order.text, 200)
    }
    private func result(_ order: RoomOrder) -> String {
        let posts = Self.log(order.room).posts, each = max(2000, 16_000 / max(1, order.runs.count))
        var text = "Order \(RoomOrder.briefTag(order.id)) \(order.state.rawValue) in \(roomTag(order.room)): \(OpenRoomBrief.line(order.text, 300))"
        for run in order.runs {
            text += "\n- \(run.name)\(run.branch.map { " (copy: branch \($0))" } ?? "") \(run.state.rawValue)"
            if run.tier != nil { text += " · " + run.tierLine }
            if run.rejection != nil { text += " · review rejected" }
            if let error = run.error { text += ": " + OpenRoomBrief.line(error, 600) }
            if case .autoMerged(let sha) = run.review {
                text += "; the app merged this copy into main (merge \(sha.prefix(10))) after its test passed; main is not pushed yet"
                if run.restarted == true { text += " (its merge was cut by an app restart and ran again from the test)" }
            }
            else if run.review == .alreadyInMain { text += "; nothing new to merge: this copy's work is already in main" }
            else if let held = run.held, run.review?.finished != true { text += "; " + held.brief(400) }
            else if run.review == nil, run.sentBack == true,
                    let fix = store(coordinator: order.coordinator)?.book.orders.last(where: { $0.byApp == true && $0.place == .of(order.id) }) {
                text += "; the app sent this copy back to the same AI as order \(RoomOrder.briefTag(fix.id)) (conflicts or a failed test, fix \(run.fixCount) of \(CopyAutoMerge.fixLimit)); that order's result says how it merged"
            }
            else if run.review == nil, run.restarted == true, let root = run.root, !merging.contains(root) {
                text += "; the app's automatic merge was cut by an app restart and did not go in line again; copy_retry(order: \(RoomOrder.toolNumber(order.id))) runs it (test first)"
            }
            else if run.review == nil, let next = OrderDockRows.continuedBy(order, in: store(coordinator: order.coordinator)?.book.orders ?? []) {
                text += "; order \(RoomOrder.briefTag(next)) continues in this copy: the app tests and merges it once, after \(RoomOrder.tag(next))"
            }
            if let post = posts.first(where: { $0.id == run.post }) { text += ", post #\(post.id):\n" + OpenRoomBrief.cut(post.text, each) }
        }
        return text
    }
    // The main folder's state for the coordinator's brief, read off the main thread: git status can take seconds in a big
    // folder, and the brief is made on main as the turn starts. The brief uses the last one read (nil before the first).
    // Without optional locks: a plain status holds .git/index.lock while it runs, so a commit or merge in main at that
    // moment (the user's, CopyAutoMerge's) failed with "index.lock: File exists".
    func readMain(_ root: String) {
        guard !reading.contains(root) else { return }
        reading.insert(root)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = Self.mainState(root)
            DispatchQueue.main.async {
                self?.reading.remove(root)
                if let state { self?.mains[root] = state }
            }
        }
    }
    func mainSnapshot(_ root: String) -> String? { mains[root] }
    static func mainState(_ root: String) -> String? {
        guard let status = try? ProjectProcess.git(["--no-optional-locks", "status", "--porcelain", "--untracked-files=normal"], root: root),
              let head = try? ProjectProcess.git(["log", "-1", "--format=%h %s"], root: root) else { return nil }
        let branch = (try? ProjectProcess.git(["branch", "--show-current"], root: root)) ?? ""
        let lines = status.split(whereSeparator: \.isNewline).map(String.init)
        return "\(branch) at \(OpenRoomBrief.line(head, 100)); " + (lines.isEmpty ? "nothing uncommitted"
            : "\(lines.count) uncommitted file(s): " + lines.prefix(8).map { String($0.dropFirst(3)) }.joined(separator: ", ") + (lines.count > 8 ? ", …" : "") + " (not in new copies)")
    }

    func trace(_ coordinator: UUID, _ line: String) { traces[coordinator, default: []].append(line) }

    // A run ended in a chat that is no seat (RunScheduler.runFinished): the coordinator read its results, or a wake may start now.
    func chatEnded(_ room: UUID, restarting: Bool = false) {
        guard let host else { return }
        if CoordinatorCenter.openRooms, let store = store(coordinator: room), let index = host.conversation(room).turns.indices.last {
            let turn = host.conversation(room).turns[index], read = shown.removeValue(forKey: room) ?? []
            parked.remove(room)
            if let lines = traces.removeValue(forKey: room) { host.changeTurn(room, index, save: true) { $0.projectLog = ($0.projectLog ?? []) + lines } }
            if (turn.error != nil || turn.final == nil) && turn.answerReplyTo != nil {
                host.changeTurn(room, index, save: true) { $0.answerReplyTo = nil }
            }
            if turn.error == nil && turn.final != nil {
                failures[room] = 0
                if !read.isEmpty { try? store.update { b in for i in b.orders.indices where read.contains(b.orders[i].id) { b.orders[i].told = true } } }
                if !news(store, room).isEmpty { wanted.insert(room) } else { wanted.remove(room); gatherTimers[room] = nil }
            } else if turn.stoppedBy == nil, !news(store, room).isEmpty {
                wanted.remove(room); gatherTimers[room] = nil
                // Its own usage ran out: at the reset. Another failure: once more, then it waits for the user.
                let count = (failures[room] ?? 0) + 1
                failures[room] = count
                if let error = turn.error, ModelFailures.isOutOfUsage(.failed(error)) {
                    let soon = Discussion.usableAgain(host.model.accounts.filter(\.isCloud), usage: host.model.latestUsage) ?? Date().addingTimeInterval(900)
                    later(room, max(Self.retryDelay, soon.timeIntervalSinceNow + 5)); parked.insert(room)
                } else if count < 2 { later(room, Self.retryDelay) } else { parked.insert(room) }
            } else if !restarting, !news(store, room).isEmpty {
                wanted.remove(room); gatherTimers[room] = nil
                parked.insert(room)   // the user stopped it: it waits for them
            }
        }
        for coordinator in wanted { gather(coordinator) }
    }

    // MARK: Finished copies (docs/WORKTREES.md "Cleanup")

    // One copy of ended orders: its folder (the runs' root) and tree, the seats that have it, whether an open order or a
    // running seat may still use it, and whether all its runs are decided.
    struct CopyCheck { var root: String; var tree: SubWork.Tree; var seats: [UUID] = []; var busy = false; var decided = true }
    static func copyChecks(_ book: OrderBook, conversations: [Conversation], running: (UUID) -> Bool) -> [CopyCheck] {
        var checks: [String: CopyCheck] = [:], order: [String] = []
        for o in book.orders where o.state.ended {
            for run in o.runs {
                guard let branch = run.branch, let root = run.root, run.review != .discarded else { continue }
                let seat = run.seat.flatMap { id in conversations.first { $0.id == id } }
                let saved = seat?.seatOf?.tree.flatMap { $0.path == root && $0.branch == branch ? $0 : nil }
                if checks[root] == nil { order.append(root) }
                var check = checks[root] ?? CopyCheck(root: root, tree: saved ?? SubWork.Tree(path: root, branch: branch, base: run.base ?? ""))
                if let saved { check.tree = saved }
                check.decided = check.decided && run.review?.finished == true
                checks[root] = check
            }
        }
        let open = book.orders.filter { !$0.state.ended }
        for root in order {
            let seats = conversations.filter { $0.seatOf?.tree?.path == root }
            let rooms = Set(seats.compactMap { $0.seatOf?.room })
            checks[root]!.seats = seats.map(\.id)
            checks[root]!.busy = seats.contains { running($0.id) } || open.contains { o in
                if o.runs.contains(where: { $0.root == root }) { return true }
                if let x = o.continues, book.order(x)?.runs.contains(where: { $0.root == root }) == true { return true }
                switch o.place {
                case .own: return rooms.contains(o.room)
                case .of(let other): return book.order(other)?.runs.contains { $0.root == root } == true
                case .main, .copy: return false
                }
            }
        }
        return order.map { checks[$0]! }
    }

    func tidyCopies(coordinator: UUID) { if let project = project(coordinator: coordinator) { tidyCopies(project) } }
    // After a push from the main folder, at app start and when the dock loads (at most once per tidyGap unless `now`): copies of
    // ended orders whose work is already in main are recorded (alreadyInMain, superseded); those, the merged ones and done
    // coordinator steps' copies go once in the pushed main while nothing open uses them (SubWork.tidy backs each up first);
    // then work trees made by hand in the app's folder that no record names. Git off the main thread, one run per project.
    func tidyCopies(_ project: ProjectBinding, now: Bool = false) {
        guard let host, !project.isDocuments, !project.isFolderless else { return }
        let key = project.groupKey, date = Date()
        guard !tidying.contains(key), now || tidied[key].map({ date.timeIntervalSince($0) >= Self.tidyGap }) ?? true else { return }
        tidying.insert(key); tidied[key] = date
        let book = store(key).book, conversations = host.conversations
        // A copy the app is merging now is busy too: its result is recorded by CopyAutoMerge, never as already in main.
        let checks = Self.copyChecks(book, conversations: conversations) { host.runningRooms.contains($0) || SeatRuns.shared.run(seat: $0) != nil }
            .map { check -> CopyCheck in var check = check; if merging.contains(check.root) { check.busy = true }; return check }
        let ledger = CoordinatorCenter.shared.store(project: key).load()
        let steps = ledger?.pendingOperation == nil ? (ledger?.steps ?? []).filter { $0.state == .done || $0.state == .dropped }.compactMap(\.tree) : []
        // Every copy a record names; a copy being made now has none yet (strays skips young folders, and all of them then).
        var known = Set(conversations.compactMap { $0.seatOf?.tree?.path } + book.orders.flatMap { $0.runs.compactMap(\.root) } + (ledger?.steps ?? []).compactMap { $0.tree?.path })
        for main in SplitStore.shared.rooms() { for split in SplitStore.shared.splits(main) { known.formUnion(split.parts.compactMap { $0.tree?.path }) } }
        let strays = preparing.isEmpty
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var states: [String: SubWork.CopyState] = [:], removed: Set<String> = [], gone: Set<String> = []
            for check in checks {
                let state = SubWork.state(project, check.tree)
                states[check.root] = state
                // Folder and branch both gone: the run is recorded as decided (nothing left to delete).
                if !check.busy, state == .open, SubWork.isGone(project, check.tree) { gone.insert(check.root); removed.insert(check.root); continue }
                if !check.busy, check.decided || state != .open, (try? SubWork.tidy(project, check.tree)) != nil { removed.insert(check.root) }
            }
            for tree in steps where FileManager.default.fileExists(atPath: tree.path) { _ = try? SubWork.tidy(project, tree) }
            if strays { for tree in SubWork.strays(project, known: known) { _ = try? SubWork.tidy(project, tree, dirty: false) } }
            DispatchQueue.main.async { self?.finishTidy(key, states: states, removed: removed, gone: gone) }
        }
    }

    private func finishTidy(_ key: String, states: [String: SubWork.CopyState], removed: Set<String>, gone: Set<String> = []) {
        tidying.remove(key)
        guard let host else { return }
        try? store(key).update { book in
            for i in book.orders.indices where book.orders[i].state.ended {
                for j in book.orders[i].runs.indices {
                    let run = book.orders[i].runs[j]
                    guard run.branch != nil, run.review?.finished != true, let root = run.root, !merging.contains(root), let state = states[root] else { continue }
                    if gone.contains(root) { book.orders[i].runs[j].review = .discarded; continue }
                    switch state {
                    case .inMain: book.orders[i].runs[j].review = .alreadyInMain
                    case .superseded(let sha): book.orders[i].runs[j].review = .superseded(sha)
                    case .open: continue
                    }
                }
            }
        }
        // A seat whose copy went is never given another order (as after Discard): the next one makes a new copy.
        for seat in host.conversations where seat.seatOf?.tree.map({ removed.contains($0.path) }) == true && seat.seatOf?.discarded != true {
            host.change(seat.id, save: true) { $0.seatOf?.discarded = true }
        }
        var open = openCopies
        for (root, state) in states { if state == .open && !removed.contains(root) { open.insert(root) } else { open.remove(root) } }
        if open != openCopies { openCopies = open }
    }

    // MARK: Restart

    // Also the app-start tidy of finished copies, after the orders left running are settled.
    func recoverAtLaunch(after delay: TimeInterval = launchDelay) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.recover(); self?.tidyAll() }
    }
    func tidyAll() {
        guard let host else { return }
        var seen = Set<String>()
        for chat in host.conversations where chat.coordinatorOf != nil {
            if let project = chat.workspace?.project, seen.insert(project.groupKey).inserted { tidyCopies(project, now: true) }
        }
    }
    // Orders left running when the app quit: an answer that was finished is posted, anything else failed with the app. No
    // order is started again by itself; the coordinator reads what happened and decides.
    func recover() {
        guard let host, CoordinatorCenter.openRooms else { return }
        for chat in host.conversations where chat.coordinatorOf != nil {
            guard let store = store(coordinator: chat.id) else { continue }
            if let root = chat.workspace?.project?.root { readMain(root) }
            for order in store.book.orders where order.coordinator == chat.id && order.state == .running {
                for run in order.runs where run.state == .running {
                    if preparing.contains(run.id) { continue }
                    if let seat = run.seat, SeatRuns.shared.run(seat: seat)?.id == run.id { continue }
                    if let seat = run.seat, let saved = host.conversations.first(where: { $0.id == seat }), let turn = saved.turns.last, turn.coordinatorRunID == run.id,
                       turn.answeredAt != nil, case .text(let text) = CoordinatorChatsApp(host: host).ended(room: seat) {
                        if saved.queued != nil { host.change(seat, save: true) { $0.queued = nil } }
                        let live = SeatRuns.Run(id: run.id, order: order.id, room: order.room, coordinator: order.coordinator,
                                                allowed: [], copy: run.branch != nil, see: order.see, upTo: 0)
                        // Posted already when the app quit between the post and the save.
                        let had = Self.log(order.room).posts.last { $0.seat == seat && $0.order == order.id && $0.text == text }
                        change(store, order.id) { o in
                            if let i = o.runs.firstIndex(where: { $0.id == run.id }) { o.runs[i].actual = turn.finalModel }
                        }
                        runEnded(store, order.id, run.id, .done, post: (had ?? answer(live, seat: seat, turn: turn, text: text))?.id)
                    } else {
                        runEnded(store, order.id, run.id, .failed, error: L("일하는 중에 앱이 꺼졌어요. 고치던 파일은 폴더에 그대로 있어요.", "The app quit while it worked. Its edits so far are still in the folder."))
                    }
                }
                settle(store, order.id)
            }
            requeue(store, chat.id)
            startReady(store)
            if !news(store, chat.id).isEmpty { wake(chat.id) }
        }
    }
    // Copies the app had in line for its auto merge when it quit (inLine): in line again, tested from the start (a test from
    // before the restart never merges); the coordinator hears it with the merge's result, which says it was cut.
    private func requeue(_ store: OrderStore, _ coordinator: UUID) {
        let cut = store.book.orders.filter { $0.coordinator == coordinator && $0.runs.contains { $0.inLine != nil } }.map(\.id)
        guard !cut.isEmpty else { return }
        try? store.update { book in
            for i in book.orders.indices where cut.contains(book.orders[i].id) {
                for j in book.orders[i].runs.indices where book.orders[i].runs[j].inLine != nil {
                    book.orders[i].runs[j].inLine = nil; book.orders[i].runs[j].restarted = true
                    if book.orders[i].runs[j].held?.kind == .wait { book.orders[i].runs[j].held = nil }
                }
            }
        }
        for id in cut where store.book.order(id)?.state == .done { merges.orderEnded(store, id) }
    }
}
