import Foundation
import Cocoa
import Combine
import AIAccounts

// The chat window's screen state (layer 4, UI; docs/AICHAT_INTERNAL_PLAN.md 6, E4a): never saved, never sent to an AI.
// The chat (Discussion) owns one and passes its changes on, so every view that observes the chat redraws as before.
final class ChatNavigation: ObservableObject {
    // Chat window only (not saved): sidebar search.
    @Published var sidebarSearching = false
    @Published var sidebarSearch = ""
    @Published var searchSide = ChatSearch.SideFilter.all
    @Published var searchKind = ChatSearch.KindFilter.all
    // The transcript's end is out of view: the chat shows a jump-to-bottom button above the message box.
    @Published var awayFromBottom = false
    // Long chats draw only the latest turns; scrolling to the top adds earlier ones. Display only:
    // the saved history and what the AIs receive are untouched.
    @Published var shownTurns = ChatNavigation.turnPage
    // Turns drawn when a chat opens, and how many each scroll to the top adds.
    static let turnPage = 20
    // Earlier turns are added only after the chat has opened at its latest turn, so opening it does not load them all.
    var reachedBottom = false
    var loadingEarlier = false
    var earlierRowInView = false
    @Published var transcriptGeneration = 0   // bumped to open the transcript afresh
    // ⌘F in the open chat (ChatFind.swift), and a turn the transcript is asked to scroll to (also from search results).
    @Published var findOpen = false
    @Published var findText = ""
    @Published var findPosition = 0
    @Published var findFocus = 0
    var findFresh = true
    var findSpeaker: String?
    @Published var replyBack: ReplyLocation?
    @Published var replyTarget: ReplyLocation?
    @Published var jumpTurn: UUID?
    @Published var jumpCount = 0

    // The answer shown in the right "Answers" panel: a summed-up turn's chip (ChatWindow.swift DigestChips).
    struct AnswersPanelTarget: Equatable {
        let turnID: UUID
        var speaker: String
        var openedByFind = false
    }
    // Each opens its tab in the right panel (RightPanel.swift) beside the others, and closing it closes the tab.
    @Published var answersPanel: AnswersPanelTarget? {
        didSet { if answersPanel != nil { if answersPanel != oldValue { showTab(.answers) } } else { dropTab(.answers) } }
    }
    @Published var diffPanel: DiffPanelModel? {
        didSet { if diffPanel != nil { showTab(.diff) } else { dropTab(.diff) } }
    }
    @Published var turnDiffs: [TurnDiff] = []

    func showDiff(_ target: DiffTarget) { diffPanel = DiffPanelModel(target) }

    // The right panel's tabs (RightPanel.swift), kept while the window is open: their order, the one in front (and the
    // one before it, which comes back when it closes), and the user's choice of the whole panel or its rail.
    @Published var panelOrder: [PanelTab] = [.notes]
    @Published var panelFront: PanelTab? = .notes
    var panelBefore: PanelTab?
    @Published var panelExpanded = true
    @Published var panelYield = false    // the sidebar was pinned where both do not fit: the panel waits on its rail
    @Published var notesClosed = false   // Notes' ×: closed until another chat opens
    @Published var chatTodos = false     // the open chat's project TODOs, opened from "+"
    @Published var activityShown = false // the assistant's activity (Discussion.activityShown)
    // Files opened from links (FileLinks.swift), each its chat's tab (hidden in other chats, back when it opens again),
    // and the chats whose Files list is open.
    @Published var fileTabs: [FileTab] = []
    @Published var filesRooms: Set<UUID> = []
    private var macShown: AnyCancellable?

    @Published var viewingSpace: String?           // a Space in place of the chat (SpaceView.swift)
    @Published var boardTab: BoardTab = .todo       // a project's folder: its Project info (ProjectInfoView.swift) or its whole TODO board
    @Published var splitPlanShown: Set<String> = []   // approved split cards unfolded by the user
    @Published var inputHeight: CGFloat = 40
    // The inbox's tab (Inbox.swift); closed at launch, so it is never a window that stays up.
    @Published var inboxShown = false {
        didSet { if inboxShown != oldValue { if inboxShown { showTab(.inbox) } else { dropTab(.inbox) } } }
    }
    // Manual opens belong to the current project; ChatView decides when its TODOs open automatically.
    @Published var todoPanelOpened = false
    @Published var teamSettingsOpen = false   // the team mode settings popover in the message box
    // @ in the message box: the list while it is open.
    @Published var mentionQuery: String?      // what was typed after @ (the list is open while this is set)
    @Published var mentionIndex = 0
    var mentionLocation = 0
    weak var mentionEditor: NSTextView?      // the message box, for picking from the list with the mouse
    @Published var focusRequest = 0          // bumped when a new chat opens: the message box takes the typing
    @Published var slashMenu: (location: Int, query: String, choices: [RouteChoice])?   // "/" typed first: the ways to pick
    @Published var drawSlash: (location: Int, query: String)?    // "/d…" typed first: "/draw" in that list (DrawPanel)
    @Published var drawText: String?                             // what follows "/draw " in the box, while it is one
    @Published var drawClosed = false                            // Esc closed the panel for this message
    @Published var drawIndex = 0
    @Published var slashIndex = 0
    @Published var imageDropActive = false  // a photo is being dragged over the chat window
    @Published var openEntries: Set<UUID> = []  // AI replies unfolded in the chat (not saved)
    // The rooms under a chat in the sidebar (sub-rooms, meetings, subagent records; Meeting.swift), unfolded or folded
    // by the user, and the chats showing all their meetings (not saved).
    @Published var childrenOpen: Set<UUID> = []
    @Published var childrenClosed: Set<UUID> = []
    @Published var meetingsAll: Set<UUID> = []
    @Published var draggingProvider: Account.Provider?
    var draggingConversationID: UUID?

    init() {
        // Another Mac beside the chat (MacConnect.shown, set from the sidebar too) is a tab like the others.
        macShown = MacConnect.shared.$shown.dropFirst().removeDuplicates().sink { [weak self] id in
            if id != nil { self?.showTab(.mac) } else { self?.dropTab(.mac) }
        }
    }

    // Another chat opened: its notes come back and take the front, unless the window's own inbox or Mac is there.
    func enterChat() {
        notesClosed = false; chatTodos = false
        if !panelOrder.contains(.notes) { panelOrder.insert(.notes, at: 0) }
        if panelFront != .inbox && panelFront != .mac { panelFront = .notes }
        panelYield = false
    }

    // Coming back to a chat (or reopening the window) starts again from its latest turns.
    func showLatestTurns() {
        shownTurns = Self.turnPage; reachedBottom = false; loadingEarlier = false; earlierRowInView = false
        jumpTurn = nil; replyBack = nil; replyTarget = nil
        transcriptGeneration += 1
    }

    // The same chip again closes it; another chip shows that answer instead.
    func showAnswer(turn: UUID, speaker: String) {
        let target = AnswersPanelTarget(turnID: turn, speaker: speaker)
        answersPanel = answersPanel?.turnID == turn && answersPanel?.speaker == speaker ? nil : target
    }
}
