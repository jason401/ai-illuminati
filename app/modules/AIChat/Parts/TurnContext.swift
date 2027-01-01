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
    var replyTo: AnswerReply?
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
    let pictures: TurnPictures
    let shared: TurnShared

    init(room: UUID? = nil, cancellation: DebateCancellation? = nil, steer: SteerChannel? = nil, models: ChatModelAccess = ChatModels(),
         pictures: TurnPictures = TurnPictures(), shared: TurnShared = TurnShared()) {
        self.room = room; self.cancellation = cancellation; self.steer = steer; self.models = models
        self.pictures = pictures; self.shared = shared
    }

    // The values an answer starts with: what was prepared for it, the pictures in a new box (numbering a picture in the
    // answer must not change the chat's own count), and empty shared fields. Meeting, heldBy and digestViews are set by the answer.
    func forWorker(room: UUID, cancellation: DebateCancellation?, steer: SteerChannel?, models: ChatModelAccess) -> TurnContext {
        var turn = TurnContext(room: room, cancellation: cancellation, steer: steer, models: models, pictures: pictures.copy())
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
    private var lastStep: ((_ cancelled: Bool, _ error: String?) -> Void)?

    // finish ran for this answer: it marks it (true only the first time), and startTurn ends a run that returned without it.
    func end() -> Bool { lock.lock(); defer { lock.unlock() }; let first = !ended; ended = true; return first }
    var hasEnded: Bool { lock.lock(); defer { lock.unlock() }; return ended }
    // One last step per answer: a second registration would silently replace the first (BusyPlanRun's card).
    func setBeforeEnd(_ step: @escaping (_ cancelled: Bool, _ error: String?) -> Void) {
        lock.lock(); defer { lock.unlock() }
        precondition(lastStep == nil, "only one last step per answer")
        lastStep = step
    }
    // Take and clear the step so finish runs it once, before the chat shows the answer has ended.
    func takeBeforeEnd() -> ((_ cancelled: Bool, _ error: String?) -> Void)? {
        lock.lock(); defer { lock.unlock() }; let step = lastStep; lastStep = nil; return step
    }

    var peerSession: PeerLink.Session? {
        get { lock.lock(); defer { lock.unlock() }; return peer }
        set { lock.lock(); peer = newValue; lock.unlock() }
    }
    var workspaceBackupPath: String? {
        get { lock.lock(); defer { lock.unlock() }; return backup }
        set { lock.lock(); backup = newValue; lock.unlock() }
    }
}
