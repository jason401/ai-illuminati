import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime
import AIWorkspace

// One answer's values (layer 2, execution; docs/AICHAT_INTERNAL_PLAN.md 5, E3). A value, not inout: the runs capture it
// in escaping closures. Fields set before a run starts are plain vars; the pictures and the fields a closure may change
// mid-answer for later closures (TurnShared, list (2) in the plan) are boxes shared by every copy of one answer's value.
struct TurnContext {
    let room: UUID?                      // nil: a chat's own values outside an answer
    var sessionRoom: UUID?
    var documentText = "", materials: [RoomDocument] = []
    var workspace: WorkspaceBinding?
    var adversarial = false
    var meeting = false                  // this answer is a meeting: the AIs may read the folders
    var heldBy: String?                  // a meeting an answering AI convened (convene_meeting): its name
    var speechLength = SpeechLength.unlimited
    var digestViews = false              // opinion mode: several answers are summed up
    let cancellation: DebateCancellation?
    let steer: SteerChannel?
    let models: ChatModelAccess          // this answer's model calls (tests set a fake on the chat, which the answer takes)
    let answer: ((Account, String, TimeInterval) -> Result<String, ModelFailure>)?   // old modes 1 and 2 (tests set it)
    let pictures: TurnPictures
    let shared: TurnShared

    init(room: UUID? = nil, cancellation: DebateCancellation? = nil, steer: SteerChannel? = nil, models: ChatModelAccess = ChatModels(),
         answer: ((Account, String, TimeInterval) -> Result<String, ModelFailure>)? = nil,
         pictures: TurnPictures = TurnPictures(), shared: TurnShared = TurnShared()) {
        self.room = room; self.cancellation = cancellation; self.steer = steer; self.models = models; self.answer = answer
        self.pictures = pictures; self.shared = shared
    }

    // The values an answer starts with: what was prepared for it, the pictures in a new box (numbering a picture in the
    // answer must not change the chat's own count), and empty shared fields. Meeting, heldBy and digestViews are set by the answer.
    func forWorker(room: UUID, cancellation: DebateCancellation?, steer: SteerChannel?, models: ChatModelAccess,
                   answer: @escaping (Account, String, TimeInterval) -> Result<String, ModelFailure>) -> TurnContext {
        var turn = TurnContext(room: room, cancellation: cancellation, steer: steer, models: models, answer: answer, pictures: pictures.copy())
        turn.sessionRoom = sessionRoom; turn.materials = materials; turn.workspace = workspace
        turn.adversarial = adversarial; turn.speechLength = speechLength; turn.documentText = documentText
        return turn
    }
}

// Pictures of one answer: several calls add and number pictures at once, so they go through `lock`.
// `images` holds only the ones sent; `number` counts the numbered list; `next` numbers pictures across the chat.
final class TurnPictures {
    let lock = NSLock()
    var images: [URL] = []
    var context = ""
    var number = 0
    var next = 1

    func copy() -> TurnPictures {
        let box = TurnPictures()
        lock.lock(); defer { lock.unlock() }
        box.images = images; box.context = context; box.number = number; box.next = next
        return box
    }
}

// Fields one closure changes mid-answer that a later closure must read new (ask_ai's session, the backup path, its end).
final class TurnShared {
    private let lock = NSLock()
    private var peer: PeerLink.Session?
    private var backup: String?
    private var ended = false

    // finish ran for this answer: it marks it (true only the first time), and startTurn ends a run that returned without it.
    func end() -> Bool { lock.lock(); defer { lock.unlock() }; let first = !ended; ended = true; return first }
    var hasEnded: Bool { lock.lock(); defer { lock.unlock() }; return ended }

    var peerSession: PeerLink.Session? {
        get { lock.lock(); defer { lock.unlock() }; return peer }
        set { lock.lock(); peer = newValue; lock.unlock() }
    }
    var workspaceBackupPath: String? {
        get { lock.lock(); defer { lock.unlock() }; return backup }
        set { lock.lock(); backup = newValue; lock.unlock() }
    }
}
