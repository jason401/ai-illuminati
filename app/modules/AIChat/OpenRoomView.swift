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
    @Published var to: [UUID: String] = [:]     // an account; none: the coordinator
    @Published var error: [UUID: String] = [:]
}

// A blank room (docs/OPEN_ROOM_PLAN.md): every post in order, whoever wrote it, and a box to write in it. An answer's
// work (tools, commands, files) is in the agent's own chat, one click away.
struct OpenRoomView: View {
    let discussion: Discussion
    @ObservedObject var rooms: OpenRooms
    let room: Conversation
    @ObservedObject private var drafts = OpenRoomDrafts.shared
    static let shownPosts = 200

    var body: some View {
        let posts = OpenRooms.log(room.id).posts
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if posts.isEmpty {
                            Text(L("아직 아무 글도 없어요. Coordinator가 지시를 내리면 여기에 쌓여요.", "Nothing here yet. The coordinator's orders and the answers appear here."))
                                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 60)
                        }
                        if posts.count > Self.shownPosts {
                            Text(L("앞의 글 \(posts.count - Self.shownPosts)개는 접었어요.", "\(posts.count - Self.shownPosts) earlier posts are not shown.")).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(posts.suffix(Self.shownPosts)) { row($0).id($0.id) }
                        ForEach(working) { run in
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(run.name + L(" 작업 중", " is working")).foregroundStyle(.secondary)
                                if let seat = run.seat { openWork(seat) }
                            }
                            .font(.system(size: 12))
                        }
                    }
                    .frame(maxWidth: 760).padding(.horizontal, 28).padding(.vertical, 20).frame(maxWidth: .infinity)
                }
                .onAppear { if let last = posts.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                .onChange(of: posts.last?.id) { id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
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
                if let seat = post.seat { openWork(seat) }
                Text(ChatTime.stamp(post.at)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if post.kind == .answer && post.failed != true { MarkdownText(text: post.text, size: 14).textSelection(.enabled) }
            else { Text(post.text).font(.system(size: order ? 13 : 14)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            if post.kind == .order, let number = post.order,
               let item = rooms.books.values.lazy.compactMap({ $0.order(number) }).first(where: { $0.room == room.id }) {
                OrderReviews(discussion: discussion, order: item)
            }
        }
        .padding(order || post.kind == .user ? 10 : 0)
        .background(RoundedRectangle(cornerRadius: 10).fill(order || post.kind == .user ? Color.primary.opacity(0.05) : .clear))
    }

    @ViewBuilder private func openWork(_ seat: UUID) -> some View {
        if discussion.conversations.contains(where: { $0.id == seat }) {
            Button(L("작업 보기", "See the work")) { discussion.open(seat) }.buttonStyle(.link).font(.system(size: 11))
        }
    }

    private var box: some View {
        let able = room.openRoom.map { rooms.agents($0.coordinator) } ?? []
        let to = drafts.to[room.id].flatMap { id in able.first { $0.id == id } }
        let text = Binding(get: { drafts.text[room.id] ?? "" }, set: { drafts.text[room.id] = $0 })
        return VStack(alignment: .leading, spacing: 8) {
            if let error = drafts.error[room.id] { Text(error).font(.caption).foregroundStyle(.red) }
            TextField(to == nil ? L("Coordinator에게 말하기", "Write to the coordinator") : L("\(discussion.label(to!))에게 바로 지시하기", "Give \(discussion.label(to!)) an order"), text: text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...8).onSubmit(send)
            HStack {
                Menu(to.map(discussion.label) ?? "Coordinator") {
                    Button("Coordinator") { drafts.to[room.id] = nil }
                    ForEach(able, id: \.id) { account in Button(discussion.label(account)) { drafts.to[room.id] = account.id } }
                }
                .menuStyle(.borderlessButton).fixedSize()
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

    private func send() {
        let text = (drafts.text[room.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        drafts.error[room.id] = rooms.userSays(text, to: drafts.to[room.id], room: room.id)
        if drafts.error[room.id] == nil { drafts.text[room.id] = "" }
    }
}

// One order may have several agents. A reused copy has a different base from the current order.
private struct OrderDiffMenu: View {
    let discussion: Discussion
    let order: RoomOrder

    var body: some View {
        let runs = order.runs.filter { $0.base != nil && $0.root != nil && $0.review != .discarded }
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
                if let seat = run.seat, let base = run.base,
                   let tree = discussion.conversations.first(where: { $0.id == seat })?.seatOf?.tree,
                   tree.path == run.root, tree.branch == run.branch,
                   run.review?.finished == true || discussion.openRooms.books[project.groupKey]?.orders.last(where: {
                       $0.runs.contains { $0.branch == tree.branch }
                   })?.id == order.id {
                    let ref = DiffTarget.Order(coordinator: order.coordinator, id: order.id, run: run.id)
                    let label = "#\(order.id) · " + run.name
                    let target = DiffTarget(root: tree.path, source: .orderRun(base: base), label: label, order: ref)
                    CopyReview(discussion: discussion, project: project, tree: tree, target: target,
                               decision: run.review, running: !order.state.ended, name: label)
                }
            }
        }
    }
}

// Finished orders stay reachable. For reused copies the latest order owns the buttons in this dock.
struct OpenRoomDock: View {
    let discussion: Discussion
    @ObservedObject var rooms: OpenRooms

    var body: some View {
        let chat = discussion.current
        let orders = chat.coordinatorOf.flatMap { rooms.books[$0]?.orders.filter { $0.coordinator == chat.id } } ?? []
        let open = orders.filter { !$0.state.ended }
        let copies = orders.filter { $0.state.ended && $0.runs.contains { $0.branch != nil } }
        Group {
            if !open.isEmpty || !copies.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        if !open.isEmpty {
                            Text(L("진행 중인 지시 \(open.count)", "Orders at work: \(open.count)")).bold()
                            Spacer()
                            Button(L("모두 멈추기", "Stop all")) { rooms.stopAll(coordinator: chat.id) }.controlSize(.small)
                        }
                    }
                    if !open.isEmpty {
                        ScrollView {
                            LazyVStack(alignment: .leading) {
                                ForEach(open) { order in row(order) }
                            }
                        }.frame(maxHeight: 148)
                    }
                    if !copies.isEmpty {
                        DisclosureGroup(L("완료된 사본 지시 검토", "Review finished copy orders")) {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    ForEach(copies.reversed()) { order in row(order) }
                                }
                            }.frame(height: 200)
                        }.id(chat.id)
                    }
                }
                .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10)).padding(.bottom, 2)
            }
        }
        .onAppear { rooms.load(coordinator: chat.id) }
        .onChange(of: chat.id) { rooms.load(coordinator: $0) }
    }

    private func row(_ order: RoomOrder) -> some View {
        VStack(alignment: .leading, spacing: 3) {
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
            OrderReviews(discussion: discussion, order: order)
        }
    }
}
