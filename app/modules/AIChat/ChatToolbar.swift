import Cocoa
import SwiftUI
import AILocalization
import AIProjects
import AIWorkspace

// The chat window's title bar holds a toolbar (.unifiedCompact): the sidebar button sits right of the traffic lights and
// stays there pinned, hidden or peeking. The title bar stays opaque and has no drag view of ours (WindowDrag.swift):
// empty toolbar space moves the window natively.
final class ChatToolbar: NSToolbar, NSToolbarDelegate {
    static let sidebar = NSToolbarItem.Identifier("chat.sidebar")
    static let path = NSToolbarItem.Identifier("chat.path")
    static let controls = NSToolbarItem.Identifier("chat.controls")
    private static let order: [NSToolbarItem.Identifier] = [sidebar, path, .flexibleSpace, controls]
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
        item.visibilityPriority = id == Self.path ? .low : .high   // the title shortens before any control goes to overflow
        switch id {
        case Self.sidebar:
            item.label = L("사이드바", "Sidebar")
            item.view = SidebarHover(StillHostingView(rootView: SidebarButton()))
        case Self.path:
            // Below the title's ideal width AppKit may compress it (fittingSizeCompression = 50).
            item.label = L("채팅 제목", "Chat title")
            item.view = Self.host(ChatPath(discussion: discussion), resistance: .init(48), minWidth: 82)
        case Self.controls:
            item.label = L("채팅 도구", "Chat controls")
            item.view = Self.host(ChatControls(discussion: discussion).labelStyle(.titleAndIcon), resistance: .required, minWidth: nil)
        default: return nil
        }
        return item
    }

    // The toolbar, not SwiftUI's min/max constraints, places the view when its size changes (room switch).
    private static func host<V: View>(_ view: V, resistance: NSLayoutConstraint.Priority, minWidth: CGFloat?) -> NSView {
        let host = StillHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        host.setContentCompressionResistancePriority(resistance, for: .horizontal)
        host.heightAnchor.constraint(equalToConstant: 24).isActive = true
        if let minWidth { host.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true }
        return host
    }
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
                    .onTapGesture(count: 2) { discussion.rename(discussion.currentID) }
                    .help(L("두 번 눌러 이름 바꾸기", "Double-click to rename"))
                    .disabled(discussion.running || discussion.importingMaterials)
                if !discussion.sessionNote.isEmpty {
                    Text(discussion.sessionNote).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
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

// Opens or closes a project's TODO panel (it takes the inbox's place); the orange number counts what waits for the user.
struct TodoPanelButton: View {
    @ObservedObject var discussion: Discussion
    let project: String
    @ObservedObject private var todos = TodoStore.shared
    @ObservedObject private var layout = ChatLayout.shared   // the panel's fit decides whether it shows
    @ObservedObject private var pin = SidebarPin.shared
    @ObservedObject private var connect = MacConnect.shared

    var body: some View {
        let shown = ChatPanelVisibility.todoProject(discussion) != nil
        let lists = todos.snapshot.lists.filter { $0.project.map(SidebarProjects.key) == project }.map(\.id)
        let waiting = SidebarProjects.waiting(todos.snapshot, lists: lists)
        Button(action: { discussion.showTodoPanel(!shown) }) {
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
        .help(shown ? L("할 일 패널 닫기", "Close the TODO panel")
                    : L("오른쪽에 이 프로젝트의 할 일 보기 (알림함은 닫혀요)", "Show this project's TODOs on the right (closes the inbox)"))
    }
}

struct ChatControls: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var layout = ChatLayout.shared
    @ObservedObject private var pin = SidebarPin.shared
    @ObservedObject private var connect = MacConnect.shared
    @ObservedObject private var sync = DeviceSync.shared

    var body: some View {
        if discussion.showingChat {
            // Reserve the traffic lights, sidebar and a usable path even with jobs and local GPU stats.
            ViewThatFits(in: .horizontal) {
                controls(compact: false).fixedSize()
                controls(compact: true).fixedSize()
            }
            .frame(maxWidth: layout.wide ? 580 : 340, alignment: .trailing)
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
        let notesShown = ChatPanelVisibility.current(discussion).panel == .notes
        return HStack(spacing: 6) {
            LocalChip(discussion: discussion, compact: compact)
            ChatJobsChip(room: room).id(room)
            if compact { AutoApprovalChip(room: room).labelStyle(.iconOnly) } else { AutoApprovalChip(room: room) }
            if let workspace = discussion.current.workspace {
                Menu {
                    ForEach(workspace.roots, id: \.path) { root in
                        Button(root.path) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root.path)]) }
                    }
                    Divider()
                    Button(L("연결 끊기", "Disconnect")) { discussion.restartRoomSessions(disconnect: true) }
                } label: {
                    Label((workspace.isFullAuto ? L("완전 자동 · ", "Full auto · ") : "") + L("연결 \(workspace.roots.count)개", "\(workspace.roots.count) linked"),
                          systemImage: workspace.isFullAuto ? "bolt.fill" : "link").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(discussion.running || discussion.importingMaterials).foregroundColor(.secondary)
                .help(discussion.configuration.mode == 0
                      ? L("이 대화에 연결한 폴더: AI가 읽고 쓰고 지울 수 있어요 (답하기 전에 자동 백업)", "Folders linked to this chat: its AI may read, edit and delete (backed up before each answer)")
                      : L("이 대화에 연결한 폴더: 권한은 모드 설정(입력창 오른쪽)에서 정해요", "Folders linked to this chat: set access in the mode settings (right of the message box)"))
            }
            Button(action: { discussion.navigation.answersPanel = nil; discussion.showNotesPanel(!notesShown, room: room) }) {
                Image(systemName: "note.text").frame(width: 24, height: 24)
            }
            .buttonStyle(.plainHit).foregroundColor(notesShown ? .accentColor : .secondary)
            .help(notesShown ? L("메모 접기", "Hide notes") : L("메모 펼치기 (AI는 읽기만 해요)", "Show notes (the AI only reads them)"))
            .accessibilityLabel(L("메모", "Notes"))
        }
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

    // A changed intrinsic width resizes the host around its old center. Ask the toolbar to place
    // its items again too, even if the window didn't resize (chat switch, jobs, timer).
    private var measuredWidth: CGFloat?
    private var pending = false
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard superview != nil, !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let first = self.superview else { self?.pending = false; return }
            self.pending = false
            let width = self.intrinsicContentSize.width
            guard width != self.measuredWidth else { return }
            self.measuredWidth = width
            for view in sequence(first: first, next: { $0.superview }) { view.needsUpdateConstraints = true; view.needsLayout = true }
        }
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
