import Foundation
import Combine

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
    @Published var jumpTurn: UUID?
    @Published var jumpCount = 0

    // Coming back to a chat (or reopening the window) starts again from its latest turns.
    func showLatestTurns() {
        shownTurns = Self.turnPage; reachedBottom = false; loadingEarlier = false; earlierRowInView = false
        jumpTurn = nil
        transcriptGeneration += 1
    }
}
