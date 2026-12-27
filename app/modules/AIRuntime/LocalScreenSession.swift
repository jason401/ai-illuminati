import Foundation
import AILocalization
import AIModels

/// A model that keeps a warm memory of the screen: whole keyframes, changed parts, then decisions (Eye's local step).
/// Values as the engine gives them (AIModels' Screen*); Eye turns them into its own in C1.
public protocol ScreenModelSession: Sendable {
    var isOn: Bool { get }
    var profile: ScreenProfile { get }
    /// Starts the model and keeps it until `stop`; nil when it answers, else why not.
    func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String?
    func stop()
    /// The whole screen (a PNG at points, `screen` its size): the conversation starts again from it.
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure>
    /// Parts that changed (PNGs at points and their rectangles on the screen, top-left origin).
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure>
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure>
    func checkpoint(_ name: String) -> Result<Int, ScreenFailure>
    func restore(_ name: String) -> Result<Int, ScreenFailure>
    func reset()
    /// Multiple choice on the screen it holds (F6): the log-probability of each candidate answer to `question`, nothing
    /// generated. A failure with `unsupported` when the engine cannot score.
    func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure>
    /// A yes/no question about the screen it holds, as the share of "yes" against "no".
    func yesNo(_ question: String, fromCheckpoint: String?) -> Result<ScreenYesNo, ScreenFailure>
}

extension ScreenModelSession {
    /// A session without multiple choice says so plainly.
    public func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure> {
        .failure(ScreenScoring.unsupported)
    }
    /// yes/no is the multiple choice of "yes" and "no".
    public func yesNo(_ question: String, fromCheckpoint: String?) -> Result<ScreenYesNo, ScreenFailure> {
        ScreenScoring.yesNo(score(["yes", "no"], question: question, fromCheckpoint: fromCheckpoint))
    }
}

/// The multiple choice's wire and words (LocalScreenSession; tested in mode2 through a pretend server).
enum ScreenScoring {
    static var unsupported: ScreenFailure {
        ScreenFailure(L("이 화면 모델 엔진은 후보 점수를 아직 못 매겨요.", "This screen model engine cannot score candidates yet."), unsupported: true)
    }
    /// POST /eye/score {"question", "candidates", "from_checkpoint"?} → {"scores": [log-probability per candidate, in order],
    /// "prefill_ms", "total_ms"} (mlx_eye adds it in F7). An engine without it answers 404 "not found", or 200 without
    /// "scores" (a pretend server): both are unsupported.
    static func body(_ candidates: [String], question: String, fromCheckpoint: String?) -> [String: Any] {
        var body: [String: Any] = ["question": question, "candidates": candidates]
        if let fromCheckpoint { body["from_checkpoint"] = fromCheckpoint }
        return body
    }
    static func scores(_ reply: Result<[String: Any], ScreenFailure>, candidates: [String]) -> Result<ScreenScores, ScreenFailure> {
        switch reply {
        case .failure(let f): return .failure(f.message == "not found" ? unsupported : f)
        case .success(let json):
            guard let list = json["scores"] as? [NSNumber] else { return .failure(unsupported) }
            guard list.count == candidates.count else {
                return .failure(ScreenFailure(L("화면 모델 엔진이 후보 \(candidates.count)개에 점수 \(list.count)개를 줬어요.",
                                                "The screen model engine gave \(list.count) scores for \(candidates.count) candidates.")))
            }
            return .success(ScreenScores(scores: zip(candidates, list).map { ScreenScore(candidate: $0, logProb: $1.doubleValue) },
                                         prefillMS: (json["prefill_ms"] as? NSNumber)?.intValue ?? 0,
                                         totalMS: (json["total_ms"] as? NSNumber)?.intValue ?? 0))
        }
    }
    static func yesNo(_ scored: Result<ScreenScores, ScreenFailure>) -> Result<ScreenYesNo, ScreenFailure> {
        scored.map { s in ScreenYesNo(yes: s.shares.first ?? 0.5, prefillMS: s.prefillMS, totalMS: s.totalMS) }
    }
}

extension ModelHub {
    /// The screen session of a screen model on this Mac (`eye:<repo>`); nil for any other model (a cloud model sees the
    /// screen through `ask`/`stream`).
    public static func screenSession(_ ref: ModelRef) -> ScreenModelSession? {
        guard let repo = screenRepo(ref) else { return nil }
        return LocalScreenSession(repo: repo)
    }

    /// The `eye.pointer` role's local model on this Mac (`EyeEngine.model`), as a `ModelRef`.
    public static var screenModel: ModelRef {
        get { .local(recordID: ModelRecord.id(.eye, EyeEngine.model)) }
        set { if let repo = screenRepo(newValue) { EyeEngine.model = repo } }
    }
    /// Whether the screen model engine server is currently running on this Mac (`EyeEngine.isOn`).
    public static var screenIsOn: Bool { EyeEngine.isOn }
    /// Whether the screen model engine venv is installed on this Mac (`EyeEngine.engineReady`).
    public static var screenEngineReady: Bool { EyeEngine.engineReady }
    /// Whether a screen model's files are complete on this Mac (`EyeEngine.modelReady`).
    public static func screenModelReady(_ ref: ModelRef) -> Bool { screenRepo(ref).map(EyeEngine.modelReady) ?? false }
    /// Installs the screen model engine venv (`EyeEngine.install`); nil when done, else why not.
    public static func installScreenEngine(progress: @escaping (String) -> Void) -> String? { EyeEngine.install(progress: progress) }
    /// Downloads a screen model (`EyeEngine.pull`); nil when done, else why not.
    public static func pullScreenModel(_ ref: ModelRef, cancel: RunCancellation, progress: @escaping (Double?) -> Void) -> String? {
        guard let repo = screenRepo(ref) else { return L("화면 모델이 아니에요.", "Not a screen model.") }
        return EyeEngine.pull(repo, cancellation: cancel, progress: progress)
    }

