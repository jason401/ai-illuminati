import Foundation

// What a screen session's multiple choice gives (AIRuntime's ScreenModelSession.score/yesNo, F6): the model's
// log-probability for each candidate answer on the screen it holds, with nothing generated. The way of Kamil Skyfall's
// Model.swift scoring (04da3e6, `session.score(targets:)` then a softmax over the targets), not its code.

/// One candidate and the model's log-probability of answering with it next.
public struct ScreenScore: Equatable {
    public let candidate: String
    public let logProb: Double
    public init(candidate: String, logProb: Double) { self.candidate = candidate; self.logProb = logProb }
}

/// Every asked candidate's score, in the order asked.
public struct ScreenScores: Equatable {
    public let scores: [ScreenScore]
    public let prefillMS: Int, totalMS: Int
    public init(scores: [ScreenScore], prefillMS: Int, totalMS: Int) {
        self.scores = scores; self.prefillMS = prefillMS; self.totalMS = totalMS
    }
    /// Each candidate's share among the asked ones (a softmax of the log-probabilities), in the same order.
    public var shares: [Double] {
        guard let top = scores.map(\.logProb).max() else { return [] }
        let raw = scores.map { exp($0.logProb - top) }
        let sum = raw.reduce(0, +)
        return raw.map { $0 / sum }
    }
    /// The likeliest candidate and its share; nil when nothing was scored.
    public var best: (candidate: String, share: Double)? {
        let shares = shares
        guard let i = shares.indices.max(by: { shares[$0] < shares[$1] }) else { return nil }
        return (scores[i].candidate, shares[i])
    }
}

/// A yes/no question about the screen: the share of "yes" against "no".
public struct ScreenYesNo: Equatable {
    public let yes: Double                 // 0…1
    public let prefillMS: Int, totalMS: Int
    public init(yes: Double, prefillMS: Int, totalMS: Int) { self.yes = yes; self.prefillMS = prefillMS; self.totalMS = totalMS }
    /// true or false when the model is at least `sure` (0.5…1) of it, else nil (not sure: ask the next lane).
    public func answer(sure: Double) -> Bool? {
        if yes >= sure { return true }
        if 1 - yes >= sure { return false }
        return nil
    }
}
