import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// The chat window's sidebar, pinned beside the chat or sliding over it (ChatView). It observes the shared objects it
// reads itself, so a TODO, fold or inbox change redraws the sidebar, not the whole window. Of the chat state it observes
// only SidebarFeed, so streamed text, typing and scrolling do not redraw it; `discussion` is for actions and for the
// conversations behind the summary (docs/AICHAT_INTERNAL_PLAN.md section 13).
// ChatView makes it again on every chat change; it is Equatable (ChatView adds .equatable()) so that keeps its body:
// SwiftUI cannot compare the @StateObject and @AppStorage, and the body ran once per streamed piece before
// (docs/aichat-split-measure.md "사이드바 다시 그리기").
struct ChatSidebar<Model: ChatSettings>: View, Equatable {
    static func == (a: Self, b: Self) -> Bool { a.discussion === b.discussion && a.feed === b.feed && a.model === b.model }
    let discussion: Discussion
    @ObservedObject var feed: SidebarFeed
    @ObservedObject var model: Model

    @ObservedObject private var sync = DeviceSync.shared
    @ObservedObject private var connect = MacConnect.shared
    @ObservedObject private var approvals = ProjectCenter.shared
    @ObservedObject private var knowledge = KnowledgeInbox.shared
    @ObservedObject private var outside = InboxOutside.shared   // the inbox's sign-ins (the bell counts them)
    @ObservedObject private var folds = SidebarFold.shared
    @ObservedObject private var folderSources = FolderSources.shared
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var projectInfo = ProjectInfoStore.shared
    @StateObject private var hoverOwner = SidebarRowHoverOwner()
    @AppStorage(AIColors.revisionKey, store: .app) private var aiColorsRevision = 0   // an AI's color changed: redraw
    // Blank-room work in hidden seat chats and between them (ProjectActivity): the feed has only chats answering now.
    @StateObject private var activityOwner = SidebarActivity()
    private var activity: OpenRooms.Shown { activityOwner.shown }
    private var sidebarHover: SidebarRowHover { hoverOwner.hover }

    // Time passing publishes nothing: redraw at midnight (date tooltips) and when a closed split's Done expires.
    var body: some View {
        SidebarCount.body += 1
        let expiries = feed.state.rows.compactMap { row -> Date? in
            guard row.splitBadge == .done, let split = discussion.splitRecords[row.id]?.last, split.closed else { return nil }
            return SplitBoard.doneEnds(split)
        }
        return TimelineView(SidebarClock(expiries: expiries)) { _ in SidebarCount.timed { sidebar() } }
            .onReceive(discussion.openRooms.$shownActivity) { if $0 != activityOwner.shown { activityOwner.shown = $0 } }
            // Opening a blank room shows its results: the coordinator's "결과 도착" mark drops them.
            .onChange(of: feed.state.currentID) { discussion.openRooms.opened(room: $0) }
    }

