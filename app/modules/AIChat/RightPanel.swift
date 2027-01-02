import Cocoa
import Combine
import SwiftUI
import AILocalization
import AIProjects

// The chat window's one right panel: a tab strip over the chosen tab, or, closed by the user or for lack of room, a thin
// rail with one icon per tab. Its tabs and their order live in ChatNavigation (kept while the window is open); what each
// tab shows stays where it was (the chat's notes, its answer, its diff, the inbox, a project's TODOs, another Mac, the
// assistant's activity). The panel never covers the chat: PanelLayout decides what sits beside it.
enum PanelTab: Hashable {
    case notes, inbox, answers, diff, todos, mac, activity
    // The chat's folder (its Files list) and each file opened from a link (FileLinks.swift), one tab per file.
    case files, file(FileTab)

    static let fixed: [PanelTab] = [.notes, .inbox, .answers, .diff, .todos, .mac, .activity, .files]

    var title: String {
        switch self {
        case .notes: return L("메모", "Notes")
        case .inbox: return L("알림함", "Inbox")
        case .answers: return L("답변", "Answers")
        case .diff: return L("변경 비교", "Diff")
        case .todos: return L("할 일", "TODOs")
        case .mac: return L("다른 Mac", "Other Mac")
        case .activity: return L("활동", "Activity")
        case .files: return L("파일", "Files")
        case .file(let tab): return tab.name
        }
    }
    var icon: String {
        switch self {
        case .notes: return "note.text"
        case .inbox: return "bell"
        case .answers: return "text.bubble"
        case .diff: return "arrow.triangle.branch"
        case .todos: return "checklist"
        case .mac: return "desktopcomputer"
        case .activity: return "clock"
        case .files: return "folder"
        case .file(let tab): return FileLinks.Kind(tab.path).icon
        }
    }
}

// Where the sidebar, the chat and the right panel go in a window `width` points wide (content, a 1pt line between
// columns). Narrower, in this order: the chat gives up what it has over its minimum, the panel shrinks to its minimum,
// a pinned sidebar folds away, the panel folds to its rail. Wider, the same back: only what the width folded returns,
// the user's choices (`pinned`, `open`) are inputs and never changed here.
struct PanelLayout: Equatable {
    let sidebar: Bool      // the pinned sidebar sits beside the chat
    let panel: CGFloat?    // the open panel's width; nil: its rail
    let chatLeft: CGFloat
    let chatRight: CGFloat

    init(width: CGFloat, pinned: Bool, open: Bool, preferred: CGFloat) {
        let side = ChatViewSize.sidebarWidth + 1, chat = ChatViewSize.chatMin + 1
        let beside = pinned && width >= side + chat + (open ? ChatViewSize.panelMin : ChatViewSize.railWidth)
        let left = beside ? side : 0
        let room = width - left - chat
        let panel = open && room >= ChatViewSize.panelMin ? min(Self.clamp(preferred), room) : nil
        sidebar = beside
        self.panel = panel
        chatLeft = left
        chatRight = width - 1 - (panel ?? ChatViewSize.railWidth)
    }

    static func clamp(_ width: CGFloat) -> CGFloat { min(max(width, ChatViewSize.panelMin), ChatViewSize.panelMax) }
    // The widest a drag may make the panel: what the chat keeps at its minimum, at most `panelMax`.
    static func widest(width: CGFloat, sidebar: Bool) -> CGFloat {
        clamp(width - (sidebar ? ChatViewSize.sidebarWidth + 1 : 0) - ChatViewSize.chatMin - 1)
    }
}

// The panel's width the user dragged to, saved per window (its key) only when a drag ends or a double click resets it;
// what the window's width takes away is never saved. Observed by the panel's column alone, so a drag redraws no chat.
final class PanelWidth: ObservableObject {
    static let shared = PanelWidth(window: "chat")
    let key: String
    @Published private(set) var preferred: CGFloat

    init(window: String, defaults: UserDefaults = .app) {
        key = "chat.panelWidth." + window
        let saved = defaults.object(forKey: key) as? Double
        preferred = saved.map { PanelLayout.clamp(CGFloat($0)) } ?? ChatViewSize.panelDefault
        self.defaults = defaults
    }
    private let defaults: UserDefaults

    func drag(to width: CGFloat, widest: CGFloat) {
        let next = min(PanelLayout.clamp(width), max(ChatViewSize.panelMin, widest)).rounded()
        if next != preferred { preferred = next }
    }
    func save() { defaults.set(Double(preferred), forKey: key) }
    func reset() {
        preferred = ChatViewSize.panelDefault
        defaults.removeObject(forKey: key)
    }
}

