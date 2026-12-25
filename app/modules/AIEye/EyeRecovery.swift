import Foundation
import AILocalization

/// 3/9: what a failed step of a goal leads to. On a cloud step, a step the model can still fix (the target changed, an
/// answer that maps to no action, an action not done, the same input again) goes back to the model with a "Not done"
/// note instead of ending the goal, at most `limit` times a goal; the user's no (a card, Esc, Stop), missing permission,
/// a refused risky action and a rule step's failure still end it. The local model keeps its old rule: only the loop's own
/// "screen changed" is looked at again (no limit), anything else ends the goal.
struct EyeRecovery {
    enum Failure: Equatable {
        case guarded(String)                  // guardAction refused before acting (its stale, the loop's check, a rule)
        case cannot(String)                   // the model's answer came but maps to no action here
        case notDone(String, partial: Bool)   // perform did not do it; partial: typing or a drag may have half happened
        case repeated                         // the same input as the last action, which was done
    }
    enum Verdict: Equatable { case retry(String), stop(String) }

    static let limit = 3
    /// The loop's own check (EyeRun): the screen changed where the model looked, or the user acted.
    static var screenChanged: String { L("화면이 바뀌어 다시 확인해요.", "Screen changed. Checking again.") }
    /// EyeHands.guardAction's own: the front app or the control moved or went away.
    static var targetChanged: String { L("앱이나 조작 대상이 바뀌었어요.", "The app or target changed.") }
    /// 4/9: the mark a cloud answer chose is no longer on the screen read just before acting (EyeMarks.relocate).
    static var targetGone: String { L("고른 대상이 화면에서 사라졌어요.", "The chosen target is gone from the screen.") }
    static var repeating: String { L("같은 동작을 되풀이하려 해서 멈췄어.", "Stopped before repeating the same input.") }

    private(set) var used = 0, repeats = 0

    /// One failure, without limits. `step` names the action ("click #5 \"Close\""), `before` the last one that ran with its
    /// check ("click #3 \"Accept\" (confirmed)").
    static func classify(reason: Failure, step: String, before: String?, isDirect: Bool, cloud: Bool) -> Verdict {
        let why: String
        switch reason {
        case .guarded(let s), .cannot(let s): why = s
        case .notDone(let s, _): why = s
        case .repeated: why = repeating
        }
        // An unusable answer's text is the model's own words (an app named "1Password"), not a refusal.
        if isDirect { return .stop(why) }
        if case .cannot = reason {} else if isFinal(why) { return .stop(why) }
        guard cloud else {
            switch reason {
            case .guarded(let s) where s == screenChanged: return .retry("")
            case .notDone(let s, false) where s == screenChanged: return .retry("")
            default: return .stop(why)
            }
        }
        switch reason {
        case .repeated:
            if before?.hasSuffix("(unconfirmed)") == true {
                return .retry("You already did \(step) (unconfirmed); it is not done twice. Check the new screen and choose the next step.")
            }
            return .retry("You already did \(step); it is done. Choose the next step.")
        case .notDone(_, true): return .stop(why)
        case .cannot:
            if let app = missingApp(step) { return .retry(notDone(step, "No app named \"\(app)\"; if it is a website use open_url", before: before)) }
            return .retry(notDone(step, "it cannot be done as given (no such control or app on this screen)", before: before))
        case .guarded, .notDone: return .retry(notDone(step, why, before: before))
        }
    }

    /// The same, counted: a cloud goal recovers `limit` times, and from the same input again only once.
    mutating func next(_ reason: Failure, step: String, before: String?, isDirect: Bool, cloud: Bool) -> Verdict {
        let verdict = Self.classify(reason: reason, step: step, before: before, isDirect: isDirect, cloud: cloud)
        guard cloud, case .retry = verdict else { return verdict }
        if reason == .repeated {
            repeats += 1
            if repeats > 1 { return .stop(Self.repeating) }
        }
        return spend() ? verdict : .stop(Self.restless)
    }
    /// A paid cloud answer thrown away (the user acted while it was coming) counts too; false past the limit.
    mutating func spend() -> Bool { used += 1; return used <= Self.limit }
    static var restless: String { L("여러 번 다시 봐도 안 돼서 멈췄어.", "Stopped after several tries that did not work.") }

    /// Typing or a drag stopped by a changed screen or target may have half happened: those still end the goal. One
    /// refused before any event (a newline, too long) did nothing.
    static func midway(_ action: EyeHands.Action, _ why: String) -> Bool {
        switch action {
        case .type, .drag: return why == EyeRecovery.screenChanged || why == EyeRecovery.targetChanged
        default: return false
        }
    }

    /// An action as the model reads it: its short name and a mark's label.
    static func describe(_ action: EyeHands.Action) -> String {
        if case .mark(_, let label, _, _) = action, !label.isEmpty { return EyeGoalState.name(action) + " \"\(label.prefix(40))\"" }
        return EyeGoalState.name(action)
    }

    /// 8/9: the step of an open_app whose name matched no single installed app, and that name back from such a step.
    static func openApp(_ name: String) -> String { "open_app \"" + name.prefix(60) + "\"" }
    static func missingApp(_ step: String) -> String? {
        guard step.hasPrefix("open_app \""), step.hasSuffix("\""), step.count > 11 else { return nil }
        return String(step.dropFirst(10).dropLast())
    }

    private static func notDone(_ step: String, _ why: String, before: String?) -> String {
        let why = why.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "Not done: \(step) — \(why)." + (before.map { " Before it: \($0)." } ?? "") + " Look at the new screen and choose again."
    }

    /// The user's no, missing permission or a safety refusal (MacControl, EyeHands): never tried again. Both languages,
    /// whichever the app speaks.
    static func isFinal(_ why: String) -> Bool {
        if why.hasPrefix("Not allowed") || why.hasPrefix("허락을") { return true }   // the card refused or unanswered
        let marks = ["다시 시도하지 말고", "Do not retry",                               // a refused app or risky action
                     "사용자가 멈췄", "The user stopped", "사용자가 마우스·키보드를 계속", "kept using the mouse",
                     "맥 조작이 끝났", "Mac control for this answer has ended",
                     "권한", "Accessibility access", "Screen Recording access", "기능이 꺼져", "feature off",
                     "비밀번호", "assword", "AI Illuminati", "다른 AI(", "Another AI ("]
        return marks.contains { why.contains($0) }
    }
}
