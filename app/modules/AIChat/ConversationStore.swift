import Foundation
import Combine
import AIChatRecords

// Every chat a Discussion holds and the one way to change them (layer 1, foundation; docs/AICHAT_INTERNAL_PLAN.md 6, E4c).
// The host's store has all the chats; a worker's has only the chat it answers and hands every change to the host's
// (`forward`), so a reply shows and is saved where the window reads it. Discussion keeps the public names and passes
// this store's changes on, so its observers redraw as before.
final class ConversationStore: ObservableObject {
    @Published var conversations: [Conversation] = [] {
        didSet {
            if !unsaved.isEmpty {
                let remaining = unsaved.intersection(conversations.map(\.id))
                if remaining != unsaved { unsaved = remaining }
            }
            if conversations.count < oldValue.count { removed?(oldValue) }
        }
    }
    // Keep only IDs. Retrying must use the latest in-memory turn and never revive a deleted room.
    @Published private(set) var unsaved: Set<UUID> = []

    func persist(_ chat: Conversation) {
        guard let saved = ChatStore.persist(chat) else { return }
        if saved {
            if unsaved.contains(chat.id) { unsaved.remove(chat.id) }
        } else if !unsaved.contains(chat.id) { unsaved.insert(chat.id) }
    }

    func retrySaves() {
        for id in unsaved {
            if let latest = conversations.first(where: { $0.id == id }) { persist(latest) }
        }
    }

    // The host's: told, with the list before, when chats went (their notes panels close). Nil on a worker.
    var removed: ((_ before: [Conversation]) -> Void)?
    // A worker's: the host's store, which every change goes to.
    weak var forward: ConversationStore?
    // The host's, per chat: when the reply so far was last saved while it was written (changeWriting) and the ticket of
    // the save waiting for its time, so two chats answering at once never hold back each other's saves. A worker hands
    // changeWriting on, so this lives where every save of the chat happens.
    private var partialSaves: [UUID: (savedAt: Date, queued: Int?)] = [:]
    private var partialSaveTicket = 0
    private let partialSaveLock = NSLock()

    // `save: false` for an empty new chat: it is saved with its first message, and dropped unsent (Discussion.dropBlanks).
    func add(_ chat: Conversation, atTop: Bool = false, save: Bool = true) {
        if let forward { return forward.add(chat, atTop: atTop, save: save) }
        if atTop { conversations.insert(chat, at: 0) } else { conversations.append(chat) }
        if save { persist(chat) }
    }

    // Changes chat `id` on the main thread (now when on it); `save` writes it and moves it to the top of the list.
    func change(_ id: UUID, save: Bool = false, _ edit: @escaping (inout Conversation) -> Void) {
        if let forward { return forward.change(id, save: save, edit) }
        let apply = {
            guard let i = self.conversations.firstIndex(where: { $0.id == id }) else { return }
            edit(&self.conversations[i])
            if save {
                // Saved now: a partial save still waiting has nothing left to keep and must not move the chat up later.
                self.partialSaved(id)
                self.conversations[i].updatedAt = Date()
                self.persist(self.conversations[i])
                if i > 0 {
                    // Publish the reorder together so observers never see the moved chat as removed.
                    let reordered = [self.conversations[i]] + self.conversations[..<i]
                    self.conversations.replaceSubrange(0...i, with: reordered)
                }
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    // A new name (80 characters at most): false for an empty name or a chat that is gone. The chat keeps its time and
    // place, renaming is not new activity.
    func rename(_ id: UUID, to text: String) -> Bool {
        if let forward { return forward.rename(id, to: text) }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = conversations.firstIndex(where: { $0.id == id }) else { return false }
        conversations[i].title = String(name.prefix(80))
        persist(conversations[i])
        return true
    }

    // Pinned or not as asked, keeping time and place: false for a chat that is gone, empty or a meeting's.
    func setPinned(_ id: UUID, _ on: Bool) -> Bool {
        if let forward { return forward.setPinned(id, on) }
        guard let i = conversations.firstIndex(where: { $0.id == id }), conversations[i].hasContent, conversations[i].meetingOf == nil else { return false }
        conversations[i].pinned = on ? true : nil
        persist(conversations[i])
        return true
    }

    func changeTurn(_ id: UUID, _ index: Int, save: Bool = false, _ edit: @escaping (inout ChatTurn) -> Void) {
        change(id, save: save) { c in if c.turns.indices.contains(index) { edit(&c.turns[index]) } }
    }

    // The reply so far as it is written: saved every few seconds too, so a crash keeps most of it (a quit keeps all, cancelAll).
    static var partialSaveEvery: TimeInterval = 2
    // Text that comes sooner is saved when the time is up, also when nothing more comes (a tool running, the network waiting).
    func changeWriting(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void) {
        if let forward { return forward.changeWriting(id, index, edit) }
        // On main with the edit, like every full save (change): a save never drops a ticket whose text is still on its way.
        guard Thread.isMainThread else { return DispatchQueue.main.async { self.changeWriting(id, index, edit) } }
        partialSaveLock.lock()
        let last = partialSaves[id] ?? (Date.distantPast, nil)
        let wait = Self.partialSaveEvery - Date().timeIntervalSince(last.savedAt)
        let due = wait <= 0, later = !due && last.queued == nil
        if later { partialSaveTicket += 1 }
        let ticket = partialSaveTicket
        if due { partialSaves[id] = (Date(), nil) }
        if later { partialSaves[id] = (last.savedAt, ticket) }
        partialSaveLock.unlock()
        changeTurn(id, index, save: due, edit)
        guard later else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            self.partialSaveLock.lock()
            let mine = self.partialSaves[id]?.queued == ticket
            if mine { self.partialSaves[id] = (Date(), nil) }
            self.partialSaveLock.unlock()
            // Only the text so far: the chat keeps its time and place. An answer that ended meanwhile was saved in full
            // (change), which dropped this ticket.
            guard mine, let c = self.conversations.first(where: { $0.id == id }) else { return }
            self.persist(c)
        }
    }

    // A full save of chat `id`: the partial save waiting for it (if any) is dropped and the next waits from now.
    private func partialSaved(_ id: UUID) {
        partialSaveLock.lock()
        if partialSaves[id] != nil { partialSaves[id] = (Date(), nil) }
        partialSaveLock.unlock()
    }
}