enum RightPanel {
    // The tabs shown on this screen, in the order they were opened: the chat's own (notes, answer, diff, a chat's
    // project TODOs), Project info's TODOs, the assistant's activity, and the window's (inbox, another Mac) everywhere.
    static func tabs(_ d: Discussion) -> [PanelTab] {
        let nav = d.navigation
        let here = (PanelTab.fixed + nav.fileTabs.map(PanelTab.file)).filter { shows($0, d) }
        return nav.panelOrder.filter(here.contains) + here.filter { !nav.panelOrder.contains($0) }
    }

    static func shows(_ tab: PanelTab, _ d: Discussion) -> Bool {
        let nav = d.navigation
        switch tab {
        case .notes: return d.showingChat && !nav.notesClosed
        case .inbox: return nav.inboxShown
        case .answers: return d.showingChat && nav.answersPanel.flatMap { PanelAnswer($0, in: d.current) } != nil
        case .diff: return d.showingChat && nav.diffPanel != nil
        case .todos: return ChatPanelVisibility.todoProject(d) != nil
        case .mac: return ChatPanelVisibility.shownMac != nil
        case .activity: return d.viewingAssistant && nav.activityShown && ChatApp.screens.activityPanel != nil
        case .files: return d.showingChat && nav.filesRooms.contains(d.currentID)
        case .file(let tab): return d.showingChat && tab.room == d.currentID && nav.fileTabs.contains(tab)
        }
    }

    // The chosen tab, or when it is not on this screen the chat's notes, else the latest one opened.
    static func front(_ d: Discussion, in tabs: [PanelTab]) -> PanelTab? {
        if let chosen = d.navigation.panelFront, tabs.contains(chosen) { return chosen }
        return tabs.contains(.notes) ? .notes : tabs.last
    }

    // The user wants the panel (not the rail) and there is a tab to show; the width may still fold it (ChatLayout.panel).
    static func wanted(_ d: Discussion) -> Bool {
        d.navigation.panelExpanded && !d.navigation.panelYield && !tabs(d).isEmpty
    }

    static func shown(_ d: Discussion) -> Bool { wanted(d) && ChatLayout.shared.panel }

    // The rail's icons: the open tabs, and Notes and the inbox, which are always there to open.
    static func railTabs(_ d: Discussion) -> [PanelTab] {
        var list = tabs(d)
        if d.showingChat && !list.contains(.notes) { list.insert(.notes, at: 0) }
        if !list.contains(.inbox) { list.insert(.inbox, at: min(1, list.count)) }
        // Many files: the latest six have an icon; the strip (and the Files list) has the rest.
        let files = list.filter { if case .file = $0 { return true } else { return false } }
        if files.count > 6 { list.removeAll { files.dropLast(6).contains($0) } }
        return list
    }
}

extension ChatNavigation {
    // Opens the tab (or brings it to the front) and the panel, as every button that shows something on the right does.
    func showTab(_ tab: PanelTab) {
        if !panelOrder.contains(tab) { panelOrder.append(tab) }
        if panelFront != tab { panelBefore = panelFront; panelFront = tab }
        panelExpanded = true
        panelYield = false
    }

    // Brought forward by itself (a screen's own tab): a panel the user folded to its rail stays folded.
    func frontTab(_ tab: PanelTab) {
        let expanded = panelExpanded
        showTab(tab)
        panelExpanded = expanded
    }

    // Its content went (closed, or gone with its chat): the tab leaves the strip, the one before it comes to the front.
    func dropTab(_ tab: PanelTab) {
        panelOrder.removeAll { $0 == tab }
        guard panelFront == tab else { return }
        panelFront = panelBefore.flatMap { panelOrder.contains($0) ? $0 : nil } ?? panelOrder.last
        panelBefore = nil
    }
}

// The open panel: the border the user drags, the tab strip and the chosen tab. Its own view so that a drag, which
// changes only the width, redraws this column and not the chat.
struct PanelColumn<Content: View>: View {
    @ObservedObject var discussion: Discussion
    let tabs: [PanelTab]
    let front: PanelTab
    @ViewBuilder let content: () -> Content
    @ObservedObject private var width = PanelWidth.shared

    var body: some View {
        HStack(spacing: 0) {
            Divider().opacity(0.5)
                .overlay(PanelResizeBorder().frame(width: 8))
                .zIndex(1)
            VStack(spacing: 0) {
                PanelTabStrip(discussion: discussion, tabs: tabs, front: front)
                Divider().opacity(0.5)
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.primary.opacity(0.035))
        }
        .frame(minWidth: ChatViewSize.panelMin + 1, idealWidth: width.preferred + 1, maxWidth: width.preferred + 1)
        .layoutPriority(1)
    }
}

