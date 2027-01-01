import Cocoa
import Combine
import SwiftUI
import AILocalization
import AIProjects
import AIWorkspace

// The chat window's title bar holds a toolbar (.unifiedCompact): the sidebar button sits right of the traffic lights and
// stays there pinned, hidden or peeking; a chat's title starts at the chat column's left in all three (other screens'
// titles center over it), and the right panel's button sits at the far right. The title bar stays opaque and
// has no drag view of ours (WindowDrag.swift): empty toolbar space moves the window natively.
final class ChatToolbar: NSToolbar, NSToolbarDelegate {
    static let sidebar = NSToolbarItem.Identifier("chat.sidebar")
    static let controls = NSToolbarItem.Identifier("chat.controls")
    private static let order: [NSToolbarItem.Identifier] = [sidebar, controls]
    private let discussion: Discussion

    init(_ discussion: Discussion) {
        self.discussion = discussion
        super.init(identifier: NSToolbar.Identifier("chat.toolbar"))
        delegate = self
        allowsUserCustomization = false
        displayMode = .iconOnly
    }

    // One surface from the title bar down, like the desktop chat apps. Opaque on purpose: a transparent one jumps between displays.
    static func style(_ w: NSWindow, discussion: Discussion) {
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarSeparatorStyle = .none
        w.titleVisibility = .hidden
        w.toolbar = ChatToolbar(discussion)
        w.toolbarStyle = .unifiedCompact   // full screen keeps it shown (render_chat.sh --fullscreen)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.order }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.order }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.isBordered = false
        item.visibilityPriority = .high
        switch id {
        case Self.sidebar:
            item.label = L("사이드바", "Sidebar")
            item.view = SidebarHover(StillHostingView(rootView: SidebarButton()))
        case Self.controls:
            item.label = L("채팅 제목과 도구", "Chat title and controls")
            item.view = ChatHeader(discussion)
        default: return nil
        }
        return item
    }
}

struct ChatHeaderLayout {
    static let toggleGap: CGFloat = 6
    static let titleInset: CGFloat = 12   // a chat's title starts this far inside the chat column
    static let marksGap: CGFloat = 12     // and the controls end this far inside it

    let title: NSRect
    let marks: NSRect

    // Window coordinates. `left`/`right`: the chat column's edges (PanelLayout; a hidden or peeking sidebar leaves it from
    // the window's left edge, so opening the peek moves nothing). A chat's title starts `titleInset` inside the column, or
    // right after the sidebar button when that is further right; other screens' titles center over the column.
    // The controls end `marksGap` inside the column and the title stops 8pt before them.
    init(slot: NSRect, left: CGFloat, right: CGFloat, leading: Bool, titleWidth: CGFloat, marksWidth: CGFloat) {
        let end = min(right - Self.marksGap, slot.maxX)
        let used = min(marksWidth, max(0, end - slot.minX))
        marks = NSRect(x: end - used, y: slot.minY, width: used, height: slot.height)
        let last = marks.minX - 8
        let inside = max(slot.minX, left + (leading ? Self.titleInset : 0))
        // Fall back beside the button when the column leaves under 28pt of title after the inset.
        let first = last - inside >= 28 ? inside : slot.minX
        let size = min(titleWidth, max(0, last - first))
        let start = leading ? first : max(first, min((left + right - size) / 2, last - size))
        title = NSRect(x: start, y: slot.minY, width: size, height: slot.height)
    }
}

// One flexible native toolbar item. Only its three hosts take clicks, leaving gaps to AppKit.
final class ChatHeader: NSView {
    let path: NSView
    let controls: NSHostingView<ChatControls>
    let toggle: NSView
    private let discussion: Discussion
    private var changes: AnyCancellable?
    private var lastPanel: Bool?
    private var pending = false

    init(_ discussion: Discussion) {
        self.discussion = discussion
        path = Self.host(ChatPath(discussion: discussion).clipped())
        controls = Self.host(ChatControls(discussion: discussion))
        toggle = Self.host(PanelToggle(discussion: discussion))
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        setContentCompressionResistancePriority(.init(48), for: .horizontal)
        for view in [path, controls, toggle] { addSubview(view) }
        changes = Publishers.MergeMany([discussion.objectWillChange, ChatLayout.shared.objectWillChange,
                                        SidebarPin.shared.objectWillChange, MacConnect.shared.objectWillChange,
                                        DeviceSync.shared.objectWillChange, PanelWidth.shared.objectWillChange])
            .sink { [weak self] _ in self?.refresh() }
    }
    required init?(coder: NSCoder) { nil }

