import Foundation
import Combine
import AIChatRecords

// Every chat a Discussion holds (layer 1, foundation; docs/AICHAT_INTERNAL_PLAN.md 6, E4c). The host's store has all
// the chats; a worker's only the chat it answers. Discussion keeps the public names and passes this store's changes
// on, so its observers redraw as before.
final class ConversationStore: ObservableObject {
    @Published var conversations: [Conversation] = [] {
        didSet { if conversations.count < oldValue.count { removed?(oldValue) } }
    }
    // The host's: told, with the list before, when chats went (their notes panels close). Nil on a worker.
    var removed: ((_ before: [Conversation]) -> Void)?
}