struct PanelTabStrip: View {
    @ObservedObject var discussion: Discussion
    let tabs: [PanelTab]
    let front: PanelTab

    var body: some View {
        HStack(spacing: 0) {
            // The tabs take the width up to "+" first (a flexible scroll view beside the drag area got half of it and cut
            // the last tab, its x too); only when even their narrowest does not fit do they scroll.
            ViewThatFits(in: .horizontal) {
                row
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) { row }
                        .onAppear { proxy.scrollTo(front) }
                        .onChange(of: front) { proxy.scrollTo($0) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity, maxHeight: .infinity)
            PanelAddMenu(discussion: discussion).padding(.trailing, 8)
        }
        .frame(height: 36)
    }

    private var row: some View {
        PanelTabRow { ForEach(tabs, id: \.self, content: tab) }.padding(.horizontal, 8)
    }

    private func tab(_ tab: PanelTab) -> some View {
        let selected = tab == front
        return HStack(spacing: 4) {
            Button(action: { discussion.openTab(tab) }) {
                HStack(spacing: 5) {
                    if case .file = tab { Image(systemName: tab.icon).font(.system(size: 10)) }
                    Text(PanelTabs.title(tab, discussion)).font(.system(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1)
                        .truncationMode(.middle)
                    PanelBadge(tab: tab, discussion: discussion)
                }
                .frame(maxWidth: 160).padding(.vertical, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plainHit).foregroundColor(selected ? .primary : .secondary)
            .help({ if case .file(let file) = tab { return file.path } else { return "" } }())
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: { discussion.closeTab(tab) }) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 16, height: 16) }
                .buttonStyle(.plainHit).foregroundColor(.secondary)
                .help(L("\(tab.title) 닫기", "Close \(tab.title)"))
        }
        .padding(.horizontal, 6)
        .overlay(alignment: .bottom) { if selected { Color.accentColor.frame(height: 2) } }
        .id(tab)
    }
}

// The tabs side by side at their own width while they fit; short of room the longest shrink to one width (their titles cut
// in the middle), never below `floor` or a shorter tab's own width, so "Files" stays whole. Its ideal width (what a
// scroll view and ViewThatFits ask) is that narrowest, so the strip scrolls only when even that does not fit.
struct PanelTabRow: Layout {
    static let floor: CGFloat = 120
    static let spacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widths = Self.widths(sizes.map(\.width), room: proposal.width)
        return CGSize(width: widths.reduce(0, +) + Self.spacing * CGFloat(max(widths.count - 1, 0)), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = Self.widths(subviews.map { $0.sizeThatFits(.unspecified).width }, room: proposal.width)
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + Self.spacing
        }
    }

    // Each tab's width in `room` (nil: as narrow as allowed): its own when all fit, else the widest cut to the one width
    // that fills the room, at least `floor`.
    static func widths(_ own: [CGFloat], room: CGFloat?) -> [CGFloat] {
        let room = (room ?? 0) - spacing * CGFloat(max(own.count - 1, 0))
        if own.reduce(0, +) <= room { return own }
        let narrowest = own.map { min($0, floor) }
        if narrowest.reduce(0, +) >= room { return narrowest }
        var rest = room, left = CGFloat(own.count)
        for width in own.sorted() {
            let share = (rest / left).rounded(.down)
            if width > share { return own.map { min($0, share) } }
            rest -= width; left -= 1
        }
        return own
    }
}

enum PanelTabs {
    static func title(_ tab: PanelTab, _ d: Discussion) -> String {
        switch tab {
        case .mac: return ChatPanelVisibility.shownMac?.name ?? tab.title
        case .answers: return d.navigation.answersPanel.map { tab.title + " · " + $0.speaker } ?? tab.title
        default: return tab.title
        }
    }
}

// The inbox's count of what blocks work, as in the sidebar (red).
private struct PanelBadge: View {
    let tab: PanelTab
    @ObservedObject var discussion: Discussion
    var body: some View {
        let blocked = tab == .inbox ? Inbox.of(discussion).blocked.count : 0
        if blocked > 0 {
            Text("\(blocked)").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white)
                .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15).background(Color.red, in: Capsule())
        }
    }
}

