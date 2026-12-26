import Foundation
import AIModels
import AILocalization

/// F5: which lane answers the next step. ① the rules (no model), ② this Mac's model picking one control on the
/// screen (multiple choice, no generation; Kamil's cascade), ③ the cloud agent, or the local agent (the Mac's model
/// writing the step itself) when no cloud model may answer. Pure: the loop says what it knows; the lane and its reason
/// go into EyeTiming and EyeTrace.
enum EyeRoute: String, Codable { case rule, local, cloud, localAgent }

struct EyeRouter {
    struct Facts: Equatable {
        var ruleStep = false        // the next clause is one the rules place (EyeHands.plan)
        var oneControl = false      // the request is one control to press, which the rules could not place
        var localChoice = false     // the Mac's model is on and answers multiple choice
        var cloud = false           // a cloud model is picked and may see the screen
        var acted = false           // an action already ran in this goal (the choice is for a goal's first step)
        var risky = false           // the request names a risky act (send, delete, pay …)
    }
    static func route(_ f: Facts) -> (EyeRoute, String) {
        if f.ruleStep { return (.rule, "rule intent") }
        if f.oneControl, f.localChoice, !f.acted, !f.risky { return (.local, "one control, local choice") }
        if f.cloud { return (.cloud, f.oneControl ? (f.risky ? "risky request" : f.acted ? "later step" : "no local choice") : "agent step") }
        return (.localAgent, "no cloud model")
    }
}

extension EyeRouter {
    /// F4: the front window's one search field of its own (not a browser's address bar), where a search is typed and
    /// sent with Return instead of opening a web search.
    static func searchField(_ marks: [EyeMark]) -> EyeMark? {
        let fields = marks.filter { m in
            guard m.source == .ax else { return false }
            let label = m.label.lowercased()
            if ["address", "주소", "url"].contains(where: label.contains) { return false }
            // The collector's roles are plain (MacControl.uiRoles: "searchfield", "textfield"); AX names kept for older marks.
            let role = m.role.lowercased().replacingOccurrences(of: "ax", with: "")
            return role == "searchfield"
                || (["textfield", "combobox"].contains(role) && ["search", "검색"].contains(where: label.contains))
        }
        return fields.count == 1 ? fields[0] : nil
    }
    /// F4: a request that is exactly one control's name on screen ("Downloads", "Issues"): that control, when it is
    /// the only one so named and not risky.
    static func onlyLabel(_ request: String, marks: [EyeMark]) -> EyeMark? {
        let key = EyeIntents.compact(request)
        guard key.count >= 2 else { return nil }
        let hits = marks.filter { $0.source == .ax && EyeIntents.compact($0.label) == key }
        guard hits.count == 1, MacControl.risky(hits[0].label) == nil else { return nil }
        return hits[0]
    }
}

/// F8: the Mac's model picks among the screen's controls by the likelihood of each control's letter (A-Z, a-y,
/// at most 51) or "none". Below `threshold`, or a different pick with the list shuffled, or a risky control the
/// request does not name: the cloud (or the local agent) decides instead.
enum EyeChoice {
    static let threshold = 0.8
    /// The share `click` needs among the eight lanes. 0.5, not 0.8: on the 20 practice cases with Qwen3.5 2B (the app's
    /// engine) 0.8 let the lane act on 6 and 0.5 on 11, both with no wrong click; the pick's 0.8 and the shuffled
    /// recheck are what keep wrong clicks out (docs/eye-local-models.md, F8).
    static let laneShare = 0.5
    static let ids: [String] = (65...90).map { String(UnicodeScalar($0)!) } + (97...121).map { String(UnicodeScalar($0)!) }
    static let none = "none"
    /// Kamil's eight lanes, scored the same way before a control is picked: only `click` goes on to the choice.
    static let lanes = ["click", "press", "type", "scroll", "open", "answer", "decline", "ask"]