    // A room change can resize both SwiftUI rows without resizing the toolbar. Measure
    // after the published change and coalesce invalidations from the same update.
    func refresh() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.path.layoutSubtreeIfNeeded()
            self.controls.layoutSubtreeIfNeeded()
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
            self.pending = false
        }
    }

    private static func host<V: View>(_ view: V) -> NSHostingView<V> {
        let host = StillHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        return host
    }

    // Prefer all the remaining toolbar width, but compress freely down to the explicit minimum.
    override var intrinsicContentSize: NSSize { NSSize(width: 10000, height: 24) }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func layout() {
        super.layout()
        guard let window else { return }
        let chat = discussion.showingChat
        let shown = RightPanel.shown(discussion)
        var slot = convert(bounds, to: nil)
        toggle.frame = NSRect(x: bounds.maxX - 24, y: 0, width: 24, height: bounds.height)
        slot.size.width = max(0, slot.width - toggle.frame.width - ChatHeaderLayout.toggleGap)
        // The chat column as ChatView places it: the sidebar pinned beside it (or floating over it), the panel or its rail.
        let columns = ChatLayout.shared.placement(width: window.frame.width)
        let left = SidebarPin.shared.showsPinned ? ChatViewSize.sidebarWidth + 1 : 0
        let right = columns.chatRight
        // Measure the compact row too when the column leaves less than the usual limit.
        let limit = min(max(0, right - ChatHeaderLayout.marksGap - slot.minX), ChatControls.widthLimit)
        if controls.rootView.limit != limit {
            controls.rootView.limit = limit
            controls.layoutSubtreeIfNeeded()   // Use the new row width from the first frame of the panel animation.
        }
        let placement = ChatHeaderLayout(slot: slot, left: left, right: right, leading: chat,
                                         titleWidth: max(0, path.intrinsicContentSize.width),
                                         marksWidth: max(0, controls.intrinsicContentSize.width))
        let animate = lastPanel != nil && shown != lastPanel && !window.inLiveResize && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        lastPanel = shown
        path.isHidden = placement.title.width < 28
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? 0.16 : 0
            for (view, target) in [(path, placement.title), (controls, placement.marks)] {
                let rect = convert(target, from: nil)
                if view.frame != rect { (animate ? view.animator() : view).frame = rect }
            }
        }
    }
}

// Handle the title bar's native click count only over the title text. AppKit otherwise
// handles the second click as a window action before SwiftUI's tap gesture recognizes it.
private struct RenameTarget: NSViewRepresentable {
    let rename: () -> Void
    final class Target: NSView {
        var rename: (() -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { rename?() }
        }
    }
    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.rename = rename }
}

