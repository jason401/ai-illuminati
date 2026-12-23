import CoreGraphics
import AILocalization

/// The goal loop's part that needs no screen (EyeRun.loop): what one model answer leads to, the action and wait limits,
/// and what the model reads next (`told`). The loop keeps what needs the screen and the Mac: looking, marks, the
/// label check, guardAction and its cards, perform and verifyStep. testEyeCloudCLI drives this with a fake EyeBrain.
struct EyeGoalState {
    /// What the loop does with an answer. Every case but `act` ends the step (and, but for `wait`, the goal).
    enum Next: Equatable {
        case point(rect: CGRect, caption: String, mark: EyeMark?, shown: String)   // global points
        case say(String)
        case done(String)
        case ask(String)
        case wait(invalid: Bool)
        case stop(String)
        case cannot(raw: String, why: String)   // an answer that maps to no action: EyeRecovery decides
        case act(EyeHands.Action, then: EyeHands.Action?)
    }

    private(set) var waits = 0, actions = 0
    /// What happened in the last step, for the model ("Done: …", "Not done: …"); empty after a wait.
    private(set) var note = ""
    private(set) var done: [String] = []
    /// The last action that ran and its check, for a recovery note ("click #3 \"Accept\" (confirmed)").
    private(set) var lastRan: String?
    private var secondRan: String?
    private var previous: EyeHands.Action?
    private var cap = 0                          // the cap of the last begin, also for its bundle's second half

    /// The model's next note: the context and the steps done so far (`full`), the numbered controls, the last result.
    func told(context: String, marks: String, full: Bool = true) -> String {
        (full ? context + (done.isEmpty ? "" : "Done so far: " + done.joined(separator: "; ") + "\n") : "") + marks + note
    }

    /// One answer (screen points of `screen`, the display in global points). `asking` and `pointing` are the goal's
    /// question and guidance modes: they never act.
    mutating func next(_ a: EyeAnswer, screen: CGRect, marks: EyeMarkSnapshot?, asking: Bool, pointing: Bool, cloud: Bool, limit: Int,
                       apps: (String) -> EyeAppMatch = { EyeApps.shared.match($0) }) -> Next {
        switch a.action {
        case "point":
            let caption = a.text.flatMap { $0.isEmpty ? nil : $0 } ?? L("여기", "Here")
            if let n = a.mark, let hit = marks?.mark(n) { return .point(rect: hit.box, caption: caption, mark: hit, shown: hit.label) }
            if let p = a.point {
                let global = CGPoint(x: screen.minX + p.x, y: screen.minY + p.y)
                return .point(rect: CGRect(x: global.x - 24, y: global.y - 24, width: 48, height: 48), caption: caption, mark: nil, shown: caption)
            }
            return .stop(L("화면에 표시할 위치를 찾지 못했어.", "Could not find where to point on screen."))
        case "say":
            return .say(a.text.flatMap { $0.isEmpty ? nil : $0 } ?? L("화면에서 확실히 못 찾았어.", "I could not find that clearly on screen."))
        case "done":
            let text = a.text ?? ""
            return asking && !text.isEmpty ? .say(text) : .done(text)
        case "ask":
            return .ask(a.text.flatMap { $0.isEmpty ? nil : $0 } ?? L("무엇을 할까?", "What should I do?"))
        case "wait":
            waits += 1
            if waits > EyeRun.goalLimits(cloud: cloud, limit: limit).waits { return .stop(L("할 일을 찾지 못했어.", "Found nothing to do.")) }
            note = ""
            return .wait(invalid: !a.valid)
        default: break
        }
        if pointing { return .stop(L("안내 요청에서는 누르지 않아. 위치를 찾지 못했어.", "Guidance never clicks; could not locate the target.")) }
        if asking {
            return .stop(L("질문 답하기에서는 화면을 조작하지 않아. 화면에서 확실히 못 찾았어.", "Questions never interact with the screen; could not find the answer clearly."))
        }
        guard a.valid, let proposed = EyeAnswerMap.action(a, screen: screen, marks: marks, apps: apps) else {
            return .cannot(raw: String(a.raw.prefix(80)), why: L("모델이 고른 행동을 할 수 없어: ", "The model's action cannot be done: ") + String(a.raw.prefix(80)))
        }
        let second = Self.bundle(a, marks: marks).flatMap { $0.actions.count == 2 ? $0.actions[1] : nil }
        return .act(proposed, then: second)
    }

