import Foundation
import AILocalization

// Eye of Providence's turns: one said or typed request and what came of it, as the panel's three lines show it: what was
// heard, what Eye understood (its steps), and the result. Skydive never leaves a request unanswered and neither may Eye:
// every turn ends with exactly one result. `EyeTurns` refuses a second end (a late failure never overwrites a done) and
// `open` lists turns that never ended, which a test fails on. Pure values, tested in mode2 testEye.
public enum EyeOutcome: Equatable {
    case working(String)        // not an end: what Eye is doing now
    case card(String)           // not an end: waiting for the user's approval
    case done(String)
    case unverified(String)
    case partial(String)
    case waitingForUser(String)
    case failed(String)         // could not, and why
    case answered(String)
    case asked(String)          // Eye asks the user; a short reply answers it
    case shown(String)
    case stopped(String)

    public var terminal: Bool {
        switch self {
        case .working, .card: return false
        default: return true
        }
    }

    /// The panel's third line.
    public var line: String {
        switch self {
        case .working(let s): return L("하는 중", "Working") + (s.isEmpty ? "" : " · " + s)
        case .card(let s): return L("카드 대기", "Waiting for approval") + (s.isEmpty ? "" : " · " + s)
        case .done(let s): return L("했음 ✓", "Done ✓") + (s.isEmpty ? "" : " " + s)
        case .unverified(let s): return L("확인 불가", "Unverified") + (s.isEmpty ? "" : " · " + s)
        case .partial(let s): return L("부분 완료 · ", "Partly completed · ") + s
        case .waitingForUser(let s): return L("사용자 대기 · ", "Waiting for you · ") + s
        case .failed(let s): return L("못 함", "Could not") + (s.isEmpty ? "" : " · " + s)
        case .answered(let s): return s
        case .asked(let s): return L("질문 · ", "Question · ") + s
        case .shown(let s): return L("가리킴 · ", "Shown · ") + s
        case .stopped(let s): return L("멈춤", "Stopped") + (s.isEmpty ? "" : " · " + s)
        }
    }
}

public struct EyeStep: Equatable {
    public enum State: Equatable { case waiting, doing, done, failed, cancelled }
    public var text: String
    public var state: State
    public init(_ text: String, _ state: State = .waiting) { self.text = text; self.state = state }
}

public struct EyeTurn: Equatable, Identifiable {
    public let id: UUID
    public var heard: String
    public var corrected: String? = nil
    public let voice: Bool
    public var understood: [EyeStep] = []
    public var outcome: EyeOutcome
    public let started: Date
    public var changed: Date
    public var ended: Date?
    /// The model that decided the turn's last step (a cloud or local model's title); nil when only rules acted.
    public var model: String? = nil

    /// The panel's second line: ① Safari 열기 ✓ ② …
    public var steps: String {
        let marks = ["①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "⑪", "⑫", "⑬", "⑭", "⑮"]
        return understood.enumerated().map { i, step in
            let mark: String
            switch step.state {
            case .done: mark = " ✓"
            case .failed: mark = " ✗"
            case .cancelled: mark = " –"
            case .doing: mark = " …"
            case .waiting: mark = ""
            }
            return (i < marks.count ? marks[i] : "\(i + 1).") + " " + step.text + mark
        }.joined(separator: "  ")
    }
}

public struct EyeTurns {
    public private(set) var all: [EyeTurn] = []
    /// The panel says "thinking" when a turn has shown nothing new for this long.
    public static let quiet: TimeInterval = 2
    static let kept = 50
    public init() {}

    public mutating func begin(_ heard: String, voice: Bool, id: UUID = UUID(), at now: Date = Date()) -> UUID {
        all.append(EyeTurn(id: id, heard: heard, voice: voice, outcome: .working(""), started: now, changed: now))
        if all.count > Self.kept { all.removeFirst(all.count - Self.kept) }
        return id
    }

