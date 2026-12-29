import Foundation
import AIAccounts
import AIChatRecords
import AIRuntime
import AIWorkspace

// How one answer runs (layer 2, execution; docs/AICHAT_INTERNAL_PLAN.md 7, E5). A way of answering is a value: it
// gets the answer's values (TurnContext) and the narrow `RunHost`, never the whole Discussion. `startTurn` keeps
// choosing the way as before and hands it to its worker.
protocol ChatRun {
    func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost)
}

// What a run may do to its chat. The worker Discussion is the host. At most 25 requirements (one function or property
// = 1; tools/tests/test_run_host.py counts them): a pure calculation is a static function instead, and a helper only
// one run uses is a method of that run. E5a measure (HEAD 2f76455c): of Discussion.swift's members, the run files
// (Meeting, Debate, Vote, Collaboration, Solo) use 34; changeTurn, finish, label and turn all five, model three.
// The Solo-only screen and setting names (draft, mentionQuery, configure, …) leave Solo with E5e1, not through here.
protocol RunHost: AnyObject {
    var model: any ChatSettings { get }
    var models: ChatModelAccess { get }
    func conversation(_ room: UUID) -> Conversation
    func label(_ account: Account) -> String
    func soloBinding(_ room: UUID) -> WorkspaceBinding
    func change(_ id: UUID, save: Bool, _ edit: @escaping (inout Conversation) -> Void)
    func changeTurn(_ id: UUID, _ index: Int, save: Bool, _ edit: @escaping (inout ChatTurn) -> Void)
    func changeWriting(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void)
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
    // CollaborationRun, LegacyRun and SequentialRun call the model themselves (their own call kinds, or `turn.answer`):
    // the chat's Enterprise gate before each call, and the session line a collaboration session writes under the toolbar.
    func permits(_ account: Account, room: UUID) -> Bool
    var sessionNote: String { get set }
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