    static func laneQuestion(_ request: String, app: String?) -> String {
        "You route one request to the action that fulfils it.\n" + (app.map { "Frontmost app: \($0)\n" } ?? "")
            + "Routes: click = press a control on the screen; press = a key or shortcut; type = write text; scroll = scroll the page; "
            + "open = open or switch to an app; answer = answer a question about the screen; decline = the screen cannot do it; ask = unclear.\n"
            + "Request: \(request)\nRoute:"
    }
    /// The question for `marks` in `order` (indices into marks): one line per control, its letter first.
    static func question(_ request: String, marks: [EyeMark], order: [Int]) -> String {
        let lines = order.prefix(ids.count).enumerated().map { i, m in
            let mark = marks[m]
            return "\(ids[i]): \(mark.role.replacingOccurrences(of: "AX", with: "").lowercased()) \"\(mark.label.prefix(60))\""
        }
        return "Controls on screen:\n" + lines.joined(separator: "\n")
            + "\nRequest: \(request)\nWhich control does the request mean? Answer with its letter, or none.\nAnswer:"
    }
    static func candidates(_ count: Int) -> [String] { Array(ids.prefix(min(count, ids.count))) + [none] }
    /// The pick from scores in candidate order: the mark index and its share, nil for "none" or an empty list.
    static func pick(_ scores: ScreenScores, order: [Int]) -> (mark: Int, share: Double)? {
        let shares = scores.shares
        guard let best = shares.indices.max(by: { shares[$0] < shares[$1] }), best < order.count, best < ids.count else { return nil }
        return (order[best], shares[best])
    }
    /// The same marks in another fixed order (a seeded shuffle), so a pick that only follows the list's order shows.
    static func shuffled(_ count: Int, seed: String) -> [Int] {
        var state = UInt64(truncatingIfNeeded: seed.utf8.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1) })
        var order = Array(0..<min(count, ids.count))
        for i in stride(from: order.count - 1, to: 0, by: -1) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            order.swapAt(i, Int(state >> 33) % (i + 1))
        }
        return order
    }
    /// Which marks go in the list: pressable ones with a name, at most 51, the screen's order (V4 ranks them first).
    static func listed(_ marks: [EyeMark]) -> [Int] {
        Array(marks.indices.filter { !marks[$0].label.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(ids.count))
    }
    /// A risky control (send, delete …) is pressed only when the request names it.
    static func named(_ label: String, in request: String) -> Bool {
        let want = EyeIntents.compact(request), have = EyeIntents.compact(label)
        return !have.isEmpty && want.contains(have)
    }
    enum Verdict: Equatable { case pick(EyeMark, share: Double), pass(String) }
    /// The whole choice through `score` (the brain's multiple choice): the lane, the pick, the shuffled check.
    static func decide(_ request: String, app: String?, marks: EyeMarkSnapshot, ahead: Bool = false,
                       score: ([String], String) -> Result<ScreenScores, ScreenFailure>) -> Verdict {
        if !ahead, let kept = Ahead.take(request, app: app, marks: marks) { return kept }
        let lane = score(lanes, laneQuestion(request, app: app))
        guard case .success(let routed) = lane else {
            if case .failure(let f) = lane { return .pass(f.unsupported ? "no multiple choice" : f.message) }
            return .pass("no lane")
        }
        let shares = routed.shares
        guard let top = shares.indices.max(by: { shares[$0] < shares[$1] }), top < lanes.count else { return .pass("no lane") }
        guard lanes[top] == "click", shares[top] >= laneShare else { return .pass("lane \(lanes[top]) \(String(format: "%.2f", shares[top]))") }
        let order = listed(marks.marks)
        guard !order.isEmpty else { return .pass("no controls") }
        guard case .success(let first) = score(candidates(order.count), question(request, marks: marks.marks, order: order)),
              let chosen = pick(first, order: order) else { return .pass("none") }
        guard chosen.share >= threshold else { return .pass(String(format: "unsure %.2f", chosen.share)) }
        let again = shuffled(order.count, seed: request).map { order[$0] }
        guard case .success(let second) = score(candidates(again.count), question(request, marks: marks.marks, order: again)),
              let recheck = pick(second, order: again), recheck.mark == chosen.mark else { return .pass("shuffled pick differs") }
        let mark = marks.marks[chosen.mark]
        if MacControl.risky(mark.label) != nil, !named(mark.label, in: request) { return .pass("risky control not named") }
        return .pick(mark, share: chosen.share)
    }
}

extension EyeChoice {
    /// F10: a choice judged while the user was still speaking (EyeRun.judgeAhead), kept 10 s for the same words, front
    /// app and marks (number, role, name and box alike: the same screen), then used once by `decide` instead of asking
    /// the model again. Never an action by itself.
    enum Ahead {
        static let life: TimeInterval = 10
        private static let lock = NSLock()
        nonisolated(unsafe) private static var kept: (key: String, verdict: Verdict, at: Date)?
        static func key(_ request: String, app: String?, marks: EyeMarkSnapshot) -> String {
            let screen = marks.marks.map { m in
                "\(m.number)|\(m.role)|\(m.label)|\(Int(m.box.minX)),\(Int(m.box.minY)),\(Int(m.box.width)),\(Int(m.box.height))"
            }
            return ([request, app ?? "", String(marks.appPID)] + screen).joined(separator: "\n")
        }
        static func keep(_ request: String, app: String?, marks: EyeMarkSnapshot, _ verdict: Verdict, now: Date = Date()) {
            lock.withLock { kept = (key(request, app: app, marks: marks), verdict, now) }
        }
        static func take(_ request: String, app: String?, marks: EyeMarkSnapshot, now: Date = Date()) -> Verdict? {
            lock.withLock {
                guard let k = kept, now.timeIntervalSince(k.at) < life, k.key == key(request, app: app, marks: marks) else { return nil }
                kept = nil
                return k.verdict
            }
        }
        static func clear() { lock.withLock { kept = nil } }
    }
}
