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

    enum ChatPanel { case none, notes, answers }

    // The toolbar toggle and the content must agree even when another panel covers notes.
    static func current(_ d: Discussion) -> (panel: ChatPanel, answer: PanelAnswer?, inline: Bool) {
        let layout = ChatLayout.shared
        let fits = layout.wide && SidebarPin.shared.pinned ? layout.notesFit : layout.notesFitAlone
        let answer = d.answersPanel.flatMap { PanelAnswer($0, in: d.current) }
        let panel = chat(available: !d.inboxShown && shownMac == nil, showingChat: d.showingChat, hasAnswer: answer != nil,
                         notesOpened: d.notesPanelOpened, fits: fits, notesClosed: d.notesPanelClosedRooms.contains(d.currentID))
        return (panel, answer, fits)
    }

    // The project whose TODO panel is open: the toolbar's TODO button and the content read the same answer.
    static func todoProject(_ d: Discussion) -> String? {
        let layout = ChatLayout.shared
        let fits = layout.wide && SidebarPin.shared.pinned ? layout.todoFit : layout.todoFitAlone
        let info = d.viewingBoard && d.boardTab == .info
        return d.boardProject.flatMap { project in
            !d.inboxShown && shownMac == nil && shows(manuallyOpened: info && d.todoPanelOpened, automatic: info, fits: fits,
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

    init?(_ target: Discussion.AnswersPanelTarget, in room: Conversation) {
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
    @ObservedObject private var modelChoices = ChatModelChoices.shared
    @AppStorage(AIColors.revisionKey, store: .app) private var aiColorsRevision = 0   // an AI's color changed: redraw

    var body: some View {
        let wide = layout.wide
        // ⌘F: find in the open chat (again: back to the words).
        let findKey = Button("") { discussion.findOpen = true; discussion.findFocus += 1 }
            .keyboardShortcut("f", modifiers: .command).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        let inline = wide && pin.pinned
        let overSidebar = !inline && (pin.pinned && pin.floating || pin.peek)   // floating (no dim, until unpinned) or peeking
        // The notes sit beside the chat when it keeps at least `wide` points, else they slide over it.
        let (panel, answer, notesInline) = ChatPanelVisibility.current(discussion)
        let inboxShown = discussion.inboxShown
        let macShown = inboxShown ? nil : ChatPanelVisibility.shownMac
        let macInline = inline ? layout.macFit : layout.macFitAlone
        let panelAvailable = !inboxShown && macShown == nil
        let todoInline = inline ? layout.todoFit : layout.todoFitAlone
        let todoProject = ChatPanelVisibility.todoProject(discussion)
        let room = discussion.currentID
        let showingChat = discussion.showingChat
        let answersAvailable = panelAvailable && showingChat
        let stale = answer == nil ? discussion.answersPanel : nil
        // A clicked photo is shown large over the whole window until it is closed.
        let photoShown = photo.image != nil && !discussion.viewingBoard && discussion.viewingSpace == nil
        Group {
            ZStack(alignment: .leading) {
                findKey
                HStack(spacing: 0) {
                    if inline {
                        ChatSidebar(discussion: discussion, model: model)
                        Divider().opacity(0.5)
                    }
                    // Never wider than what is left: something too wide is cut on the right, the sidebar stays whole.
                    Group {
                        if discussion.viewingAssistant { ChatApp.screens.assistant(discussion) }
                        else { chat() }
                    }
                        .frame(minWidth: 0, maxWidth: .infinity).clipped()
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
                        InboxPanel(discussion: discussion) { discussion.inboxShown = false }
                    }
                    if let todoProject, todoInline {
                        Divider().opacity(0.5)
                        ChatApp.screens.todoPanel(discussion, todoProject).frame(width: ChatViewSize.panelWidth)
                    }
                }
                if overSidebar {
                    // Under the right panels and the toolbar, whose sidebar button pins or hides from here.
                    slidOver(ChatSidebar(discussion: discussion, model: model).onHover { pin.hover("panel", $0, holds: discussion.sidebarSearching) }, from: .leading)
                }
                if let todoProject, !todoInline { slidOver(ChatApp.screens.todoPanel(discussion, todoProject).frame(width: ChatViewSize.panelWidth)) }
                if inboxShown && !notesInline { slidOver(InboxPanel(discussion: discussion) { discussion.inboxShown = false }) }
                if let macShown, !macInline { slidOver(MacPanel(device: macShown, sync: sync)) }
                if panel != .none && !notesInline { slidOver(chatPanel(room: room, answer: answer)) }
                if photoShown, let image = photo.image {
                    PhotoOverlay(item: image) { photo.image = nil }
                }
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
            if !available { discussion.answersPanel = nil }
            discussion.findPanelChanged()
        }
        .task(id: stale) {
            if let stale, discussion.answersPanel == stale, PanelAnswer(stale, in: discussion.current) == nil {
                discussion.answersPanel = nil
            }
        }
        .onChange(of: discussion.currentID) { _ in discussion.viewingAssistant = false; photo.image = nil }
        // Wide again: a floating sidebar goes beside the chat, and a peek ends (else it would return when narrow again).
        .onChange(of: wide) { if $0 { pin.floating = false; pin.close() } }
        .onChange(of: discussion.viewingAssistant) {
            if $0 {
                discussion.notesPanelOpened = false
                discussion.todoPanelOpened = false
                discussion.inboxShown = false
                connect.shown = nil
                photo.image = nil
            }
        }
        .onChange(of: discussion.viewingBoard) { if $0 { discussion.viewingAssistant = false } }
        // A peeking sidebar closes too, so it does not cover the inbox opened from it.
        .onChange(of: discussion.inboxShown) { if $0 { connect.shown = nil; discussion.notesPanelOpened = false; pin.close(); discussion.todoPanelOpened = false } }
        .onChange(of: connect.shown) { if $0 != nil { discussion.inboxShown = false; discussion.notesPanelOpened = false; discussion.todoPanelOpened = false } }
        // Leaving the chat (another Mac's chat, the board or a Space) closes the photo, so it does not come back later.
        .onChange(of: discussion.viewingRemote == nil) { if !$0 { discussion.viewingAssistant = false }; photo.image = nil }
        .onChange(of: discussion.viewingBoard) { _ in photo.image = nil }
        .onChange(of: discussion.viewingSpace == nil) { if !$0 { discussion.viewingAssistant = false }; photo.image = nil }
        // Back in front, or back from the board/Space/another Mac's chat: the open chat counts as seen.
        .onChange(of: discussion.showingChat) { _ in discussion.seeOpenChat() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in discussion.seeOpenChat() }
        .frame(minWidth: ChatViewSize.minSize.width, minHeight: ChatViewSize.minSize.height)
        .background(Color(nsColor: .textBackgroundColor))
        // A photo dropped anywhere in the window is attached, not only on the message box.
        .onDrop(of: [UTType.fileURL, UTType.image, UTType.item], delegate: ImageAttachmentDropDelegate(discussion: discussion))
        .overlay {
            if discussion.imageDropActive {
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
        if let answer {
            AnswersPanel(discussion: discussion, target: answer) { discussion.answersPanel = nil }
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
            if discussion.findOpen && discussion.viewingRemote == nil && !discussion.viewingBoard && !discussion.viewingAssistant && discussion.viewingSpace == nil && !discussion.current.turns.isEmpty {
                ChatFindBar(discussion: discussion).padding(.horizontal, 28).padding(.bottom, 4)
            }
            if discussion.viewingBoard, let project = discussion.boardProject, discussion.boardTab == .info {
                ChatApp.screens.projectInfo(discussion, project)
            } else if discussion.viewingBoard {
                ChatApp.screens.board(discussion)
            } else if let space = discussion.viewingSpace {
                SpaceMainView(discussion: discussion, id: space)
            } else if let remote = discussion.viewingRemote {
                RemoteChatView(viewing: remote, discussion: discussion, sync: sync)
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
                        if goalDockShown { GoalDock(discussion: discussion) }
                        composer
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
                    GoalDock(discussion: discussion)
                        .frame(maxWidth: 760)
                        .padding(.horizontal, 28)
                        .frame(maxWidth: .infinity)
                }
                composer
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 28).padding(.top, 4).padding(.bottom, 18)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var goalDockShown: Bool {
        discussion.viewingRemote == nil && !discussion.viewingBoard && !discussion.viewingAssistant && discussion.viewingSpace == nil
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

    // A team mode's settings, opened from the chip in the message box.
    private var teamSettings: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(ModeChangeMarker.name(discussion.configuration.mode)).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    if discussion.configuration.mode <= 2 {
                        Menu {
                            Picker(L("AI마다 최대 발언", "Maximum turns per AI"), selection: Binding(
                                get: { discussion.configuration.turnsPerAI ?? 4 },
                                set: { limit in discussion.configure { $0.turnsPerAI = limit } })) {
                                ForEach(2...10, id: \.self) { limit in
                                    Text(L("\(limit)회", "\(limit) turns")).tag(limit)
                                }
                            }
                        } label: {
                            Text(L("AI마다 \(discussion.configuration.turnsPerAI ?? 4)회", "\(discussion.configuration.turnsPerAI ?? 4) turns each"))
                        }
                        .fixedSize()
                        .disabled(discussion.running || discussion.importingMaterials)
                    }
                    if discussion.configuration.mode != 3 {
                        Menu {
                            Picker(L("AI 발언 길이", "Length of each AI turn"), selection: Binding(
                                get: { SpeechLength.clamp(discussion.configuration.speechLength) },
                                set: { length in discussion.configure { $0.speechLength = length } })) {
                                ForEach(SpeechLength.all, id: \.self) { length in
                                    Text(SpeechLength.name(length)).tag(length)
                                }
                            }
                            Divider()
                            Text(L("기본은 제한 없음: AI가 근거와 예시를 필요한 만큼 써요. 화면에는 한 줄 요약과 최종 답이 보여요.",
                                   "No limit by default: each AI uses the evidence and examples its point needs. The chat shows one-line summaries and the final answer."))
                        } label: {
                            Text(SpeechLength.name(SpeechLength.clamp(discussion.configuration.speechLength)))
                        }
                        .fixedSize()
                        .disabled(discussion.running || discussion.importingMaterials)
                    }
                    Menu {
                        Text(L("1 토론: 대표가 논점을 맡기고 답을 정리합니다. 2 비판 토론: 반론·대안·실패 조건을 검증합니다. 3 협업: 선택 계정에 필요한 결과물 작업을 나누고 검토·통합합니다. 4 투표: 선택지를 한 줄에 하나씩 적으면 모든 계정이 서로 보지 않고 한 표씩 이유와 함께 던지고, 앱이 개표합니다.", "1 Discussion: moderator-led discussion and synthesis. 2 Critical debate: test objections, alternatives and failure cases. 3 Collaboration: assign work to selected accounts, cross-review and integrate deliverables. 4 Vote: list the choices one per line; every account casts one vote with its reason without seeing the others, and the app counts."))
                        if discussion.configuration.mode == 4 {
                            Text(L("연결된 모든 계정(개인·엔터프라이즈 포함)이 한 표씩 던져요. 체크를 끄면 빠져요. 선택지를 적지 않으면 대표(왕관)가 선택지를 만들고, 대표도 한 표만 던져요.", "Every connected account (personal and Enterprise) casts one vote; uncheck to leave one out. Without a list, the moderator (crown) drafts the choices and still gets one vote."))
                        } else if discussion.configuration.mode >= 2 {
                            Text(L("손잡이를 끌어 순서를 바꾸고, 이름 옆 메뉴에서 대표를 정하세요.", "Drag the handles to reorder. Use the menu beside a name to choose the moderator."))
                        }
                        if discussion.configuration.mode == 3 {
                            Text(L("첫 의견도 1회로 셉니다. 대표의 진행 판단과 마지막 정리는 발언 수에 포함하지 않습니다.", "The opening view counts as one turn. Moderator decisions and final synthesis do not count."))
                        }
                        if !discussion.current.turns.isEmpty && Discussion.availableModes.count > 1 {
                            Text(L("대화 중에도 방식을 바꿀 수 있어요. 다음 질문부터 적용돼요.", "You can switch modes mid-chat. It applies from the next message."))
                        }
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel(L("대화 방식 안내", "About this chat mode"))
                }
                HStack {
                    if let workspace = discussion.current.workspace {
                        Menu {
                            ForEach(workspace.roots, id: \.path) { root in
                                Button(root.path) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root.path)]) }
                            }
                            Button(L("연결 끊기", "Disconnect")) { discussion.restartRoomSessions(disconnect: true) }
                        } label: { Text(L("연결 \(workspace.roots.count)개", "\(workspace.roots.count) links")) }
                        Picker(L("권한", "Access"), selection: Binding(get: { workspace.level }, set: { discussion.setWorkspaceLevel($0) })) {
                            ForEach(WorkspaceLevel.offered, id: \.self) { Text($0.title).tag($0) }
                        }.frame(width: 145)
                    }
                    if discussion.current.workspace?.level == .execute {
                        Text(L("Gemini는 개인 권한 설정에 따라 문서 도구·명령이 거절될 수 있습니다. 앱은 개인 설정을 넓히지 않습니다.", "Gemini document tools or commands may be denied by personal permission settings; the app does not widen them."))
                            .font(.caption).foregroundColor(.secondary)
                        Text(L("실행은 각 도구의 샌드박스·계정 정책을 따릅니다. 엔터프라이즈 ChatGPT의 승인 요청은 자동 승인하지 않습니다.", "Execution follows each tool’s sandbox and account policy. Enterprise ChatGPT approval requests are not auto-approved."))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if discussion.current.workspace == nil, let documents = discussion.current.documents, !documents.isEmpty {
                        Menu {
                            ForEach(documents) { document in
                                Text(document.name + " · \(document.units?.count ?? 1) parts")
                                if let notice = document.notice { Text(notice) }
                            }
                            Divider()
                            Button(L("자료 연결 해제", "Disconnect materials")) {
                                discussion.restartRoomSessions(disconnect: true)
                                discussion.sessionNote = L("다음 질문은 자료 없이 새 세션에서 시작합니다.", "Next question starts a fresh session without materials.")
                            }
                        } label: { Text(L("자료 \(documents.count)개", "\(documents.count) materials")) }
                    }
                    Spacer()
                    Menu {
                        Text(L("연결은 경로만 저장합니다. 필요한 내용은 AI가 요청할 때 읽어 참여 AI 회사에 전달합니다.", "Links store paths only. Requested file contents are sent to the participating AI provider on demand."))
                        Text(L("PDF는 페이지 이미지도 읽습니다. DOCX·PPTX는 텍스트·노트·삽입 이미지를 추출하며 원래 화면 배치를 완전히 재현하지는 않습니다.", "PDF pages include rendered images. DOCX/PPTX extract text, notes and embedded images; original layouts are not fully rendered."))
                        Text(L("세션 기록은 앱 전용 계정 폴더에 저장되고, 방을 삭제하면 이 방이 만든 세션 기록과 백업도 함께 지워져요. Gemini 자체 기록은 남아요.", "Session history is kept in the app's account folders. Deleting a chat also removes the sessions and backups it created. Gemini keeps its own history."))
                        Button(L("원본 자료로 세션 다시 시작", "Restart sessions from originals")) {
                            discussion.restartRoomSessions()
                            discussion.sessionNote = L("다음 질문에서 원본 자료와 대화로 다시 시작합니다.", "Next question rebuilds sessions from source materials and conversation.")
                        }
                    } label: { Image(systemName: "info.circle") }.fixedSize()
                }.disabled(discussion.running || discussion.importingMaterials)
                if discussion.importingMaterials { ProgressView(L("자료를 가져오는 중…", "Importing materials…")).controlSize(.small) }
                if discussion.configuration.mode == 3 {
                    Text(L("선택 계정 중 필요한 AI에게 작업을 배분합니다. 한 AI가 여러 작업을 맡을 수 있고 결과는 교차 검토합니다.", "Necessary tasks go to selected accounts. One AI can do multiple tasks; results are cross-reviewed.")).font(.caption).foregroundColor(.secondary)
                }
                if !discussion.sessionNote.isEmpty {
                    Text(discussion.sessionNote).font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                Text(L("참여 AI", "Participants")).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary).padding(.top, 4)
                if discussion.configuration.mode == 3 {
                    collaborationControls
                } else if discussion.configuration.mode == 4 {
                    voteControls
                } else {
                    sequentialControls
                }
            }
            .padding(16)
            .frame(width: 520)
    }

    private var transcript: some View {
    ScrollViewReader { proxy in
      GeometryReader { viewport in
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                let conversation = discussion.current
                let busy = discussion.running || discussion.importingMaterials
                let accountLabels = Dictionary(discussion.model.accounts.map { ($0.id, discussion.label($0)) }, uniquingKeysWith: { first, _ in first })
                let chatFolder = Discussion.chatFolder(discussion.currentID).path
                let found = discussion.findOpen ? Set(ChatFind.hits(conversation, discussion.findText).map(\.turn)) : []
                if conversation.turns.isEmpty {
                    Text(L("자료를 연결하고 협업 참여 계정을 선택하세요. 보기에서는 읽기만, 작성에서는 자동 백업 후 파일을 고치고 결과물을 만듭니다.", "Link materials and select collaboration accounts. View only reads; Write backs up linked files before editing and creating deliverables."))
                        .foregroundColor(.secondary)
                        .padding(.top, 40)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
                if discussion.configuration.mode == 1 && !conversation.summary.isEmpty {
                    DisclosureGroup(L("대화 요약 보기 (다음 질문 때 AI들이 읽는 내용)", "Conversation summary (context for the next question)")) {
                        Text(conversation.summary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                    .font(.callout)
                    .foregroundColor(.secondary)
                }
                let hidden = max(0, conversation.turns.count - discussion.shownTurns)
                if hidden > 0 {
                    Button(action: { showEarlierTurns(proxy) }) {
                        Text(L("이전 대화 \(min(hidden, Discussion.turnPage))턴 더 보기 · \(hidden)턴 숨김", "Show \(min(hidden, Discussion.turnPage)) earlier turns · \(hidden) hidden"))
                            .font(.callout)
                    }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity)
                    .background(GeometryReader { marker in
                        Color.clear.preference(key: TranscriptTopKey.self, value: marker.frame(in: .named(ChatViewSize.bottomID)).minY)
                    })
                }
                // Lazy, so a window resize re-lays out only the turns near the screen, not every shown turn.
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(Array(conversation.turns.enumerated()).dropFirst(hidden), id: \.element.id) { index, turn in
                        VStack(alignment: .leading, spacing: 28) {
                            if index > 0, (turn.mode ?? 1) != (conversation.turns[index - 1].mode ?? 1) || turn.modeVersion != conversation.turns[index - 1].modeVersion {
                                ModeChangeMarker(mode: turn.mode ?? 1, version: turn.modeVersion)
                            }
                            let last = index == conversation.turns.count - 1
                            if let day = Self.dayLine(conversation, index) {
                                Text(day)
                                    .font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                                    .frame(maxWidth: .infinity)
                            }
                            TurnView(turn: turn, discussion: discussion, busy: busy,
                                     openEntries: discussion.openEntries.intersection((turn.entries + (turn.peerNotes ?? [])).map(\.id)),
                                     accountLabels: accountLabels, chatFolder: chatFolder, language: AppLanguage.current,
                                     askedTime: turn.askedAt.map { ChatTime.stamp($0) },
                                     answeredTime: (turn.answeredAt ?? (last && turn.askedAt == nil && turn.final != nil ? conversation.updatedAt : nil)).map { ChatTime.stamp($0) },
                                     last: last,
                                     highlight: found.contains(turn.id) ? discussion.findHighlight(turn: turn.id) : FindHighlight())
                                .equatable()
                        }
                        .id(turn.id)
                    }
                }
                // Where the transcript ends, for the jump-to-bottom button (macOS 13 has no scroll position API).
                Color.clear.frame(height: 1).id(ChatViewSize.bottomID)
                    .background(GeometryReader { marker in
                        Color.clear.preference(key: TranscriptBottomKey.self, value: marker.frame(in: .named(ChatViewSize.bottomID)).maxY)
                    })
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .coordinateSpace(name: ChatViewSize.bottomID)
        .onPreferenceChange(TranscriptBottomKey.self) { end in
            let away = end > viewport.size.height + ChatViewSize.bottomSlack
            if away != discussion.awayFromBottom { withAnimation(.easeOut(duration: 0.15)) { discussion.awayFromBottom = away } }
        }
        .onPreferenceChange(TranscriptTopKey.self) { top in
            // The "show earlier" row came into view near the top: add the next page.
            discussion.earlierRowInView = top > -40 && top < viewport.size.height
            if discussion.reachedBottom && discussion.earlierRowInView { showEarlierTurns(proxy) }
        }
        // A new scroll view for each chat (the .id below), so it opens at the latest turn once,
        // instead of keeping the last chat's offset and landing in empty space.
        .onAppear { openAtLatestTurn(proxy) }
        .overlay(alignment: .bottom) {
            if discussion.awayFromBottom {
                Button(action: { withAnimation { proxy.scrollTo(ChatViewSize.bottomID, anchor: .bottom) } }) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                        .overlay(Circle().stroke(Color.secondary.opacity(0.25)))
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
                }
                .buttonStyle(.plainHit).foregroundColor(.primary)
                .padding(.bottom, 10)
                .help(L("맨 아래로", "Scroll to bottom"))
                .accessibilityLabel(L("맨 아래로", "Scroll to bottom"))
                .transition(.opacity)
            }
        }
        // Only a new turn in the same chat: switching chats makes a new scroll view, which does not fire this.
        // Not animated, and once more after the lazy list has laid the new turn out: an animated jump
        // to a turn it knew only by estimate could stop in empty space until the next scroll.
        .onChange(of: discussion.jumpCount) { _ in scrollToJump(proxy) }
        .onChange(of: discussion.current.turns.count) { _ in
            guard let last = discussion.current.turns.last?.id else { return }
            proxy.scrollTo(last, anchor: .top)
            DispatchQueue.main.async { if discussion.current.turns.last?.id == last { proxy.scrollTo(last, anchor: .top) } }
        }
        // A new scroll view also when the window is reopened (showLatestTurns), so it opens at the latest turn again.
        .id("\(discussion.currentID)-\(discussion.transcriptGeneration)")
      }
    }
    }


    // The day above a turn when it starts a new day (turns from before times were saved have none).
    static func dayLine(_ conversation: Conversation, _ index: Int) -> String? {
        let turns = conversation.turns
        let when = { (i: Int) in ChatTime.when(turns[i], last: i == turns.count - 1, updatedAt: conversation.updatedAt) }
        guard let date = when(index) else { return nil }
        if index > 0, let before = when(index - 1), Calendar.current.isDate(before, inSameDayAs: date) { return nil }
        return ChatTime.day(date)
    }

    // Scrolls a just opened chat to its latest turn (twice: the lazy list knows far turns only by estimate),
    // then lets scrolling to the top add earlier turns.
    private func openAtLatestTurn(_ proxy: ScrollViewProxy) {
        let chat = discussion.currentID
        // Opened from a search result: show that turn instead.
        if discussion.jumpTurn != nil { return scrollToJump(proxy, opening: true) }
        DispatchQueue.main.async {
            if let last = discussion.current.turns.last { proxy.scrollTo(last.id, anchor: .top) }
            DispatchQueue.main.async {
                if discussion.currentID == chat, let last = discussion.current.turns.last { proxy.scrollTo(last.id, anchor: .top) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard discussion.currentID == chat else { return }
            discussion.reachedBottom = true
            // A short last page leaves the row in view already: no scroll would add the next one.
            if discussion.earlierRowInView { showEarlierTurns(proxy) }
        }
    }

    // Scrolls to the turn asked for (⌘F, a search result). Again after layout: far turns are known only by estimate.
    private func scrollToJump(_ proxy: ScrollViewProxy, opening: Bool = false) {
        guard let target = discussion.jumpTurn else { return }
        let chat = discussion.currentID
        for delay in [0.0, 0.05, 0.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if discussion.currentID == chat, discussion.jumpTurn == target { proxy.scrollTo(target, anchor: .top) }
            }
        }
        // Earlier pages load only after the user scrolls up from here.
        if opening { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if discussion.currentID == chat { discussion.reachedBottom = true } } }
    }

    // Adds the next page of earlier turns and keeps the turn being read where it was.
    private func showEarlierTurns(_ proxy: ScrollViewProxy) {
        let turns = discussion.current.turns
        guard !discussion.loadingEarlier, turns.count > discussion.shownTurns else { return }
        discussion.loadingEarlier = true
        let anchor = turns[turns.count - discussion.shownTurns].id
        discussion.shownTurns += Discussion.turnPage
        DispatchQueue.main.async {
            proxy.scrollTo(anchor, anchor: .top)
            DispatchQueue.main.async { discussion.loadingEarlier = false }
        }
    }
    // How far (pt) the end may sit below the visible area and still count as the bottom, so the button does not flicker.

    // The message box: text on top, then + on the left and who answers and send on the right. A meeting's own chat
    // is read only: a bar back to the chat it was held for instead.
    @ViewBuilder private var composer: some View {
        if discussion.currentID == Discussion.legacyHistoryRoom {
            Text(L("이전 기록 · 읽기 전용", "Archived history · read only")).foregroundColor(.secondary).padding()
        } else if let link = discussion.current.meetingOf { meetingBar(link) } else { messageBox }
    }

    private func meetingBar(_ link: MeetingLink) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "person.3").foregroundColor(.secondary)
            Text(discussion.current.agentOf != nil ? L("에이전트 기록 · 읽기 전용", "Agent record · read only")
                 : L("회의 기록 · 읽기 전용", "Meeting record · read only")).font(.system(size: 13)).foregroundColor(.secondary)
            Spacer()
            if discussion.conversations.contains(where: { $0.id == link.room }) {
                Button(L("← 원래 채팅으로", "← Back to the chat")) {
                    discussion.open(link.room); discussion.jumpTurn = link.turn; discussion.jumpCount += 1
                }
                .buttonStyle(.link).font(.system(size: 13))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.10)))
    }

    private var messageBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = discussion.attachmentError {
                Text(error).font(.caption).foregroundColor(.red)
            }
            if discussion.hasImages && discussion.configuration.mode != 0 {
                Text(discussion.configuration.mode == 3
                     ? L("그림은 Claude·ChatGPT가 읽고, Gemini에는 근거 메모를 공유합니다.", "Claude/ChatGPT read images; Gemini receives their evidence notes.")
                     : L("사진과 AI가 그린 그림은 참여한 모든 AI에게 전달돼요(Gemini는 파일로 봐요).", "Photos and pictures the AIs drew go to every participating AI (Gemini reads them as files)."))
                    .font(.caption).foregroundColor(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !(discussion.current.queued ?? []).isEmpty || !(discussion.steering[discussion.currentID] ?? []).isEmpty { waitingList }
                if discussion.mentionQuery != nil { mentionList }
                if discussion.slashMenu != nil || discussion.drawSlash != nil { slashList }
                if let text = discussion.drawText, !discussion.drawClosed { DrawOptionsPanel(discussion: discussion, text: text) }
                if !discussion.pendingImages.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(discussion.pendingImages) { item in
                                ZStack(alignment: .topTrailing) {
                                    AttachmentThumbnail(item: item, size: 56)
                                    Button(action: { discussion.removePendingImage(item) }) {
                                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.7))
                                    }
                                    .buttonStyle(.plainHit)
                                    .accessibilityLabel(L("첨부 제거: ", "Remove attachment: ") + item.name)
                                    .disabled(discussion.importingMaterials)
                                }
                                .help(item.name)
                            }
                        }
                    }
                }
                ZStack(alignment: .topLeading) {
                    if discussion.draft.isEmpty {
                        Text(discussion.configuration.mode == 0 ? L("무엇이든 물어보세요", "How can I help you today?") : L("메시지를 입력하세요…", "Write a message…"))
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                            .padding(.leading, 5).padding(.top, 2)
                            .allowsHitTesting(false)
                    }
                    MultilineInput(text: $discussion.draft, height: $discussion.inputHeight,
                                   onSend: { discussion.send() }, onPasteImages: { discussion.addPastedImages($0) },
                                   onKey: { event, editor in mentionKey(event, editor) },
                                   onTextChange: { editor in mentionChanged(editor) }, focusRequest: discussion.focusRequest)
                        .frame(height: discussion.inputHeight)
                        .accessibilityLabel(L("질문 입력", "Message"))
                }
                HStack(spacing: 10) {
                    plusMenu
                    if discussion.configuration.mode == 0 && discussion.current.meetingOf == nil {
                        // A Space (a small app) made from what is typed: the words say so, and the AI hears the Space rules.
                        Button(action: { discussion.askForSpace() }) {
                            Image(systemName: "square.grid.2x2").font(.system(size: 13)).frame(width: 28, height: 28)
                                .background(Circle().strokeBorder(Color.primary.opacity(0.15)))
                        }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .disabled(discussion.running || discussion.importingMaterials)
                        .help(L("Space 만들기: 적은 내용으로 작은 앱(트래커·보드·게임)을 만들어요", "Make a Space: a small app (tracker, board, game) from what you type"))
                        .accessibilityLabel("Space")
                    }
                    if discussion.importingMaterials {
                        ProgressView().controlSize(.small)
                        Text(L("자료를 가져오는 중…", "Importing materials…")).font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    if discussion.running {
                        Text(discussion.stopping ? L("중지 중…", "Stopping…") : L("답변 중…", "Responding…"))
                            .font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    Spacer()
                    if !discussion.routeChoices.isEmpty && !discussion.running { routeChip }
                    if discussion.configuration.mode == 0 && !discussion.running { accountChip; modelChip; effortChip }
                    if discussion.configuration.mode != 0 && !discussion.running { teamChip }
                    composerAction
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            // A light wash over the box colour, so the box stands out from the page in dark mode too.
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.primary.opacity(0.045)))
            .background(RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.10)))
            .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
        }
    }

    static func shortName(_ mode: Int) -> String {
        switch mode {
        case 1: return L("토론", "Discussion")
        case 2: return L("비판 토론", "Critical debate")
        case 3: return L("협업", "Collaboration")
        case 4: return L("투표", "Vote")
        default: return L("기본 대화", "Chat")
        }
    }

    // Who takes part (the crown is the moderator) and, for discussions, turns and length; click for all settings.
    private var teamChip: some View {
        let config = discussion.configuration
        let accounts = discussion.model.accounts
        var names: [String]
        switch config.mode {
        case 3:
            names = accounts.filter { config.accountIDs?.contains($0.id) ?? false }
                .map { ($0.id == config.leaderAccountID ? "👑 " : "") + discussion.label($0) }
        case 4:
            names = accounts.filter { !(config.voteSkippedIDs ?? []).contains($0.id) && !ModelHub.pairEntry($0) }.map { discussion.label($0) }
        default:
            names = config.order.filter { config.participants.contains($0) }
                .map { ($0 == config.leader ? "👑 " : "") + $0.title }
        }
        if names.isEmpty { names = [L("참여 AI 고르기", "Choose participants")] }
        var summary = names.count > 3 ? names.prefix(2).joined(separator: " · ") + L(" 외 \(names.count - 2)", " +\(names.count - 2)") : names.joined(separator: " · ")
        if (1...2).contains(config.mode) {
            summary += "  " + L("\(config.turnsPerAI ?? 4)회", "\(config.turnsPerAI ?? 4) turns") + " · " + SpeechLength.name(SpeechLength.clamp(config.speechLength)).components(separatedBy: " · ").first!
        }
        return Button(action: { discussion.teamSettingsOpen.toggle() }) {
            HStack(spacing: 4) {
                Text(summary).foregroundColor(.primary)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
            }
            .font(.system(size: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("참여 AI와 이 모드의 설정", "Participants and settings for this mode"))
        .popover(isPresented: $discussion.teamSettingsOpen, arrowEdge: .bottom) { teamSettings }
        .disabled(discussion.importingMaterials)
    }

    // @ in plain chat: a numbered list of accounts above the text. 1–9 or Return picks, ↑↓ moves, Esc closes;
    // a picked name is one colored piece that ⌫ removes at once.
    private var mentionList: some View {
        let list = discussion.mentionCandidates()
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element.id) { n, account in
                let usage = discussion.model.latestUsage[account.id]
                Button(action: { if let editor = discussion.mentionEditor { pickMention(account, editor) } }) {
                    HStack(spacing: 8) {
                        Text("\(n + 1)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .frame(width: 18, height: 18)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        Circle().fill(account.provider.color).frame(width: 7, height: 7)
                        Text(discussion.label(account)).font(.system(size: 13))
                        Spacer()
                        Text(AutoPick.describe(usage))
                            .font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(n == discussion.mentionIndex ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text(L("숫자나 Enter로 고르기 · Esc 닫기", "Number or Return to pick · Esc to close"))
                .font(.system(size: 10)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.top, 2)
        }
        .padding(4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // "/" at the start of a message: the ways this chat offers, narrowed as the word is typed. Return or Tab picks
    // (the word becomes "/work "), ↑↓ moves, Esc closes.
    private var slashList: some View {
        let list = discussion.slashMenu?.choices ?? []
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element) { n, choice in
                Button(action: { if let editor = discussion.mentionEditor { pickSlash(choice, editor) } }) {
                    HStack(spacing: 8) {
                        Image(systemName: choice.icon).font(.system(size: 11)).frame(width: 18, height: 18)
                        Text(choice.title).font(.system(size: 13))
                        Text(Route.words(choice).map { "/" + $0 }.joined(separator: "  "))
                            .font(.system(size: 11).monospaced()).foregroundColor(.secondary)
                        Spacer()
                        Text(Route.hint(choice)).font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(n == discussion.slashIndex ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            // "/draw": this Mac's picture model draws the words as typed (Pictures.direct), listed while it can.
            if discussion.drawSlash != nil {
                Button(action: { if let editor = discussion.mentionEditor { pickDraw(editor) } }) {
                    HStack(spacing: 8) {
                        Image(systemName: "paintbrush.pointed").font(.system(size: 11)).frame(width: 18, height: 18)
                        Text(L("그림 그리기", "Draw a picture")).font(.system(size: 13))
                        Text("/draw  /그림").font(.system(size: 11).monospaced()).foregroundColor(.secondary)
                        Spacer()
                        Text(L("이 Mac의 그림 모델이 그대로 그려요", "This Mac's picture model draws it as typed")).font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(discussion.slashIndex >= list.count ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text(L("Enter나 Tab으로 고르기 · Esc 닫기 · 이 메시지에만 적용돼요", "Return or Tab to pick · Esc to close · for this message only"))
                .font(.system(size: 10)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.top, 2)
        }
        .padding(4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func slashChanged(_ editor: NSTextView) {
        let menu = discussion.mentionQuery == nil
            ? Route.slashMenu(editor.string, cursor: editor.selectedRange().location, offered: discussion.routeChoices) : nil
        let draw = discussion.mentionQuery == nil && DrawPanel.available(discussion) ? DrawPanel.slash(editor.string, cursor: editor.selectedRange().location) : nil
        if menu?.query != discussion.slashMenu?.query || draw?.query != discussion.drawSlash?.query { discussion.slashIndex = 0 }
        discussion.slashMenu = menu
        discussion.drawSlash = draw
        // "/draw …" in the box: the option panel reads it as it is typed; Esc closed it until the box holds another message.
        let typed = DrawPanel.available(discussion) && draw == nil ? DrawPanel.typed(editor.string) : nil
        let opened = typed != nil
        if !opened { discussion.drawClosed = false }
        if opened && typed != discussion.drawText { discussion.drawIndex = 0 }
        discussion.drawText = opened ? typed : nil
    }

    private func pickDraw(_ editor: NSTextView) {
        guard let menu = discussion.drawSlash else { return }
        discussion.slashMenu = nil; discussion.drawSlash = nil
        let range = NSRange(location: menu.location, length: 1 + (menu.query as NSString).length)
        guard NSMaxRange(range) <= (editor.string as NSString).length else { return }
        let after = NSMaxRange(range) < (editor.string as NSString).length
        let token = "/draw" + (after ? "" : " ")
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        // Past the space already there, and the "/" list stays shut on the word just picked (as pickSlash); the panel opens.
        if after { editor.setSelectedRange(NSRange(location: menu.location + (token as NSString).length + 1, length: 0)) }
        discussion.slashMenu = nil; discussion.drawSlash = nil
        discussion.drawText = DrawPanel.typed(editor.string)
        editor.window?.makeFirstResponder(editor)
    }

    private func pickSlash(_ choice: RouteChoice, _ editor: NSTextView) {
        guard let menu = discussion.slashMenu else { return }
        discussion.slashMenu = nil
        let range = NSRange(location: menu.location, length: 1 + (menu.query as NSString).length)
        guard NSMaxRange(range) <= (editor.string as NSString).length else { return }
        // Keep a space already there after the word instead of doubling it.
        let after = NSMaxRange(range) < (editor.string as NSString).length
            && CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar((editor.string as NSString).character(at: NSMaxRange(range))) ?? "x")
        let token = "/" + (Route.words(choice).first ?? "") + (after ? "" : " ")
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        if after { editor.setSelectedRange(NSRange(location: menu.location + (token as NSString).length + 1, length: 0)) }
        discussion.slashMenu = nil
        editor.window?.makeFirstResponder(editor)
    }

    // Opens, narrows or closes the list as the text after @ changes; colors the picked names.
    private func mentionChanged(_ editor: NSTextView) {
        discussion.mentionEditor = editor
        defer { colorMentions(editor); slashChanged(editor) }
        guard discussion.configuration.mode == 0 else { discussion.mentionQuery = nil; return }
        let text = editor.string as NSString
        let cursor = editor.selectedRange().location
        var at: Int?
        var i = cursor - 1
        while i >= 0 && cursor - i <= 24 {
            let c = text.character(at: i)
            if c == 64 { at = i; break }       // @
            if c == 10 { break }               // a new line ends the search
            i -= 1
        }
        guard let at, at == 0 || CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: at - 1)) ?? " ") else {
            discussion.mentionQuery = nil; return
        }
        // Right after a name already picked: no list.
        let tail = text.substring(from: at)
        for id in discussion.draftMentions {
            if let account = discussion.model.accounts.first(where: { $0.id == id }), tail.hasPrefix("@" + discussion.label(account)) {
                discussion.mentionQuery = nil; return
            }
        }
        let query = text.substring(with: NSRange(location: at + 1, length: cursor - at - 1))
        if query != discussion.mentionQuery { discussion.mentionIndex = 0 }
        discussion.mentionLocation = at
        discussion.mentionQuery = query
        if discussion.mentionCandidates().isEmpty { discussion.mentionQuery = nil }
    }

    private func mentionKey(_ event: NSEvent, _ editor: NSTextView) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if event.keyCode == 51, flags.isEmpty, editor.selectedRange().length == 0 {
            // ⌫ right after a picked name removes the whole name and the pick.
            let text = editor.string as NSString
            let cursor = editor.selectedRange().location
            for id in discussion.draftMentions {
                guard let account = discussion.model.accounts.first(where: { $0.id == id }) else { continue }
                for token in ["@" + discussion.label(account) + " ", "@" + discussion.label(account)] {
                    let length = (token as NSString).length
                    if cursor >= length, text.substring(with: NSRange(location: cursor - length, length: length)) == token {
                        let range = NSRange(location: cursor - length, length: length)
                        if editor.shouldChangeText(in: range, replacementString: "") {
                            editor.replaceCharacters(in: range, with: "")
                            editor.didChangeText()
                        }
                        if !(editor.string.contains("@" + discussion.label(account))) { discussion.draftMentions.removeAll { $0 == id } }
                        return true
                    }
                }
            }
            return false
        }
        // Shift too: Shift+Return keeps making a new line.
        if discussion.slashMenu != nil || discussion.drawSlash != nil, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           discussion.mentionQuery == nil {
            let choices = discussion.slashMenu?.choices ?? []
            let count = choices.count + (discussion.drawSlash == nil ? 0 : 1)
            switch event.keyCode {
            case 36, 76, 48:                              // Return, Enter, Tab
                let n = min(discussion.slashIndex, count - 1)
                if n < choices.count { pickSlash(choices[n], editor) } else { pickDraw(editor) }
                return true
            case 125: discussion.slashIndex = min(discussion.slashIndex + 1, count - 1); return true   // ↓
            case 126: discussion.slashIndex = max(discussion.slashIndex - 1, 0); return true            // ↑
            case 53: discussion.slashMenu = nil; discussion.drawSlash = nil; return true               // Esc
            default: return false
            }
        }
        // The /draw panel: Tab fills the option name being typed, ↑↓ moves among them, Esc closes the panel.
        if let text = discussion.drawText, !discussion.drawClosed, flags.isEmpty, !event.modifierFlags.contains(.shift) {
            let list = DrawPanel.read(text).completions
            switch event.keyCode {
            case 48 where !list.isEmpty: DrawPanel.complete(list[min(discussion.drawIndex, list.count - 1)], editor); return true   // Tab
            case 125 where !list.isEmpty: discussion.drawIndex = min(discussion.drawIndex + 1, list.count - 1); return true       // ↓
            case 126 where !list.isEmpty: discussion.drawIndex = max(discussion.drawIndex - 1, 0); return true                    // ↑
            case 53: discussion.drawClosed = true; return true                                                                     // Esc
            default: break
            }
        }
        guard discussion.mentionQuery != nil, flags.isEmpty else { return false }
        let list = discussion.mentionCandidates()
        guard !list.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76, 48:                                  // Return, Enter, Tab
            pickMention(list[min(discussion.mentionIndex, list.count - 1)], editor); return true
        case 125: discussion.mentionIndex = min(discussion.mentionIndex + 1, list.count - 1); return true   // ↓
        case 126: discussion.mentionIndex = max(discussion.mentionIndex - 1, 0); return true                // ↑
        case 53: discussion.mentionQuery = nil; return true                                                // Esc
        default:
            if let key = event.charactersIgnoringModifiers, let n = Int(key), (1...list.count).contains(n) {
                pickMention(list[n - 1], editor); return true
            }
            return false
        }
    }

    private func pickMention(_ account: Account, _ editor: NSTextView) {
        let cursor = editor.selectedRange().location
        let start = discussion.mentionLocation
        guard start <= cursor, cursor <= (editor.string as NSString).length else { return }
        if !discussion.draftMentions.contains(account.id) { discussion.draftMentions.append(account.id) }
        discussion.mentionQuery = nil
        let range = NSRange(location: start, length: cursor - start)
        let token = "@" + discussion.label(account) + " "
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        editor.window?.makeFirstResponder(editor)
    }

    private func colorMentions(_ editor: NSTextView) {
        guard !editor.hasMarkedText(), let storage = editor.textStorage else { return }
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor]
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(plain, range: whole)
        for id in discussion.draftMentions {
            guard let account = discussion.model.accounts.first(where: { $0.id == id }) else { continue }
            let token = "@" + discussion.label(account)
            var search = NSRange(location: 0, length: storage.length)
            while true {
                let found = (storage.string as NSString).range(of: token, options: [], range: search)
                if found.location == NSNotFound { break }
                storage.addAttributes([.foregroundColor: NSColor.controlAccentColor, .font: NSFont.systemFont(ofSize: 14, weight: .semibold)], range: found)
                let next = found.location + found.length
                search = NSRange(location: next, length: storage.length - next)
            }
        }
        storage.endEditing()
        editor.typingAttributes = plain
    }

    private var plusMenu: some View {
        Menu {
            Button(L("파일 첨부", "Attach files")) { discussion.chooseFiles() }
            Button(L("폴더 연결 (모든 권한)", "Link folder (full access)")) { discussion.chooseMaterials(folder: true) }
            if discussion.configuration.mode == 0 {
                Button(L("새 프로젝트… (Git·GitHub)", "New project… (Git and GitHub)")) { discussion.newProjectFromMenu() }
                if discussion.current.workspace?.project == nil {
                    Button(L("문서 프로젝트 연결… (논문·슬라이드, Git 없음)", "Documents project… (papers and slides, no Git)")) { discussion.linkDocumentsProject() }
                }
                if discussion.current.workspace?.project != nil || discussion.current.workspace?.roots.contains(where: \.directory) == true {
                    Button(discussion.current.workspace?.isFullAuto == true ? L("완전 자동 끄기 (카드로 확인)", "Turn off full auto (confirm with cards)") : L("완전 자동 켜기", "Turn on full auto")) { discussion.toggleFullAuto() }
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                .frame(width: 28, height: 28)
                .background(Circle().strokeBorder(Color.primary.opacity(0.15)))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .foregroundColor(.secondary)
        .accessibilityLabel(L("첨부", "Attach"))
        .help(L("사진·파일·폴더 첨부", "Attach photos, files or folders"))
        .disabled(discussion.running || discussion.importingMaterials)
    }

    // Messages sent while this chat answers: the ones the answer may still read, then the queue (sent together at the end).
    private var waitingList: some View {
        let queued = discussion.current.queued ?? [], steering = discussion.steering[discussion.currentID] ?? []
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "tray.full").foregroundColor(.secondary)
                Text(queued.isEmpty ? L("답에 전달 중 \(steering.count)개", "\(steering.count) passing into the answer")
                     : L("대기 중 \(queued.count)개 · 답이 끝나면 한 번에 보내요", "\(queued.count) waiting · sent together when the answer ends"))
                    .font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
                Spacer()
                if !queued.isEmpty {
                    Button(discussion.running ? L("멈추고 지금 보내기", "Stop and send now") : L("지금 보내기", "Send now")) { discussion.sendQueueNow() }
                        .buttonStyle(.link).font(.system(size: 12))
                        .disabled(discussion.stopping || (!discussion.running && discussion.runningRooms.count >= Discussion.maxRunning))
                }
            }
            ForEach(steering, id: \.message.id) { pair in
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10)).foregroundColor(.secondary)
                    Text(pair.message.text).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    Text(L("AI가 읽으면 이 답에 반영돼요", "Read into this answer when the AI gets to it")).font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
            ForEach(Array(queued.enumerated()), id: \.element.id) { n, message in
                HStack(spacing: 6) {
                    Text("\(n + 1).").font(.system(size: 12)).foregroundColor(.secondary)
                    if !(message.images ?? []).isEmpty { Image(systemName: "photo").font(.system(size: 11)).foregroundColor(.secondary) }
                    Text(message.text).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    Button(action: { discussion.editQueued(message.id) }) { Image(systemName: "pencil") }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .help(L("입력창으로 꺼내서 고치기", "Back into the message box to change it"))
                    Button(action: { discussion.removeQueued(message.id) }) { Image(systemName: "xmark") }
                        .buttonStyle(.plainHit).foregroundColor(.secondary)
                        .help(L("대기 중인 메시지 지우기", "Remove the waiting message"))
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    private var queueButton: some View {
        Button(action: { discussion.send() }) {
            Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white).frame(width: 30, height: 30)
        }
        .buttonStyle(.plainHit)
        .background(Color.accentColor, in: Circle())
        .accessibilityLabel(L("보내기 (답이 끝나면 이어서)", "Send (after this answer)"))
        .help(L("답하는 중이에요. 지금 답에 전달하거나, 끝나면 이어서 보내요 (Enter)", "Still answering: passed into this answer, or sent when it ends (Enter)"))
        .keyboardShortcut(.return, modifiers: .command)
    }

    @ViewBuilder private var composerAction: some View {
        if discussion.running && discussion.canSend { queueButton }
        if discussion.running && discussion.debateCancellation != nil {
            Button(action: { discussion.stopDebate() }) {
                Image(systemName: "stop.fill").font(.system(size: 11, weight: .semibold))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plainHit)
            .background(Color.secondary.opacity(0.18), in: Circle())
            .accessibilityLabel(L("중지", "Stop"))
            .help(L("응답 중지", "Stop responding"))
            .disabled(discussion.stopping)
        } else if discussion.running {
            ProgressView().controlSize(.small).frame(width: 30, height: 30)
        } else {
            Button(action: { discussion.send() }) {
                Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white).frame(width: 30, height: 30)
            }
            .buttonStyle(.plainHit)
            .background(!discussion.canSend
                        ? Color.secondary.opacity(0.3) : Color.accentColor, in: Circle())
            .accessibilityLabel(L("보내기", "Send"))
            .help(discussion.runningRooms.count >= Discussion.maxRunning
                  ? L("동시에 \(Discussion.maxRunning)개 대화까지 답할 수 있어요. 하나가 끝나면 보낼 수 있어요.",
                      "Up to \(Discussion.maxRunning) chats can answer at once. Send when one finishes.")
                  : L("전송 (Enter)", "Send (Enter)"))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!discussion.canSend)
        }
    }

    private var collaborationControls: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack {
                ForEach(discussion.model.accounts.filter { $0.isCloud || discussion.model.localEnabled }, id: \.id) { account in
                    HStack(spacing: 3) {
                        Toggle(discussion.label(account), isOn: Binding(
                            get: { discussion.configuration.accountIDs?.contains(account.id) ?? false },
                            set: { enabled in discussion.configure { config in
                                var selected = config.accountIDs ?? []
                                selected.removeAll { $0 == account.id }
                                // A local model takes the place of the other one checked (only one fits in memory).
                                if enabled && account.isLocal {
                                    selected.removeAll { id in discussion.model.accounts.contains { $0.id == id && $0.isLocal } }
                                }
                                if enabled { selected.append(account.id) }
                                config.accountIDs = selected
                            } }))
                        Button(action: { discussion.configure { $0.leaderAccountID = account.id; $0.leader = account.provider } }) {
                            Image(systemName: discussion.configuration.leaderAccountID == account.id ? "crown.fill" : "crown")
                        }.buttonStyle(.plainHit).help(L("대표로 지정", "Make moderator"))
                    }.padding(5).background(Color.secondary.opacity(0.1)).cornerRadius(6)
                    .aiColorMenu(account.provider)
                }
            }.toggleStyle(.checkbox)
        }.disabled(discussion.running || discussion.importingMaterials)
    }

    // Who answers: automatic (most usage left), or the accounts checked for this chat. Two or more checked: in a
    // plain chat all answer every message at the same time; in a project chat one works (the lead) and the others
    // review its changes. @ in a message calls others for that message only.
    // How the next message is answered: the app decides (automatic), or the way picked here, for that message only.
    private var routeChip: some View {
        let picked = discussion.pickedRoute
        return Menu {
            Button((picked == nil ? "✓ " : "") + L("자동 (앱이 판단)", "Automatic (the app decides)")) { discussion.pickedRoute = nil }
            Divider()
            ForEach(discussion.routeChoices, id: \.self) { choice in
                Button((picked == choice ? "✓ " : "") + choice.title + "  /" + (Route.words(choice).first ?? "")) {
                    discussion.pickedRoute = choice
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: picked?.icon ?? "wand.and.stars").font(.system(size: 11))
                Text(picked?.title ?? L("자동", "Auto"))
            }
            .font(.system(size: 12))
            .foregroundColor(picked == nil ? .secondary : .accentColor)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("이 메시지를 어떻게 답할지 고르기. 보내면 다시 자동이 돼요. 메시지 앞에 /work(/w), /meet(/m) 처럼 써도 돼요. / 만 치면 목록이 나와요.",
                "How to answer this message. Back to automatic after sending. You can also start the message with /work (/w), /meet (/m)… Type / for the list."))
    }

    // The four pickers' look: the picker's own icon, then Auto (gray) or what was picked (accent).
    private func chipLabel(_ icon: String, _ title: String, picked: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11))
            Text(title).lineLimit(1)
        }
        .font(.system(size: 12))
        .foregroundColor(picked ? .accentColor : .secondary)
    }

    // Who answers. Auto shows only "Auto": the app picks (the tooltip says who it would be now); usage is in the menu.
    private var accountChip: some View {
        let config = discussion.configuration
        let members = discussion.memberIDs
        let project = discussion.current.workspace?.project != nil
        let crew = discussion.crew(project: project)
        let next = discussion.soloNext
        let lock = discussion.current.enterpriseLock
        func name(_ id: String) -> String { discussion.model.accounts.first { $0.id == id }.map { discussion.label($0) } ?? id }
        return Menu {
            Button((members.isEmpty ? "✓ " : "") + L("자동 (남은 사용량 기준)", "Automatic (most usage left)")) { discussion.pickAccountAuto(room: discussion.currentID) }
            Divider()
            Text(project ? L("여러 명 체크: 한 명이 작업하고 나머지가 검수해요", "Check several: one works, the others review")
                         : L("여러 명 체크: 모두 함께 답해요", "Check several: they all answer"))
            // Accounts switched off in Settings are not picked automatically, but may be checked here.
            ForEach(discussion.model.accounts, id: \.id) { account in
                Button((members.contains(account.id) ? "✓ " : "") + discussion.label(account) + " · "
                       + AutoPick.describe(discussion.model.latestUsage[account.id])) {
                    discussion.toggleMember(account.id, room: discussion.currentID)
                }
                .disabled(!Enterprise.permits(account, lock: lock))   // an Enterprise chat: personal accounts cannot take part
            }
            if members.count >= 2 {
                Divider()
                Menu(L("작업 담당", "Who does the work")) {
                    Button((config.leadID == nil ? "✓ " : "") + L("자동 (앱이 정하고 유지)", "Automatic (the app picks and keeps one)")) {
                        discussion.configure { $0.leadID = nil }
                    }
                    ForEach(members.filter { id in !project || discussion.model.accounts.contains { $0.id == id && $0.isCloud } }, id: \.self) { id in
                        Button((config.leadID == id ? "✓ " : "") + name(id)) { discussion.configure { $0.leadID = id } }
                    }
                }
            }
            Divider()
            if let lock {
                Text(lock.isPersonal ? L("🔒 개인 방 (해제할 수 없어요)", "🔒 Personal chat (cannot be undone)")
                                     : L("🔒 \(lock.name) Enterprise 방 (해제할 수 없어요)", "🔒 \(lock.name) Enterprise chat (cannot be undone)"))
            } else {
                EnterpriseLockButtons(discussion: discussion, room: discussion.currentID)
            }
        } label: {
            // A menu label keeps a single text view, so the name and usage are one concatenated Text.
            if let crew, project {
                (Text(Image(systemName: "person.2")) + Text(" " + L("작업 ", "Work ")).foregroundColor(.secondary) + Text(name(crew.lead)).foregroundColor(.primary)
                 + Text(" · " + L("검수 ", "Review ")).foregroundColor(.secondary) + Text(crew.others.map(name).joined(separator: ", ")).foregroundColor(.primary))
                    .font(.system(size: 12))
            } else if let crew {
                (Text(Image(systemName: "person.2")) + Text(" " + ([crew.lead] + crew.others).map(name).joined(separator: " + ")).foregroundColor(.primary))
                    .font(.system(size: 12))
            } else if members.count >= 2 {
                (Text(Image(systemName: "person.2")) + Text(" " + members.map(name).joined(separator: " + ")).foregroundColor(.secondary))
                    .font(.system(size: 12))
            } else {
                let side = lock.map { $0.isPersonal ? L("개인 · ", "Personal · ") : "Enterprise · " } ?? ""
                chipLabel("person.crop.circle", side + (members.isEmpty ? L("자동", "Auto") : name(members[0])), picked: !members.isEmpty)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help((members.isEmpty ? L("지금 자동이면: ", "Automatic now: ") + (next.map { discussion.label($0) } ?? L("쓸 수 있는 계정 없음", "No account available")) + "\n" : "")
              + L("답할 AI: 자동이면 5시간이 \(Int(AutoPick.threshold))% 이상 남은 계정 중 주간이 가장 많이 남은 계정. 여러 명을 체크하면 일반 채팅에서는 모두 동시에 답하고, 프로젝트 채팅에서는 한 명이 작업하고 나머지가 바뀐 내용을 검수해요 (@는 그 메시지에만 적용).",
                "Who answers: automatic picks, among accounts with at least \(Int(AutoPick.threshold))% of the 5-hour limit left, the one with the most weekly usage left. Check several: in a plain chat they all answer at the same time; in a project chat one works and the others review its changes (@ applies to one message only)."))
    }

    // The account picked by hand (one only), whose model the chat may pick.
    private var pickedAccount: Account? {
        discussion.configuration.soloAccountID.flatMap { id in discussion.model.accounts.first { $0.id == id } }
    }

    // The model, only once one account is picked by hand (a model belongs to an account's kind and plan). Auto: the
    // account's setting in Settings by AI. Kept until changed; picking another account or Auto sets it back to Auto.
    @ViewBuilder private var modelChip: some View {
        let account = pickedAccount
        if let account, account.isCloud {
            let room = discussion.currentID
            let picked = discussion.configuration.model
            CloudModelPicker(account: account, picked: picked,
                             autoTitle: L("자동 (AI별 설정)", "Automatic (Settings by AI)"),
                             choose: { discussion.pickModel($0, room: room) }) { title in
                chipLabel("cpu", title, picked: picked != nil)
                    .frame(minHeight: 22)
            }
            .id(room)
            .help(L("이 채팅에서 쓸 모델", "Model for this chat"))
        } else {
            localModelChip(account)
        }
    }

    private func localModelChip(_ account: Account?) -> some View {
        let picked = account == nil ? nil : discussion.configuration.model
        let choices = account.map { ChatModelChoices.shared.choices($0) } ?? []
        let title = picked.map { p in choices.first { $0.id == p }?.title ?? p } ?? L("자동", "Auto")
        let local = account.map(ModelHub.isLocalAI) == true ? modelChoices.memory : nil
        return Menu {
            if let local {
                ForEach(ModelMemoryText.header(local), id: \.self) { Text($0) }
                Divider()
            }
            Button((picked == nil ? "✓ " : "") + L("자동 (Settings의 AI별 설정)", "Automatic (Settings by AI)")) { discussion.pickModel(nil, room: discussion.currentID) }
            if !choices.isEmpty { Divider() }
            let text = choices.filter { Discussion.pictureModel($0.id) == nil }, pictures = choices.filter { Discussion.pictureModel($0.id) != nil }
            ForEach(text, id: \.id) { choice in
                Button((picked == choice.id ? "✓ " : "") + (local.map { ModelMemoryText.line(choice, $0) } ?? choice.title)) { discussion.pickModel(choice.id, room: discussion.currentID) }
            }
            if local != nil {
                Divider()
                Text(ModelMemoryText.legend)
            }
            // Picture models: picked, the chat's messages are drawn as written (like /draw); the AIs' pictures follow
            // Settings by AI (Illuminati's picture maker).
            if !pictures.isEmpty {
                Divider()
                Text(L("그림 모델: 고르면 이 방 메시지를 그대로 그려요", "Picture models: picked, this chat's messages are drawn as written"))
                ForEach(pictures, id: \.id) { choice in
                    Button((picked == choice.id ? "✓ " : "") + choice.title + (ModelHub.pictureModel(.imageDraw).map { Discussion.picturePrefix + $0.repo == choice.id } == true ? L(" · 기본", " · default") : "")) {
                        discussion.pickModel(choice.id, room: discussion.currentID)
                    }
                }
                Text(L("어느 AI에서든 /draw 프롬프트: 기본 그림 모델이 바로 그려요", "/draw prompt in any chat: the default picture model draws it"))
            }
        } label: { chipLabel("cpu", title, picked: picked != nil) }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // Read just before the menu opens (the pointer reaches the chip first), so its numbers are the Mac's now.
        .onHover { inside in if inside, let account, ModelHub.isLocalAI(account) { modelChoices.readMemory() } }
        .onAppear { if let account, ModelHub.isLocalAI(account) { modelChoices.readMemory() } }
        // The chip stays on screen while the AI chip changes, so switching to Illuminati reads too (a click with no hover).
        .onChange(of: account?.id) { _ in if let account, ModelHub.isLocalAI(account) { modelChoices.readMemory() } }
        .disabled(account == nil || account.map { $0.isLocal && !ModelHub.isLocalAI($0) } == true)
        .help(account == nil ? L("모델: 계정을 하나 고르면 그 계정의 모델을 정할 수 있어요", "Model: pick one account to choose its model")
              : L("이 채팅에서 쓸 모델. 계정을 바꾸거나 자동으로 돌리면 모델도 자동이 돼요.", "The model for this chat. Changing the account, or setting it to automatic, sets the model back to automatic."))
    }

    // How hard this chat's answers think. Auto: the account's setting, else medium for chats and higher for work. A level
    // the model does not take runs at the highest one it does (ModelHub.efforts).
    private var effortChip: some View {
        let account = pickedAccount, picked = discussion.configuration.effort
        let levels = ModelHub.efforts(account, model: discussion.configuration.model)
        return Menu {
            Button((picked == nil ? "✓ " : "") + L("자동 (일에 맞게)", "Automatic (by the work)")) { discussion.pickEffort(nil, room: discussion.currentID) }
            Divider()
            ForEach(levels, id: \.self) { level in
                Button((picked == level ? "✓ " : "") + ModelHub.effortTitle(level)) { discussion.pickEffort(level, room: discussion.currentID) }
            }
        } label: { chipLabel("brain", ModelHub.effortTitle(levels.isEmpty ? nil : picked), picked: picked != nil && !levels.isEmpty) }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(levels.isEmpty)
        .help(levels.isEmpty ? L("thinking: 이 모델은 모델이 정해요", "Thinking: this model decides it itself")
              : L("이 채팅의 thinking. 자동이면 일반 답은 중간, 작업·검수는 높게. 모델이 못 받는 단계면 받는 가장 높은 단계로 내려요.",
                  "Thinking for this chat. Automatic: medium for answers, higher for work and review. A level the model lacks runs at the highest it takes."))
    }

    // Mode 4: every account votes unless unchecked (two-Mac MLX models never: they start only when asked by name); the
    // crown drafts the choices when none are listed.
    private var voteControls: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack {
                ForEach(discussion.model.accounts.filter { !ModelHub.pairEntry($0) }, id: \.id) { account in
                    let config = discussion.configuration
                    let moderator = config.leaderAccountID ?? discussion.model.accounts.first { $0.provider == config.leader }?.id
                    HStack(spacing: 3) {
                        Toggle(discussion.label(account), isOn: Binding(
                            get: { !(discussion.configuration.voteSkippedIDs ?? []).contains(account.id) },
                            set: { enabled in discussion.configure { config in
                                var skipped = config.voteSkippedIDs ?? []
                                skipped.removeAll { $0 == account.id }
                                if !enabled { skipped.append(account.id) }
                                config.voteSkippedIDs = skipped
                            } }))
                        Button(action: { discussion.configure { $0.leaderAccountID = account.id; $0.leader = account.provider } }) {
                            Image(systemName: moderator == account.id ? "crown.fill" : "crown")
                        }.buttonStyle(.plainHit).help(L("대표로 지정 (선택지를 적지 않았을 때 선택지를 만듦)", "Make moderator (drafts the choices when none are listed)"))
                    }.padding(5).background(Color.secondary.opacity(0.1)).cornerRadius(6)
                    .aiColorMenu(account.provider)
                }
            }.toggleStyle(.checkbox)
        }.disabled(discussion.running || discussion.importingMaterials)
    }

    private var sequentialControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(discussion.configuration.order, id: \.rawValue) { provider in
                    HStack(spacing: 3) {
                        Toggle(provider.title, isOn: Binding(
                            get: { discussion.configuration.participants.contains(provider) },
                            set: { discussion.setParticipation(provider, enabled: $0) }))
                            .aiColorMenu(provider)
                        Menu {
                            Button(L("대표로 지정", "Make moderator")) {
                                discussion.configure { $0.leader = provider }
                            }
                            .disabled(!discussion.configuration.participants.contains(provider))
                        } label: {
                            if discussion.configuration.leader == provider {
                                Image(systemName: "crown.fill")
                                    .foregroundColor(.accentColor)
                            } else {
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(L("대표 선택", "Choose moderator"))
                        Image(systemName: "line.3.horizontal")
                            .foregroundColor(.secondary)
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                            .help(L("끌어서 발언 순서 변경", "Drag to reorder speakers"))
                            .accessibilityLabel(provider.title + L(" 순서 이동", " reorder handle"))
                            .onDrag {
                                guard !discussion.running else { return NSItemProvider() }
                                discussion.draggingProvider = provider
                                discussion.draggingConversationID = discussion.currentID
                                return NSItemProvider(object: provider.rawValue as NSString)
                            }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(6)
                    .onDrop(of: [UTType.text], delegate: ParticipantDropDelegate(discussion: discussion, target: provider))
                }
                Spacer(minLength: 0)
            }
            .toggleStyle(.checkbox)

        }
        .disabled(discussion.running || discussion.importingMaterials)
    }
}

private struct TranscriptTopKey: PreferenceKey {
    static var defaultValue: CGFloat = -.infinity
    // Only the "show earlier" row sets it; the larger value keeps it from being overwritten by the views after it.
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct TranscriptBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ParticipantDropDelegate: DropDelegate {
    let discussion: Discussion
    let target: Account.Provider

    func validateDrop(info: DropInfo) -> Bool {
        !discussion.running && discussion.draggingProvider != nil
            && discussion.draggingConversationID == discussion.currentID
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info), let source = discussion.draggingProvider else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            discussion.moveProvider(source, to: target)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        discussion.draggingProvider = nil
        discussion.draggingConversationID = nil
        return true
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
                discussion.showLatestTurns()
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
        discussion.focusRequest += 1   // opened from the menu or the Dock: type right away
    }
}

// Which side panels fit in the chat window (no @State: this Mac's Command Line Tools cannot build SwiftUI's @State macro). Published only when one changes.
final class ChatLayout: ObservableObject {
    static let shared = ChatLayout()
    @Published private(set) var wide = true
    @Published private(set) var notesFit = true
    @Published private(set) var notesFitAlone = true
    @Published private(set) var macFit = true
    @Published private(set) var macFitAlone = true
    @Published private(set) var todoFit = true
    @Published private(set) var todoFitAlone = true
    @Published private(set) var short = false   // under 600pt high: the goal card unfolds fewer rows


    func measure(_ width: CGFloat) {
        let isWide = width >= ChatViewSize.sidebarFits
        let beside = width - ChatViewSize.panelWidth
        let besideWithSidebar = beside - ChatViewSize.sidebarWidth - 1
        let fit = besideWithSidebar >= ChatViewSize.wide
        let fitAlone = beside >= ChatViewSize.wide
        if isWide != wide { wide = isWide }
        if fit != notesFit { notesFit = fit }
        if fitAlone != notesFitAlone { notesFitAlone = fitAlone }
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

    // Illuminati's: its text models, then the picture models on this Mac ("picture:<repo>", Discussion.picturePick), which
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
        ModelHub.pictureModels.map { Choice(id: Discussion.picturePrefix + $0.repo, title: "🖼 " + $0.title) }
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
