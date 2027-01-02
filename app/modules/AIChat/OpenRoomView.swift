import SwiftUI
import AIAccounts
import AIChatRecords
import AILocalization
import AIProjects

// What is typed in each blank room and who it is for (an ObservableObject: this Mac's Command Line Tools cannot build
// SwiftUI's @State macro). Kept while the app runs.
final class OpenRoomDrafts: ObservableObject {
    static let shared = OpenRoomDrafts()
    @Published var text: [UUID: String] = [:]
    @Published var tier: [UUID: OrderTier] = [:]
    @Published var to: [UUID: String] = [:]     // an account; none: the coordinator
    @Published var reply: [UUID: AnswerReply] = [:]
    @Published var earlier: Set<UUID> = []
    @Published var target: [UUID: Int] = [:]
    @Published var back: [UUID: Int] = [:]
    @Published var error: [UUID: String] = [:]
    @Published var steps: Set<String> = []       // answers whose run steps are unfolded ("room/post")
    @Published var fullSteps: Set<String> = []   // steps shown whole instead of one line
}

// A blank room (docs/OPEN_ROOM_PLAN.md): every post in order, whoever wrote it, and a box to write in it. An answer's
// work (tools, commands, files) is folded under it (RunSteps), read from the agent's own chat.
struct OpenRoomView: View {
    let discussion: Discussion
    @ObservedObject var rooms: OpenRooms
    let room: Conversation
    @ObservedObject private var drafts = OpenRoomDrafts.shared
    @FocusState private var writing: Bool
    static let shownPosts = 200