    // Pinned, Working and Unread stay above the project and recent chat list.
    private func sidebar() -> some View {
        let state = feed.state
        let chats = discussion.listedConversations.filter {
            $0.hasContent && (!state.sidebarSearching || ChatSearch.passes($0, side: state.searchSide, kind: state.searchKind))
        }
        let query = state.sidebarSearching ? state.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        // Searching lists chats on their own, newest first: no projects, folders or pins.
        let grouped = state.sidebarSearching
            ? (projects: [], loose: [])
            : SidebarProjects.group(chats, todo: todos.snapshot, pinned: folds.pinnedProjects, names: projectInfo.names)
        return VStack(alignment: .leading, spacing: 0) {
            // The toolbar above is macOS's own; it moves the window (no drag view of ours there). Pinned and peeking start
            // alike, the first row right under the toolbar.
            Color.clear.frame(height: 6)
            VStack(alignment: .leading, spacing: 1) {
                ChatApp.screens.assistantRow(discussion)
                SidebarRow(hover: sidebarHover, title: L("새 대화", "New chat"), symbol: "square.and.pencil") {
                    discussion.viewingAssistant = false
                    discussion.newConversation()
                }
                    .contextMenu { EnterpriseLockButtons(discussion: discussion, room: nil) }
                if state.sidebarSearching {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(.secondary).frame(width: 18)
                        TextField(L("대화 검색", "Search chats"), text: Binding(get: { feed.state.sidebarSearch }, set: { discussion.navigation.sidebarSearch = $0 }))
                            .textFieldStyle(.plain)
                        Button(action: {
                            discussion.navigation.sidebarSearching = false; discussion.navigation.sidebarSearch = ""
                            discussion.navigation.searchSide = .all; discussion.navigation.searchKind = .all
                        }) { Image(systemName: "xmark.circle.fill").frame(width: 22, height: 22) }
                            .buttonStyle(.plainHit).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    ChatSearchFilters(discussion: discussion)
                } else {
                    SidebarRow(hover: sidebarHover, title: L("검색", "Search"), symbol: "magnifyingglass") { discussion.navigation.sidebarSearching = true }
                }
                inboxRow
            }
            .padding(.horizontal, 10)
            // Other chats stay usable while one answers (Discussion.maxRunning at once).
            .disabled(state.importingMaterials)
            // Expanded lists share the scroll area so their controls stay reachable in a short window.
            Divider().padding(.top, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if !state.sidebarSearching {
                        pinnedChats(SidebarProjects.pinned(grouped), projects: grouped.projects)
                        workingChats
                        unreadChats
                    }
                    if state.sidebarSearching {
                        searchResults(query, in: chats)
                    } else {
                        SidebarHeader(title: L("프로젝트", "Projects"), fold: "projects", badge: todos.waitingForUser) { addProjectMenu }
                        if !folds.isFolded("projects") { ChatApp.screens.boardRow(discussion) }
                        if folds.isFolded("projects") {
                        } else if grouped.projects.isEmpty {
                            Button(action: { discussion.linkProjectFromSidebar() }) {
                                Label(L("프로젝트 추가", "Add a project"), systemImage: "folder.badge.plus")
                                    .font(.system(size: 12)).foregroundColor(.secondary)
                                    .padding(.horizontal, 10).frame(height: 28, alignment: .leading)
                            }
                            .buttonStyle(.plainHit).disabled(state.running || state.importingMaterials)
                        } else {
                            let listed = folds.listedProjects(grouped.projects, open: state.listedOpen)
                            ForEach(listed) { projectGroup($0, projects: grouped.projects) }
                            folds.moreRow("projects", total: grouped.projects.count, listed: listed.count)
                        }
                        SpaceSidebarSection(discussion: discussion); sharedFolders
                        // Loose pinned chats stay at the top of Recents too.
                        let recents = grouped.loose
                        if !recents.isEmpty {
                            SidebarHeader(title: L("최근", "Recents"), fold: "recents")
                            if !folds.isFolded("recents") {
                                // The newest page (and the open chat, or the chat of the open meeting).
                                let listed = SidebarFold.listed(recents, limit: folds.limit("recents"), open: state.listedOpen)
                                ForEach(listed) { chatGroup($0, projects: grouped.projects) }
                                folds.moreRow("recents", total: recents.count, listed: listed.count)
                            }
                        }
                    }
                    // Their "n min ago" tooltips count on with the clock.
                    if sync.settings.enabled { TimelineView(.everyMinute) { _ in VStack(alignment: .leading, spacing: 1) { otherMacs } } }
                }
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 12)
            }
            // The scroll view fills the rest, so this line is where its rows are clipped.
            .frame(minHeight: 48, maxHeight: .infinity)
            Divider()
            // Settings: what Manage chats held (iPhone access, deleting every chat) is in its Chat tab now.
            HStack {
                Button(action: { ChatApp.screens.openSettings() }) {
                    Label(L("설정", "Settings"), systemImage: "gearshape").font(.system(size: 12))
                }
                .buttonStyle(.plainHit)
                .foregroundColor(.secondary)
                .help(L("설정 열기 (iPhone 연결, 대화 전부 지우기는 채팅 탭에 있어요)", "Open Settings (Connect iPhone and Delete all chats are in the Chat tab)"))
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: ChatViewSize.sidebarWidth)
        .background(Color.primary.opacity(0.035))
        // Other words or filters start the list again at its first page.
        .onChange(of: state.sidebarSearch) { _ in folds.showLess(Self.searchFold) }
        .onChange(of: state.sidebarSearching) { _ in folds.showLess(Self.searchFold) }
        .onChange(of: state.searchSide) { _ in folds.showLess(Self.searchFold) }
        .onChange(of: state.searchKind) { _ in folds.showLess(Self.searchFold) }
    }

    // While searching: the newest chats before a word is typed, then the newest that have every word; a page at a time.
    private static var searchFold: String { "search" }
    @ViewBuilder private func searchResults(_ query: String, in chats: [Conversation]) -> some View {
        let found = ChatSearch.newest(query, in: chats, limit: folds.limit(Self.searchFold))
        if query.isEmpty {
            SidebarHeader(title: L("최근", "Recent")) { EmptyView() }
        } else {
            SidebarHeader(title: L("검색 결과", "Results")) {
                Text("\(found.total)").font(.system(size: 10)).monospacedDigit().foregroundColor(.secondary)
            }
        }
        if found.results.isEmpty {
            Text(query.isEmpty ? L("대화가 없어요", "No chats") : L("찾은 대화가 없어요", "No chats found"))
                .font(.system(size: 12)).foregroundColor(.secondary).padding(.horizontal, 10)
        }
        ForEach(found.results) { result in
            let key = "search." + result.id.uuidString
            ChatSearchRow(result: result, conversation: chats.first { $0.id == result.id },
                          selected: result.id == feed.state.currentID && feed.state.remoteID == nil,
                          hover: sidebarHover, key: key)
                .onTapGesture { discussion.openResult(result) }
                .onHover { inside in sidebarHover.set(key, inside) }
                .help(dateText(result.updatedAt))
                .disabled(feed.state.importingMaterials)
        }
        folds.moreRow(Self.searchFold, total: found.total, listed: found.results.count)
    }

    @ViewBuilder private func pinnedChats(_ chats: [Conversation], projects: [ProjectGroup]) -> some View {
        if !chats.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                SidebarHeader(title: L("고정됨", "Pinned"), fold: "pinned")
                if !folds.isFolded("pinned") {
                    let page = SidebarFold.listedChats(chats, limit: folds.limit("pinned"), open: nil)
                    ForEach(page.rows) { chatGroup($0, projects: projects) }
                    folds.moreRow("pinned", total: page.total, listed: page.listed)
                }
            }
        }
    }

    // Working keeps its existing height and row cap.
    private func fixedSidebarRows<Rows: View>(rowHeight: CGFloat, maxRows: Int, @ViewBuilder rows: () -> Rows) -> some View {
        CappedSidebarRows(rowHeight: rowHeight, maxHeight: CGFloat(maxRows) * (rowHeight + 1) - 1, rows: rows)
    }

    // Shortcuts to the chats answering now; hidden when none.
    // Opening one selects it in its own list below too (the same currentID).
    @ViewBuilder private var workingChats: some View {
        let state = feed.state
        // A coordinator whose orders are still going is listed too, though it does not answer itself (ProjectActivity).
        let working = WorkingChats.list(conversations: discussion.conversations, running: state.runningRooms.union(activity.coordinators.filter { $0.value.orders > 0 }.keys),
                                        stopping: state.stoppingRooms, todo: todos.snapshot, names: projectInfo.names)
        let rooms = activity.projects.values.reduce(ProjectActivity(), +)
        if !working.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                SidebarHeader(title: L("작업 중", "Working"), fold: "working") {
                    // Seats take no place of the chats' (maxRunning): their agents are counted after it.
                    Text("\(state.runningRooms.filter { SeatRuns.shared.run(seat: $0) == nil }.count)/\(Discussion.maxRunning)" + (rooms.agents > 0 ? " · " + L("Agent \(rooms.agents)", "Agents \(rooms.agents)") : ""))
                        .font(.system(size: 10).monospacedDigit()).foregroundColor(.secondary)
                        .help(L("동시에 \(Discussion.maxRunning)개 대화까지 답할 수 있어요", "Up to \(Discussion.maxRunning) chats can answer at once")
                              + (rooms.summary.isEmpty ? "" : "\n" + L("백지 방: ", "Blank rooms: ") + rooms.summary))
                }
                if !folds.isFolded("working") {
                    // At most maxRunning rows (a meeting or attachments can add more); the rest as "+n".
                    fixedSidebarRows(rowHeight: ChatViewSize.sidebarCompactRowHeight, maxRows: Discussion.maxRunning) {
                        ForEach(working.prefix(Discussion.maxRunning)) { workingRow($0) }
                    }
                    if working.count > Discussion.maxRunning {
                        Text(L("+\(working.count - Discussion.maxRunning)개 더", "+\(working.count - Discussion.maxRunning) more"))
                            .font(.system(size: 11)).foregroundColor(.secondary).padding(.leading, 28).frame(height: 20)
                    }
                }
            }
            .disabled(state.importingMaterials)
        }
    }

    @ViewBuilder private var unreadChats: some View {
        let chats = UnreadChats.list(conversations: discussion.conversations, unread: discussion.unreadRooms,
                                    running: feed.state.runningRooms, todo: todos.snapshot, names: projectInfo.names)
        if !chats.isEmpty {
            let key = "unread"
            VStack(alignment: .leading, spacing: 1) {
                SidebarHeader(title: L("안 읽음", "Unread"), fold: key) {
                    Button(L("모두 읽음", "Mark all read")) { discussion.markSeen(chats.map(\.id)) }
                        .buttonStyle(.plainHit).font(.system(size: 11)).foregroundColor(.accentColor)
                    Text("\(chats.count)").font(.system(size: 10)).monospacedDigit().foregroundColor(.secondary)
                }
                if !folds.isFolded(key) {
                    let listed = chats.prefix(folds.limit(key))
                    ForEach(listed) { unreadRow($0) }
                    folds.moreRow(key, total: chats.count, listed: listed.count)
                }
            }
        }
    }

    private func unreadRow(_ chat: UnreadChat) -> some View {
        let key = "unread." + chat.id.uuidString
        let coordinator = chat.conversation.coordinatorOf != nil
        let title = chat.conversation.displayTitle(projectName: chat.project)
        return Button(action: { discussion.open(chat.id) }) {
            HStack(spacing: ChatViewSize.sidebarChatSpacing) {
                Group {
                    if chat.failed {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundColor(.orange)
                    } else {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                    }
                }
                .frame(width: ChatViewSize.sidebarChatIconWidth)
                Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                // A coordinator's name already ends with its project.
                if let project = chat.project, !coordinator {
                    Text(project).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1)
                        .frame(maxWidth: 72, alignment: .trailing)
                }
            }
            .font(.system(size: 12)).padding(.horizontal, ChatViewSize.chatRowInset(depth: 0)).frame(height: ChatViewSize.sidebarCompactRowHeight)
            .background(SidebarHoverBackground(hover: sidebarHover, key: key))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .onHover { sidebarHover.set(key, $0) }
        .help(chat.failed ? L("작업 실패 · ", "Failed · ") + title : title)
        .contextMenu { Button(L("읽음으로 표시", "Mark as read")) { discussion.markSeen(chat.id) } }
    }

    // The red badge counts what blocks work, like the Dock. The second number counts requests and reviews.
    private var inboxRow: some View {
        let inbox = Inbox.of(discussion)
        return Button(action: { discussion.toggleInbox() }) {
            HStack(spacing: 8) {
                Image(systemName: inbox.blocked.isEmpty ? "bell" : "bell.badge").frame(width: 18)
                    .foregroundColor(inbox.blocked.isEmpty ? nil : .red)
                Text(L("알림함", "Inbox"))
                Spacer()
                if !inbox.blocked.isEmpty {
                    Text("\(inbox.blocked.count)").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white)
                        .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16).background(Color.red, in: Capsule())
                }
                if !inbox.check.isEmpty {
                    Text("\(inbox.check.count)").font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10).frame(height: 30)
            .background(SidebarHoverBackground(hover: sidebarHover, key: "row.inbox", selected: feed.state.inboxShown, hoverOpacity: 0.06))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .onHover { sidebarHover.set("row.inbox", $0) }
        .help(L("알림함 · 막힘 \(inbox.blocked.count) · 응답·검토 필요 \(inbox.check.count)",
                "Inbox · \(inbox.blocked.count) blocked · \(inbox.check.count) to reply to or review"))
        .accessibilityLabel(L("알림함", "Inbox"))
    }

    private func workingRow(_ chat: WorkingChat) -> some View {
        let id = chat.conversation.id
        let key = "working." + id.uuidString
        let selected = feed.state.selected(id)
        let coordinator = chat.conversation.coordinatorOf != nil
        let title = chat.conversation.displayTitle(projectName: chat.project)
        let rooms = activity.coordinators[id] ?? ProjectActivity()
        return HStack(spacing: 6) {
            if chat.stopping {
                Image(systemName: "stop.circle").font(.system(size: 10)).foregroundColor(.secondary).frame(width: 14)
            } else {
                RunningRing(color: answering(id)).frame(width: 14)
            }
            Text(chat.todo && title.hasPrefix("TODO · ") ? String(title.dropFirst("TODO · ".count)) : title)
                .lineLimit(1).truncationMode(.tail)
                .foregroundColor(chat.stopping ? .secondary : RunningRing.titleColor)
                .frame(maxWidth: .infinity, alignment: .leading)
            if chat.stopping {
                Text(L("멈추는 중", "Stopping")).font(.system(size: 10)).foregroundColor(.secondary)
            } else {
                // Short, so the title keeps most of the row: a TODO mark, then the project's name.
                if chat.todo {
                    Image(systemName: "checkmark.square").font(.system(size: 9)).foregroundColor(.secondary).help(L("TODO 작업방", "TODO chat"))
                }
                if let project = chat.project, !coordinator {
                    Text(project).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: 72, alignment: .trailing)
                } else if !rooms.headline.isEmpty {
                    Text(rooms.headline).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1).fixedSize()
                }
            }
        }
        .font(.system(size: 12))
        .padding(.leading, 10).padding(.trailing, 10).frame(height: ChatViewSize.sidebarCompactRowHeight)
        .background(SidebarHoverBackground(hover: sidebarHover, key: key, selected: selected))
        .contentShape(Rectangle())
        .onTapGesture { discussion.open(id) }
        .onHover { inside in sidebarHover.set(key, inside) }
        .help(chat.stopping ? L("멈추는 중 · ", "Stopping · ") + title
              : feed.state.runningRooms.contains(id) || rooms.line.isEmpty ? L("답하는 중 · ", "Answering · ") + title : title + " · " + rooms.line)
        .accessibilityAddTraits(.isButton)
    }

    // Projects header +: make a new Git project or an empty one, or link an existing folder (Git → code project, otherwise documents).
    private var addProjectMenu: some View {
        Menu {
            Button(L("빈 프로젝트… (Git·기존 폴더 없이)", "Empty project… (no Git, no existing folder)")) { discussion.newEmptyProject() }
            Button(L("새 프로젝트… (Git·GitHub)", "New project… (Git and GitHub)")) { discussion.newProjectFromMenu() }
            Button(L("기존 폴더 연결… (Git 저장소 또는 문서 폴더)", "Link a folder… (Git repository or documents)")) { discussion.linkProjectFromSidebar() }
        } label: {
            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundColor(.secondary)
        .help(L("프로젝트 추가", "Add a project"))
        .accessibilityLabel(L("프로젝트 추가", "Add project"))
        .disabled(feed.state.running || feed.state.importingMaterials)
    }

    // The same items in the ⋯ menu and on right-click.
    @ViewBuilder private func chatMenu(_ conversation: Conversation, projects: [ProjectGroup]) -> some View {
        // One coordinator per project: its name is fixed (ConversationStore.rename refuses it too).
        Button(L("이름 바꾸기…", "Rename…")) { discussion.rename(conversation.id) }
            .disabled(conversation.coordinatorOf != nil)
            .help(conversation.coordinatorOf != nil ? L("프로젝트마다 하나 있는 채팅이라 이름이 고정돼요", "This chat is one per project, so its name is fixed") : "")
        // A project chat too: pinned, it shows in Pinned at the top and stays in its folder.
        Button(conversation.pinned == true ? L("고정 해제", "Unpin") : L("맨 위에 고정", "Pin to top")) { discussion.togglePin(conversation.id) }
        moveMenu(conversation, projects: projects)
        if let todo = Discussion.todoToFinish(room: conversation.id, in: todos.snapshot) {
            Button(L("완료로 표시", "Mark as done")) { discussion.markTodoDone(todo.id) }
        }
        Button(L("이 대화 폴더 열기", "Show this chat's folder")) { discussion.openChatFolder(conversation.id) }
        if sync.settings.enabled && !sync.settings.shareAll {
            Button(conversation.shareToDevices == true ? L("다른 기기에서 숨기기", "Hide on other Macs") : L("다른 기기에 보이기", "Show on other Macs")) {
                discussion.toggleShareToDevices(conversation.id)
            }
        }
        Divider()
        Button(L("대화 삭제…", "Delete chat…"), role: .destructive) { discussion.delete(conversation.id) }
            .disabled(feed.state.stoppingJobsForDeletion || feed.state.runningRooms.contains(conversation.id))
    }

    // The same as dragging the chat onto a project folder: the projects it can go into.
    @ViewBuilder private func moveMenu(_ conversation: Conversation, projects: [ProjectGroup]) -> some View {
        let mode = feed.state.row(conversation.id)?.mode ?? discussion.configuration(of: conversation.id).mode
        let targets = projects.filter {
            SidebarProjects.moveRefusal(conversation, into: $0, todo: todos.snapshot, running: false, mode: mode) == nil
        }
        if !targets.isEmpty {
            Menu(L("프로젝트로 옮기기", "Move to project")) {
                ForEach(targets) { group in Button(group.name) { discussion.moveChat(conversation.id, into: group) } }
            }
            .disabled(feed.state.runningRooms.contains(conversation.id))
        }
    }

    // A chat that may be dragged onto a project folder: not a TODO's chat (it stays with its TODO).
    private func draggable(_ conversation: Conversation, todo: TodoItem.State?) -> Bool {
        conversation.hasContent && todo == nil && conversation.meetingOf == nil && !todos.snapshot.items.contains { $0.room == conversation.id }
    }

    // A chat dragged over a project folder outlines it; dropped, the chat joins the project (unfolded to show it).
    private func dropTargeted(_ project: String) -> Binding<Bool> {
        Binding(get: { folds.dropProject == project },
                set: { inside in
                    if inside { folds.dropProject = project } else if folds.dropProject == project { folds.dropProject = nil }
                })
    }
    private func dropChat(_ providers: [NSItemProvider], into group: ProjectGroup) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
        let key = "project." + group.id
        _ = provider.loadObject(ofClass: NSString.self) { item, _ in
            guard let text = item as? String, text.hasPrefix(SidebarProjects.dragPrefix),
                  let id = UUID(uuidString: String(text.dropFirst(SidebarProjects.dragPrefix.count))) else { return }
            DispatchQueue.main.async {
                if discussion.moveChat(id, into: group), folds.isFolded(key) { folds.toggle(key) }
            }
        }
        return true
    }

    // A project folder: click to open its TODO board, double-click or the chevron to fold or unfold, + for a new chat in it,
    // right-click to pin. Inside: answering chats, ongoing TODOs, regular chats, and any finished chat in view.
    @ViewBuilder private func projectGroup(_ group: ProjectGroup, projects: [ProjectGroup]) -> some View {
        let state = feed.state
        let open = !folds.isFolded("project." + group.id)
        let openTodo = state.openTodoChat
        projectRow(group, open: open)
        if open || group.todoRooms.contains(where: { $0.id == openTodo }) {
            let todoIDs = Set(group.todoRooms.map(\.id))
            let running = state.runningRooms.union(state.runningTodoRooms.intersection(todoIDs))
            let rooms = SidebarProjects.runningFirst(group, todo: todos.snapshot, running: running,
                                                     groupPieces: true)
            if open {
                let key = SidebarFold.projectChatsPrefix + group.id
                let rest = rooms.going + rooms.chats
                // Keep the finish row in view for an open piece.
                let parent = rooms.pieces.first { $0.value.rows.contains { $0.id == openTodo } }?.key
                let listed = folds.projectChats(key, running: rooms.running, rest: rest, open: parent ?? state.listedOpen)
                ForEach(listed) { room in
                    if todoIDs.contains(room.id) { todoRoom(room, pieces: rooms.pieces[room.id], projects: projects) }
                    else { chatGroup(room, depth: 1, projects: projects) }
                }
                folds.moreRow(key, total: rooms.running.count + rest.count, listed: listed.count, depth: 1)
            }
            ForEach(SidebarProjects.visibleFinished(rooms.finished, pieces: rooms.pieces, open: openTodo,
                                                     searching: false)) {
                todoRoom($0, pieces: rooms.pieces[$0.id], contextOnly: true, projects: projects)
            }
        }
    }

    private func todoRoom(_ room: Conversation, pieces: TodoPieceGroup?, contextOnly: Bool = false, projects: [ProjectGroup]) -> some View {
        chatGroup(room, depth: 1, todo: todos.snapshot.items.first { $0.room == room.id }?.state, pieceNumber: nil, projects: projects) {
            if let pieces { todoPieces(pieces, parent: room.id, contextOnly: contextOnly, projects: projects) }
        }
    }

    @ViewBuilder private func todoPieces(_ pieces: TodoPieceGroup, parent: UUID, contextOnly: Bool, projects: [ProjectGroup]) -> some View {
        let current = feed.state.openTodoChat
        let running = feed.state.runningTodoRooms
        let automatic = pieces.rows.contains { $0.id == current || running.contains($0.id) }
        let shown = !contextOnly && folds.piecesShown(parent, automatically: automatic)
        if !contextOnly {
            Button(action: { folds.togglePieces(parent, automatically: automatic) }) {
                HStack(spacing: 5) {
                    Image(systemName: shown ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold)).frame(width: 14)
                    Image(systemName: "list.number").font(.system(size: 10)).frame(width: 14)
                    Text(L("조각 \(pieces.total)개 · \(pieces.finished)/\(pieces.total) 끝남",
                           "\(pieces.total) pieces · \(pieces.finished)/\(pieces.total) done"))
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 12)).foregroundColor(.secondary)
                .padding(.leading, 28).padding(.trailing, 10).frame(minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            .accessibilityValue(shown ? L("펼쳐짐", "Expanded") : L("접힘", "Collapsed"))
        }
        let key = "todo-pieces." + parent.uuidString
        let rows = SidebarProjects.visiblePieces(pieces, open: current, contextOnly: contextOnly, expanded: shown)
        let listed = SidebarFold.listed(rows, limit: folds.limit(key), open: current)
        ForEach(listed) {
            chatGroup($0.chat, depth: 2, todo: $0.state, pieceNumber: $0.number, projects: projects)
        }
        if shown { folds.moreRow(key, total: rows.count, listed: listed.count, depth: 2) }
    }

    private func projectRow(_ group: ProjectGroup, open: Bool) -> some View {
        let key = "project." + group.id
        let rooms = Set((group.chats + group.todoRooms).map(\.id))
        let waiting = SidebarProjects.waiting(todos.snapshot, lists: group.lists)
        let state = feed.state
        let selected = state.viewingBoard && state.boardProject == group.id
        let todoCount = todos.snapshot.items.filter { group.lists.contains($0.listID) && $0.state != .done && $0.state != .cancelled }.count
        return HStack(spacing: 5) {
            Button(action: { folds.toggle(key) }) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundColor(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 22, height: 22)
            }
            .buttonStyle(.plainHit).padding(.leading, -6).padding(.trailing, -6)
            .help(open ? L("접기", "Fold") : L("펼치기", "Unfold"))
            ProjectFolderIcon(open: open, git: SidebarProjects.isGit(group))
            // A chat of it answering: a ring right after the name (the name shortens first, the ring stays),
            // in the answering AI's color, or a neutral one when AIs of different kinds answer.
            // Its blank rooms' agents answer in hidden seat chats, which are in no list here: ProjectActivity says so, folded too.
            let work = activity.projects[group.id] ?? ProjectActivity()
            HStack(spacing: 5) {
                Text(group.name).lineLimit(1).truncationMode(.tail)
                if !state.runningRooms.isDisjoint(with: rooms) {
                    let kinds = Set(state.runningRooms.intersection(rooms).map { answering($0) })
                    RunningRing(color: kinds.count == 1 ? kinds.first! : nil)
                        .help(L("이 프로젝트의 채팅이 답하는 중", "A chat of this project is answering") + (work.summary.isEmpty ? "" : "\n" + work.summary))
                } else if !work.isEmpty {
                    RunningRing(color: nil).help(L("이 프로젝트의 백지 방: ", "This project's blank rooms: ") + work.summary)
                }
                if !work.headline.isEmpty {
                    Text(work.headline).font(.system(size: 10, weight: .regular)).foregroundColor(.secondary).lineLimit(1).fixedSize()
                        .help(work.summary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LockBadge(lock: SidebarProjects.lock(of: group, todo: todos.snapshot))
            if group.pinned { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundColor(.secondary).help(L("고정된 프로젝트", "Pinned project")) }
            if waiting > 0 {
                Text("\(waiting)").font(.system(size: 10, weight: .semibold)).foregroundColor(.white)
                    .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16).background(Color.orange, in: Capsule())
                    .help(L("네 결정이나 확인을 기다리는 TODO", "TODOs waiting for your decision or check"))
            }
            // Folded: what is going on inside still shows.
            if !open {
                if approvals.requests.contains(where: { rooms.contains($0.room) }) {
                    Circle().fill(Color.orange).frame(width: 7, height: 7).help(L("허가를 기다려요", "Waiting for approval"))
                }
            }
            if let binding = group.bindings.first {
                SidebarHoverOnly(hover: sidebarHover, key: key) {
                    // Hit area 30x30 (the whole row height), laid out as 20pt like before so nothing moves;
                    // more on the left would cover the badge and pin.
                    Button(action: { newChat(in: group, binding) }) { Image(systemName: "square.and.pencil").font(.system(size: 11)).frame(width: 30, height: 30) }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .padding(.leading, -4).padding(.trailing, -6)
                        .help(L("이 프로젝트에 새 대화", "New chat in this project"))
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 10).frame(height: 30)
        .background(SidebarHoverBackground(hover: sidebarHover, key: key, selected: selected))
        // A chat dragged over it: outlined; dropped, it joins this project.
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).opacity(folds.dropProject == group.id ? 1 : 0))
        .contentShape(Rectangle())
        .onDrop(of: [UTType.text], isTargeted: dropTargeted(group.id)) { providers in dropChat(providers, into: group) }
        // A click opens its board and leaves the fold alone; a double click (or the chevron) folds or unfolds it.
        .onTapGesture(count: 2) {
            if !selected { discussion.openBoard(project: group.id) }
            folds.toggle(key)
        }
        .onTapGesture { if !selected { discussion.openBoard(project: group.id) } }
        .onHover { inside in sidebarHover.set(key, inside) }
        .help((group.bindings.map(\.root) + [todoCount > 0 ? L("눌러서 프로젝트 정보·할 일 보드 (할 일 \(todoCount))", "Click for the project info and TODO board (\(todoCount) TODOs)")
                                                             : L("눌러서 프로젝트 정보·할 일 보드", "Click for the project info and TODO board")]).joined(separator: "\n"))
        .contextMenu {
            if let binding = group.bindings.first { Button(L("이 프로젝트에 새 대화", "New chat in this project")) { newChat(in: group, binding) } }
            if CoordinatorCenter.enabled, let binding = group.bindings.first(where: { !$0.isFolderless && !$0.isDocuments }) {
                Button(L("Coordinator 열기", "Open Coordinator")) {
                    discussion.openCoordinator(project: binding)
                    if folds.isFolded("project." + group.id) { folds.toggle("project." + group.id) }
                }
            }
            Button(L("프로젝트 정보", "Project info")) { discussion.openBoard(project: group.id, tab: .info) }
            Button(L("할 일 보드", "TODO board")) { discussion.openBoard(project: group.id, tab: .todo) }
            Button(L("이름 바꾸기…", "Rename…")) { ChatApp.screens.renameProject(group.id, group.name) }
            Button(group.pinned ? L("프로젝트 고정 해제", "Unpin project") : L("프로젝트 맨 위에 고정", "Pin project to top")) { folds.togglePin(group.id) }
            if let lock = SidebarProjects.lock(of: group, todo: todos.snapshot) {
                Text(lock.isPersonal ? L("🔒 개인 프로젝트 (해제할 수 없어요)", "🔒 Personal project (cannot be undone)")
                                     : L("🔒 \(lock.name) Enterprise 프로젝트 (해제할 수 없어요)", "🔒 \(lock.name) Enterprise project (cannot be undone)"))
                let left = discussion.unlockedParts(group.id, todos: todos.snapshot)
                if left.chats + left.lists > 0 {
                    Button(L("안 잠긴 대화·TODO도 잠그기…", "Lock Its Unlocked Chats and TODOs…")) {
                        discussion.askToLockProject(group.id, name: group.name, organization: lock)
                    }
                    .disabled(!state.runningRooms.isDisjoint(with: (group.chats + group.todoRooms).map(\.id)) || state.importingMaterials)
                }
            } else {
                EnterpriseLockButtons(discussion: discussion, room: nil, project: group)
            }
            if let binding = group.bindings.first, !binding.isFolderless {
                Button(L("Finder에서 열기", "Open in Finder")) { NSWorkspace.shared.open(URL(fileURLWithPath: binding.root)) }
            }
            Divider()
            if !group.bindings.isEmpty, !group.bindings.contains(where: \.isFolderless) {
                Button(L("작업 폴더 연결 끊기…", "Disconnect Work Folder…")) { discussion.disconnectProjectFolder(group.id, name: group.name) }
            }
            Button(L("프로젝트 삭제…", "Delete Project…")) { discussion.deleteProject(group.id, name: group.name) }
                .disabled(state.stoppingJobsForDeletion)
        }
        .disabled(state.importingMaterials)
    }

    // The project's blank chat, or a new one linked to its newest root, locked like its chats or its TODO lists when
    // they are locked (a project may have only a locked list left).
    private func newChat(in group: ProjectGroup, _ binding: ProjectBinding) {
        let lock = SidebarProjects.lock(of: group, todo: todos.snapshot)
        discussion.openOrAddProjectChat(group, binding, lock: lock, todo: todos.snapshot)
        if folds.isFolded("project." + group.id) { folds.toggle("project." + group.id) }
    }

    // A chat and its attached rooms share one fold chip. Each parent has its own page.
    private func chatGroup(_ conversation: Conversation, depth: Int = 0, todo: TodoItem.State? = nil, pieceNumber: Int? = nil, projects: [ProjectGroup]) -> some View {
        chatGroup(conversation, depth: depth, todo: todo, pieceNumber: pieceNumber, projects: projects) { EmptyView() }
    }

    @ViewBuilder private func chatGroup<Below: View>(_ conversation: Conversation, depth: Int, todo: TodoItem.State?, pieceNumber: Int?,
                                                     projects: [ProjectGroup], @ViewBuilder below: () -> Below) -> some View {
        let state = feed.state
        // Blank rooms are listed; their agents' own chats open from the room.
        let attached = discussion.conversations.filter { $0.sidebarParent == conversation.id && $0.seatOf == nil }
        let working = Set(attached.filter { discussion.childWorking($0) }.map(\.id))
        let steps = attached.filter { $0.coordinatorAgent != nil }
        let children = ChatChildren(subs: attached.filter { $0.subOf != nil }.count,
                                    meetings: attached.filter { $0.subOf == nil && $0.agentOf == nil && $0.coordinatorAgent == nil && $0.openRoom == nil }.count,
                                    agents: attached.filter { $0.agentOf != nil }.count, working: working.count,
                                    steps: steps.count, rooms: attached.filter { $0.openRoom != nil }.count)
        let shown = children.total > 0 && discussion.childrenShown(conversation.id)
        let selectedChild = todo != nil && state.openTodoChat == conversation.id && state.currentID != conversation.id ? state.currentID : nil
        chatRow(conversation, children: children, shown: shown, depth: depth, todo: todo, pieceNumber: pieceNumber, projects: projects)
        below()
        if shown || selectedChild != nil || steps.contains(where: { $0.id == state.currentID }) {
            let key = "children." + conversation.id.uuidString
            let active = working.union(state.runningRooms)
            if let project = conversation.coordinatorOf, !steps.isEmpty {
                CoordinatorChildren(project: project, root: conversation.workspace?.project?.root) { ledger in
                    childRows(attached, key: key, shown: shown, working: active, ledger: ledger, depth: depth, coordinator: conversation.id)
                }
            } else {
                childRows(attached, key: key, shown: shown, working: active, ledger: nil, depth: depth, coordinator: conversation.id)
            }
        }
    }

    @ViewBuilder private func childRows(_ rooms: [Conversation], key: String, shown: Bool, working: Set<UUID>,
                                        ledger: Ledger?, depth: Int, coordinator: UUID) -> some View {
        // Finished blank rooms leave the list for one closed row under it (a running or unread one stays on top).
        let openRooms = discussion.openRooms
        let active = SidebarRooms.active(openRooms.books, opened: openRooms.opened).union(working)
        let parts = SidebarRooms.split(rooms, active: active, open: feed.state.currentID)
        let listed = SidebarChild.listed(parts.top, ledger: ledger, working: working, limit: shown ? folds.limit(key) : 0,
                                         open: feed.state.currentID)
        ForEach(listed) { child in
            let room = child.room
            if room.openRoom != nil {
                openRoomRow(room, depth: depth)
            } else if room.coordinatorAgent != nil {
                CoordinatorStepRow(room: room, title: child.title, state: child.state, discussion: discussion, feed: feed, hover: sidebarHover, depth: depth)
            } else if room.subOf != nil {
                SubRoomRow(room: room, discussion: discussion, feed: feed, hover: sidebarHover, depth: depth)
            } else if room.agentOf != nil {
                AgentRoomRow(room: room, discussion: discussion, feed: feed, hover: sidebarHover, depth: depth)
            } else {
                meetingRow(room, depth: depth)
            }
        }
        if shown { folds.moreRow(key, total: parts.top.count, listed: listed.count, depth: depth + 1) }
        if shown, !parts.finished.isEmpty { finishedRooms(parts.finished, coordinator: coordinator, depth: depth) }
    }

    // "▸ 끝난 방 N개": closed unless the user opened it (kept per coordinator chat), newest first, paged like the other lists.
    @ViewBuilder private func finishedRooms(_ rooms: [Conversation], coordinator: UUID, depth: Int) -> some View {
        let fold = SidebarRooms.foldKey(coordinator)
        let open = folds.isOpened(fold)
        Button(action: { folds.toggle(fold) }) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                Text(L("끝난 방 \(rooms.count)개", "\(rooms.count) finished rooms"))
                Spacer(minLength: 0)
            }
            .font(.system(size: 11)).foregroundColor(.secondary)
            .padding(.leading, ChatViewSize.titleInset(depth: depth + 1) - 12).frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .accessibilityValue(open ? L("펼쳐짐", "Expanded") : L("접힘", "Collapsed"))
        if open {
            let listed = SidebarFold.listed(rooms, limit: folds.limit(fold + ".page"), open: feed.state.currentID)
            ForEach(listed) { openRoomRow($0, depth: depth) }
            folds.moreRow(fold + ".page", total: rooms.count, listed: listed.count, depth: depth + 1)
        }
    }

    private func openRoomRow(_ room: Conversation, depth: Int) -> some View {
        ChildRoomRow(room: room, title: OpenRooms.rowLabel(room), help: room.title, key: "room." + room.id.uuidString,
                     discussion: discussion, feed: feed, hover: sidebarHover, depth: depth) {
            Image(systemName: "rectangle.and.pencil.and.ellipsis").font(.system(size: 9)).foregroundColor(.secondary)
        } trailing: {
            if discussion.childWorking(room) { ProgressView().controlSize(.mini).help(L("작업 중", "Working")) } else { Text(dateText(room.updatedAt)) }
        }
    }

    // A meeting held for the chat above: its topic and when, or a spinner while it is held (its chat is read only).
    private func meetingRow(_ meeting: Conversation, depth: Int = 0) -> some View {
        ChildRoomRow(room: meeting, title: meeting.turns.first?.question ?? meeting.title, help: meeting.title,
                     key: "meeting." + meeting.id.uuidString, discussion: discussion, feed: feed, hover: sidebarHover, depth: depth) {
            Image(systemName: "person.3").font(.system(size: 9)).foregroundColor(.secondary)
        } trailing: {
            if discussion.meetingRunning(meeting) {
                ProgressView().controlSize(.mini).help(L("회의 중", "Meeting"))
            } else {
                Text(dateText(meeting.createdAt))
            }
        }
    }

    // Which kind of AI is answering in a chat now, from its newest message: the one writing, the ones called
    // together, or the name the status starts with ("Claude (Work) answering…"). nil: not known yet.
    private func answering(_ room: UUID) -> Account.Provider? {
        guard let turn = discussion.conversations.first(where: { $0.id == room })?.turns.last else { return nil }
        if let by = turn.partialBy, let kind = Account.Provider.of(speaker: by) { return kind }
        if let order = turn.answerOrder {
            let kinds = Set(order.compactMap { id in model.accounts.first { $0.id == id }?.provider })
            return kinds.count == 1 ? kinds.first : nil
        }
        return Account.Provider.of(speaker: turn.status) ?? turn.entries.last.flatMap { Account.Provider.of(speaker: $0.speaker) }
    }

    private func chatRow(_ conversation: Conversation, children: ChatChildren = ChatChildren(), shown: Bool = false, depth: Int = 0, todo: TodoItem.State? = nil,
                         pieceNumber: Int? = nil, projects: [ProjectGroup]) -> some View {
        let state = feed.state
        let selected = state.selected(conversation.id)
        let key = conversation.id.uuidString
        let todoPrefix = "TODO · "
        let coordinator = conversation.coordinatorOf != nil
        // Inside a project folder (depth 1 or more) a coordinator is just "코디네이터"; in Pinned it names its project.
        let title = coordinator ? SidebarChatName.of(conversation, inFolder: depth > 0, todo: todos.snapshot, names: projectInfo.names)
            : conversation.turns.isEmpty && todo == nil ? L("새 대화", "New chat")
            : todo != nil && conversation.title.hasPrefix(todoPrefix) ? String(conversation.title.dropFirst(todoPrefix.count)) : conversation.title
        let piecePrefix = pieceNumber.map { n in ((1...20).contains(n) ? String(UnicodeScalar(0x245F + n)!) : "(\(n))") + " " } ?? ""
        let running = state.runningRooms.contains(conversation.id)
        // A coordinator's orders: their agents answer elsewhere, so it gets a neutral ring and a line, never runningRooms.
        let rooms = coordinator ? activity.coordinators[conversation.id] ?? ProjectActivity() : ProjectActivity()
        return HStack(spacing: ChatViewSize.sidebarChatSpacing) {
            // The leading slot: a ring in the answering AI's color while it answers, else the TODO or work chat
            // mark. Kept the same width either way, so the title never moves when an answer starts or ends.
            if running {
                RunningRing(color: answering(conversation.id)).frame(width: ChatViewSize.sidebarChatIconWidth).help(L("답하는 중", "Answering"))
            } else if rooms.orders > 0 {
                RunningRing(color: nil).frame(width: ChatViewSize.sidebarChatIconWidth).help(rooms.line)
            } else if let todo {
                Image(systemName: "checkmark.square").font(.system(size: 10)).foregroundColor(todo.color).frame(width: ChatViewSize.sidebarChatIconWidth)
                    .help(L("TODO 작업방 · ", "TODO chat · ") + todo.title)
            } else if coordinator {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 10, weight: .semibold)).foregroundColor(.accentColor).frame(width: ChatViewSize.sidebarChatIconWidth)
                    .help(L("Coordinator: 이 프로젝트의 계획을 세우고 작업 대화에 일을 나눠 줘요", "Coordinator: plans this project and hands work to agent chats"))
            } else if conversation.isProjectChat && depth == 0 {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary).frame(width: ChatViewSize.sidebarChatIconWidth)
                    .help(L("작업방: Git 프로젝트가 연결된 대화", "Work chat: a Git project is linked"))
            } else {
                Color.clear.frame(width: ChatViewSize.sidebarChatIconWidth, height: 1)
            }
            HStack(spacing: 5) {
                // Answering: the title turns a soft blue (same weight, so it does not change width or cut off elsewhere).
                Text(piecePrefix + title)
                    .lineLimit(1).truncationMode(.tail)
                    .foregroundColor(running ? RunningRing.titleColor : nil)
                if rooms.orders > 0 {
                    // "Coordinator · 지시 2개 진행 중": the title keeps its place, this shortens first.
                    Text("· " + L("지시 \(rooms.orders)개 진행 중", "\(rooms.orders) in progress")).font(.system(size: 11)).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(-1).help(rooms.line)
                }
                LockBadge(lock: conversation.enterpriseLock)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if rooms.arrived > 0 {
                ArrivedBadge(count: rooms.arrived)
            }
            if let badge = discussion.splitBadge(conversation.id, requests: approvals.requests) {
                SplitBadgeView(badge: badge)
            } else if approvals.requests.contains(where: { $0.room == conversation.id }) {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                    .help(L("허가를 기다려요", "Waiting for approval"))
            }
            // One chip for everything under the chat: how many, blue while one of them works, each kind in the tooltip.
            if ChatChildren.chip(conversation, children) {
                Button(action: { discussion.toggleChildren(conversation.id) }) {
                    HStack(spacing: 2) {
                        Image(systemName: shown ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                        Text("\(children.total)").font(.system(size: 10))
                    }
                    .padding(.horizontal, 6).frame(minWidth: 30, minHeight: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plainHit).foregroundColor(children.working > 0 ? RunningRing.titleColor : .secondary)
                .help(children.summary + "\n" + (shown ? L("접기 (줄을 두 번 눌러도 돼요)", "Fold (or double-click the row)")
                                                       : L("펼치기 (줄을 두 번 눌러도 돼요)", "Unfold (or double-click the row)")))
                .accessibilityLabel(children.summary)
            }
            if conversation.hasContent {
                SidebarHoverOnly(hover: sidebarHover, key: key, always: selected) {
                    Menu { chatMenu(conversation, projects: projects) } label: { Image(systemName: "ellipsis").frame(width: 18, height: 18) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("대화 메뉴: ", "Chat options: ") + title)
                }
            }
        }
        .font(.system(size: 13))
        .padding(.leading, ChatViewSize.chatRowInset(depth: depth)).padding(.trailing, 10).frame(height: ChatViewSize.sidebarChatRowHeight)
        .background(SidebarHoverBackground(hover: sidebarHover, key: key, selected: selected))
        .contentShape(Rectangle())
        // Double-click folds or unfolds the rooms under it. The single click runs alongside, so opening is not delayed.
        .onTapGesture(count: 2) { if children.total > 0 { discussion.toggleChildren(conversation.id) } }
        .simultaneousGesture(TapGesture().onEnded { discussion.open(conversation.id) })
        .onHover { inside in sidebarHover.set(key, inside) }
        .help(coordinator ? dateText(conversation.updatedAt) + "\n" + L("두 번 눌러 step 채팅 펼치기/접기", "Double-click to show or hide step chats")
                          : dateText(conversation.updatedAt))
        .contextMenu {
            if conversation.hasContent { chatMenu(conversation, projects: projects) }
        }
        // Drag it onto a project folder to put it in that project.
        .onDrag {
            guard draggable(conversation, todo: todo) else { return NSItemProvider() }
            return NSItemProvider(object: (SidebarProjects.dragPrefix + conversation.id.uuidString) as NSString)
        }
        .disabled(state.importingMaterials)
    }

    // Your other Macs: one row per Mac with whether it can be opened now; clicking opens its phone page in the notes'
    // place (MacConnect.swift). Its read-only chat copies (for when it is off) unfold under the row.
    @ViewBuilder private var otherMacs: some View {
        let search = feed.state.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        SidebarHeader(title: L("다른 기기", "Other Macs"), fold: "devices") {
            Button(action: { sync.scan() }) { Image(systemName: "arrow.clockwise").font(.system(size: 10)) }
                .buttonStyle(.plainHit).foregroundColor(.secondary)
                .help(sync.lastChecked.map { L("지금 확인 · 마지막 확인 ", "Check now · last checked ") + DeviceSync.ago($0) } ?? L("지금 확인", "Check now"))
        }
        if folds.isFolded("devices") {
        } else if !sync.folderAvailable {
            Text(L("iCloud Drive가 꺼져 있거나 동기화 폴더가 없어요. 설정 → 채팅에서 확인해 주세요.", "iCloud Drive is off or the sync folder is missing. Check Settings → Chat."))
                .font(.system(size: 11)).foregroundColor(.secondary).padding(.horizontal, 10)
        } else if sync.devices.isEmpty {
            Text(sync.lastChecked == nil ? L("확인하는 중…", "Checking…") : L("아직 다른 Mac이 없어요. 다른 Mac에서도 켜 주세요.", "No other Macs yet. Turn this on there too."))
                .font(.system(size: 11)).foregroundColor(.secondary).padding(.horizontal, 10)
        }
        ForEach(folds.isFolded("devices") ? [] : sync.devices) { device in
            let chats = device.chats.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
            if !chats.isEmpty || search.isEmpty {
                macRow(device)
                if connect.copiesOpen.contains(device.id) || !search.isEmpty {
                    // Each Mac shows its newest page (and the open chat); every match once words are typed.
                    let all = !search.isEmpty
                    let key = "device." + device.id
                    let listed = all ? chats : SidebarFold.listed(chats, limit: folds.limit(key), open: feed.state.remoteID)
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(listed) { remoteRow($0) }
                        if !all { folds.moreRow(key, total: chats.count, listed: listed.count) }
                        if chats.isEmpty {
                            Text(L("저장된 사본이 없어요", "No saved copies")).font(.system(size: 11)).foregroundColor(.secondary)
                                .padding(.leading, ChatViewSize.chatRowInset(depth: 0)).frame(height: 22)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
    }

    private func macRow(_ device: RemoteDevice) -> some View {
        let selected = connect.shown == device.id
        let key = "mac." + device.id
        let copies = connect.copiesOpen.contains(device.id)
        return HStack(spacing: 6) {
            Image(systemName: "desktopcomputer").font(.system(size: 11)).foregroundColor(.secondary).frame(width: 14)
            Text(device.name).lineLimit(1).truncationMode(.tail)
            MacReachDot(reach: sync.reach(device))
            Spacer(minLength: 0)
            SidebarHoverOnly(hover: sidebarHover, key: key, always: copies) {
                Button(action: { connect.toggleCopies(device.id) }) {
                    Image(systemName: copies ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plainHit).foregroundColor(.secondary)
                .help(copies ? L("저장된 사본 접기", "Hide saved copies") : L("저장된 사본 보기 (읽기 전용)", "Show saved copies (read only)"))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).frame(height: 30)
        .background(SidebarHoverBackground(hover: sidebarHover, key: key, selected: selected))
        .contentShape(Rectangle())
        .onTapGesture {
            if device.connection?.url != nil { connect.toggle(device) } else { connect.toggleCopies(device.id) }
        }
        .onHover { inside in sidebarHover.set(key, inside) }
        .contextMenu {
            if device.connection?.url != nil {
                Button(L("옆에 열기", "Open Beside")) { connect.shown = device.id }
                Button(L("새 창으로 열기", "Open in New Window")) { connect.openWindow(device) }
                Divider()
            }
            Button(copies ? L("저장된 사본 접기", "Hide Saved Copies") : L("저장된 사본 보기", "Show Saved Copies")) { connect.toggleCopies(device.id) }
        }
        .help(device.connection == nil ? L("그 Mac에서 ‘다른 Mac에서 연결 허용’이 꺼져 있어요. 눌러서 저장된 사본 보기", "‘Let my other Macs connect’ is off on that Mac. Click for saved copies")
              : device.writtenAt.map { L("마지막으로 올린 시각 ", "Last written ") + DeviceSync.ago($0) } ?? "")
        .disabled(feed.state.importingMaterials)
    }

    private func remoteRow(_ chat: RemoteChat) -> some View {
        let selected = feed.state.remoteID == chat.id
        let key = "remote." + chat.id
        return HStack(spacing: ChatViewSize.sidebarChatSpacing) {
            Image(systemName: chat.status == .ready ? "desktopcomputer" : chat.status == .downloading ? "icloud.and.arrow.down" : "exclamationmark.triangle")
                .font(.system(size: 10)).foregroundColor(.secondary).frame(width: ChatViewSize.sidebarChatIconWidth)
            Text(chat.title).lineLimit(1).truncationMode(.tail)
                .foregroundColor(chat.status == .ready ? .primary : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .padding(.horizontal, ChatViewSize.chatRowInset(depth: 0)).frame(height: 30)
        .background(SidebarHoverBackground(hover: sidebarHover, key: key, selected: selected))
        .contentShape(Rectangle())
        .onTapGesture { discussion.openRemote(chat) }
        .onHover { inside in sidebarHover.set(key, inside) }
        .help(chat.updatedAt.map { L("내용 ", "Changed ") + DeviceSync.ago($0) } ?? "")
        .disabled(feed.state.importingMaterials)
    }

    // Shared folders: this Mac's folders first (plain chats' AIs read them as files), then each outside kind's rows
    // (FolderSources; none now). One section, one + menu; each kind keeps its own storage.
    private var sharedFolders: some View {
        VStack(alignment: .leading, spacing: 1) {
            SidebarHeader(title: L("공동 폴더", "Shared folders"), fold: "shared") {
                Menu { addSharedMenu } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundColor(.secondary)
                .help(L("공동 폴더 추가: 이 Mac의 폴더", "Add a shared folder on this Mac"))
                .accessibilityLabel(L("공동 폴더 추가", "Add shared folder"))
            }
            if folds.isFolded("shared") {
            } else if model.sharedFolders.isEmpty && folderSources.isEmpty {
                // A plain button (a Menu's label would not take the hint's gray) that opens the + menu's items.
                Button(action: popUpAddShared) {
                    Label(L("폴더 추가", "Add a folder"), systemImage: "folder.badge.plus")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                        .padding(.horizontal, 10).frame(height: 28, alignment: .leading)
                }
                .buttonStyle(.plainHit)
            }
            // Double-click opens the folder in Finder; the pencil lets the AIs change it (backed up before each
            // answer); the eye turns sharing on or off (the folder stays listed); right-click to remove it.
            let listed = model.sharedFolders.prefix(folds.isFolded("shared") ? 0 : folds.limit("shared"))
            ForEach(listed, id: \.self) { path in
                let paused = model.pausedSharedFolders.contains(path)
                let writable = model.writableSharedFolders.contains(path)
                let toggleWrite = { if writable { model.writableSharedFolders.remove(path) } else { model.writableSharedFolders.insert(path) } }
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundColor(.secondary).frame(width: 18)
                    Text((path as NSString).lastPathComponent).lineLimit(1)
                        .foregroundColor(paused ? .secondary : .primary)
                    Spacer(minLength: 2)
                    if !paused {
                        Button(action: toggleWrite) {
                            Image(systemName: writable ? "pencil" : "pencil.slash").font(.system(size: 12, weight: .medium))
                                .foregroundColor(writable ? .accentColor : .secondary.opacity(0.6)).frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plainHit)
                        .help(writable ? L("쓰기 허용: AI가 고치고 만들고 지울 수 있어요(답하기 전에 자동 백업). 눌러서 읽기만", "Writable: the AIs may edit, create and delete (backed up before each answer). Click for read only")
                                       : L("읽기만: AI가 고칠 수 없어요. 눌러서 쓰기 허용", "Read only: the AIs cannot change it. Click to allow changes"))
                        .accessibilityLabel(writable ? L("읽기만으로", "Make read only") : L("쓰기 허용", "Allow changes"))
                    }
                    Button(action: {
                        if paused { model.pausedSharedFolders.remove(path) } else { model.pausedSharedFolders.insert(path) }
                    }) {
                        Image(systemName: paused ? "eye.slash" : "eye").font(.system(size: 12))
                            .foregroundColor(.secondary.opacity(paused ? 0.6 : 0.9)).frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plainHit)
                    .help(paused ? L("공유 꺼짐: AI가 이 폴더를 못 봐요. 눌러서 켜기", "Not shared: the AIs cannot see it. Click to share")
                                 : L("공유 중: 일반 채팅의 AI가 파일로 바로 읽어요 (함께 묻는 AI·회의는 읽기만, 토론 모드에는 안 보여요). 눌러서 끄기",
                                     "Shared: the AIs of plain chats read it as files (AIs asked along and meetings read only; not in discussion modes). Click to stop"))
                    .accessibilityLabel(paused ? L("공유 켜기", "Share") : L("공유 끄기", "Stop sharing"))
                }
                .font(.system(size: 13))
                .padding(.horizontal, 10).frame(height: 30)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                .help(path + "\n" + L("두 번 눌러 Finder에서 열기", "Double-click to open in Finder"))
                .contextMenu {
                    Button(L("Finder에서 열기", "Open in Finder")) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    Button(paused ? L("공유 켜기", "Share") : L("공유 끄기", "Stop sharing")) {
                        if paused { model.pausedSharedFolders.remove(path) } else { model.pausedSharedFolders.insert(path) }
                    }
                    Button(writable ? L("읽기만으로", "Make read only") : L("쓰기 허용 (자동 백업)", "Allow changes (backed up)"), action: toggleWrite)
                    Divider()
                    Button(L("공동 폴더에서 빼기", "Remove from shared folders"), role: .destructive) { model.sharedFolders.removeAll { $0 == path } }
                }
            }
            if !folds.isFolded("shared") { folds.moreRow("shared", total: model.sharedFolders.count, listed: listed.count) }
            // Shown folded too: a kind's rows hide themselves under the fold but keep their sheets and refreshes.
            ForEach(folderSources.list, id: \.id) { source in source.rows() }
        }
        .disabled(feed.state.importingMaterials)
    }

    private func popUpAddShared() {
        let menu = NSMenu()
        let actions = [(L("로컬 폴더…", "Local Folder…"), { model.addSharedFolder() })] + folderSources.list.map { ($0.addTitle, $0.add) }
        for (title, run) in actions {
            let target = SidebarMenuAction(run)
            let item = NSMenuItem(title: title, action: #selector(SidebarMenuAction.fire), keyEquivalent: "")
            item.target = target; item.representedObject = target   // the item keeps its target alive
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // Local first, then each outside kind (another cloud later is one more FolderSource).
    @ViewBuilder private var addSharedMenu: some View {
        Button(L("로컬 폴더…", "Local Folder…")) { model.addSharedFolder() }
        ForEach(folderSources.list, id: \.id) { source in Button(source.addTitle) { source.add() } }
    }

    private func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = AppLanguage.current.locale
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(date) ? "jm" : "MdEEE")
        return f.string(from: date)
    }
}

// Observe ledger saves at the list, so even a step outside the page can move to the top.
private struct CoordinatorChildren<Rows: View>: View {
    let project: String
    let root: String?
    let rows: (Ledger?) -> Rows
    @ObservedObject private var coordinators = CoordinatorCenter.shared

    var body: some View {
        rows(coordinators.ledgers[project])
            .onAppear { coordinators.refresh(project: project, root: root) }
    }
}

private struct CoordinatorStepRow: View {
    let room: Conversation
    let title: String
    let state: StepState?
    let discussion: Discussion
    @ObservedObject var feed: SidebarFeed
    let hover: SidebarRowHover
    let depth: Int

    var body: some View {
        ChildRoomRow(room: room, title: title, help: room.title + (state.map { " · " + CoordinatorDock.label($0) } ?? ""),
                     key: "step." + room.id.uuidString, discussion: discussion, feed: feed, hover: hover, depth: depth) {
            Circle().fill(state.map { CoordinatorDock.color($0) } ?? Color.secondary).frame(width: 7, height: 7)
        } trailing: {
            if feed.state.runningRooms.contains(room.id) { ProgressView().controlSize(.mini).help(L("작업 중", "Working")) }
            else if let state { Text(CoordinatorDock.label(state)) }
        }
    }
}
