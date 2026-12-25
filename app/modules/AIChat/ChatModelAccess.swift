import Foundation
import AIAccounts
import AIRuntime
import AIWorkspace

// The one way a chat reaches its models (B1): a plain answer, a call the chat built itself, a picture by this Mac.
// ChatModels runs them through ModelHub and the CLIs; tests set `Discussion.models` to a fake and answer by the call's kind.
protocol ChatModelAccess {
    // A plain answer (meetings, votes, several views, helpers): no folders, no pictures. Thinking hard and the chat's
    // picks come from the asking thread (Discussion.thinkingHard / picking), not from parameters.
    func answer(_ account: Account, prompt: String, timeout: TimeInterval, cancel: RunCancellation, web: Bool) -> Result<String, ModelFailure>
    // A call as the chat built it: folders, pictures, a collaboration speech, the chat's CLI session.
    func ask(_ account: Account, _ call: ChatCall, cancel: RunCancellation, progress: ((RunProgress) -> Void)?) -> Result<String, ModelFailure>
    // One picture by this Mac's picture model; `steps(step, of)` after each step.
    func draw(_ prompt: String, source: URL?, cancel: RunCancellation, progress: ((RunProgress) -> Void)?,
              steps: @escaping (Int, Int) -> Void) -> Result<ImageEngine.Picture, ModelFailure>
}

// One model call a chat built. `kind` is what a fake answers by; the rest is how the real call runs.
struct ChatCall {
    enum Kind {
        case chat                       // no fake took these before: they always reach the model
        case workspace(WorkspaceBinding)   // folders attached (mode 0 always), the binding the AI sees
        case pictures                   // pictures attached, no folders
        case collaboration              // one speech of a collaboration (mode 3)
    }
    // The chat's CLI session: the turn goes on in it, or the whole prompt is asked (NativeSessions.ask).
    struct Sessions {
        let native: NativeSessions
        let room: UUID
        let speaker: String
        var fresh: String?
        let note: (String) -> Void
    }
    var kind: Kind
    var prompt: String
    var images: [URL] = []
    var timeout: TimeInterval
    var deadline: Date?   // a running work's end: the timeout is what is left of it when each call starts
    var web = false
    var run: () -> RunConditions   // built only when the model is really asked (ChatApp.run writes the tools' setup)
    var session: NativeSessionCall?
    var sessions: Sessions?
    // The saved model names the thinking level it was given (Discussion.notingEffort); a fake gets the bare progress.
    var effort: (hard: Bool, harder: Bool, picks: (model: String?, effort: String?))?

    var timeLeft: TimeInterval { deadline?.timeIntervalSinceNow ?? timeout }
}

struct ChatModels: ChatModelAccess {
    func answer(_ account: Account, prompt: String, timeout: TimeInterval, cancel: RunCancellation, web: Bool) -> Result<String, ModelFailure> {
        let run = RunConditions.app(account).tagged("meeting").thinkingHard(Discussion.thinkingHardHere)
            .picking(model: Discussion.picksHere.model, effort: Discussion.picksHere.effort)
        return ModelHub.ask(account, ModelRequest(prompt: prompt, web: web, timeout: timeout, run: run), cancel: cancel, progress: nil)
    }

    func ask(_ account: Account, _ call: ChatCall, cancel: RunCancellation, progress: ((RunProgress) -> Void)?) -> Result<String, ModelFailure> {
        let run = call.run()
        let progress = call.effort.map { Discussion.notingEffort(progress, account, hard: $0.hard, harder: $0.harder, picks: $0.picks) } ?? progress
        func invoke(_ prompt: String, _ images: [URL], _ session: NativeSessionCall?) -> Result<String, ModelFailure> {
            // A session handed by the chat's own NativeSessions has no ModelSession yet (sessions move to the hub later).
            guard let session else {
                return ModelHub.ask(account, ModelRequest(prompt: prompt, images: images, web: call.web, timeout: call.timeLeft, run: run),
                                    cancel: cancel, progress: progress)
            }
            return Answerer.ask(account, prompt: prompt, timeout: call.timeLeft, cancellation: cancel, images: images, web: call.web,
                                session: session, run: run, progress: progress)
        }
        guard let sessions = call.sessions else { return invoke(call.prompt, call.images, call.session) }
        return sessions.native.ask(account, room: sessions.room, prompt: call.prompt, images: call.images, timeout: call.timeLeft,
                                   token: cancel, web: call.web, speaker: sessions.speaker, fresh: sessions.fresh,
                                   persist: run.screenTools == nil, invoke: invoke, note: sessions.note)
    }

    func draw(_ prompt: String, source: URL?, cancel: RunCancellation, progress: ((RunProgress) -> Void)?,
              steps: @escaping (Int, Int) -> Void) -> Result<ImageEngine.Picture, ModelFailure> {
        ImageEngine.draw(prompt, source: source, cancellation: cancel, progress: progress, steps: steps)
    }
}
