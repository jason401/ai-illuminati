import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime
import AIWorkspace

// How one answer runs (layer 2, execution; docs/AICHAT_INTERNAL_PLAN.md 7, E5). A way of answering is a value: it
// gets the answer's values (TurnContext) and the narrow `RunHost` (SoloRun: `SoloHost`), never the whole Discussion. `startTurn` keeps
// choosing the way as before and hands it to its worker.
protocol ChatRun {
    func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost)
}

// What a run may do to its chat: only what several kinds of run use (docs/AICHAT_INTERNAL_PLAN.md 7.2, 8-5 table). The worker
// Discussion is the host. A line only one kind uses goes to that role's host (`SoloHost`), a pure calculation is a static
// function, and a helper only one run uses is a method of that run. No size cap (user decision 2026-12-29).
protocol RunHost: AnyObject {
    var model: any ChatSettings { get }
    func conversation(_ room: UUID) -> Conversation
    func label(_ account: Account) -> String
    func soloBinding(_ room: UUID) -> WorkspaceBinding
    func change(_ id: UUID, save: Bool, _ edit: @escaping (inout Conversation) -> Void)
    func changeTurn(_ id: UUID, _ index: Int, save: Bool, _ edit: @escaping (inout ChatTurn) -> Void)
    func collectPictures(_ turn: TurnContext, _ text: String, account: Account, since: Date, id: UUID, index: Int?,
                         cancellation: DebateCancellation?, ran: AnswerModel?) -> Pictures.Harvest
    func finish(_ turn: TurnContext, _ id: UUID, _ index: Int, error: String?)
    // DebateRun and VoteRun (meetings through DebateRun): one model call of the chat with its
    // Enterprise check, model picks and sessions (Attachments.swift); the pictures a speaker made, shown to every later
    // speaker of the answer; how an AI makes pictures in this chat (its picture makers and this Mac's picture model).
    func requestDebate(_ turn: TurnContext, _ account: Account, _ prompt: String, _ timeout: TimeInterval, _ token: DebateCancellation,
                       hard: Bool, web: Bool, fresh: String?, workspace: WorkspaceBinding?, screen: ChatApp.ScreenAnswer?,
                       steering: SteerChannel?, progress: ((AnswerProgress) -> Void)?) -> Result<String, ModelFailure>
    func sharePictures(_ turn: TurnContext, _ images: [ChatImage], by speaker: String)
    func pictureRule(_ account: Account, chat id: UUID?) -> String
    // CollaborationRun calls the model itself (its own call kind):
    // the chat's Enterprise gate before each call, and the session line a collaboration session writes under the toolbar
    // (a call, so a run never sets the screen's state itself).
    func permits(_ account: Account, room: UUID) -> Bool
    func noteSession(_ text: String)
}

// What only SoloRun (one AI, the AIs called with @, a linked project's work) may do. Only SoloRun takes it, so the team runs
// (Debate, Vote, Collaboration, Meeting, HeldMeeting) cannot reach these names: a linked project's answer and the summary of
// several views go on in ProjectChat and Route (outside this plan, 7.1); the instruction and a local model's short prompt read
// the chat's state (folders, members, Spaces, memory, ask_ai; ProjectChat builds them too); the reply so far as it is written,
// agent records, a Mac control grant's Stop, ask_ai outcomes and the Space card belong to the host's chat; the lock as saved
// now (a chat that is gone is locked to nobody).
protocol SoloHost: RunHost {
    func changeWriting(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void)
    func runProjectSolo(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, config: ChatConfiguration,
                        mentions: [String], pickedBy: PickSource, reviewers: [String], cancellation: DebateCancellation, id: UUID, index: Int,
                        binding: WorkspaceBinding, fresh: String?, keepState: Bool, note: String)
    func digestOpinions(_ turn: TurnContext, question: String, answers: [(Account, String)], rules: String, binding: WorkspaceBinding,
                        cancellation: DebateCancellation, id: UUID, index: Int)
    func soloInstruction(_ turn: TurnContext, _ account: Account, binding: WorkspaceBinding, helper: String, project: SoloRun.ProjectPart?,
                         chat id: UUID?, spaceRule: Bool, toolsBinding: WorkspaceBinding?) -> String
    func briefPrompt(_ account: Account, chat id: UUID?, history: [ChatTurn], question: String) -> String?
    func agentProgress(_ event: AgentProgress, room: UUID, index: Int)
    func screenAnswer(_ account: Account, room: UUID, index: Int) -> ChatApp.ScreenAnswer
    func notePeerOutcome(_ turn: TurnContext, _ account: Account, reply: String)
    func deliverSpaceBuild(_ turn: TurnContext, _ reply: String, room: UUID, turn index: Int, cancellation: DebateCancellation?)
    func lock(of room: UUID) -> EnterpriseLock?
}

// The defaults Discussion's own functions have (a protocol requirement cannot have them).
extension RunHost {
    func changeTurn(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void) { changeTurn(id, index, save: false, edit) }
    func finish(_ turn: TurnContext, _ id: UUID, _ index: Int) { finish(turn, id, index, error: nil) }
    func requestDebate(_ turn: TurnContext, _ account: Account, _ prompt: String, _ timeout: TimeInterval, _ token: DebateCancellation,
                       hard: Bool = false, web: Bool = false, progress: ((AnswerProgress) -> Void)? = nil) -> Result<String, ModelFailure> {
        requestDebate(turn, account, prompt, timeout, token, hard: hard, web: web, fresh: nil, workspace: nil, screen: nil, steering: nil, progress: progress)
    }
    func pictureRule(_ account: Account) -> String { pictureRule(account, chat: nil) }
}