    /// Before an action runs (a rule step's or the model's): why not (the goal's action cap, the same input twice), or nil
    /// and it counts.
    mutating func begin(_ action: EyeHands.Action, cloud: Bool, limit: Int) -> String? {
        cap = EyeRun.goalLimits(cloud: cloud, limit: limit).actions
        guard actions < cap else { return L("행동 \(cap)번을 넘어서 멈췄어.", "Stopped after \(cap) actions.") }
        if action == previous {
            switch action {
            case .scroll: break
            default: return EyeRecovery.repeating
            }
        }
        previous = action
        actions += 1
        return nil
    }
    /// A bundle's second half counts as an action of its own, under the same cap as its first: false when it is reached.
    mutating func beginSecond() -> Bool {
        guard actions < cap else { return false }
        actions += 1
        return true
    }
    /// A bundle's second half done; `checked` is its verifyStep note.
    mutating func didSecond(_ action: EyeHands.Action, checked: String = "") {
        done.append(Self.name(action))
        secondRan = Self.name(action) + Self.confirmed(checked)
    }
    /// A rule step done; `checked` is verifyStep's note (empty when confirmed).
    mutating func didRule(_ action: EyeHands.Action, summary: String, message: String, checked: String) {
        done.append(summary + checked)
        note = "Done: " + message + checked
        ran(action, checked: checked)
    }
    /// The model's action ran (or not): the last six steps and the result, for the next answer.
    mutating func did(_ action: EyeHands.Action, summary: String, message: String, ran: Bool, checked: String) {
        done = Array((done + [summary + (ran ? checked : " (not done)")]).suffix(6))
        note = (ran ? "Done: " : "Not done: ") + message + checked
        if ran { self.ran(action, checked: checked) } else { secondRan = nil }
    }
    private mutating func ran(_ action: EyeHands.Action, checked: String) {
        lastRan = EyeRecovery.describe(action) + Self.confirmed(checked) + (secondRan.map { " then " + $0 } ?? "")
        secondRan = nil
    }
    private static func confirmed(_ checked: String) -> String { checked.isEmpty ? " (confirmed)" : " (unconfirmed)" }
    /// A failure the goal recovers from (EyeRecovery): the model reads `note` next. An action not done may come again
    /// (`forget`); the same input again stays refused.
    mutating func retry(_ note: String, forget: Bool) {
        if forget { previous = nil }
        if !note.isEmpty { self.note = note }
    }

    /// W13: a short same-target bundle (`click_type` or `key_type`) from a model answer.
    static func bundle(_ a: EyeAnswer, marks: EyeMarkSnapshot?) -> EyeBundle? {
        guard let text = a.text, !text.isEmpty else { return nil }
        switch a.action {
        case "click_type":
            guard let n = a.mark, let hit = marks?.mark(n) else { return nil }
            return EyeBundle.validate([.mark(n, label: hit.label, right: false, double: false), .type(text)])
        case "key_type":
            guard let keys = a.keys else { return nil }
            return EyeBundle.validate([.key(keys), .type(text)])
        default: return nil
        }
    }

    /// An action's short name, in the log and in what the model reads ("click #7").
    static func name(_ action: EyeHands.Action) -> String {
        switch action {
        case .click(_, let right, let twice): return right ? "right_click" : twice ? "double_click" : "click"
        case .unverifiedClick(_, let right, let twice): return right ? "right_click" : twice ? "double_click" : "click_unverified"
        case .mark(let n, _, let right, let twice): return (right ? "right_click" : twice ? "double_click" : "click") + " #\(n)"
        case .drag: return "drag"
        case .openApp(let name): return "open_app " + name
        case .openURL: return "open_url"
        case .scroll(_, let up): return up ? "scroll up" : "scroll down"
        case .type: return "type"
        case .key(let keys): return "key " + keys
        case .quitApp: return "quit_app"
        }
    }
}
