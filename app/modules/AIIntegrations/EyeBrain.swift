import Foundation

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
    let valid: Bool, raw: String
    let prefillMS, decodeMS: Int
    let needKeyframe: Bool
    public init(action: String, mark: Int?, point: CGPoint?, destination: CGPoint?, direction: String?, keys: String?,
                text: String?, valid: Bool, raw: String, prefillMS: Int, decodeMS: Int, needKeyframe: Bool) {
        self.action = action; self.mark = mark; self.point = point; self.destination = destination
        self.direction = direction; self.keys = keys; self.text = text; self.valid = valid; self.raw = raw
        self.prefillMS = prefillMS; self.decodeMS = decodeMS; self.needKeyframe = needKeyframe
    }
}
