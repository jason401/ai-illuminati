import Foundation
import CoreGraphics

// Adapts ModelHubClient's `screen.session.*` endpoints to EyeBrain (zero dependency on AIRuntime/LocalEyeEngine).
@MainActor final class RemoteScreenBrain: EyeBrain {
    private let client: ModelHubClient
    private let modelRefProvider: @Sendable () -> ModelRef?
    private let powerQueue = DispatchQueue(label: "eye.remote.power")
    private let lock = NSLock()
    private nonisolated(unsafe) var activeSessionID: String?
    private nonisolated(unsafe) var activeProfile = EyeProfile(budget: 960, contextCrop: true, rekeyShare: 0.35)
    private var startup: RunCancellation?

    init(client: ModelHubClient = .shared, modelRefProvider: @escaping @Sendable () -> ModelRef? = { nil }) {
        self.client = client
        self.modelRefProvider = modelRefProvider
    }

    var starting: Bool { startup != nil }
    nonisolated var isOn: Bool { lock.withLock { activeSessionID != nil } && client.isConnected }
    nonisolated var profile: EyeProfile { lock.withLock { activeProfile } }

    func start(progress: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (String?) -> Void) {
        let token = RunCancellation()
        startup = token
        let sid = "eye-" + UUID().uuidString.prefix(8)
        let ref = modelRefProvider()
        powerQueue.async { [self] in
            let res = client.screenSessionStart(sessionId: sid, ref: ref, cancel: token) { text in
                Task { @MainActor in if self.startup === token { progress(text) } }
            }
            Task { @MainActor in
                guard self.startup === token else {
                    if case .success = res { self.powerQueue.async { _ = self.client.screenSessionStop(sessionId: sid) } }
                    return
                }
                self.startup = nil
                switch res {
                case .success(let p):
                    self.lock.withLock {
                        self.activeSessionID = sid
                        self.activeProfile = EyeProfile(budget: p.budget, contextCrop: p.contextCrop, rekeyShare: p.rekeyShare)
                    }
                    completion(nil)
                case .failure(let err):
                    self.lock.withLock { self.activeSessionID = nil }
                    completion(err.message)
                }
            }
        }
    }

    func stop() {
        startup?.cancel()
        startup = nil
        let sid: String? = lock.withLock {
            let s = activeSessionID
            activeSessionID = nil
            return s
        }
        guard let sid else { return }
        powerQueue.async { [client] in _ = client.screenSessionStop(sessionId: sid) }
    }

    private nonisolated func priorityString(_ value: EyePriority) -> String {
        switch value {
        case .speechStart: return "speech_start"
        case .appChange: return "app_change"
        case .background: return "background"
        case .preAction: return "pre_action"
        }
    }

    private nonisolated func feed(_ f: ScreenFeedDTO) -> EyeFeed {
        EyeFeed(tokens: f.tokens, visionMS: f.visionMS, prefillMS: f.prefillMS,
                unitPoints: f.unitPoints, needKeyframe: f.needKeyframe, skipped: f.skipped)
    }

    private nonisolated func answer(_ a: ScreenAnswerDTO) -> EyeAnswer {
        EyeAnswer(action: a.action, mark: a.mark, point: a.point?.cgPoint, destination: a.destination?.cgPoint,
                  direction: a.direction, keys: a.keys, text: a.text, url: a.url, valid: a.valid, raw: a.raw,
                  prefillMS: a.prefillMS, decodeMS: a.decodeMS, needKeyframe: a.needKeyframe)
    }

    nonisolated func keyframe(png: Data, screen: CGSize, budget: Int, priority: EyePriority, instructions: String,
                              saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure> {
        guard let sid = lock.withLock({ activeSessionID }) else {
            return .failure(EyeFailure(L("화면 모델 세션이 열려 있지 않아요.", "Screen model session is not active.")))
        }
        return client.screenSessionKeyframe(sessionId: sid, png: png, screen: screen, budget: budget,
                                            priority: priorityString(priority), instructions: instructions,
                                            saveCheckpoint: saveCheckpoint)
            .map(feed).mapError { EyeFailure($0.message) }
    }

    nonisolated func delta(_ crops: [(png: Data, rect: CGRect)], priority: EyePriority, budget: Int, allowMulti: Bool,
                           saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure> {
        guard let sid = lock.withLock({ activeSessionID }) else {
            return .failure(EyeFailure(L("화면 모델 세션이 열려 있지 않아요.", "Screen model session is not active.")))
        }
        return client.screenSessionDelta(sessionId: sid, crops: crops, priority: priorityString(priority),
                                         budget: budget, allowMulti: allowMulti, saveCheckpoint: saveCheckpoint)
            .map(feed).mapError { EyeFailure($0.message) }
    }

    nonisolated func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?,
                            restoreAfter: Bool) -> Result<EyeAnswer, EyeFailure> {
        guard let sid = lock.withLock({ activeSessionID }) else {
            return .failure(EyeFailure(L("화면 모델 세션이 열려 있지 않아요.", "Screen model session is not active.")))
        }
        return client.screenSessionDecide(sessionId: sid, goal: goal, note: note, maxTokens: maxTokens,
                                          fromCheckpoint: fromCheckpoint, restoreAfter: restoreAfter)
            .map(answer).mapError { EyeFailure($0.message) }
    }

    nonisolated func checkpoint(_ name: String) -> Result<Int, EyeFailure> {
        guard let sid = lock.withLock({ activeSessionID }) else {
            return .failure(EyeFailure(L("화면 모델 세션이 열려 있지 않아요.", "Screen model session is not active.")))
        }
        return client.screenSessionCheckpoint(sessionId: sid, name: name, restore: false).mapError { EyeFailure($0.message) }
    }

    nonisolated func restore(_ name: String) -> Result<Int, EyeFailure> {
        guard let sid = lock.withLock({ activeSessionID }) else {
            return .failure(EyeFailure(L("화면 모델 세션이 열려 있지 않아요.", "Screen model session is not active.")))
        }
        return client.screenSessionCheckpoint(sessionId: sid, name: name, restore: true).mapError { EyeFailure($0.message) }
    }

    nonisolated func reset() {
        guard let sid = lock.withLock({ activeSessionID }) else { return }
        client.screenSessionReset(sessionId: sid)
    }

    nonisolated func score(_ candidates: [String], question: String) -> Result<ScreenScores, ScreenFailure> {
        guard let sid = lock.withLock({ activeSessionID }) else {
            return .failure(ScreenFailure(L("화면 모델 세션이 열려 있지 않아요.", "Screen model session is not active."), unsupported: false))
        }
        return client.screenSessionScore(sessionId: sid, candidates: candidates, question: question)
    }
}