    static func screenRepo(_ ref: ModelRef) -> String? {
        let prefix = ModelRecord.Engine.eye.rawValue + ":"
        guard case .local(let id) = ref, id.hasPrefix(prefix), id.count > prefix.count else { return nil }
        return String(id.dropFirst(prefix.count))
    }
}

/// Internal cancellation extension for LocalScreenSession so ModelHubServer aborts in-flight HTTP calls without
/// widening the public ScreenModelSession protocol.
protocol CancellableScreenModelSession: ScreenModelSession {
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenFeed, ScreenFailure>
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenFeed, ScreenFailure>
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool,
                cancel: RunCancellation?) -> Result<ScreenAnswer, ScreenFailure>
    func checkpoint(_ name: String, cancel: RunCancellation?) -> Result<Int, ScreenFailure>
    func restore(_ name: String, cancel: RunCancellation?) -> Result<Int, ScreenFailure>
    func score(_ candidates: [String], question: String, fromCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenScores, ScreenFailure>
}

/// EyeEngine as a ScreenModelSession, the part of App's LocalEyeBrain that hands EyeEngine's values on as they are.
struct LocalScreenSession: CancellableScreenModelSession {
    let repo: String

    var isOn: Bool { EyeEngine.isOn }
    var profile: ScreenProfile {
        let p = EyeEngine.profile(repo)
        return ScreenProfile(budget: p.budget, contextCrop: p.contextCrop, rekeyShare: p.rekeyShare, measured: p.measured)
    }
    func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String? {
        EyeEngine.start(repo: repo, cancellation: cancel, progress: progress)
    }
    func stop() {
        if EyeEngine.isOn { EyeEngine.stop() }
        LocalWatch.shared.refresh()
    }

    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
        keyframe(png: png, screen: screen, budget: budget, priority: priority, instructions: instructions, saveCheckpoint: saveCheckpoint, cancel: nil)
    }
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenFeed, ScreenFailure> {
        EyeEngine.keyframe(png: png, screen: screen, budget: budget, priority: Self.priority(priority), instructions: instructions,
                           saveCheckpoint: saveCheckpoint, cancel: cancel).map(Self.feed).mapError(Self.failure)
    }
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
        delta(crops, priority: priority, budget: budget, allowMulti: allowMulti, saveCheckpoint: saveCheckpoint, cancel: nil)
    }
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenFeed, ScreenFailure> {
        EyeEngine.delta(crops, priority: Self.priority(priority), budget: budget, allowMulti: allowMulti,
                        saveCheckpoint: saveCheckpoint, cancel: cancel).map(Self.feed).mapError(Self.failure)
    }
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure> {
        decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter, cancel: nil)
    }
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool,
                cancel: RunCancellation?) -> Result<ScreenAnswer, ScreenFailure> {
        EyeEngine.decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint,
                         restoreAfter: restoreAfter, cancel: cancel).map(Self.answer).mapError(Self.failure)
    }
    func checkpoint(_ name: String) -> Result<Int, ScreenFailure> { checkpoint(name, cancel: nil) }
    func checkpoint(_ name: String, cancel: RunCancellation?) -> Result<Int, ScreenFailure> {
        EyeEngine.checkpoint(name, cancel: cancel).mapError(Self.failure)
    }
    func restore(_ name: String) -> Result<Int, ScreenFailure> { restore(name, cancel: nil) }
    func restore(_ name: String, cancel: RunCancellation?) -> Result<Int, ScreenFailure> {
        EyeEngine.restore(name, cancel: cancel).mapError(Self.failure)
    }
    func reset() { EyeEngine.reset() }
    func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure> {
        score(candidates, question: question, fromCheckpoint: fromCheckpoint, cancel: nil)
    }
    func score(_ candidates: [String], question: String, fromCheckpoint: String?, cancel: RunCancellation?) -> Result<ScreenScores, ScreenFailure> {
        guard !candidates.isEmpty else { return .failure(ScreenFailure(L("고를 후보가 없어요.", "No candidates to choose from."))) }
        let reply = EyeEngine.post("/eye/score", ScreenScoring.body(candidates, question: question, fromCheckpoint: fromCheckpoint),
                                   timeout: 30, cancel: cancel).mapError(Self.failure)
        return ScreenScoring.scores(reply, candidates: candidates)
    }

    static func priority(_ value: ScreenPriority) -> EyeEngine.Priority { EyeEngine.Priority(rawValue: value.rawValue) ?? .normal }
    static func feed(_ f: EyeEngine.Fed) -> ScreenFeed {
        ScreenFeed(tokens: f.tokens, visionMS: f.visionMS, prefillMS: f.prefillMS, unitPoints: f.unitPoints,
                   needKeyframe: f.needKeyframe, skipped: f.skipped)
    }
    static func answer(_ a: EyeEngine.Answer) -> ScreenAnswer {
        ScreenAnswer(action: a.action, mark: a.mark, x: a.x, y: a.y, point: a.point, destination: a.destination, direction: a.direction,
                     keys: a.keys, text: a.text, url: a.url, valid: a.valid, raw: a.raw, prefillMS: a.prefillMS, decodeMS: a.decodeMS,
                     totalMS: a.totalMS, needKeyframe: a.needKeyframe)
    }
    static func failure(_ f: EyeEngine.Failure) -> ScreenFailure { ScreenFailure(f.message) }
}
