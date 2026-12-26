import Foundation
import CoreGraphics

// What a screen model session (AIRuntime's ScreenModelSession, A10) takes and gives: EyeEngine's values as they are,
// so Eye reads them without the engine's types. Eye turns them into its own (EyeFeed, EyeAnswer) in C1.

/// Why a screen update came: the engine lets a newer one of the same kind replace a waiting one.
public enum ScreenPriority: String {
    case normal, speechStart = "speech_start", preAction = "pre_action", appChange = "app_change", background
}

/// What a keyframe or a change cost.
public struct ScreenFeed: Equatable {
    public let tokens: Int                 // the conversation's length now
    public let visionMS: Int, prefillMS: Int
    public let unitPoints: Double?         // keyframe: points per image token side (changes snap to it)
    public let needKeyframe: Bool          // near the context's end: send a keyframe next
    public let skipped: Bool               // a background update a newer one replaced
    public init(tokens: Int, visionMS: Int, prefillMS: Int, unitPoints: Double?, needKeyframe: Bool, skipped: Bool) {
        self.tokens = tokens; self.visionMS = visionMS; self.prefillMS = prefillMS; self.unitPoints = unitPoints
        self.needKeyframe = needKeyframe; self.skipped = skipped
    }
}

/// One decision. mark: numbered screen target; x, y: 0…1000 across and down the screen; point: screen points.
public struct ScreenAnswer: Equatable {
    public let action: String              // click, double_click, right_click, scroll, type, key, wait, done, ask
    public let mark: Int?
    public let x: Double?, y: Double?
    public let point: CGPoint?
    public let destination: CGPoint?
    public let direction: String?
    public let keys: String?
    public let text: String?
    public let url: String?
    public let valid: Bool                 // false: the answer did not fit and counts as wait
    public let raw: String
    public let prefillMS: Int, decodeMS: Int, totalMS: Int
    public let needKeyframe: Bool
    public init(action: String, mark: Int?, x: Double?, y: Double?, point: CGPoint?, destination: CGPoint?, direction: String?,
                keys: String?, text: String?, url: String?, valid: Bool, raw: String, prefillMS: Int, decodeMS: Int, totalMS: Int,
                needKeyframe: Bool) {
        self.action = action; self.mark = mark; self.x = x; self.y = y; self.point = point; self.destination = destination
        self.direction = direction; self.keys = keys; self.text = text; self.url = url; self.valid = valid; self.raw = raw
        self.prefillMS = prefillMS; self.decodeMS = decodeMS; self.totalMS = totalMS; self.needKeyframe = needKeyframe
    }
}

/// How the session's model looks: its tokens per keyframe, whether it crops context, its share of re-keyed changes.
public struct ScreenProfile: Equatable {
    public let budget: Int
    public let contextCrop: Bool
    public let rekeyShare: Double
    public let measured: Bool              // false: no measurement for this model (the defaults)
    public init(budget: Int, contextCrop: Bool, rekeyShare: Double, measured: Bool) {
        self.budget = budget; self.contextCrop = contextCrop; self.rekeyShare = rekeyShare; self.measured = measured
    }
}

/// Why a screen call failed, in the engine's words. `unsupported`: the engine has no such call (an older engine), so the
/// caller takes another lane instead of retrying.
public struct ScreenFailure: Error, Equatable {
    public let message: String
    public let unsupported: Bool
    public init(_ message: String, unsupported: Bool = false) { self.message = message; self.unsupported = unsupported }
}
