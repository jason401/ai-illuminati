import AppKit
import AIModels

/// F10 (Kamil K5, josh J4): judging while the user is still speaking. EyeVoice's `paused` (200 ms without new words)
/// hands over the words so far; Eye judges them as the loop would judge that request now:
/// ① a rule needs nothing ahead (the rules are instant); ② the Mac's multiple choice is scored now on fresh marks and
/// kept (EyeChoice.Ahead), used only when the final words, the front app and the marks are the same; ③ a cloud step only
/// gets its next process ready (EyeController.warmCloud). Nothing touches the screen ahead, and a risky request never
/// goes to the local lane (EyeRouter), so it is never judged ahead.
extension EyeRun {
    /// The lane the loop would take for `text` said alone, and the request the lane would get; nil when the words are
    /// more than one step (a rule step first changes the screen) or empty.
    func aheadLane(_ text: String) -> (lane: EyeRoute, request: String)? {
        let steps = EyeIntents.parse(text, isApp: { EyeApps.shared.knows($0) })
        guard steps.count == 1, let only = steps.first else { return nil }
        guard case .model(let request) = only.intent else { return (.rule, only.text) }
        var facts = EyeRouter.Facts()
        facts.oneControl = Self.oneControl(only.intent)
        facts.localChoice = !choiceUnsupported && brain.isOn
        facts.cloud = usingCloud
        facts.risky = MacControl.risky(request) != nil
        return (EyeRouter.route(facts).0, request)
    }

    /// Starts the ahead judgment of `text`; the lane it would take (the controller warms the cloud for `.cloud`).
    @discardableResult func judgeAhead(_ text: String) -> EyeRoute? {
        aheadTask?.cancel(); aheadTask = nil
        guard #available(macOS 14.0, *), state == .idle, !locked, let eyes, let (lane, request) = aheadLane(text) else { return nil }
        guard lane == .local else { return lane }
        let limit = host.cloudMarks
        aheadTask = Task { [weak self, brain] in
            guard let snap = await EyeMarks.collect(display: eyes.screen, goal: request, png: eyes.png(), limit: limit, unnamed: true),
                  !Task.isCancelled else { return }
            let app = NSWorkspace.shared.frontmostApplication?.localizedName
            let verdict = await Task.detached { EyeChoice.decide(request, app: app, marks: snap, ahead: true, score: { brain.score($0, question: $1) }) }.value
            guard !Task.isCancelled, let self, self.state == .idle, Self.keepsAhead(verdict) else { return }
            EyeChoice.Ahead.keep(request, app: app, marks: snap, verdict)
        }
        return lane
    }

    /// A verdict worth keeping: a pick, or a pass the same words and screen would give again (not an engine error).
    nonisolated static func keepsAhead(_ verdict: EyeChoice.Verdict) -> Bool {
        guard case .pass(let why) = verdict else { return true }
        return ["lane ", "unsure", "none", "shuffled", "risky", "no controls"].contains { why.hasPrefix($0) }
    }
}