struct ChatPath: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var projectInfo = ProjectInfoStore.shared

    var body: some View {
        if discussion.showingChat {
            let project = WorkingChats.titleProject(discussion.current, in: discussion.conversations, todo: todos.snapshot, names: projectInfo.names)
            let titled = !discussion.current.turns.isEmpty || discussion.current.openRoom != nil   // a blank room has posts, no turns
            HStack(spacing: 6) {
                // A project's chat: "📁 Project › Title", the project dimmed and opening its Project info. The title
                // shortens first; a new chat shows the project alone.
                if let project {
                    Button(action: { discussion.openBoard(project: project.id) }) {
                        HStack(spacing: 5) {
                            Image(systemName: "folder").font(.system(size: 12))
                            Text(project.name).lineLimit(1).truncationMode(.tail)
                        }
                        .font(.system(size: 13)).frame(minHeight: 24)
                    }
                    .buttonStyle(.plainHit).foregroundColor(.secondary).layoutPriority(1)
                    .help(L("\(project.name) 프로젝트 정보 열기", "Open \(project.name)'s Project info"))
                    if titled { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary) }
                }
                Text(titled ? discussion.current.title : "")
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .frame(minWidth: titled ? 28 : 0, alignment: .leading).contentShape(Rectangle())
                    .overlay {
                        if titled && !discussion.running && !discussion.importingMaterials {
                            RenameTarget { discussion.rename(discussion.currentID) }
                        }
                    }
                    .accessibilityAction { discussion.rename(discussion.currentID) }
                    .help(discussion.current.title + "\n" + L("두 번 눌러 이름 바꾸기", "Double-click to rename"))
                    .disabled(discussion.running || discussion.importingMaterials)
                    .layoutPriority(2)
                // Short of room the status shortens first, then the folder; the chat's title stays longest.
                if !discussion.sessionNote.isEmpty {
                    Text(discussion.sessionNote).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1).help(discussion.sessionNote)
                }
            }
        } else if discussion.viewingBoard && discussion.boardProject != nil && discussion.navigation.boardTab == .todo {
            // A project's whole board: the way back to its Project info.
            Button(action: { discussion.showBoardTab(.info) }) {
                Label(L("프로젝트 정보", "Project info"), systemImage: "chevron.left").font(.system(size: 13, weight: .medium)).frame(minHeight: 24)
            }
            .buttonStyle(.plainHit).foregroundColor(.accentColor)
            .help(L("프로젝트 정보로 돌아가기 (할 일은 오른쪽에)", "Back to Project info (TODOs on the right)"))
        } else if discussion.viewingBoard {
            title(discussion.boardProject != nil ? L("프로젝트 정보", "Project info") : L("할 일 보드", "TODO board"))
        } else if let space = discussion.navigation.viewingSpace {
            SpaceHeader(discussion: discussion, id: space, actions: false)
        } else if let remote = discussion.viewingRemote {
            HStack(spacing: 6) {
                title(remote.snapshot?.title ?? remote.chat.title)
                Text(L("\(remote.chat.deviceName) · 읽기 전용", "\(remote.chat.deviceName) · read only"))
                    .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
            }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1) }
}

// Opens (or brings to the front) or closes a project's TODOs tab; the orange number counts what waits for the user.
struct TodoPanelButton: View {
    @ObservedObject var discussion: Discussion
    let project: String
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var layout = ChatLayout.shared   // the panel's fit decides whether it shows
    @ObservedObject private var pin = SidebarPin.shared
    @ObservedObject private var connect = MacConnect.shared

    var body: some View {
        let shown = ChatPanelVisibility.todoProject(discussion) != nil && RightPanel.shown(discussion)
            && RightPanel.front(discussion, in: RightPanel.tabs(discussion)) == .todos
        let lists = todos.snapshot.lists.filter { $0.project.map(SidebarProjects.key) == project }.map(\.id)
        let waiting = SidebarProjects.waiting(todos.snapshot, lists: lists)
        Button(action: { if shown { discussion.showTodoPanel(false) } else { discussion.openTab(.todos) } }) {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                Text(L("할 일", "TODOs"))
                if waiting > 0 {
                    Text("\(waiting)").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white)
                        .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16).background(Color.orange, in: Capsule())
                }
            }
            .font(.system(size: 12, weight: .medium)).foregroundColor(shown ? .accentColor : .primary)
            .padding(.horizontal, 9).frame(height: 24)
            .background(shown ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .help(shown ? L("할 일 탭 닫기", "Close the TODOs tab")
                    : L("오른쪽 패널에 이 프로젝트의 할 일 보기", "Show this project's TODOs in the right panel"))
    }
}

// Measure the chosen row itself. A maxWidth frame around ViewThatFits reports the whole
// budget even when it switches to a much smaller icon row, needlessly truncating the title.
private struct MarksLayout: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: min(proposal.width ?? limit, limit), height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(bounds.size))
    }
}

struct ChatControls: View {
    @ObservedObject var discussion: Discussion
    static var widthLimit: CGFloat { ChatLayout.shared.wide ? 580 : 340 }
    var limit = widthLimit

