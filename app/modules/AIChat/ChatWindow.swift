import Cocoa
import SwiftUI
import UniformTypeIdentifiers
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects

// The chat window: pick which AIs take part, ask, and get one final answer. What the AIs said to
// each other (own answers, then reviews) is folded under the answer.
// The window's sizes (ChatView is generic over the app's settings, which holds no stored statics).
enum ChatViewSize {
    // Smallest window: room for the chat or the TODO board (its rows fold onto more lines) on their own. The sidebar
    // sits beside them only while they keep that width (`sidebarFits`); narrower, it slides over them.
    static let minSize = NSSize(width: 560, height: 480)
    static let shortHeight: CGFloat = 600   // below it the goal card unfolds 3 rows, not 6 (approval cards need the room)
    static let sidebarWidth: CGFloat = 250
    static let sidebarChatRowHeight: CGFloat = 30
    static let sidebarCompactRowHeight: CGFloat = 26
    static let sidebarChatIconWidth: CGFloat = 14
    static let sidebarChatSpacing: CGFloat = 4
    static func chatRowInset(depth: Int) -> CGFloat { 10 + CGFloat(depth) * 12 }
    static func titleInset(depth: Int) -> CGFloat { chatRowInset(depth: depth) + sidebarChatIconWidth + sidebarChatSpacing }
    static let sidebarFits = sidebarWidth + 1 + minSize.width
    // The notes sit beside a chat that keeps at least this much.
    static let wide: CGFloat = 700
    static let panelWidth: CGFloat = 340
    static let diffWidth: CGFloat = 680
    static let infoBeside: CGFloat = 440   // Project info keeps this much beside the TODO panel (its sections wrap), else the panel slides over it
    static let bottomSlack: CGFloat = 80
    static let bottomID = "transcript-bottom"
}

enum ChatPanelVisibility {
    static var shownMac: RemoteDevice? {
        MacConnect.shared.shown.flatMap { id in DeviceSync.shared.devices.first { $0.id == id } }
    }

    static func shows(manuallyOpened: Bool, automatic: Bool, fits: Bool, wasClosed: Bool) -> Bool {
        manuallyOpened || (automatic && fits && !wasClosed)
    }

    enum ChatPanel { case none, notes, answers, diff }

    // The toolbar toggle and the content must agree even when another panel covers notes.
    static func current(_ d: Discussion) -> (panel: ChatPanel, answer: PanelAnswer?, inline: Bool) {
        let layout = ChatLayout.shared
        let pinned = layout.wide && SidebarPin.shared.pinned
        if d.navigation.diffPanel != nil, d.showingChat, !d.navigation.inboxShown, shownMac == nil {
            return (.diff, nil, pinned ? layout.diffFit : layout.diffFitAlone)
        }
        let fits = pinned ? layout.notesFit : layout.notesFitAlone
        let answer = d.navigation.answersPanel.flatMap { PanelAnswer($0, in: d.current) }
        let panel = chat(available: !d.navigation.inboxShown && shownMac == nil, showingChat: d.showingChat, hasAnswer: answer != nil,
                         notesOpened: d.navigation.notesPanelOpened, fits: fits, notesClosed: d.navigation.notesPanelClosedRooms.contains(d.currentID))
        return (panel, answer, fits)
    }

    // The project whose TODO panel is open: the toolbar's TODO button and the content read the same answer.
    static func todoProject(_ d: Discussion) -> String? {
        let layout = ChatLayout.shared
        let fits = layout.wide && SidebarPin.shared.pinned ? layout.todoFit : layout.todoFitAlone
        let info = d.viewingBoard && d.navigation.boardTab == .info
        return d.boardProject.flatMap { project in
            !d.navigation.inboxShown && shownMac == nil && shows(manuallyOpened: info && d.navigation.todoPanelOpened, automatic: info, fits: fits,
                                                     wasClosed: d.todoPanelWasClosed(project)) ? project : nil
        }
    }

    static func chat(available: Bool, showingChat: Bool, hasAnswer: Bool, notesOpened: Bool, fits: Bool, notesClosed: Bool) -> ChatPanel {
        guard available && showingChat else { return .none }
        if hasAnswer { return .answers }
        return shows(manuallyOpened: notesOpened, automatic: true, fits: fits, wasClosed: notesClosed) ? .notes : .none
    }
}

// Chip targets use speaker names, while the turn's order contains account IDs.
struct PanelAnswer {
    let turn: ChatTurn
    let columns: [ChatTurn.Column]
    let selected: ChatTurn.Column
    let answeredTime: String?

    init?(_ target: ChatNavigation.AnswersPanelTarget, in room: Conversation) {
        guard let turn = room.turns.first(where: { $0.id == target.turnID }), let order = turn.answerOrder else { return nil }
        let columns = turn.columns(order)
        guard let selected = columns.first(where: { $0.name == target.speaker }) else { return nil }
        self.turn = turn
        self.columns = columns
        self.selected = selected
        let last = room.turns.last?.id == turn.id
        answeredTime = (turn.answeredAt ?? (last && turn.askedAt == nil && turn.final != nil ? room.updatedAt : nil)).map { ChatTime.stamp($0) }
    }
}

enum AnswersAvailable: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var answersAvailable: Bool {
        get { self[AnswersAvailable.self] }
        set { self[AnswersAvailable.self] = newValue }
    }
}

