import Foundation
import AIAccounts
import AIWorkspace

// What the coordinator does through the chats (AIChat's CoordinatorChatsApp): AIProjects names no chat type, so the chat
// side makes the agent's chat, picks who works, starts its turn and says how it ended.
public protocol CoordinatorChats: AnyObject {
    // Places an agent may take now: the answering places left, less two kept for the user's own chats.
    var freeAgentSlots: Int { get }
    // A new project chat for a step's agent, folded under the coordinator chat.
    func agentRoom(project: ProjectBinding, title: String, coordinator: UUID, step: String, lock: EnterpriseLock?) -> UUID
    // AIProjects checks the work tree off the main thread. Only that tree is writable.
    func attach(room: UUID, tree: ProjectBinding, project: ProjectBinding) -> Bool
    // A main step's agent: the main work tree itself is writable (its turn takes the project's lock like any work turn).
    func attachMain(room: UUID, project: ProjectBinding) -> Bool
    // Picks a lead (and, with `review`, a reviewer of another company) and starts the agent's turn as `run`.
    // nil: started; else why not (nothing is left registered then).
    func dispatch(room: UUID, run: UUID, brief: String, review: Bool) -> String?
    // How the chat's last turn ended.
    func ended(room: UUID) -> CoordinatorTurnEnd
    func isAnswering(room: UUID) -> Bool
    func stop(room: UUID)
    // The chat is still there (the user may have deleted an agent chat).
    func exists(room: UUID) -> Bool
    // When the chat's last turn was asked (restart: did it end after the step was handed out).
    func lastAsked(room: UUID) -> Date?
    // The project's coordinator chat `room` (stage 3): its project, its open turn and whether the user's message began it.
    func coordinator(room: UUID) -> CoordinatorRoom?
}

public struct CoordinatorRoom: Equatable {
    public var project: ProjectBinding
    public var openTurn: UUID?                // the newest message while its answer is open
    public var userStarted: Bool              // that turn began with the user's message (or the app's reminder about it), not a wake
    public var lock: EnterpriseLock?
    public var fullAuto: Bool                 // ship runs the full test without a card
    public init(project: ProjectBinding, openTurn: UUID?, userStarted: Bool, lock: EnterpriseLock?, fullAuto: Bool = false) {
        self.project = project; self.openTurn = openTurn; self.userStarted = userStarted; self.lock = lock; self.fullAuto = fullAuto
    }
}

public enum CoordinatorTurnEnd: Equatable {
    case text(String)                         // the final answer
    case error(String)
    case stopped(byUser: Bool)
    case usageLimit                           // out of usage: not the agent's failure
    case busy                                 // another chat writes the project: not the agent's failure
    case none                                 // no turn yet
}
