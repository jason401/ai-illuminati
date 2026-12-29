import Foundation
import Combine
import AIChatRecords

// Every chat a Discussion holds and the one way to change them (layer 1, foundation; docs/AICHAT_INTERNAL_PLAN.md 6, E4c).
// The host's store has all the chats; a worker's has only the chat it answers and hands every change to the host's
// (`forward`), so a reply shows and is saved where the window reads it. Discussion keeps the public names and passes
// this store's changes on, so its observers redraw as before.
final class ConversationStore: ObservableObject {
    @Published var conversations: [Conversation] = [] {
        didSet { if conversations.count < oldValue.count { removed?(oldValue) } }
    }
    // The host's: told, with the list before, when chats went (their notes panels close). Nil on a worker.
    var removed: ((_ before: [Conversation]) -> Void)?
    // A worker's: the host's store, which every change goes to.
    weak var forward: ConversationStore?
    // A worker: when the reply so far was last saved while it was written (changeWriting); each worker keeps its own,
    // so two chats answering at once never hold back each other's saves.
    private var partialSavedAt = Date.distantPast
    private var partialSaveQueued = false
    private let partialSaveLock = NSLock()

    // Changes chat `id` on the main thread (now when on it); `save` writes it and moves it to the top of the list.
    func change(_ id: UUID, save: Bool = false, _ edit: @escaping (inout Conversation) -> Void) {
        if let forward { return forward.change(id, save: save, edit) }
        let apply = {
            guard let i = self.conversations.firstIndex(where: { $0.id == id }) else { return }
            edit(&self.conversations[i])
            if save {
                self.conversations[i].updatedAt = Date()
                ChatStore.save(self.conversations[i])
                if i > 0 {
                    // Publish the reorder together so observers never see the moved chat as removed.
                    let reordered = [self.conversations[i]] + self.conversations[..<i]
                    self.conversations.replaceSubrange(0...i, with: reordered)
                }
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    func changeTurn(_ id: UUID, _ index: Int, save: Bool = false, _ edit: @escaping (inout ChatTurn) -> Void) {
        change(id, save: save) { c in if c.turns.indices.contains(index) { edit(&c.turns[index]) } }
    }

    // The reply so far as it is written: saved every few seconds too, so a crash keeps most of it (a quit keeps all, cancelAll).
    static var partialSaveEvery: TimeInterval = 2
    // Text that comes sooner is saved when the time is up, also when nothing more comes (a tool running, the network waiting).
    func changeWriting(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void) {
        partialSaveLock.lock()
        let wait = Self.partialSaveEvery - Date().timeIntervalSince(partialSavedAt)
        let due = wait <= 0, later = !due && !partialSaveQueued
        if due { partialSavedAt = Date() }
        if later { partialSaveQueued = true }
        partialSaveLock.unlock()
        changeTurn(id, index, save: due, edit)
        guard later else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            self.partialSaveLock.lock(); self.partialSavedAt = Date(); self.partialSaveQueued = false; self.partialSaveLock.unlock()
            self.change(id, save: true) { _ in }
        }
    }
}