// "+": what this screen can open on the right. An answer and a diff open from their chip and card in the chat.
struct PanelAddMenu: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject private var sync = DeviceSync.shared

    var body: some View {
        Menu {
            if discussion.showingChat { Button(PanelTab.notes.title) { discussion.openTab(.notes) } }
            if discussion.showingChat { Button(PanelTab.files.title) { discussion.openTab(.files) } }
            Button(PanelTab.inbox.title) { discussion.openTab(.inbox) }
            if PanelAddMenu.todoProject(discussion) != nil { Button(PanelTab.todos.title) { discussion.openTab(.todos) } }
            if discussion.viewingAssistant && ChatApp.screens.activityPanel != nil { Button(PanelTab.activity.title) { discussion.openTab(.activity) } }
            let macs = sync.devices.filter { $0.connection?.url != nil }
            if !macs.isEmpty {
                Divider()
                ForEach(macs, id: \.id) { device in
                    Button(device.name) { MacConnect.shared.shown = device.id; discussion.openTab(.mac) }
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundColor(.secondary)
        .help(L("오른쪽에 열기", "Open on the right"))
        .accessibilityLabel(L("탭 추가", "Add tab"))
    }

    // Project info's project, or the open chat's.
    static func todoProject(_ d: Discussion) -> String? {
        if d.viewingBoard && d.navigation.boardTab == .info { return d.boardProject }
        return d.showingChat ? d.chatProject : nil
    }
}

// The panel folded: one icon per tab (and Notes, the inbox), "+" below. A click opens the panel on that tab.
struct PanelRail: View {
    @ObservedObject var discussion: Discussion
    let tabs: [PanelTab]
    let front: PanelTab?
    @ObservedObject private var layout = ChatLayout.shared

    var body: some View {
        let fits = layout.panel || !RightPanel.wanted(discussion)
        HStack(spacing: 0) {
            Divider().opacity(0.5)
            VStack(spacing: 6) {
                ForEach(tabs, id: \.self) { tab in
                    let lit = tab == front && RightPanel.tabs(discussion).contains(tab)
                    Button(action: { discussion.openTab(tab) }) {
                        Image(systemName: tab.icon).font(.system(size: 14)).frame(width: 30, height: 30)
                            .background(lit ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .topTrailing) { if tab == .inbox { RailDot(discussion: discussion) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHit).foregroundColor(lit ? .accentColor : .secondary)
                    .help(fits ? PanelTabs.title(tab, discussion)
                               : L("\(tab.title): 창을 \(Int(ChatViewSize.chatMin + 1 + ChatViewSize.panelMin + 1))pt 이상으로 넓히면 열려요",
                                   "\(tab.title): opens when the window is at least \(Int(ChatViewSize.chatMin + 1 + ChatViewSize.panelMin + 1)) pt wide"))
                    .accessibilityLabel(tab.title)
                }
                PanelAddMenu(discussion: discussion)
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
            .frame(width: ChatViewSize.railWidth)
            .frame(maxHeight: .infinity)
            .background(Color.primary.opacity(0.035))
        }
    }
}

private struct RailDot: View {
    @ObservedObject var discussion: Discussion
    var body: some View {
        if !Inbox.of(discussion).blocked.isEmpty { Circle().fill(Color.red).frame(width: 7, height: 7).offset(x: -4, y: 4) }
    }
}

// The line between the chat and the panel: ↔ on hover, a drag sets the panel's width (PanelWidth: 340 to 760, never
// taking the chat under its minimum), a double click resets it. AppKit, so the drag never moves the window
// (mouseDownCanMoveWindow) and the cursor is a real cursor rect. VoiceOver adjusts it as a splitter.
struct PanelResizeBorder: NSViewRepresentable {
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView {
        static let step: CGFloat = 20
        var width = PanelWidth.shared
        var widest: () -> CGFloat = { ChatLayout.shared.widestPanel }
        private var start: (x: CGFloat, width: CGFloat)?
        private var hovering = false { didSet { needsDisplay = true } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.splitter)
            setAccessibilityLabel(L("오른쪽 패널 폭", "Right panel width"))
        }
        required init?(coder: NSCoder) { nil }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { if start == nil { hovering = false } }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { start = nil; width.reset(); return }
            start = (event.locationInWindow.x, width.preferred)
            hovering = true
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            // Left widens the panel.
            width.drag(to: start.width + start.x - event.locationInWindow.x, widest: widest())
        }
        override func mouseUp(with event: NSEvent) {
            guard start != nil else { return }
            start = nil
            width.save()
            hovering = bounds.contains(convert(event.locationInWindow, from: nil))
        }

        override func draw(_ dirtyRect: NSRect) {
            guard hovering || start != nil else { return }
            NSColor.controlAccentColor.setFill()
            NSRect(x: bounds.midX - 1, y: 0, width: 2, height: bounds.height).fill()
        }

        override func accessibilityValue() -> Any? { Int(width.preferred) }
        override func accessibilityPerformIncrement() -> Bool { step(Self.step) }
        override func accessibilityPerformDecrement() -> Bool { step(-Self.step) }
        private func step(_ by: CGFloat) -> Bool {
            width.drag(to: width.preferred + by, widest: widest()); width.save(); return true
        }
    }
}
