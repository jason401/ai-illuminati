import AppKit
import AIModels
import AILocalization

/// The local model's screen memory and next action. Startup and shutdown are serialized by the App.
/// Frame and decision calls block, so EyeRun makes them off the main actor.
public protocol EyeBrain: Sendable {
    var profile: EyeProfile { get }
    var isOn: Bool { get }
    @MainActor var starting: Bool { get }
    @MainActor func start(progress: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (String?) -> Void)
    @MainActor func stop()
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: EyePriority, instructions: String,
                  saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure>
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: EyePriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure>
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<EyeAnswer, EyeFailure>
    func checkpoint(_ name: String) -> Result<Int, EyeFailure>
    func restore(_ name: String) -> Result<Int, EyeFailure>
    func reset()
    /// F8: multiple choice on the screen (the log-probability of each candidate answer), nothing generated.
    func score(_ candidates: [String], question: String) -> Result<ScreenScores, ScreenFailure>
}

extension EyeBrain {
    /// A brain without multiple choice says so; the router then asks the next lane.
    public func score(_ candidates: [String], question: String) -> Result<ScreenScores, ScreenFailure> {
        .failure(ScreenFailure(L("이 Eye 엔진은 후보 점수를 아직 못 매겨요.", "This Eye engine cannot score candidates yet."), unsupported: true))
    }
}

public struct EyeProfile: Sendable {
    let budget: Int, contextCrop: Bool, rekeyShare: Double
    public init(budget: Int, contextCrop: Bool, rekeyShare: Double) {
        self.budget = budget; self.contextCrop = contextCrop; self.rekeyShare = rekeyShare
    }
}

public enum EyePriority: Sendable { case speechStart, preAction, appChange, background }

public struct EyeFailure: Error {
    let message: String
    public init(_ message: String) { self.message = message }
}

/// Only the feed metadata used for tile alignment, re-keying and timing.
public struct EyeFeed: Sendable {
    let tokens, visionMS, prefillMS: Int
    let unitPoints: Double?
    let needKeyframe, skipped: Bool
    public init(tokens: Int, visionMS: Int, prefillMS: Int, unitPoints: Double?, needKeyframe: Bool, skipped: Bool) {
        self.tokens = tokens; self.visionMS = visionMS; self.prefillMS = prefillMS
        self.unitPoints = unitPoints; self.needKeyframe = needKeyframe; self.skipped = skipped
    }
}

/// Points are already in screen points. The loop validates the proposed action against the current screen.
public struct EyeAnswer: Sendable {
    let action: String, mark: Int?
    let point, destination: CGPoint?
    let direction, keys, text: String?
    let url: String?                             // open_url's address, checked by EyePrompt.web
    let valid: Bool, raw: String
    let prefillMS, decodeMS: Int
    let needKeyframe: Bool
    public init(action: String, mark: Int?, point: CGPoint?, destination: CGPoint?, direction: String?, keys: String?,
                text: String?, url: String? = nil, valid: Bool, raw: String, prefillMS: Int, decodeMS: Int, needKeyframe: Bool) {
        self.action = action; self.mark = mark; self.point = point; self.destination = destination
        self.direction = direction; self.keys = keys; self.text = text; self.url = url; self.valid = valid; self.raw = raw
        self.prefillMS = prefillMS; self.decodeMS = decodeMS; self.needKeyframe = needKeyframe
    }
}

/// Live settings and App callbacks. Cloud steps are stateless and use the App's account and CLI cancellation.
@MainActor protocol EyeRunHost: AnyObject {
    var state: EyeRun.State { get set }
    var isOn: Bool { get }
    var display: Int { get }
    var limit: Int { get }
    var handsOn: Bool { get }
    var instructions: String { get }
    var speed: EyeSpeed { get }
    var sound: Bool { get }
    var speakAnswers: Bool { get }
    var hearing: String { get }
    var record: ((UUID, String?, String) -> UUID?)? { get }
    var chatBusy: (() -> Bool)? { get }
    func turnOff(why: String?)
    func refreshPanel()
    func placePanel()
    func isSubmitting(_ event: NSEvent) -> Bool
    func watchEscape(scope: UUID)
    func stopWatchingEscape()
    func setContextWords(_ labels: [String])
    func speakAnswer(_ text: String)
    var overlay: EyeOverlay? { get }

    var usingCloud: Bool { get }
    var cloudMarks: Int { get }
    var cloudOnline: Bool { get }
    var cloudTitle: String? { get }
    /// The model of the step about to be decided (cloud or local), for the turn's result line.
    var modelTitle: String { get }
    /// Before each paid call: who answers (Auto picks again and names a change; a model the user picked is checked
    /// again). nil: none may now, and `cloudUnavailable` says what happens.
    func selectCloud() -> String?
    /// One paid call as it goes (7/9): Claude's lines while it writes on, then the end (EyeCloudEvent); the loop runs the
    /// first line at once and the others one by one (6/9). `cancelCloud` stops it.
    func decideCloud(png: Data, screen: CGSize, goal: String, note: String, stepID: UUID) -> AsyncStream<EyeCloudEvent>
    /// 9/9: the model said `done` (its text); the same account and model look at the settled screen once more and say
    /// whether the goal is reached. nil when it was cancelled (`cancelCloud`) or no cloud model is picked.
    func verifyCloud(png: Data, screen: CGSize, goal: String, done: String) async -> Result<EyeReached, EyeFailure>?
    /// 9/9: why the done's check may not run (the account lost the screen since the step); nil when it may. Then the
    /// goal fails as not checked: never believed, never sent to another account.
    func verifyBlocked() -> String?
    func cancelCloud()
    /// A cloud call failed (its message): the App greys out a model that needs usage credits. True: Auto has another
    /// model, so the loop looks again; false: the step fails with the message.
    func cloudFailed(_ why: String) -> Bool
    /// No cloud model may answer now: the App decides. Auto moves to the local model; a model the user picked stops and
    /// nothing else is called. The words of the turn's result.
    func cloudUnavailable(_ why: String) -> String
}

/// 7/9: one cloud call as it goes: lines already written (in order, each once), then its end: every answer (the lines
/// sent first, then the rest; never empty), why it failed, or nil when it was cancelled.
public enum EyeCloudEvent: Sendable {
    case lines([EyeAnswer])
    case end(Result<[EyeAnswer], EyeFailure>?)
}

/// 9/9: a check of a cloud `done` on the screen after it settled: reached, or what is still missing (`why`).
public struct EyeReached: Sendable, Equatable {
    let reached: Bool, why: String
    public init(reached: Bool, why: String) { self.reached = reached; self.why = why }
}