struct ChatView<Model: ChatSettings>: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject var model: Model


    // Which side panels fit. Kept apart from the window size so resizing rebuilds the views only when one
    // of these changes, not on every frame of the drag.
    @ObservedObject private var layout = ChatLayout.shared
    @ObservedObject private var pin = SidebarPin.shared
    @ObservedObject private var sync = DeviceSync.shared
    @ObservedObject private var connect = MacConnect.shared
    @ObservedObject private var photo = PhotoViewer.shared
    @AppStorage(AIColors.revisionKey, store: .app) private var aiColorsRevision = 0   // an AI's color changed: redraw
    @StateObject private var sidebarFeed: SidebarFeedOwner   // the sidebar redraws from this summary, not every chat change

    init(discussion: Discussion, model: Model) {
        _discussion = ObservedObject(wrappedValue: discussion)
        _model = ObservedObject(wrappedValue: model)
        _sidebarFeed = StateObject(wrappedValue: SidebarFeedOwner(discussion))
    }

    var body: some View {
        let _ = SidebarCount.chatView += 1   // redraw count (SidebarCount)
        let wide = layout.wide
        // ⌘F: find in the open chat (again: back to the words).
        let findKey = Button("") { discussion.navigation.findOpen = true; discussion.navigation.findFocus += 1 }
            .keyboardShortcut("f", modifiers: .command).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        let inline = wide && pin.pinned
        let overSidebar = !inline && (pin.pinned && pin.floating || pin.peek)   // floating (no dim, until unpinned) or peeking
        // The notes sit beside the chat when it keeps at least `wide` points, else they slide over it.
        let (panel, answer, notesInline) = ChatPanelVisibility.current(discussion)
        let inboxShown = discussion.navigation.inboxShown
        let macShown = inboxShown ? nil : ChatPanelVisibility.shownMac
        let macInline = inline ? layout.macFit : layout.macFitAlone
        let panelAvailable = !inboxShown && macShown == nil
        let todoInline = inline ? layout.todoFit : layout.todoFitAlone
        let todoProject = ChatPanelVisibility.todoProject(discussion)
        let room = discussion.currentID
        let showingChat = discussion.showingChat
        let answersAvailable = panelAvailable && showingChat
        let stale = answer == nil ? discussion.navigation.answersPanel : nil
        // A clicked photo is shown large over the chat area only, so the sidebar and right panels stay usable.
        let photoShown = photo.image != nil && !discussion.viewingBoard && discussion.navigation.viewingSpace == nil
        Group {
            ZStack(alignment: .leading) {
                findKey
                HStack(spacing: 0) {
                    if inline {
                        ChatSidebar(discussion: discussion, feed: sidebarFeed.feed, model: model).equatable()
                        Divider().opacity(0.5)
                    }
                    // Never wider than what is left: something too wide is cut on the right, the sidebar stays whole.
                    Group {
                        if discussion.viewingAssistant { ChatApp.screens.assistant(discussion) }
                        else { chat() }
                    }
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .overlay {
                            if photoShown, let image = photo.image {
                                PhotoOverlay(item: image, editor: photo.editor, actions: photoActions(image)) { photo.image = nil }
                            }
                        }
                        .clipped()
                    if panel != .none && notesInline {
                        Divider().opacity(0.5)
                        chatPanel(room: room, answer: answer)
                    }
                    if let macShown, macInline {
                        Divider().opacity(0.5)
                        MacPanel(device: macShown, sync: sync)
                    }
                    if inboxShown && notesInline {
                        Divider().opacity(0.5)
                        InboxPanel(discussion: discussion) { discussion.navigation.inboxShown = false }
                    }
                    if let todoProject, todoInline {
                        Divider().opacity(0.5)
                        ChatApp.screens.todoPanel(discussion, todoProject).frame(width: ChatViewSize.panelWidth)
                    }
                }
                if overSidebar {
                    // Under the right panels and the toolbar, whose sidebar button pins or hides from here.
                    slidOver(ChatSidebar(discussion: discussion, feed: sidebarFeed.feed, model: model).equatable().onHover { pin.hover("panel", $0, holds: discussion.navigation.sidebarSearching) }, from: .leading)
                }
                if let todoProject, !todoInline { slidOver(ChatApp.screens.todoPanel(discussion, todoProject).frame(width: ChatViewSize.panelWidth)) }
                if inboxShown && !notesInline { slidOver(InboxPanel(discussion: discussion) { discussion.navigation.inboxShown = false }) }
                if let macShown, !macInline { slidOver(MacPanel(device: macShown, sync: sync)) }
                if panel != .none && !notesInline { slidOver(chatPanel(room: room, answer: answer)) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            if discussion.stoppingJobsForDeletion {
                ProgressView(L("삭제할 채팅의 작업을 멈추는 중…", "Stopping jobs in chats to be deleted…"))
                    .controlSize(.small).padding(6).frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { layout.measure(geometry.size.width); layout.measure(height: geometry.size.height) }
                .onChange(of: geometry.size.width) { layout.measure($0) }
                .onChange(of: geometry.size.height) { layout.measure(height: $0) }
        })
        .onAppear {
            let chats = discussion
            PhotoViewer.shared.chatTitle = { [weak chats] id in chats?.conversations.first { $0.id == id }?.title }
        }
        .environment(\.answersAvailable, answersAvailable)
        .onChange(of: answersAvailable) { available in
            if !available { discussion.navigation.answersPanel = nil; discussion.navigation.diffPanel = nil }
            discussion.findPanelChanged()
        }
        .task(id: stale) {
            if let stale, discussion.navigation.answersPanel == stale, PanelAnswer(stale, in: discussion.current) == nil {
                discussion.navigation.answersPanel = nil
            }
        }
        .onChange(of: discussion.currentID) { _ in discussion.viewingAssistant = false; photo.image = nil }
        // Wide again: a floating sidebar goes beside the chat, and a peek ends (else it would return when narrow again).
        .onChange(of: wide) { if $0 { pin.floating = false; pin.close() } }
        .onChange(of: discussion.viewingAssistant) {
            if $0 {
                discussion.navigation.notesPanelOpened = false
                discussion.navigation.todoPanelOpened = false
                discussion.navigation.inboxShown = false
                connect.shown = nil
                photo.image = nil
            }
        }
        .onChange(of: discussion.viewingBoard) { if $0 { discussion.viewingAssistant = false } }
        // A peeking sidebar closes too, so it does not cover the inbox opened from it.
        .onChange(of: discussion.navigation.inboxShown) { if $0 { connect.shown = nil; discussion.navigation.notesPanelOpened = false; pin.close(); discussion.navigation.todoPanelOpened = false } }
        .onChange(of: connect.shown) { if $0 != nil { discussion.navigation.inboxShown = false; discussion.navigation.notesPanelOpened = false; discussion.navigation.todoPanelOpened = false } }
        // Leaving the chat (another Mac's chat, the board or a Space) closes the photo, so it does not come back later.
        .onChange(of: discussion.viewingRemote == nil) { if !$0 { discussion.viewingAssistant = false }; photo.image = nil }
        .onChange(of: discussion.viewingBoard) { _ in photo.image = nil }
        .onChange(of: discussion.navigation.viewingSpace == nil) { if !$0 { discussion.viewingAssistant = false }; photo.image = nil }
        // Back in front, or back from the board/Space/another Mac's chat: the open chat counts as seen.
        .onChange(of: discussion.showingChat) { _ in discussion.seeOpenChat() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in discussion.seeOpenChat() }
        .frame(minWidth: ChatViewSize.minSize.width, minHeight: ChatViewSize.minSize.height)
        .background(Color(nsColor: .textBackgroundColor))
        // A photo dropped anywhere in the window is attached, not only on the message box.
        .onDrop(of: [UTType.fileURL, UTType.image, UTType.item], delegate: ImageAttachmentDropDelegate(discussion: discussion))
        .overlay {
            if discussion.navigation.imageDropActive {
                ZStack {
                    Color.accentColor.opacity(0.08)
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .padding(8)
                    Label(L("놓으면 파일이 첨부돼요", "Drop to attach files"), systemImage: "paperclip")
                        .font(.title3.weight(.medium))
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                }
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private func chatPanel(room: UUID, answer: PanelAnswer?) -> some View {
        if let model = discussion.navigation.diffPanel {
            DiffPanel(model: model, discussion: discussion) { discussion.navigation.diffPanel = nil }
                .id(ObjectIdentifier(model))
                .frame(minWidth: 0, idealWidth: ChatViewSize.diffWidth, maxWidth: ChatViewSize.diffWidth)
                .layoutPriority(1)
        } else if let answer {
            AnswersPanel(discussion: discussion, target: answer) { discussion.navigation.answersPanel = nil }
        } else {
            NotesPanel(room: room) { discussion.showNotesPanel(false, room: room) }
        }
    }

    // A panel over the window's side, with a shadow; a click beside it reaches what is under it.
    private func slidOver<V: View>(_ panel: V, from edge: HorizontalEdge = .trailing) -> some View {
        HStack(spacing: 0) {
            if edge == .trailing { Spacer(minLength: 0) }
            panel.background(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.25), radius: 12)
            if edge == .leading { Spacer(minLength: 0) }
        }
    }

    private func chat() -> some View {
        VStack(spacing: 0) {
            // Every screen's title and actions are in the toolbar (ChatToolbar: ChatPath, ChatControls).
            // Another chat waits for approval: say so here, whichever chat is open.
            ApprovalBanner(discussion: discussion)
            if !discussion.store.unsaved.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(L("대화 \(discussion.store.unsaved.count)개를 저장하지 못했어요. 앱을 닫기 전에 다시 저장하세요.",
                           "Couldn’t save \(discussion.store.unsaved.count) chat(s). Retry before quitting."))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("다시 저장", "Retry saving")) { discussion.store.retrySaves() }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.orange.opacity(0.10))
            }
            if discussion.navigation.findOpen && discussion.viewingRemote == nil && !discussion.viewingBoard && !discussion.viewingAssistant && discussion.navigation.viewingSpace == nil && !discussion.current.turns.isEmpty {
                ChatFindBar(discussion: discussion).padding(.horizontal, 28).padding(.bottom, 4)
            }
            if discussion.viewingBoard, let project = discussion.boardProject, discussion.navigation.boardTab == .info {
                ChatApp.screens.projectInfo(discussion, project)
            } else if discussion.viewingBoard {
                ChatApp.screens.board(discussion)
            } else if let space = discussion.navigation.viewingSpace {
                SpaceMainView(discussion: discussion, id: space)
            } else if let remote = discussion.viewingRemote {
                RemoteChatView(viewing: remote, discussion: discussion, sync: sync)
            } else if discussion.current.openRoom != nil {
                OpenRoomView(discussion: discussion, rooms: discussion.openRooms, room: discussion.current)
            } else if discussion.current.turns.isEmpty {
                // A new chat: the greeting and the message box in the middle, like the desktop apps.
                VStack(spacing: 28) {
                    Spacer(minLength: 0)
                    HStack(spacing: 12) {
                        Image(nsImage: ChatApp.screens.icon(true)).resizable().frame(width: 30, height: 30)
                        Text(Self.greeting(discussion.configuration.mode))
                            // Serif reads well in English; Korean serif fonts look like handwriting, so Korean stays sans.
                            .font(.system(size: 30, weight: AppLanguage.current == .korean ? .light : .regular,
                                          design: AppLanguage.current == .korean ? .default : .serif))
                    }
                    // A TODO's chat can be empty when its run stopped before the first message: its card still shows.
                    VStack(spacing: 4) {
                        ChatApp.screens.cards(discussion.currentID, discussion)
                        if goalDockShown { dock }
                        ChatComposer(discussion: discussion, model: model)
                    }
                    Text(Self.greetingNote(discussion.configuration.mode))
                        .font(.system(size: 12)).foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer(minLength: 0)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
            } else {
                transcript
                // TODO report cards and approval cards sit right above the message box, where the user is looking.
                ChatApp.screens.cards(discussion.currentID, discussion)
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                SubRoomCards(discussion: discussion, room: discussion.currentID)
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                ProjectApprovalView(room: discussion.currentID, discussion: discussion)
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 28)
                    .frame(maxWidth: .infinity)
                // This chat's goal (ChatGoal.swift), right above the message box and outside the scroll: how far it is, pause / go on.
                if goalDockShown {
                    dock
                        .frame(maxWidth: 760)
                        .padding(.horizontal, 28)
                        .frame(maxWidth: .infinity)
                }
                ChatComposer(discussion: discussion, model: model)
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 28).padding(.top, 4).padding(.bottom, 18)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // The photo viewer's Send and Attach, only where the message box works and for this chat's picture. A picture still
    // waiting in the message box is replaced in place by its edit (no Send: the box's own send takes it from there).
    private func photoActions(_ item: ChatImage) -> PhotoActions? {
        guard discussion.composerOpen, item.conversationID == discussion.currentID else { return nil }
        if discussion.pendingImages.contains(where: { $0.id == item.id }) {
            return PhotoActions(send: nil, attach: { [discussion] data, name in discussion.replacePendingImage(item, with: data, name: name) }, replaces: true)
        }
        return PhotoActions(send: { [discussion] data, name, words in discussion.sendEdited(data, name: name, instruction: words) },
                            attach: { [discussion] data, name in discussion.attachEdited(data, name: name) })
    }

    // A coordinator chat shows its plan where a chat's goal card goes (CoordinatorDock).
    @ViewBuilder private var dock: some View {
        if discussion.current.coordinatorOf != nil && CoordinatorCenter.openRooms { OpenRoomDock(discussion: discussion, rooms: discussion.openRooms) }
        else if CoordinatorDock.shown(discussion.current) { CoordinatorDock(discussion: discussion) } else { GoalDock(discussion: discussion) }
    }

    private var goalDockShown: Bool {
        discussion.viewingRemote == nil && !discussion.viewingBoard && !discussion.viewingAssistant && discussion.navigation.viewingSpace == nil
    }

    static func greeting(_ mode: Int) -> String {
        switch mode {
        case 1: return L("여러 AI와 토론해요", "Discuss it with several AIs")
        case 2: return L("서로 반론하며 따져 봐요", "Put it to a critical debate")
        case 3: return L("여러 AI와 함께 만들어요", "Work on it together")
        case 4: return L("AI들에게 투표를 맡겨요", "Let the AIs vote")
        default: return L("무엇을 도와드릴까요?", "What should we work on?")
        }
    }

    static func greetingNote(_ mode: Int) -> String {
        switch mode {
        case 1: return L("각자 의견을 낸 뒤, 대표가 논점을 맡기고 답을 하나로 정리해요.", "Each gives a view, the moderator assigns the open points and writes one answer.")
        case 2: return L("반론, 대안, 실패할 조건을 서로 검증한 뒤 정리해요.", "They test objections, alternatives and failure cases, then sum up.")
        case 3: return L("대표가 작업을 나누고, 결과를 서로 검토해서 하나로 합쳐요.", "The moderator splits the work; results are cross-reviewed and combined.")
        case 4: return L("선택지를 한 줄에 하나씩 적으면 모든 계정이 서로 보지 않고 한 표씩 던져요.", "List the choices one per line; every account votes without seeing the others.")
        default: return L("남은 사용량이 넉넉한 AI가 답하고, 한도에 가까워지면 다른 AI가 이어받아요.", "The AI with the most usage left answers; another one continues when it runs low.")
        }
    }

    // How far (pt) the end may sit below the visible area and still count as the bottom, so the button does not flicker.

    static func shortName(_ mode: Int) -> String {
        switch mode {
        case 1: return L("토론", "Discussion")
        case 2: return L("비판 토론", "Critical debate")
        case 3: return L("협업", "Collaboration")
        case 4: return L("투표", "Vote")
        default: return L("기본 대화", "Chat")
        }
    }
}

// One chat window, reused. Conversations are saved, so closing it loses nothing.
// While it is open the app shows in the Dock and ⌘Tab like a normal app (so it can be kept in the Dock);
// closed, it is a menu bar app again. A Dock icon kept there reopens the chat (applicationShouldHandleReopen).
public final class ChatWindow {
    private static func host<M: ChatSettings>(_ discussion: Discussion, _ model: M) -> NSViewController {
        let host = NSHostingController(rootView: ChatView(discussion: discussion, model: model))
        // Keep content changes from renegotiating window size during a native drag.
        host.sizingOptions = []
        return host
    }
    private var window: NSWindow?
    private var closing: NSObjectProtocol?
    public init() {}

    public func show(discussion: Discussion) {
        if window == nil {
            let host = Self.host(discussion, discussion.model)
            let w = ChatDragWindow(contentViewController: host)
            w.title = L("AI Illuminati 채팅", "AI Illuminati Chat")
            ChatToolbar.style(w, discussion: discussion)
            w.minimumContentSize = ChatViewSize.minSize
            w.setContentSize(NSSize(width: 1040, height: 720))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                // Waiting approval cards stay: the approval window, menu bar, inbox and iPhone still answer them.
                NSApp.setActivationPolicy(.accessory)
                // Reopened later, the chat starts again from its latest turns.
                discussion.navigation.showLatestTurns()
                ChatNotes.shared.flush()
                // No chat open: Gemma need not hold its memory (an answer under way finishes first).
                if discussion.model.hasLocal {
                    ModelHub.unloadLocalWhenIdle(busy: { discussion.anyRunning }, reopened: { self?.window?.isVisible == true })
                }
            }
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        discussion.navigation.focusRequest += 1   // opened from the menu or the Dock: type right away
    }
}

// Which side panels fit in the chat window (no @State: this Mac's Command Line Tools cannot build SwiftUI's @State macro). Published only when one changes.
final class ChatLayout: ObservableObject {
    static let shared = ChatLayout()
    @Published private(set) var wide = true
    @Published private(set) var diffFit = false
    @Published private(set) var diffFitAlone = false
    @Published private(set) var notesFit = true
    @Published private(set) var notesFitAlone = true
    @Published private(set) var macFit = true
    @Published private(set) var macFitAlone = true
    @Published private(set) var todoFit = true
    @Published private(set) var todoFitAlone = true
    @Published private(set) var short = false   // under 600pt high: the goal card unfolds fewer rows
    @Published private(set) var ordersMost: CGFloat = 240   // a coordinator's unfolded orders: about 35% of the chat, 4 rows at least


    func measure(_ width: CGFloat) {
        let isWide = width >= ChatViewSize.sidebarFits
        let beside = width - ChatViewSize.panelWidth
        let besideWithSidebar = beside - ChatViewSize.sidebarWidth - 1
        let fit = besideWithSidebar >= ChatViewSize.wide
        let fitAlone = beside >= ChatViewSize.wide
        if isWide != wide { wide = isWide }
        if fit != notesFit { notesFit = fit }
        if fitAlone != notesFitAlone { notesFitAlone = fitAlone }
        let diff = width - ChatViewSize.diffWidth - ChatViewSize.sidebarWidth - 1 >= ChatViewSize.wide
        let diffAlone = width - ChatViewSize.diffWidth >= ChatViewSize.wide
        if diff != diffFit { diffFit = diff }
        if diffAlone != diffFitAlone { diffFitAlone = diffAlone }
        let mac = besideWithSidebar >= ChatViewSize.minSize.width
        let macAlone = beside >= ChatViewSize.minSize.width
        if mac != macFit { macFit = mac }
        if macAlone != macFitAlone { macFitAlone = macAlone }
        let todo = besideWithSidebar >= ChatViewSize.infoBeside
        let todoAlone = beside >= ChatViewSize.infoBeside
        if todo != todoFit { todoFit = todo }
        if todoAlone != todoFitAlone { todoFitAlone = todoAlone }
    }
    func measure(height: CGFloat) {
        let isShort = height < ChatViewSize.shortHeight
        if isShort != short { short = isShort }
        // In 20pt steps: a resize does not redraw the chat on every point.
        let most = max(4 * 56, (height * 0.35 / 20).rounded(.down) * 20)
        if most != ordersMost { ordersMost = most }
    }
}

// Which Copy button was pressed last, so it shows a check mark for a moment (no @State, as above). Code cards use it too.
final class CopyFeedback: ObservableObject {
    static let shared = CopyFeedback()
    @Published var copied: String?
}

// A small Copy button under a message or an answer, like the desktop apps. Copies the text as written (Markdown).
public struct CopyButton: View {
    let text: String
    let key: String
    @ObservedObject var feedback = CopyFeedback.shared

    public init(text: String, key: String) { self.text = text; self.key = key }

    public var body: some View {
        let done = feedback.copied == key
        Button(action: {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            feedback.copied = key
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if feedback.copied == key { feedback.copied = nil } }
        }) {
            Image(systemName: done ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
        .foregroundColor(.secondary)
        .help(done ? L("복사했어요", "Copied") : L("복사", "Copy"))
        .accessibilityLabel(L("복사", "Copy"))
    }
}

// Each AI's own color for its name in the chat, close to its company's brand color, unless the user picked
// another one (AIColors). A lighter shade in dark mode and a deeper one in light mode keep it readable on both.
extension Account.Provider {
    public var color: Color { Color(nsColor: AIColors.color(self)) }

    // Speaker labels start with the AI's name (for example, "Claude (Work)"), so older replies get a color too.
    // Models on this Mac are "Illuminati" (older replies: "로컬 (…)" / "Local (…)", and before those "Ollama (…)").
    static func of(speaker: String) -> Self? {
        if speaker.hasPrefix("로컬 (") || speaker.hasPrefix("Local (") || speaker.hasPrefix("Ollama") {
            return allCases.first { $0.traits.kind == .local }
        }
        return allCases.first { speaker.hasPrefix($0.title) }
    }
}

// These are app-generated notices saved with a chat, never user or AI messages.
func localizedNotice(_ text: String) -> String {
    for prefix in ["다음 순서: ", "Next order: "] where text.hasPrefix(prefix) {
        return L("다음 순서: ", "Next order: ") + text.dropFirst(prefix.count)
    }
    let notices = [
        ("대표의 순서 지정에 실패해 기존 순서를 유지합니다.", "Scheduling failed. Keeping the current order."),
        ("대표가 발언하지 못해 기존 순서를 유지합니다.", "The moderator was unavailable. Keeping the current order.")
    ]
    for (ko, en) in notices where text == ko || text == en { return L(ko, en) }
    return text
}

// The colors the user can give each AI (Settings > Display, or the AI's title in the usage menu): one of the
// presets, which have a dark- and a light-mode shade like the brand colors, or any color from the color panel.
// Saved in UserDefaults "aiColors" as provider → preset id or "#RRGGBB"; nothing saved = the brand color.
// The colors are read when drawn, so views showing them only need to redraw (they watch `revisionKey` with @AppStorage).
public enum AIColors {
    static let key = "aiColors"
    public static let revisionKey = "aiColorsRevision"   // bumped on every change; views watch it to redraw

    public struct Preset {
        public let id: String
        public let name: String
        let dark: NSColor, light: NSColor
        public var color: NSColor { AIColors.dynamic(dark, light) }
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    public static let presets: [Preset] = [
        Preset(id: "coral", name: L("코랄", "Coral"), dark: rgb(0.88, 0.55, 0.42), light: rgb(0.74, 0.36, 0.22)),
        Preset(id: "red", name: L("빨강", "Red"), dark: rgb(0.97, 0.45, 0.45), light: rgb(0.78, 0.16, 0.18)),
        Preset(id: "pink", name: L("분홍", "Pink"), dark: rgb(0.96, 0.52, 0.76), light: rgb(0.78, 0.20, 0.52)),
        Preset(id: "yellow", name: L("노랑", "Yellow"), dark: rgb(0.95, 0.80, 0.35), light: rgb(0.62, 0.47, 0.02)),
        Preset(id: "green", name: L("초록", "Green"), dark: rgb(0.27, 0.76, 0.60), light: rgb(0.05, 0.53, 0.41)),
        Preset(id: "lime", name: L("연두", "Lime"), dark: rgb(0.62, 0.84, 0.36), light: rgb(0.32, 0.55, 0.08)),
        Preset(id: "teal", name: L("청록", "Teal"), dark: rgb(0.35, 0.80, 0.86), light: rgb(0.05, 0.50, 0.58)),
        Preset(id: "blue", name: L("파랑", "Blue"), dark: rgb(0.45, 0.66, 0.99), light: rgb(0.10, 0.45, 0.91)),
        Preset(id: "purple", name: L("보라", "Purple"), dark: rgb(0.72, 0.58, 0.98), light: rgb(0.45, 0.30, 0.80)),
        Preset(id: "gray", name: L("회색", "Gray"), dark: rgb(0.70, 0.70, 0.72), light: rgb(0.42, 0.42, 0.45)),
    ]
    // The brand colors, as the presets they match.
    public static func brand(_ provider: Account.Provider) -> Preset {
        let id = ModelHub.companyColorID(provider)
        return presets.first { $0.id == id }!
    }

    // What is saved for this AI: a preset id, "#RRGGBB", or nil for the brand color.
    public static func saved(_ provider: Account.Provider, in defaults: UserDefaults = .standard) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[provider.rawValue]
    }

    public static func set(_ value: String?, for provider: Account.Provider, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        all[provider.rawValue] = value
        if all.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(all, forKey: key) }
        defaults.set(defaults.integer(forKey: revisionKey) + 1, forKey: revisionKey)
    }

    public static func set(custom color: NSColor, for provider: Account.Provider, in defaults: UserDefaults = .standard) {
        set(hex(color), for: provider, in: defaults)
    }

    public static func color(_ provider: Account.Provider, in defaults: UserDefaults = .standard) -> NSColor {
        color(saved: saved(provider, in: defaults), brand: brand(provider))
    }

    static func color(saved: String?, brand: Preset) -> NSColor {
        if let saved, let preset = presets.first(where: { $0.id == saved }) { return preset.color }
        if let saved, let picked = color(hex: saved) {
            // One picked color: as it is in dark mode, a deeper shade in light mode so it stays readable on white.
            return dynamic(picked, picked.blended(withFraction: 0.3, of: .black) ?? picked)
        }
        return brand.color
    }

    // Other AIs already shown in this color (the menu marks them, so two AIs are not mixed up by accident).
    public static func sharing(_ value: String, besides provider: Account.Provider, in defaults: UserDefaults = .standard) -> [Account.Provider] {
        Account.Provider.allCases.filter { $0 != provider && (saved($0, in: defaults) ?? brand($0).id) == value }
    }

    static func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }

    static func color(hex: String) -> NSColor? {
        guard hex.count == 7, hex.hasPrefix("#"), let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return rgb(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func dynamic(_ dark: NSColor, _ light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
}

// A project's folder in the sidebar: outlined when unfolded, filled when folded. A Git project adds a small gray
// branch badge at its bottom right; the folder is cut out around it (transparent, so it reads on any row background).
struct ProjectFolderIcon: View {
    let open: Bool
    let git: Bool
    var body: some View {
        let folder = Image(systemName: open ? "folder" : "folder.fill").font(.system(size: 12)).frame(width: 16, height: 16)
        Group {
            if git {
                ZStack {
                    folder.mask(ZStack {
                        Rectangle()
                        Circle().frame(width: 11, height: 11).offset(x: 5, y: 4).blendMode(.destinationOut)
                    }.compositingGroup())
                    GitBranchGlyph().frame(width: 8, height: 9).offset(x: 5, y: 4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("Git 저장소", "Git repository"))
                .help(L("Git 저장소", "Git repository"))
            } else {
                folder
            }
        }
        .foregroundColor(.secondary).frame(width: 16)
    }
}

// Drawn rather than arrow.triangle.branch: at 8 pt that symbol reads as an arrowed Y. A trunk with a branch joining
// it and filled dots (open rings would close up at this size).
struct GitBranchGlyph: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height, r = w * 0.17
            let trunk = CGPoint(x: w * 0.25, y: r), base = CGPoint(x: w * 0.25, y: h - r), tip = CGPoint(x: w - r, y: h * 0.3)
            var lines = Path()
            lines.move(to: trunk); lines.addLine(to: base)
            lines.move(to: tip); lines.addQuadCurve(to: CGPoint(x: trunk.x, y: h * 0.72), control: CGPoint(x: tip.x, y: h * 0.62))
            context.stroke(lines, with: .foreground, lineWidth: w * 0.14)
            for p in [trunk, base, tip] { context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .foreground) }
        }
    }
}

// The chat also shows what each local model needs in memory and whether it fits now.
final class ChatModelChoices: ObservableObject {
    // A picture model picked as Illuminati's model (ChatModelChoices: "picture:<repo>"): the chat's messages are drawn as
    // written, like "/draw" (startTurn). nil for a text model or Auto.
    static let picturePrefix = "picture:"
    static func pictureModel(_ model: String?) -> String? {
        guard let model, model.hasPrefix(picturePrefix) else { return nil }
        return String(model.dropFirst(picturePrefix.count))
    }

    static let shared = ChatModelChoices()
    @Published private(set) var memory: ModelMemoryText.Reading?
    private var catalogObserver: NSObjectProtocol?

    private init() {
        catalogObserver = NotificationCenter.default.addObserver(forName: ModelHub.modelsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func readMemory() {
        let read = ModelHub.localFit()
        memory = ModelMemoryText.Reading(checks: read.checks, mlx: read.mlx, ollama: read.ollama, pressure: read.pressure,
                                         peer: ModelHub.peerMemory, peerName: ModelHub.peerName,
                                         pairs: read.checks.values.contains { $0.pair }, mlxAny: read.checks.values.contains { $0.mlx })
        if memory?.pairs == true { ModelHub.refreshPeer { [weak self] in self?.readMemory() } }
    }

    // Illuminati's: its text models, then the picture models on this Mac ("picture:<repo>", ChatPicks.picturePick), which
    // draw the chat's messages as written. The automatic pick never takes a picture model (it reads the local AI's models).
    struct Choice: Equatable { let id: String, title: String }

    func choices(_ account: Account) -> [Choice] {
        if ModelHub.isLocalAI(account) { return ModelHub.localModelTitles.map { Choice(id: $0.id, title: $0.title) } + Self.pictures() }
        return Self.listed(account)
    }
    // A cloud account's list (ModelHub.models(for:)); none for an old local entry, which has no list.
    static func listed(_ account: Account) -> [Choice] {
        guard !account.isLocal else { return [] }
        return ModelHub.models(for: account).compactMap { info in
            guard case .cloud(_, let model?, _) = info.ref else { return nil }
            return Choice(id: model, title: info.shortTitle)
        }
    }
    static func pictures() -> [Choice] {
        ModelHub.pictureModels.map { Choice(id: ChatModelChoices.picturePrefix + $0.repo, title: "🖼 " + $0.title) }
    }
}

// The model menu's memory lines: this Mac (and the other one for two-Mac models), then each model with a colored dot,
// what it needs and whether it starts now, so a model can be judged before asking it.
enum ModelMemoryText {
    struct Reading: Equatable {
        static func == (a: Reading, b: Reading) -> Bool {
            a.checks == b.checks && a.mlx == b.mlx && a.ollama == b.ollama && a.pressure == b.pressure && a.peer?.memory == b.peer?.memory
                && a.peer?.at == b.peer?.at && a.peerName == b.peerName && a.pairs == b.pairs && a.mlxAny == b.mlxAny
        }
        let checks: [String: LocalFitCheck]
        let mlx: LocalFreeMemory, ollama: LocalFreeMemory
        let pressure: LocalPressure
        let peer: (memory: PeerMemory, at: Date)?
        let peerName: String
        let pairs: Bool, mlxAny: Bool
    }
    static func gb(_ value: Double) -> String { String(format: "%.1f", value) }
    static func header(_ r: Reading, now: Date = Date()) -> [String] {
        var lines = [r.mlxAny
            ? L("이 Mac: 쓸 수 있는 메모리 \(gb(r.mlx.free))GB · GPU 한도 \(gb(r.mlx.limit))GB", "This Mac: \(gb(r.mlx.free)) GB free · GPU limit \(gb(r.mlx.limit)) GB")
            : L("이 Mac: 쓸 수 있는 메모리 \(gb(r.ollama.free))GB", "This Mac: \(gb(r.ollama.free)) GB free")]
        if r.pairs {
            let name = r.peerName.isEmpty ? L("상대 Mac", "Other Mac") : r.peerName
            if let peer = r.peer {
                let minutes = Int(now.timeIntervalSince(peer.at) / 60)
                let age = minutes < 1 ? L("방금", "just now") : L("\(minutes)분 전", "\(minutes) min ago")
                lines.append(L("\(name): 쓸 수 있는 메모리 \(gb(peer.memory.availableGb))GB · GPU 한도 \(gb(peer.memory.gpuLimitGb - 0.5))GB · \(age)",
                               "\(name): \(gb(peer.memory.availableGb)) GB free · GPU limit \(gb(peer.memory.gpuLimitGb - 0.5)) GB · \(age)"))
            } else {
                lines.append(L("\(name): 메모리를 아직 못 읽었어요 (연결돼 있으면 곧 읽어요)", "\(name): memory not read yet (soon, while paired)"))
            }
        }
        switch r.pressure {
        case .critical: lines.append(L("메모리 압박 위험 단계: 지금은 새 모델을 켜지 않아요", "Memory pressure critical: no new model starts now"))
        case .warn: lines.append(r.mlxAny ? L("메모리 압박 경고 중: 직접 고른 MLX 모델만 다른 앱을 밀어내요", "Memory pressure raised: only an MLX model picked here pushes other apps out")
                                        : L("메모리 압박 경고 중: 지금은 다른 앱을 밀어내지 않아요", "Memory pressure raised: other apps are not pushed out now"))
        case .normal: break
        }
        return lines
    }
    static func dot(_ fit: LocalFit) -> String {
        switch fit { case .fits: return "🟢"; case .tight: return "🟡"; case .unknown: return "⚪️"; case .short, .overLimit: return "🔴" }
    }
    static func verdict(_ fit: LocalFit, loaded: Bool) -> String {
        switch fit {
        case .fits: return loaded ? L("지금 켜져 있음", "in memory now") : L("여유 있음", "fits")
        case .tight(let gb): return gb >= 0.1 ? L("다른 앱 약 \(Self.gb(gb))GB 밀어내고 켜짐", "starts by pushing about \(Self.gb(gb)) GB of other apps out")
                                              : L("다른 앱을 조금 밀어내고 켜짐", "starts by pushing other apps a little")
        case .short(let gb): return L("\(Self.gb(max(0.1, gb)))GB 모자람", "\(Self.gb(max(0.1, gb))) GB short")
        case .overLimit: return L("GPU 한도 넘음", "over the GPU limit")
        case .unknown: return L("상대 Mac 메모리 모름", "other Mac's memory unknown")
        }
    }
    static func line(_ choice: ChatModelChoices.Choice, _ r: Reading) -> String {
        guard let check = r.checks[choice.id] else { return choice.title }
        let pair = check.pair
        let need = pair ? L("대당 \(gb(check.need))GB", "\(gb(check.need)) GB per Mac") : L("\(gb(check.need))GB 필요", "needs \(gb(check.need)) GB")
        var why = verdict(check.fit, loaded: check.loaded)
        if pair, let peer = check.peer, peer == check.fit, peer != check.here {
            why = (r.peerName.isEmpty ? L("상대 Mac", "Other Mac") : r.peerName) + ": " + why
        }
        switch check.fit {
        case .short, .overLimit:
            // Its two-Mac entry answers instead (ModelHub.ask) when that one may start.
            if let twin = ModelHub.pairTwin(of: choice.id), let other = r.checks[twin], Self.starts(other.fit) {
                why += L(" → 두 대로 켜요", " → runs on two Macs")
            }
        default: break
        }
        return dot(check.fit) + " " + choice.title + "   " + need + " · " + why
    }
    static func starts(_ fit: LocalFit) -> Bool {
        switch fit { case .fits, .tight, .unknown: return true; case .short, .overLimit: return false }
    }
    static let legend = L("🟢 바로 켜짐 · 🟡 다른 앱을 밀어내고 켜짐 · 🔴 지금은 다른 모델이 대신 답함",
                          "🟢 starts · 🟡 starts by pushing other apps out · 🔴 another model answers for now")
}