    var body: some View {
        let posts = OpenRooms.log(room.id).posts
        let limit = drafts.earlier.contains(room.id) ? posts.count : Self.shownPosts
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if posts.isEmpty {
                            Text(L("아직 아무 글도 없어요. Coordinator가 지시를 내리면 여기에 쌓여요.", "Nothing here yet. The coordinator's orders and the answers appear here."))
                                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 60)
                        }
                        if posts.count > limit {
                            Button { drafts.earlier.insert(room.id) } label: {
                            Text(L("앞의 글 \(posts.count - Self.shownPosts)개는 접었어요.", "\(posts.count - Self.shownPosts) earlier posts are not shown.")).font(.caption).foregroundStyle(.secondary)
                            }.buttonStyle(.link)
                        }
                        ForEach(posts.suffix(limit)) { post in
                            row(post)
                                .background(Color.blue.opacity(drafts.target[room.id] == post.id ? 0.15 : 0))
                                .id(post.id)
                        }
                        ForEach(working) { run in
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(run.name + L(" 작업 중", " is working")).foregroundStyle(.secondary)
                                if let seat = run.seat { RunSteps(discussion: discussion, seat: seat, key: "\(room.id)/\(run.id)", at: nil) }
                            }
                            .font(.system(size: 12))
                        }
                    }
                    .frame(maxWidth: 760).padding(.horizontal, 28).padding(.vertical, 20).frame(maxWidth: .infinity)
                }
                .onAppear { if let last = posts.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: posts.last?.id) { id in if let id, drafts.back[room.id] == nil { proxy.scrollTo(id, anchor: .bottom) } }
                .onChange(of: drafts.target[room.id]) { value in
                    guard let value else { return }
                    DispatchQueue.main.async { proxy.scrollTo(value, anchor: .center) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if drafts.target[room.id] == value { drafts.target[room.id] = nil }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let back = drafts.back[room.id] {
                        Button(L("답장으로 돌아가기", "Back to reply")) {
                            drafts.target[room.id] = back; drafts.back[room.id] = nil
                        }.buttonStyle(.borderedProminent)
                    }
                }
            }
            box.frame(maxWidth: 760).padding(.horizontal, 28).padding(.bottom, 16).frame(maxWidth: .infinity)
        }
        .onAppear { if let coordinator = room.openRoom?.coordinator { rooms.load(coordinator: coordinator) } }
    }

    private var working: [RoomOrder.Run] {
        rooms.books.values.flatMap(\.orders).filter { $0.room == room.id && $0.state == .running }.flatMap(\.runs).filter { $0.state == .running }
    }

    @ViewBuilder private func row(_ post: RoomPost) -> some View {
        let order = post.kind == .order || post.kind == .tell
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(post.by).font(.system(size: 13, weight: .semibold))
                if let to = post.to { Text("→ " + to).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                if let number = post.order { Text((post.kind == .order ? L("지시 ", "Order ") : "") + "#\(number)").font(.system(size: 11)).foregroundStyle(.secondary) }
                if post.failed == true { Text(L("실패", "failed")).font(.system(size: 11)).foregroundStyle(.red) }
                Spacer(minLength: 4)
                if post.kind == .order, let number = post.order,
                   let item = rooms.books.values.lazy.compactMap({ $0.order(number) }).first(where: { $0.room == room.id }) {
                    OrderDiffMenu(discussion: discussion, order: item)
                }
                Text(ChatTime.stamp(post.at)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let ref = post.replyTo {
                let original = OpenRooms.log(room.id).posts.first { $0.id == ref }
                QuoteBar(title: original?.by ?? "AI", text: original == nil ? AnswerReply.unavailable : post.excerpt ?? "",
                         jump: original == nil ? nil : { visit(ref, from: post.id) })
            }
            if let source = AnswerSource.post(post, in: room.id) {
                VStack(alignment: .leading, spacing: 5) {
                    MarkdownText(text: post.text, size: 14).textSelection(.enabled)
                    ReplyButton()
                }
                .postReply(source) { selection in
                    guard let reply = source.reply(selection) else {
                        drafts.error[room.id] = L("800자 이내로 다시 선택해 주세요.", "Select up to 800 characters."); return
                    }
                    drafts.reply[room.id] = reply; writing = true
                }
            }
            else { Text(post.text).font(.system(size: order ? 13 : 14)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            if post.kind == .answer, let seat = post.seat {
                RunSteps(discussion: discussion, seat: seat, key: "\(room.id)/\(post.id)", at: post.at)
            }
            if post.kind == .order, let number = post.order,
               let item = rooms.books.values.lazy.compactMap({ $0.order(number) }).first(where: { $0.room == room.id }) {
                if let related = item.related, !related.isEmpty {
                    DisclosureGroup(L("관련 대화", "Related conversation") + " (\(related.count))") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("사용자가 코디네이터에게 한 말 · 참고용, 위 지시가 우선", "The user's words to the coordinator · reference only, the order above decides")).font(.system(size: 11)).foregroundStyle(.secondary)
                            ForEach(Array(related.enumerated()), id: \.offset) { _, item in
                                Text(OpenRoomBrief.relatedStamp(item.at) + item.text).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.padding(.top, 3)
                    }.font(.system(size: 12))
                }
                OrderTierMenu(rooms: rooms, order: item)
                OrderReviews(discussion: discussion, order: item)
            }
        }
        .padding(order || post.kind == .user ? 10 : 0)
        .background(RoundedRectangle(cornerRadius: 10).fill(order || post.kind == .user ? Color.primary.opacity(0.05) : .clear))
    }

    private var box: some View {
        let able = room.openRoom.map { rooms.agents($0.coordinator) } ?? []
        let to = drafts.to[room.id].flatMap { id in able.first { $0.id == id } }
        let text = Binding(get: { drafts.text[room.id] ?? "" }, set: { drafts.text[room.id] = $0 })
        return VStack(alignment: .leading, spacing: 8) {
            if let error = drafts.error[room.id] { Text(error).font(.caption).foregroundStyle(.red) }
            if let reply = drafts.reply[room.id], let ref = Int(reply.part) {
                QuoteBar(title: L("\(reply.name) 답변 인용", "Quoting \(reply.name)"), text: reply.preview,
                         jump: { visit(ref, from: OpenRooms.log(room.id).posts.last?.id ?? ref) },
                         cancel: { drafts.reply[room.id] = nil })
            }
            TextField(to == nil ? L("방 R\(room.openRoom?.number ?? 0)에 지시", "Message Room R\(room.openRoom?.number ?? 0)") : L("\(discussion.label(to!))에게 바로 지시하기", "Give \(discussion.label(to!)) an order"), text: text, axis: .vertical)
                .focused($writing).textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...8).onSubmit(send)
            HStack {
                Menu(to.map(discussion.label) ?? "Coordinator") {
                    Button("Coordinator") { drafts.to[room.id] = nil }
                    ForEach(able, id: \.id) { account in Button(discussion.label(account)) { drafts.to[room.id] = account.id } }
                }
                .menuStyle(.borderlessButton).fixedSize()
                if to != nil && OrderTierTable.current.enabled {
                    Menu(drafts.tier[room.id]?.label ?? L("난이도 자동", "Auto tier")) {
                        Button(L("자동", "Auto")) { drafts.tier[room.id] = nil }
                        ForEach(OrderTier.allCases, id: \.self) { t in Button(t.label) { drafts.tier[room.id] = t } }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                Spacer()
                if let coordinator = room.openRoom?.coordinator, discussion.conversations.contains(where: { $0.id == coordinator }) {
                    Button(L("← Coordinator 채팅", "← Coordinator chat")) { discussion.open(coordinator) }.buttonStyle(.link).font(.system(size: 12))
                }
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)) }
                    .buttonStyle(.plain).disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help(L("보내기", "Send"))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.10)))
    }

    private func visit(_ id: Int, from: Int) {
        drafts.earlier.insert(room.id); drafts.back[room.id] = from; drafts.target[room.id] = id
    }

    private func send() {
        let text = (drafts.text[room.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        drafts.error[room.id] = rooms.userSays(text, to: drafts.to[room.id], room: room.id, replyTo: drafts.reply[room.id], tier: drafts.tier[room.id])
        if drafts.error[room.id] == nil { drafts.text[room.id] = ""; drafts.reply[room.id] = nil; drafts.tier[room.id] = nil }
    }
}

// Under an answer: the agent's run, folded. It reads the agent's own chat (its turn's project steps and changed files), so
// nothing is copied. A step is one line, whole on a click. No @State: what is unfolded lives in OpenRoomDrafts.
private struct RunSteps: View {
    @ObservedObject var discussion: Discussion   // the seat turn's projectLog/workspaceChanges change while it works; the store forwards each change
    let seat: UUID
    let key: String
    let at: Date?       // an answer's time picks the seat's turn it came from (a follow-up is a turn of its own); nil: the newest
    @ObservedObject private var drafts = OpenRoomDrafts.shared

    // The newest turn asked before the answer; an older chat without times: the newest.
    static func turn(_ chat: Conversation, at: Date?) -> ChatTurn? {
        guard let at else { return chat.turns.last }
        return chat.turns.last { ($0.askedAt ?? .distantFuture) <= at } ?? chat.turns.last
    }

    // "steps 12 · files edited 3 · PASS · 4m 20s": only the parts the turn has. PASS/FAIL is the last project_run's exit code.
    static func summary(_ turn: ChatTurn) -> String {
        let log = turn.projectLog ?? []
        var parts: [String] = []
        if !log.isEmpty { parts.append(L("단계 \(log.count)개", "\(log.count) steps")) }
        if let changes = turn.workspaceChanges, !changes.isEmpty { parts.append(L("수정 파일 \(changes.count)개", "\(changes.count) files edited")) }
        if let line = log.last(where: { $0.hasPrefix("project_run") && $0.contains("exit=") }), let range = line.range(of: "exit="),
           let code = Int(line[range.upperBound...].prefix { $0.isNumber || $0 == "-" }) {
            parts.append(code == 0 ? "PASS" : "FAIL")
        }
        if let from = turn.askedAt, let to = turn.answeredAt, to > from {
            let seconds = Int(to.timeIntervalSince(from))
            parts.append(seconds < 60 ? L("\(seconds)초", "\(seconds)s") : L("\(seconds / 60)분 \(seconds % 60)초", "\(seconds / 60)m \(seconds % 60)s"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        if let chat = discussion.conversations.first(where: { $0.id == seat }), let turn = Self.turn(chat, at: at),
           !(turn.projectLog ?? []).isEmpty || !(turn.workspaceChanges ?? []).isEmpty {
            let open = drafts.steps.contains(key)
            let log = turn.projectLog ?? [], changes = turn.workspaceChanges ?? []
            VStack(alignment: .leading, spacing: 4) {
                Button { if open { drafts.steps.remove(key) } else { drafts.steps.insert(key) } } label: {
                    HStack(spacing: 6) {
                        Text((open ? "▾ " : "▸ ") + L("실행 과정", "Run steps")).font(.system(size: 12, weight: .medium))
                        Text(Self.summary(turn)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open {
                    let list = VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(log.enumerated()), id: \.offset) { index, line in
                            let whole = drafts.fullSteps.contains("\(key)#\(index)")
                            Button { if whole { drafts.fullSteps.remove("\(key)#\(index)") } else { drafts.fullSteps.insert("\(key)#\(index)") } } label: {
                                Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                    .lineLimit(whole ? nil : 1).frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain).help(whole ? L("한 줄로 접기", "Fold to one line") : L("전체 보기", "Show whole"))
                        }
                        ForEach(changes) { change in
                            Text(change.kind + " " + change.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(change.path)
                        }
                    }.padding(.leading, 12)
                    if log.count + changes.count > 10 { ScrollView { list }.frame(maxHeight: 220) } else { list }
                }
            }
        }
    }
}

// One order may have several agents. A reused copy has a different base from the current order.
private struct OrderDiffMenu: View {
    let discussion: Discussion
    let order: RoomOrder

    var body: some View {
        // A copy tidied away has no folder left to show.
        let runs = order.runs.filter { $0.base != nil && $0.root.map(FileManager.default.fileExists(atPath:)) == true && $0.review != .discarded }
        if !runs.isEmpty {
            Menu(L("변경 보기", "View diff")) {
                ForEach(runs) { run in
                    if let base = run.base, let root = run.root {
                        let label = "#\(order.id) · " + run.name
                        let ref = DiffTarget.Order(coordinator: order.coordinator, id: order.id, run: run.id)
                        Button(label + L(" · 지시 시작부터", " · Since order start")) {
                            discussion.navigation.showDiff(DiffTarget(root: root, source: .orderRun(base: base), label: label, order: ref))
                        }
                        if let seat = run.seat,
                           let tree = discussion.conversations.first(where: { $0.id == seat })?.seatOf?.tree,
                           tree.path == root, tree.branch == run.branch {
                            Button(label + L(" · 사본 브랜치", " · Copy branch")) {
                                discussion.navigation.showDiff(.copy(tree, order: ref))
                            }
                        }
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }
}

private struct OrderReviews: View {
    let discussion: Discussion
    let order: RoomOrder

    var body: some View {
        if let project = discussion.openRooms.project(coordinator: order.coordinator) {
            ForEach(order.runs) { run in
                if let seat = run.seat, run.base != nil,
                   let tree = discussion.conversations.first(where: { $0.id == seat })?.seatOf?.tree,
                   tree.path == run.root, tree.branch == run.branch,
                   run.review?.finished == true || discussion.openRooms.books[project.groupKey]?.orders.last(where: {
                       $0.runs.contains { $0.branch == tree.branch }
                   })?.id == order.id {
                    let ref = DiffTarget.Order(coordinator: order.coordinator, id: order.id, run: run.id)
                    let label = "#\(order.id) · " + run.name
                    let target = DiffTarget(root: tree.path, source: .orderRun(base: tree.base), label: label, order: ref)
                    CopyReview(discussion: discussion, project: project, tree: tree, target: target,
                               decision: run.review, running: !order.state.ended, name: label, held: run.held?.why,
                               merging: discussion.openRooms.mergeJobs[tree.path],
                               source: .order(coordinator: order.coordinator, id: order.id, run: run.id))
                }
            }
        }
    }
}

// Above a coordinator chat's message box while blank rooms are on: open orders (OrderDockRows, folded to one line)
// and finished copy orders still to decide. For reused copies the latest order owns the buttons. Decided ones (merged,
// discarded, already in main: OpenRooms.tidyCopies) fold into 기록; a failed one with work left comes first, marked.
struct OpenRoomDock: View {
    @ObservedObject var discussion: Discussion   // Switching chats alone doesn't change OpenRooms.
    @ObservedObject var rooms: OpenRooms
    @ObservedObject private var layout = ChatLayout.shared
    static let rowHeight: CGFloat = 64, recordHeight: CGFloat = 24

    // Its copy is still open (tidy's last look), on disk, and its run failed or stopped.
    static func failedWithWork(_ order: RoomOrder, open: Set<String>) -> Bool {
        order.runs.contains { run in
            run.branch != nil && run.review?.finished != true && (run.state == .failed || run.state == .stopped) && run.root.map { open.contains($0) && FileManager.default.fileExists(atPath: $0) } == true
        }
    }
    // Ended copy orders: those with a run to decide (failed with work left first, then the newest), and the decided ones.
    static func copyLists(_ orders: [RoomOrder], open: Set<String>) -> (copies: [RoomOrder], record: [RoomOrder]) {
        let ended = orders.filter { $0.state.ended && $0.runs.contains { $0.branch != nil } }
        let pending = ended.filter { $0.runs.contains { $0.branch != nil && $0.review?.finished != true } }.reversed()
        let failed = pending.filter { failedWithWork($0, open: open) }
        return (failed + pending.filter { !failedWithWork($0, open: open) }, ended.filter { o in !pending.contains { $0.id == o.id } }.reversed())
    }

    static func visible(hasOpen: Bool, ended: Int, copies: Int, recent: Bool, jobs: Int) -> Bool { hasOpen || ended > 0 || copies > 0 || recent || jobs > 0 }
    // This coordinator's auto merges, the running one first, then the line in order.
    static func mergeJobs(_ all: [String: MergeProgress], coordinator: UUID) -> [MergeProgress] {
        all.values.filter { $0.coordinator == coordinator }.sorted { ($0.isQueued ? 1 : 0, $0.queuedAt, $0.path) < ($1.isQueued ? 1 : 0, $1.queuedAt, $1.path) }
    }

    static func recentAutoMerge(_ record: [RoomOrder], now: Date = Date()) -> Bool {
        record.contains { order in
            (order.ended ?? order.at) > now.addingTimeInterval(-86_400) && order.runs.contains { if case .autoMerged = $0.review { return true }; return false }
        }
    }

    var body: some View {
        let _ = rooms.posted   // redraw as soon as an ended order posts its answer
        let chat = discussion.current
        let book = chat.coordinatorOf.flatMap { rooms.books[$0] }
        let orders = book?.orders.filter { $0.coordinator == chat.id } ?? []
        let hasOpen = orders.contains { !$0.state.ended }
        let mergePlan = MergePlanRows.current(rooms, coordinator: chat.id)
        let ended = OrderDockRows.ended(coordinator: chat.id, book: book, conversations: discussion.conversations, plan: mergePlan)
        let (copies, record) = Self.copyLists(orders, open: rooms.openCopies)
        // A copy the app merged by itself in the last day keeps the list, folded, for its Undo.
        let recent = Self.recentAutoMerge(record)
        // Copies the app merges by itself for this coordinator, shown even with no order open (only a job coming or going redraws this).
        let jobs = Self.mergeJobs(rooms.mergeJobs, coordinator: chat.id)
        Group {
            if Self.visible(hasOpen: hasOpen, ended: ended.count, copies: copies.count, recent: recent, jobs: jobs.count) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(jobs) { MergeRow(job: $0, all: Array(rooms.mergeJobs.values)) }
                    if mergePlan != nil { MergePlanDock(room: chat.id, plan: { MergePlanRows.current(rooms, coordinator: chat.id) }, jobs: { Self.mergeJobs(rooms.mergeJobs, coordinator: chat.id) }) }
                    if hasOpen {
                        // Each minute, for the minutes a row shows; everything else redraws it when it changes.
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            let rows = OrderDockRows.rows(coordinator: chat.id, book: book, conversations: discussion.conversations, plan: mergePlan, now: context.date)
                            if !rows.isEmpty || !ended.isEmpty { OrderDockCard(discussion: discussion, coordinator: chat.id, rows: rows, ended: ended, orders: orders) }
                        }
                    } else if !ended.isEmpty {
                        OrderDockCard(discussion: discussion, coordinator: chat.id, rows: [], ended: ended, orders: orders)
                    }
                    if !copies.isEmpty || recent {
                        DisclosureGroup(copies.isEmpty ? L("끝난 사본 기록", "Finished copies") : L("완료된 사본 지시 검토", "Review finished copy orders") + " (\(copies.count))") {
                            // As the orders dock: as tall as its rows, at most ordersMost, then it scrolls.
                            let list = VStack(alignment: .leading, spacing: 8) {
                                ForEach(copies) { order in finishedCopyRow(order, next: OrderDockRows.continuedBy(order, in: orders)) }
                                if !record.isEmpty { records(record) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if CGFloat(copies.count) * (Self.rowHeight + 8) + (record.isEmpty ? 0 : Self.recordHeight) > layout.ordersMost {
                                ScrollView { list }.frame(height: layout.ordersMost)
                            } else { list }
                        }
                        .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10)).padding(.bottom, 2)
                    }
                }
                .id(chat.id)   // Order numbers can repeat across projects.
            }
        }
        .onAppear { rooms.load(coordinator: chat.id); rooms.tidyCopies(coordinator: chat.id) }
        .onChange(of: chat.id) { rooms.load(coordinator: $0); rooms.tidyCopies(coordinator: $0) }
    }

    private func records(_ record: [RoomOrder]) -> some View {
        DisclosureGroup(L("기록", "Record") + " (\(record.count))") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(record) { order in
                    let decided = order.runs.compactMap { run in run.branch == nil ? nil : run.review.map { run.name + " · " + $0.label } }
                    HStack(spacing: 6) {
                        Text("#\(order.id) " + decided.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1).help(order.text)
                        ForEach(order.runs) { run in
                            if case .autoMerged(let sha) = run.review {
                                AutoMergeUndo(discussion: discussion, source: .order(coordinator: order.coordinator, id: order.id, run: run.id), merge: sha)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func finishedCopyRow(_ order: RoomOrder, next: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if Self.failedWithWork(order, open: rooms.openCopies) {
                Text(L("실패 · 남은 변경 있음", "Failed · changes left")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.red)
            }
            HStack(spacing: 8) {
                Button { discussion.open(order.room) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(order.state == .running ? Color.blue : Color.gray).frame(width: 7, height: 7)
                        Text("#\(order.id) " + (order.state == .waiting ? L("대기", "waiting") : order.runs.map(\.name).joined(separator: ", "))).lineLimit(1)
                        Text(OpenRoomBrief.line(order.text, 120)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(order.text)
                OrderDiffMenu(discussion: discussion, order: order)
            }
            if let next {
                Text(OrderDockRows.continuing(next)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.blue)
            }
            // A git error about a copy that is not on disk is no use to the user: tidy records such a run as decided.
            let ghost = order.runs.contains { $0.branch != nil && $0.post == nil && $0.error != nil && $0.root.map { !FileManager.default.fileExists(atPath: $0) } == true }
            let preview = ghost ? "" : OrderDockRows.resultPreview(order)
            if !preview.isEmpty {
                Text(preview).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            OrderReviews(discussion: discussion, order: order)
        }
    }
}

// Which coordinator chats show their orders unfolded, and the Stop all that waits for a yes (no @State, as above). Kept
// while the app runs.
final class OrderDockFold: ObservableObject {
    static let shared = OrderDockFold()
    @Published private(set) var open: Set<UUID> = []
    @Published var stopping: UUID?
    func toggle(_ chat: UUID) { if open.contains(chat) { open.remove(chat) } else { open.insert(chat) } }
}

private struct OrderTierMenu: View {
    let rooms: OpenRooms
    let order: RoomOrder
    var body: some View {
        if let label = order.tierLabel {
            Menu(label) {
                ForEach(Array(order.tierDetails.components(separatedBy: "\n").enumerated()), id: \.offset) { entry in
                    if !entry.element.isEmpty { Text(entry.element) }
                }
                if !order.state.ended {
                    Divider()
                    if order.state == .running { Text(L("다음 시도부터 적용", "Applies on the next attempt")) }
                    Button(L("자동", "Auto")) { set(nil) }
                    ForEach(OrderTier.allCases, id: \.self) { tier in
                        Button(tier.label) { set(tier) }.disabled(tier < order.minimum)
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize().font(.system(size: 11, weight: .medium)).help(order.tierDetails)
        }
    }
    private func set(_ tier: OrderTier?) {
        do { try rooms.changeTier(order.id, room: order.room, coordinator: order.coordinator, tier: tier) }
        catch { OpenRoomDrafts.shared.error[order.room] = error.localizedDescription }
    }
}

struct OrderDockCard: View {
    let discussion: Discussion
    let coordinator: UUID
    let rows: [OrderDockRow]
    var ended: [OrderDockResult] = []
    let orders: [RoomOrder]     // for each row's diff menu and live copy review
    @ObservedObject private var fold = OrderDockFold.shared
    @ObservedObject private var layout = ChatLayout.shared
    // About how tall a row is unfolded: a line, a second one while waiting, and two lines of the order.
    static func height(_ row: OrderDockRow) -> CGFloat { row.state == .waiting ? 64 : 50 }

    var body: some View {
        let open = fold.open.contains(coordinator)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { withAnimation(.easeInOut(duration: 0.15)) { fold.toggle(coordinator) } } label: {
                    HStack(spacing: 6) {
                        Text(OrderDockRows.summary(rows, ended: ended)).font(.system(size: 12, weight: .semibold))
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(open ? L("접기", "Fold") : L("지시 모두 보기", "Show all orders"))
                if !rows.isEmpty {
                    Button(L("모두 멈추기", "Stop all")) { fold.stopping = coordinator }.controlSize(.small)
                        .confirmationDialog(L("지시 \(rows.count)개를 모두 멈출까요?", "Stop all \(rows.count) orders?"),
                                            isPresented: Binding(get: { fold.stopping == coordinator }, set: { if !$0 { fold.stopping = nil } })) {
                            Button(L("모두 멈추기", "Stop all"), role: .destructive) { discussion.openRooms.stopAll(coordinator: coordinator) }
                        } message: {
                            Text(L("하다 만 수정은 폴더에 그대로 남아요.", "Half-done edits stay in their folders."))
                        }
                }
            }
            if !open && !ended.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(ended) { item in compactResultRow(item) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if open {
                let list = VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows) { row($0) }
                    ForEach(ended) { endedRow($0) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                let totalHeight = rows.map(Self.height).reduce(0, +) + CGFloat(ended.count) * 56 + CGFloat(rows.count + ended.count) * 6
                if totalHeight > layout.ordersMost {
                    ScrollView { list }.frame(height: layout.ordersMost)
                } else { list }
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10)).padding(.bottom, 2)
    }

    private func resultColor(_ state: RoomOrder.State) -> Color {
        state == .done ? .green : state == .failed ? .red : .secondary
    }

    private func compactResultRow(_ item: OrderDockResult) -> some View {
        let room = discussion.openRooms.room(item.room, coordinator: coordinator)
        let mark = item.state == .done ? "✓" : item.state == .failed ? "×" : "■"
        return Button { if let room { discussion.open(room.id) } } label: {
            HStack(spacing: 6) {
                Text(mark).font(.system(size: 11, weight: .semibold)).foregroundStyle(resultColor(item.state))
                Text(OrderDockRows.resultHead(item)).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text(item.result).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(item.result)
    }

    private func endedRow(_ item: OrderDockResult) -> some View {
        let room = discussion.openRooms.room(item.room, coordinator: coordinator)
        let order = orders.first { $0.id == item.id }
        let meta = [item.who.isEmpty ? nil : item.who, OrderDockRows.resultStatus(item.state)].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { if let room { discussion.open(room.id) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(resultColor(item.state)).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 0) {
                                Text(OrderDockRows.resultHead(item)).lineLimit(1)
                                if !meta.isEmpty {
                                    Text(" · " + meta).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                                }
                            }
                            if let chip = item.chip { Text(chip).font(.system(size: 10, weight: .semibold)).foregroundStyle(.blue) }
                            Text(item.result).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(item.result)
                if let order {
                    OrderTierMenu(rooms: discussion.openRooms, order: order)
                    OrderDiffMenu(discussion: discussion, order: order)
                }
            }
            if let order { OrderReviews(discussion: discussion, order: order) }
        }
    }

    private func row(_ row: OrderDockRow) -> some View {
        let waiting = row.state == .waiting
        let room = discussion.openRooms.room(row.room, coordinator: coordinator), detail = OrderDockRows.detail(row)
        let order = orders.first { $0.id == row.id }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { if let room { discussion.open(room.id) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(waiting ? Color.gray : Color.blue).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 0) {
                                Text(OrderDockRows.head(row)).lineLimit(1)
                                if !waiting && !detail.isEmpty {
                                    Text(" · " + detail).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                                }
                            }
                            if waiting { Text(detail).foregroundStyle(.secondary).lineLimit(1) }
                            if let chip = row.chip { Text(chip).font(.system(size: 10, weight: .semibold)).foregroundStyle(.blue) }
                            Text(OpenRoomBrief.line(row.prompt, 300)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(row.prompt)
                if let order {
                    OrderTierMenu(rooms: discussion.openRooms, order: order)
                    OrderDiffMenu(discussion: discussion, order: order)
                }
                Menu {
                    Button(L("이 지시 멈추기", "Stop this order")) { try? discussion.openRooms.stop(row.id, coordinator: coordinator, byUser: true) }
                    Button(L("방 열기", "Open room")) { if let room { discussion.open(room.id) } }.disabled(room == nil)
                } label: { Text("⋯") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("이 지시", "This order"))
            }
            if let order { OrderReviews(discussion: discussion, order: order) }
        }
    }
}