    public func turn(_ id: UUID) -> EyeTurn? { all.last { $0.id == id } }
    public var last: EyeTurn? { all.last }
    public var open: [EyeTurn] { all.filter { !$0.outcome.terminal } }

    private mutating func change(_ id: UUID, at now: Date, _ body: (inout EyeTurn) -> Void) {
        guard let i = all.lastIndex(where: { $0.id == id }), !all[i].outcome.terminal else { return }
        body(&all[i])
        all[i].changed = now
    }

    public mutating func understood(_ id: UUID, _ steps: [EyeStep], at now: Date = Date()) { change(id, at: now) { $0.understood = steps } }
    public mutating func corrected(_ id: UUID, _ text: String, at now: Date = Date()) { change(id, at: now) { $0.corrected = text } }
    public mutating func judged(_ id: UUID, _ model: String, at now: Date = Date()) { change(id, at: now) { $0.model = model } }
    public mutating func add(_ id: UUID, _ step: EyeStep, at now: Date = Date()) { change(id, at: now) { $0.understood.append(step) } }
    public mutating func mark(_ id: UUID, last state: EyeStep.State, at now: Date = Date()) {
        change(id, at: now) { if !$0.understood.isEmpty { $0.understood[$0.understood.count - 1].state = state } }
    }
    public mutating func mark(_ id: UUID, step index: Int, _ state: EyeStep.State, at now: Date = Date()) {
        change(id, at: now) { if $0.understood.indices.contains(index) { $0.understood[index].state = state } }
    }
    /// What the turn is doing now; ignored once it ended.
    public mutating func progress(_ id: UUID, _ outcome: EyeOutcome, at now: Date = Date()) {
        guard !outcome.terminal else { return }
        change(id, at: now) { $0.outcome = outcome }
    }

    /// The turn's one result: false, and nothing changes, when it already ended. Steps still running end with it.
    @discardableResult
    public mutating func finish(_ id: UUID, _ outcome: EyeOutcome, at now: Date = Date()) -> Bool {
        guard outcome.terminal, let i = all.lastIndex(where: { $0.id == id }), !all[i].outcome.terminal else { return false }
        all[i].outcome = outcome
        all[i].ended = now
        all[i].changed = now
        let ok: Bool
        if case .done = outcome { ok = true } else { ok = false }
        for s in all[i].understood.indices where all[i].understood[s].state == .doing || all[i].understood[s].state == .waiting {
            all[i].understood[s].state = ok ? .done : .cancelled
        }
        return true
    }

    /// The last turn has shown nothing new for `quiet` while working: the panel adds that Eye is still thinking.
    public func silent(now: Date) -> Bool {
        guard let last, !last.outcome.terminal else { return false }
        return now.timeIntervalSince(last.changed) >= Self.quiet
    }
}

/// How late the main thread runs what Eye hands it, in milliseconds (the measurement that decides whether Eye moves to an
/// app of its own; see the plan's §13). Kept apart for while a chat is streaming.
public struct EyeLag {
    public private(set) var samples: [Double] = []
    static let kept = 1200
    public init() {}
    public mutating func add(_ ms: Double) {
        samples.append(ms)
        if samples.count > Self.kept { samples.removeFirst(samples.count - Self.kept) }
    }
    /// p in 0...1; 0 when empty.
    public func percentile(_ p: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        return sorted[Swift.min(sorted.count - 1, Swift.max(0, Int((Double(sorted.count) * p).rounded(.up)) - 1))]
    }
    public var count: Int { samples.count }
    public var max: Double { samples.max() ?? 0 }
}

/// Eye of Providence's Esc-twice-within-1-second stop detector (W8). Pure value so tests verify 1-press, <=1.0s 2-press,
/// and >1.0s 2-press deterministically.
public struct EyeEscGuard {
    public static let window: TimeInterval = 1.0
    private var last: Date?
    public init() {}