    var body: some View {
        if discussion.showingChat {
            // Reserve the traffic lights, sidebar and a usable path even with jobs and local GPU stats.
            MarksLayout(limit: limit) {
                ViewThatFits(in: .horizontal) {
                    controls(compact: false).labelStyle(.titleAndIcon).fixedSize()
                    controls(compact: true).labelStyle(.iconOnly).fixedSize()
                }
            }
        } else if discussion.viewingBoard, discussion.navigation.boardTab == .info, let project = discussion.boardProject {
            TodoPanelButton(discussion: discussion, project: project).fixedSize()
        } else if let space = discussion.navigation.viewingSpace {
            SpaceHeader(discussion: discussion, id: space, actions: true).fixedSize()
        } else {
            Color.clear.frame(width: 1, height: 24)   // AppKit treats a zero-sized toolbar view as ambiguous
        }
    }

    private func controls(compact: Bool) -> some View {
        let room = discussion.currentID
        return HStack(spacing: compact ? 2 : 6) {
            LocalChip(discussion: discussion, compact: compact)
            ChatJobsChip(room: room).id(room)
            AutoApprovalChip(room: room)
            if let workspace = discussion.current.workspace {
                let count = workspace.roots.count
                let summary = (workspace.isFullAuto ? L("완전 자동 · ", "Full auto · ") : "")
                    + L("연결 \(count)개", count == 1 ? "1 linked folder" : "\(count) linked folders")
                Menu {
                    ForEach(workspace.roots, id: \.path) { root in
                        Button(root.path) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root.path)]) }
                    }
                    Divider()
                    Button(L("연결 끊기", "Disconnect")) { discussion.restartRoomSessions(disconnect: true) }
                } label: {
                    Label("\(count)", systemImage: workspace.isFullAuto ? "bolt.fill" : "link")
                        .font(.system(size: 12))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(discussion.running || discussion.importingMaterials).foregroundColor(.secondary)
                .accessibilityLabel(summary)
                .help(summary + "\n" + (discussion.configuration.mode == 0
                      ? L("이 대화에 연결한 폴더: AI가 읽고 쓰고 지울 수 있어요 (답하기 전에 자동 백업)", "Folders linked to this chat: its AI may read, edit and delete (backed up before each answer)")
                      : L("이 대화에 연결한 폴더: 권한은 모드 설정(입력창 오른쪽)에서 정해요", "Folders linked to this chat: set access in the mode settings (right of the message box)")))
            }
        }
    }
}

// The right panel (RightPanel.swift): the whole panel or its rail, its tabs kept.
private struct PanelToggle: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var layout = ChatLayout.shared
    @ObservedObject private var connect = MacConnect.shared

    var body: some View {
        let shown = RightPanel.shown(discussion)
        Button(action: { discussion.togglePanel() }) {
            Image(systemName: "sidebar.right").frame(width: 24, height: 24)
        }
        .buttonStyle(.plainHit).foregroundColor(shown ? .accentColor : .secondary)
        .help(shown ? L("오른쪽 패널 접기 (⌥⌘B)", "Fold the right panel (⌥⌘B)") : L("오른쪽 패널 펼치기 (⌥⌘B)", "Show the right panel (⌥⌘B)"))
        .accessibilityLabel(L("오른쪽 패널", "Right panel"))
    }
}

// Click: pin or hide. Resting on it peeks (SidebarPin); SidebarHover tracks the pointer.
struct SidebarButton: View {
    @ObservedObject private var pin = SidebarPin.shared
    @ObservedObject private var layout = ChatLayout.shared   // showsPinned reads `wide`
    var body: some View {
        Button(action: { pin.click() }) { Image(systemName: "sidebar.left").frame(width: 24, height: 24) }
            .buttonStyle(.plainHit).foregroundColor(pin.showsPinned ? .accentColor : .secondary)
            .help(pin.showsPinned ? L("사이드바 숨기기", "Hide sidebar") : L("사이드바 고정 (올려두면 잠깐 보여요)", "Pin sidebar (rest the pointer here to peek)"))
    }
}

// A press on the button clicks it; it never starts a window drag from the title bar.
private final class StillHostingView<V: View>: NSHostingView<V> {
    override var mouseDownCanMoveWindow: Bool { false }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        (superview as? ChatHeader)?.refresh()
    }
}

// A tracking area of our own around the hosting view: SwiftUI's onHover inside a toolbar item is not relied on.
final class SidebarHover: NSView {
    init(_ content: NSView) {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with event: NSEvent) { SidebarPin.shared.hover("button", true) }
    override func mouseExited(with event: NSEvent) { SidebarPin.shared.hover("button", false) }
}
