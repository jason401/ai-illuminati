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
    // Until E5c1 makes it DebateRun: meetings and the app's background meetings hold their discussion with it.
    func runDebate(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, team: [Account],
                   leader: Account.Provider, perAI: Int, cancellation: DebateCancellation, id: UUID, index: Int,
                   meeting: String?, cleanup: Bool, resultPrompt: String?, minSpeakers: Int?) -> (text: String, images: [ChatImage], attendees: [String])?
}

// The defaults Discussion's own functions have (a protocol requirement cannot have them).
extension RunHost {
    func changeTurn(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void) { changeTurn(id, index, save: false, edit) }
    func finish(_ turn: TurnContext, _ id: UUID, _ index: Int) { finish(turn, id, index, error: nil) }
}