    /// Returns true only when pressed twice within `window` (1.0 s), resetting on trigger.
    public mutating func press(at now: Date = Date()) -> Bool {
        if let prev = last, now.timeIntervalSince(prev) <= Self.window {
            last = nil
            return true
        }
        last = now
        return false
    }

    public mutating func reset() { last = nil }
}

/// Top edge slot where the Eye panel snaps and remembers its position (W8: top left / center / right).
public enum EyeDockEdge: String, CaseIterable, Sendable {
    case left, center, right

    public static func snap(panelMidX: CGFloat, screenMinX: CGFloat, screenWidth: CGFloat) -> EyeDockEdge {
        guard screenWidth > 0 else { return .center }
        let ratio = (panelMidX - screenMinX) / screenWidth
        if ratio < 1.0 / 3.0 { return .left }
        if ratio > 2.0 / 3.0 { return .right }
        return .center
    }

    public func origin(panelSize: CGSize, visibleFrame: CGRect, topMargin: CGFloat = 46, sideMargin: CGFloat = 16) -> CGPoint {
        let x: CGFloat
        switch self {
        case .left: x = visibleFrame.minX + sideMargin
        case .center: x = visibleFrame.midX - panelSize.width / 2
        case .right: x = visibleFrame.maxX - panelSize.width - sideMargin
        }
        return CGPoint(x: x, y: visibleFrame.maxY - panelSize.height - topMargin)
    }
}

/// Minimized-mode voice guard (W8): while minimized, ambient speech (TV, calls) must not trigger free-form model actions.
/// Only explicit stop words or concrete recognized intents (non-`.model` first clause) pass.
public enum EyeMinimizedFilter {
    public static func allow(_ text: String, isApp: (String) -> Bool) -> Bool {
        let heard = EyeSpeech.heard(text)
        switch heard {
        case .stop: return true
        case .goal(let g):
            let clauses = EyeIntents.parse(g, isApp: isApp)
            guard let first = clauses.first else { return false }
            switch first.intent {
            case .model, .declined: return false
            default: return true
            }
        default: return false
        }
    }
}

/// W7 mid-flight steering classifier: while Eye is working, distinguishes correcting remaining steps ("아니 구글로"),
/// appending extra steps ("그리고 새 탭도"), and replacing with a new goal.
public enum EyeSteer: Equatable {
    case correct(String)
    case append(String)
    case replace(String)

    public static func classify(_ text: String, running: Bool) -> EyeSteer {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard running else { return .replace(trimmed) }
        let lower = trimmed.lowercased()
        let correctionLeads = ["아니야 ", "아니요 ", "아니 ", "그거 말고 ", "그거말고 ", "말고 ", "대신 ", "취소하고 ", "아니다 ",
                               "no ", "no, ", "nope ", "wait ", "instead ", "not that ", "actually "]
        for lead in correctionLeads where lower.hasPrefix(lead) {
            let rest = String(trimmed.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return .correct(rest) }
        }
        if let r = trimmed.range(of: " 말고 ") {
            let rest = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return .correct(rest) }
        }
        let appendLeads = ["그리고 ", "그 다음에 ", "그다음에 ", "그 다음 ", "그다음 ", "다음에 ", "또 ", "추가로 ", "거기에 ",
                           "and then ", "then ", "and ", "also ", "plus "]
        for lead in appendLeads where lower.hasPrefix(lead) {
            let rest = String(trimmed.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty { return .append(rest) }
        }
        return .replace(trimmed)
    }

    /// Removes an already-early-executed leading clause from the final utterance's parsed clauses so it never runs twice.
    public static func droppingEarly(_ clauses: [(text: String, intent: EyeIntent)], early: [EyeIntent]) -> [(text: String, intent: EyeIntent)] {
        guard !early.isEmpty else { return clauses }
        var remaining = clauses
        for doneIntent in early {
            guard let first = remaining.first, first.intent.code == doneIntent.code else { break }
            remaining.removeFirst()
        }
        return remaining
    }
}
