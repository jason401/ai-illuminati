import AppKit
// A goal's loop (split out of EyeRun.swift, P1): wait for a quiet, settled screen, take the next rule step or ask
// the model (the last call's next line, a speculation, the cloud or the local model), then EyeAct.swift reads the
// answer and runs it. Also what the local model sees: the keyframe or changed parts, and its always-on vision.
extension EyeRun {
    /// What a goal carries from one look to the next.
    struct Goal {
        let scope: UUID
        let gen: Int
        let stepOffset: Int
        let voiceTurnID: UUID?
        let voiceTurn: Bool
        let started: Date
        let context: String
        var steps: [(text: String, intent: EyeIntent)]
        var step = 0                                  // the next rule step
        var ruled: Int
        var goal: String
        var modelled: Bool
        var tally = EyeGoalState()                    // answers to actions, limits and what the model reads next
        var recovery = EyeRecovery()                  // 3/9: a cloud step the model can fix goes back to it, 3 times a goal
        var prior: (action: EyeHands.Action, seen: EyeHands.Observation, marks: EyeMarkSnapshot?)?
        var goalBranched = false
        var askingMode = false
        var pointingMode = false
        var paused: TimeInterval = 0
        var previousTick = Date.distantPast
        var settleMore = false                        // 4/9: a cloud action ran; its next look waits for a finished screen
        var callMarks: EyeMarkSnapshot?               // 6/9: the marks the last cloud call saw, for its later lines
        var callCrop: CGRect?                         // V5: the cropped front window used for the last cloud call
        var lastCropArea: CGRect?                     // V5: tracks view switches between whole display and cropped window
        var markPager = EyeMarkPager()                // V4: batch 0 + up to 3 overflow batches of ranked marks
        var continueMarksBatch = false                // V4: send the next overflow batch immediately on more_marks
        var lineCheck: EyeLineCheck?                  // 6/9: what the line that just ran expected to change
        var cloudCall: EyeCloudCall?                  // 7/9: the last call, its lines still coming while it runs
        var acted = false                             // 7/9: the goal's first action (TTFA) began
        var switched: String?                         // Auto moved to another model this goal (the result line's note)
    }

    /// One look: when it began, the screen then, and what the rule step or the model picked on it.
    struct Look {
        let id = UUID()
        var settleMS = 0, captureMS = 0, marksMS = 0
        var route = "", routeWhy = ""
        var oneShot = false                           // F4/F8: one control picked on fresh marks; its click ends the goal
        var sent: (png: Data, note: String)?          // M1: what a cloud step was sent, for the trace
        var traceBlocked = false                      // M1: a password field was focused when the screen was sent
        var answer: String?                           // M1: the model's line
        func timing(_ original: EyeTiming) -> EyeTiming {
            var row = original
            row.stepID = id
            row.settleMS = settleMS
            row.captureMS = captureMS
            row.marksMS = marksMS
            row.route = route.isEmpty ? original.kind : route
            row.routeWhy = routeWhy
            return row
        }
        let looked: Date
        let before: [Int]
        var observed: EyeHands.Observation
        let since: Date
        var direct: EyeHands.Action?                  // a rule step's action, not the model's
        var second: EyeHands.Action?                  // the second half of a validated same-target bundle
        var marks: EyeMarkSnapshot?
        var capturedPNG: Data?                        // V3: captured concurrently with settle and marks
        var capturedVersions: [Int]?
        var rawAX: (pid: pid_t, bundle: String, raw: [EyeMark])?
        var cropArea: CGRect?                         // V5: front window crop sent for this look (nil = whole display)
        var lineSeen: [Int]?                          // a queued line's screen from now; its points keep the call's picture
    }

    /// V3: result of running settle, capture and marks collection concurrently.
    struct ConcurrentLookResult<Frame, Marks> {
        let frame: Frame
        let marks: Marks
        let settleMS: Int
        let captureMS: Int
        let marksMS: Int
        let totalMS: Int
    }

    /// V3: runs settle, capture and marks collection concurrently so wall time is ~max instead of sum, while
    /// preserving each stage's own duration (`settleMS`, `captureMS`, `marksMS`).
    nonisolated static func concurrentLook<Frame, Marks>(
        settle: @escaping () async -> Bool,
        capture: @escaping () async -> Frame,
        collectMarks: @escaping () async -> Marks,
        recapture: (() async -> Frame)? = nil,
        recollect: (() async -> Marks)? = nil
    ) async -> ConcurrentLookResult<Frame, Marks> {
        let started = ProcessInfo.processInfo.systemUptime
        async let settleRes: (changed: Bool, ms: Int) = {
            let t0 = ProcessInfo.processInfo.systemUptime
            let changed = await settle()
            return (changed, Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded()))
        }()
        async let captureRes: (frame: Frame, ms: Int) = {
            let t0 = ProcessInfo.processInfo.systemUptime
            let frame = await capture()
            return (frame, Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded()))
        }()
        async let marksRes: (marks: Marks, ms: Int) = {
            let t0 = ProcessInfo.processInfo.systemUptime
            let marks = await collectMarks()
            return (marks, Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded()))
        }()
        let (s, c, m) = await (settleRes, captureRes, marksRes)
        var frame = c.frame, marks = m.marks
        var captureMS = c.ms, marksMS = m.ms
        // The screen moved while settling: the picture and the controls read during it may be half-drawn; read both again.
        if s.changed, let recapture {
            let t0 = ProcessInfo.processInfo.systemUptime
            frame = await recapture()
            captureMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
        }
        if s.changed, let recollect {
            let t0 = ProcessInfo.processInfo.systemUptime
            marks = await recollect()
            marksMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
        }
        let totalMS = Int(((ProcessInfo.processInfo.systemUptime - started) * 1000).rounded())
        return ConcurrentLookResult(frame: frame, marks: marks, settleMS: s.ms, captureMS: captureMS, marksMS: marksMS, totalMS: totalMS)
    }

    /// What a look ends in: look again, end the goal with this result, or run this action.
    enum Next {
        case again
        case end(EyeOutcome)
        case act(EyeHands.Action, summary: String, timing: EyeTiming)
    }

    func live(_ g: Goal) -> Bool { scope == g.scope && generation == g.gen && !Task.isCancelled }
    func staleAgain(_ g: inout Goal) -> Bool { usingCloud && !g.recovery.spend() }   // a paid answer thrown away counts too
    func dropCall(_ g: inout Goal) { if g.cloudCall?.running == true { host.cancelCloud() }; g.cloudCall = nil }
    var restless: String { L("화면이 계속 바뀌어 멈췄어.", "The screen kept changing, so I stopped.") }

    // Every way out returns the turn's result; `gone` only when the goal already ended elsewhere (Esc, a new request, Off).
    // The rule steps run first, in order, through the same checks as the model's; from the first step only the model
    // can do, the model gets the rest of the request as its goal (EyeIntents.parse).
    func loop(_ initialSteps: [(text: String, intent: EyeIntent)], scope: UUID, generation gen: Int, stepOffset: Int = 0, context extra: String, voiceTurnID: UUID? = nil) async -> EyeOutcome {
        let gone = EyeOutcome.stopped("")
        guard #available(macOS 14.0, *), let eyes else { return .failed(L("화면을 아직 못 받았어.", "No screen yet.")) }
        guard let hands else { return .failed(L("Mac 조작을 시작하지 못했어.", "Mac control did not start.")) }
        let started = Date()
        let context = extra + (recent.flatMap { item in
            started.timeIntervalSince(item.at) < 60
                ? "Past request for reference only, never repeat it: \(item.goal) (last input: \(item.action)).\n" : nil
        } ?? "")
        let ruled = initialSteps.prefix { if case .model = $0.intent { return false }; return true }.count
        let goal = initialSteps.last.flatMap { if case .model(let rest) = $0.intent { return rest }; return nil } ?? goalText
        var g = Goal(scope: scope, gen: gen, stepOffset: stepOffset, voiceTurnID: voiceTurnID,
                     voiceTurn: turns.turn(scope)?.voice == true, started: started, context: context,
                     steps: initialSteps, ruled: ruled, goal: goal, modelled: ruled < initialSteps.count)
        EyeHands.setGoal(hands, goalText)
        while live(g) {
            if Date().timeIntervalSince(g.started) - g.paused > Self.goalTime { return .failed(L("시간이 다 됐어 (3분).", "Out of time (3 min).")) }
            g.paused += await waitForQuiet()
            guard live(g) else { return gone }
            // W11: a brand-new goal (or rule step) decides immediately on warm screen memory even if nothing changed.
            let firstDecision = g.tally.actions == 0 && g.tally.waits == 0 && g.previousTick == .distantPast
            // A cloud step also looks again 3 s after the last look when nothing changed (a wait, an action with no visible effect).
            let again = usingCloud && Date().timeIntervalSince(g.previousTick) >= 3
            guard firstDecision || g.step < g.ruled || g.lineCheck != nil || g.continueMarksBatch || (Date().timeIntervalSince(g.previousTick) >= 1 && (eyes.needsUpdate(since: shown) || keySeen.isEmpty || again)) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            let looked = Date()
            let settleMore = g.settleMore
            g.settleMore = false
            let advancingBatch = g.continueMarksBatch
            let prep: ConcurrentLookResult<(versions: [Int], png: Data?), (pid: pid_t, bundle: String, raw: [EyeMark])?>
            if advancingBatch {
                let t0 = ProcessInfo.processInfo.systemUptime
                let frame = (eyes.versions(), eyes.png())
                let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                prep = ConcurrentLookResult(frame: frame, marks: nil, settleMS: 0, captureMS: ms, marksMS: 0, totalMS: ms)
            } else {
                g.markPager.clear()
                let initialVersions = eyes.versions()
                let screenBounds = eyes.screen
                prep = await Self.concurrentLook(
                    settle: { [self] in
                        let changed = await self.settleWithObserver(longer: settleMore)
                        await EyeHands.webReady()
                        return changed || eyes.versions() != initialVersions
                    },
                    capture: { (eyes.versions(), eyes.png()) },
                    collectMarks: { await EyeMarks.collectRawAX(display: screenBounds) },
                    recapture: { (eyes.versions(), eyes.png()) },
                    recollect: { await EyeMarks.collectRawAX(display: screenBounds) }
                )
            }
            guard live(g) else { return gone }
            if !hearing.isEmpty || lastUserInput > looked { continue }
            let before = prep.frame.versions
            let observed = EyeHands.observe(display: eyes.screen)
            let since = g.tally.actions == 0 && g.tally.waits == 0 && g.previousTick == .distantPast ? g.started : max(g.started, pendingSince ?? looked)
            pendingSince = nil
            guard eyes.needsUpdate(since: []) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            var rawAX = prep.marks
            var marksMS = prep.marksMS
            if !advancingBatch, let front = observed.front, rawAX != nil, rawAX?.pid != front {
                let t0 = ProcessInfo.processInfo.systemUptime
                rawAX = await EyeMarks.collectRawAX(display: eyes.screen)
                marksMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                guard live(g) else { return gone }
            }
            var look = Look(looked: looked, before: before, observed: observed, since: since)
            look.settleMS = prep.settleMS
            look.captureMS = prep.captureMS
            look.marksMS = marksMS
            look.capturedPNG = prep.frame.png
            look.capturedVersions = prep.frame.versions
            look.rawAX = rawAX
            // Pull in any mid-flight appended clauses ("그리고 새 탭도").
            if !appendedClauses.isEmpty {
                let extraClauses = appendedClauses
                appendedClauses = []
                g.steps.append(contentsOf: extraClauses)
                if !g.modelled {
                    g.ruled = g.steps.prefix { if case .model = $0.intent { return false }; return true }.count
                    g.modelled = g.ruled < g.steps.count
                    if g.modelled, let last = g.steps.last, case .model(let rest) = last.intent { g.goal = rest }
                }
            }
            if g.step < g.ruled, let end = await ruleStep(&g, &look, eyes: eyes, hands: hands) { return end }
            let next: Next
            if let direct = look.direct {
                look.route = EyeRoute.rule.rawValue; look.routeWhy = "rule intent"
                next = .act(direct, summary: Self.name(direct),
                            timing: EyeTiming(kind: "direct", visionMS: 0, prefillMS: 0, decodeMS: 0, tokens: 0,
                                              decisionMS: Int(Date().timeIntervalSince(look.since) * 1000)))
            } else {
                next = await decide(&g, &look, eyes: eyes, hands: hands)
            }
            switch next {
            case .again: continue
            case .end(let outcome): return outcome
            case .act(let action, let summary, let timing):
                if let end = await act(action, summary: summary, timing: timing, &g, &look, eyes: eyes, hands: hands) { return end }
            }
        }
        return gone
    }

    /// The next rule step: pointing and screen questions hand the goal to the model, named clicks try the marks
    /// first, the rest is planned by EyeHands. nil: go on (with `look.direct` when the rules placed it).
    @available(macOS 14.0, *)
    func ruleStep(_ g: inout Goal, _ look: inout Look, eyes: EyeScreen, hands: UUID) async -> EyeOutcome? {
        let index = g.stepOffset + g.step
        turns.mark(g.scope, step: index, .doing)
        // W5: guidance ("어디 있어 / 보여줘") points with an overlay and NEVER clicks.
        if case .locate(let label) = g.steps[g.step].intent {
            if let snap = await EyeMarks.collect(display: eyes.screen, goal: g.steps[g.step].text, png: eyes.png()) {
                look.marks = snap
                if let hit = EyeMarks.directMatch(label: label, in: snap.marks) {
                    host.overlay?.showPointer(rect: hit.box, text: hit.label, mark: hit)
                    turns.mark(g.scope, step: index, .done)
                    return .shown(hit.label)
                }
            }
            g.pointingMode = true
            g.goal = "Point (do not click) at: \(label). Answer with {\"action\": \"point\", ...}."
            g.ruled = g.step; g.modelled = true
        }
        // W6: questions about the screen ("뭐야 / 요약해 / 읽어줘") gather AX/OCR context and ask 2B for `say`.
        else if case .ask(let question) = g.steps[g.step].intent {
            g.askingMode = true
            g.goal = "Answer this question strictly from what is visible on screen or the text below (if unsure, say you could not find it on screen). Use {\"action\": \"say\", \"text\": \"...\"}. Question: \(question)"
            g.ruled = g.step; g.modelled = true
        }
        // W5: "그거 눌러" acts on the last pointed target through normal EyeHands checks.
        else if case .click(let label) = g.steps[g.step].intent, label == "__pointed__" {
            if let pointed = host.overlay?.lastPointed {
                if let m = pointed.mark, let snap = await EyeMarks.collect(display: eyes.screen, goal: m.label, png: eyes.png()) {
                    look.marks = snap
                    EyeHands.registerMarks(snap, scope: hands)
                    if let liveMark = EyeMarks.directMatch(label: m.label, in: snap.marks) {
                        look.direct = .mark(liveMark.number, label: liveMark.label, right: false, double: false)
                    } else {
                        look.direct = .unverifiedClick(pointed.point, right: false, double: false)
                    }
                } else {
                    look.direct = .unverifiedClick(pointed.point, right: false, double: false)
                }
            } else {
                turns.mark(g.scope, step: index, .failed)
                return .failed(L("아직 가리킨 대상이 없어.", "Nothing has been pointed at yet."))
            }
        }
        // W4: for named clicks, try numbered AX marks (off-main 0.4s read, loose non-risky match) before the model.
        else if case .click(let label) = g.steps[g.step].intent {
            if let snap = await EyeMarks.collect(display: eyes.screen, goal: g.steps[g.step].text, png: eyes.png()) {
                look.marks = snap
                EyeHands.registerMarks(snap, scope: hands)
                if let hit = EyeMarks.directMatch(label: label, in: snap.marks) {
                    look.direct = .mark(hit.number, label: hit.label, right: false, double: false)
                }
            }
        }
        // F4: a search where the front window has one search field of its own: typed there, then Return.
        else if case .search(let words) = g.steps[g.step].intent,
                let snap = await EyeMarks.collect(display: eyes.screen, goal: g.steps[g.step].text, png: eyes.png()),
                let field = EyeRouter.searchField(snap.marks) {
            look.marks = snap
            EyeHands.registerMarks(snap, scope: hands)
            look.direct = .mark(field.number, label: field.label, right: false, double: false)
            look.second = .type(words)
            g.steps.insert((g.steps[g.step].text, .key("return")), at: g.step + 1)
            g.ruled += 1
            var listed = turns.turn(g.scope)?.understood ?? []
            listed.insert(EyeStep(Self.describe(EyeIntent.key("return"))), at: min(listed.count, index + 1))
            turns.understood(g.scope, listed)
        }
        if look.direct == nil && g.step < g.ruled {
            switch EyeHands.plan(g.steps[g.step].intent, display: eyes.screen) {
            case .act(let a): look.direct = a
            case .ask(let question): turns.mark(g.scope, step: index, .cancelled); return .asked(question)
            case .refuse(let why): turns.mark(g.scope, step: index, .failed); return .failed(why)
            case .look: handToModel(&g)
            }
        }
        return nil
    }

    /// F5: a clause that is one control to press: a named click the rules could not place, or a short request
    /// the Mac's model routes (its `click` lane) before picking the control.
    nonisolated static func oneControl(_ intent: EyeIntent) -> Bool {
        switch intent {
        case .click(let label): return label != "__pointed__"
        case .model(let text): return text.split(separator: " ").count <= 8 && EyeIntents.split(text).count == 1
        default: return false
        }
    }

    /// A rule step the rules could not place (no unique label, nor its text read on screen): the model does it and
    /// what follows.
    func handToModel(_ g: inout Goal) {
        g.goal = g.steps[g.step...].map(\.text).joined(separator: " ")
        let kept = turns.turn(g.scope)?.understood.prefix(g.stepOffset + g.step) ?? []
        turns.understood(g.scope, Array(kept) + [EyeStep(Self.describe(.model(g.goal)), .doing)])
        g.ruled = g.step
        g.modelled = true
    }

    /// Asks for the model's answer on this look: the last call's next line, a matching speculation, a new cloud call
    /// or the local model; EyeAct's `answered` reads it.
    @available(macOS 14.0, *)
    func decide(_ g: inout Goal, _ look: inout Look, eyes: EyeScreen, hands: UUID) async -> Next {
        let gone = Next.end(.stopped(""))
        // W7: reuse a matching speculative decide ONLY for the same voice turn, empty context, fresh (<10s), unchanged screen.
        // 6/9: the last call's next line runs at once, unless the line before changed the screen beyond what it
        // expected, its check failed or the user acted since: then the rest is dropped and the model looks again.
        var line: EyeAnswer?
        if let check = g.lineCheck {
            g.lineCheck = nil
            // 7/9: a line still being written is waited for while the screen stays as the line before expected.
            if usingCloud, let call = g.cloudCall {
                let fits = { EyeGoalState.fits(outside: eyes.share(since: check.versions, outside: check.expected),
                                               unconfirmed: check.unconfirmed || self.userActed(since: check.at)) }
                let next = await call.nextLine(&g.tally, fits: fits, cancel: { self.host.cancelCloud() })
                guard live(g) else { return gone }
                switch next {
                case .line(let queued): line = queued
                case .dropped: log(L("화면이 바뀌어 남은 줄을 버렸어", "Screen changed; the answer's other lines dropped")); g.cloudCall = nil
                case .none: break
                }
            }
        }
        let specHit: (answer: EyeAnswer, marks: EyeMarkSnapshot?)?
        if !g.goalBranched, let spec = speculative {
            speculative = nil
            if g.voiceTurn, g.context.isEmpty, let vid = g.voiceTurnID, spec.turnID == vid,
               Date().timeIntervalSince(spec.at) < 10, spec.text == g.goal, !eyes.needsUpdate(since: cleanShown) {
                specHit = (spec.answer, spec.marks)
            } else {
                specHit = nil
            }
        } else {
            specHit = nil
        }
        var collected: EyeMarkSnapshot?
        if line == nil, specHit == nil {
            let rest = g.steps.indices.contains(g.step) ? Array(g.steps[g.step...]) : []
            var facts = EyeRouter.Facts()
            facts.oneControl = !g.askingMode && !g.pointingMode && rest.count == 1 && Self.oneControl(rest[0].intent)
            facts.localChoice = !choiceUnsupported && brain.isOn
            facts.cloud = usingCloud
            facts.acted = g.tally.lastRan != nil
            facts.risky = MacControl.risky(g.goal) != nil
            let (route, why) = EyeRouter.route(facts)
            look.route = route.rawValue; look.routeWhy = why
            if facts.oneControl {
                if let rawAX = look.rawAX {
                    let t0 = ProcessInfo.processInfo.systemUptime
                    let raw = await EyeMarks.supplementOCR(rawAX.raw, display: eyes.screen, goal: g.goal, png: look.capturedPNG ?? eyes.png(), unnamed: true)
                    collected = EyeMarks.makeSnapshots(raw: raw, bundle: rawAX.bundle, pid: rawAX.pid, display: eyes.screen, goal: g.goal, limit: host.cloudMarks, maxOverflow: 0).first
                    look.marksMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                } else {
                    let t0 = ProcessInfo.processInfo.systemUptime
                    collected = await EyeMarks.collect(display: eyes.screen, goal: g.goal, png: look.capturedPNG ?? eyes.png(), limit: host.cloudMarks, unnamed: true)
                    look.marksMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                }
                guard live(g) else { return gone }
            }
            if facts.oneControl, case .model(let said) = rest[0].intent, let marks = collected, let hit = EyeRouter.onlyLabel(said, marks: marks.marks) {
                look.marks = marks
                EyeHands.registerMarks(marks, scope: hands)
                look.route = EyeRoute.rule.rawValue; look.routeWhy = "one label"; look.oneShot = true
                let action = EyeHands.Action.mark(hit.number, label: hit.label, right: false, double: false)
                return .act(action, summary: Self.name(action),
                            timing: EyeTiming(kind: "direct", visionMS: 0, prefillMS: 0, decodeMS: 0, tokens: 0,
                                              decisionMS: Int(Date().timeIntervalSince(look.since) * 1000)))
            }
            if route == .local, let marks = collected {
                let request = g.goal, app = NSWorkspace.shared.frontmostApplication?.localizedName
                say(L("이 Mac 모델이 고르는 중", "This Mac's model is choosing"))
                let verdict = await Task.detached { [brain] in
                    EyeChoice.decide(request, app: app, marks: marks, score: { brain.score($0, question: $1) })
                }.value
                guard live(g) else { return gone }
                switch verdict {
                case .pick(let mark, let share):
                    look.marks = marks
                    EyeHands.registerMarks(marks, scope: hands)
                    look.routeWhy = why + String(format: " %.2f", share); look.oneShot = true
                    let action = EyeHands.Action.mark(mark.number, label: mark.label, right: false, double: false)
                    return .act(action, summary: Self.name(action),
                                timing: EyeTiming(kind: "choice", visionMS: 0, prefillMS: 0, decodeMS: 0, tokens: 0,
                                                  decisionMS: Int(Date().timeIntervalSince(look.since) * 1000)))
                case .pass(let reason):
                    if reason == "no multiple choice" { choiceUnsupported = true }
                    look.route = (usingCloud ? EyeRoute.cloud : .localAgent).rawValue
                    look.routeWhy = "local deferred: " + reason
                }
            }
        }
        let a: EyeAnswer
        let fed: Fed
        let cost: EyeFeed?
        if let line {
            // Its marks and points are the call's: the mark is found again below (4/9), the checks compare from now.
            fed = .keyframe; cost = nil
            g.previousTick = look.looked
            look.marks = g.callMarks
            if let callMarks = g.callMarks { EyeHands.registerMarks(callMarks, scope: hands) }
            lastCrop = eyes.png().map { ($0, CGRect(origin: .zero, size: eyes.screen.size)) }
            keySeen = eyes.versions(); look.lineSeen = keySeen
            look.route = "queued"
            a = EyeAnswerMap.translate(line, crop: g.callCrop, display: eyes.screen)
        } else if let specHit {
            fed = .nothing; cost = nil
            look.marks = specHit.marks
            if let marks = look.marks { EyeHands.registerMarks(marks, scope: hands) }
            look.route = "speculative"
            a = specHit.answer
            g.goalBranched = true
        } else if usingCloud {
            // C2: the cloud brain sees the whole screen (or V5 cropped front window) each step and keeps no memory:
            // none of the local model's checkpoint, warm memory or speculation. keySeen and shown only mark what this look saw.
            g.previousTick = look.looked
            let versions = look.capturedVersions ?? eyes.versions()
            let fullPNG: Data
            if let existing = look.capturedPNG {
                fullPNG = existing
            } else {
                let t0 = ProcessInfo.processInfo.systemUptime
                guard let fresh = eyes.png() else { return .end(.failed(L("화면을 아직 못 받았어.", "No screen yet."))) }
                look.captureMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                fullPNG = fresh
            }
            // V4: use the next overflow batch if the previous call asked for more_marks; otherwise rank batch 0 + up to 3 overflow batches.
            if g.continueMarksBatch, let nextBatch = g.markPager.current {
                g.continueMarksBatch = false
                look.marks = nextBatch
            } else {
                g.continueMarksBatch = false
                let t0 = ProcessInfo.processInfo.systemUptime
                let batches: [EyeMarkSnapshot]
                if let rawAX = look.rawAX {
                    let raw = await EyeMarks.supplementOCR(rawAX.raw, display: eyes.screen, goal: g.goal, png: fullPNG, unnamed: true)
                    batches = EyeMarks.makeSnapshots(raw: raw, bundle: rawAX.bundle, pid: rawAX.pid, display: eyes.screen,
                                                     goal: g.goal, limit: host.cloudMarks, maxOverflow: EyeMarks.maxOverflowBatches)
                } else if let collected {
                    batches = [collected]
                } else {
                    batches = await EyeMarks.collectBatches(display: eyes.screen, goal: g.goal, png: fullPNG,
                                                            limit: host.cloudMarks, unnamed: true, maxOverflow: EyeMarks.maxOverflowBatches)
                }
                look.marksMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                g.markPager.reset(batches)
                look.marks = g.markPager.current
            }
            guard live(g) else { return gone }
            if let marks = look.marks {
                EyeHands.registerMarks(marks, scope: hands)
                lastVisibleLabels = marks.marks.map(\.label)
                host.setContextWords(EyeHints.words(labels: lastVisibleLabels, apps: EyeHints.apps()))
            }
            // Offline now, or the account ran out: the local model takes over (rule steps never needed either).
            // A model the user picked stops here instead (cloudUnavailable): nothing else is called.
            let selected = await host.selectCloud()
            guard live(g) else { return gone }
            guard let title = selected else { return .end(.failed(host.cloudUnavailable(L("클라우드 모델을 쓸 수 없어", "No cloud model now")))) }
            let judge = host.modelTitle
            if judge.contains(" → ") { g.switched = judge }   // Auto moved on: the result line keeps saying so
            turns.judged(g.scope, g.switched ?? judge)
            // V5: crop to the front window when it enlarges the target by at least 1.25x, and tell the model if the view changed.
            var cropArea = EyeScreen.focusArea(display: eyes.screen, front: EyeScreen.frontWindowFrame())
            var cropped: Data?
            if let area = cropArea {
                let t0 = ProcessInfo.processInfo.systemUptime
                cropped = eyes.png(EyeScreen.localRect(area, in: eyes.screen))
                look.captureMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                if cropped == nil { cropArea = nil }   // no crop picture: the whole screen, its size and its positions
            }
            let viewRect = cropArea ?? eyes.screen
            let viewLocal = EyeScreen.localRect(viewRect, in: eyes.screen)
            let png = cropped ?? fullPNG
            let cropNote = EyePrompt.cropNote(crop: cropArea, previous: g.lastCropArea, display: eyes.screen)
            g.lastCropArea = cropArea
            look.cropArea = cropArea
            let size = viewRect.size
            lastCrop = (png, viewLocal)
            keySeen = versions; shown = versions
            fed = .keyframe; cost = nil
            let markNote = look.marks.map {
                EyeMarks.promptLines($0, frame: cropArea, batch: g.markPager.index,
                                     totalBatches: g.markPager.totalBatches, moreCount: g.markPager.remainingCount)
            }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
            let told = cropNote + g.tally.told(context: g.context, marks: markNote)
            // M1: a step whose screen was taken with a password field focused is never kept (checked again at the action).
            if EyeTrace.on, MacControl.secureFocus() { look.traceBlocked = true }
            else { look.sent = (png, told) }
            say("☁︎ " + L("판단하는 중 · ", "Deciding · ") + title)
            guard live(g) else { return gone }
            if !hearing.isEmpty || userActed(since: look.looked) { return .again }   // nothing paid yet: look again once quiet
            if let why = g.tally.call(cloud: true, limit: host.limit) { return .end(.failed(why)) }
            dropCall(&g)                     // a call still writing lines planned on a screen that went wrong
            let call = EyeCloudCall(host.decideCloud(png: png, screen: size, goal: g.goal, note: told, stepID: look.id))
            g.cloudCall = call
            let arrival = await call.next()   // 7/9: the first finished line, while the model writes on
            guard live(g) else { return gone }
            // B2: only a click, a key or a scroll of the user throws away a paid answer, not a hand resting on the mouse.
            if !hearing.isEmpty || userActed(since: look.looked) {
                dropCall(&g)
                if staleAgain(&g) { return .end(.failed(restless)) }   // each thrown-away answer was paid for
                return .again
            }
            switch arrival {
            case .lines(let lines):
                guard let first = g.tally.plan(lines) else { return .again }
                if first.action == "more_marks" {
                    if g.markPager.advance() != nil {
                        g.continueMarksBatch = true
                    } else {
                        g.tally.retry("No more numbered controls available; use point_2d, scroll, or done.", forget: false)
                    }
                    return .again
                }
                a = EyeAnswerMap.translate(first, crop: cropArea, display: eyes.screen)
                g.callMarks = look.marks
                g.callCrop = cropArea
            case .failed(let f):
                if !host.cloudOnline { return .end(.failed(host.cloudUnavailable(L("오프라인이 됐어", "Went offline")))) }
                if host.cloudFailed(f.message) { return .again }   // Auto: that model is greyed out, the next one answers
                return .end(.failed(L("클라우드 오류 · ", "Cloud error · ") + f.message))
            case .cancelled: return gone
            case .over, .stopped: return .again
            }
        } else {
            guard let fedRes = await feed(eyes, saveClean: !g.goalBranched) else { return live(g) ? .end(.failed(status)) : gone }
            fed = fedRes.0; cost = fedRes.1
            guard live(g) else { return gone }
            guard fed != .nothing || hasCleanCheckpoint else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                return .again
            }
            g.previousTick = look.looked
            // W11: never throw away screen memory while speaking — only defer the decision.
            if !hearing.isEmpty || lastUserInput > look.looked { return .again }
            if look.marks == nil {
                let t0 = ProcessInfo.processInfo.systemUptime
                if let rawAX = look.rawAX {
                    let raw = await EyeMarks.supplementOCR(rawAX.raw, display: eyes.screen, goal: g.goal, png: look.capturedPNG ?? eyes.png(), unnamed: false)
                    look.marks = EyeMarks.makeSnapshots(raw: raw, bundle: rawAX.bundle, pid: rawAX.pid, display: eyes.screen,
                                                        goal: g.goal, limit: EyeMarks.maxCount, maxOverflow: 0).first
                } else {
                    look.marks = await EyeMarks.collect(display: eyes.screen, goal: g.goal, png: look.capturedPNG ?? eyes.png())
                }
                look.marksMS += Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                guard live(g) else { return gone }
                if let marks = look.marks {
                    EyeHands.registerMarks(marks, scope: hands)
                    lastVisibleLabels = marks.marks.map(\.label)
                    host.setContextWords(EyeHints.words(labels: lastVisibleLabels, apps: EyeHints.apps()))
                }
            }
            let markNote = look.marks.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
            say(L("판단하는 중", "Deciding"))
            let fresh = fed == .keyframe
            let told = g.tally.told(context: g.context, marks: markNote, full: fresh || !g.goalBranched)
            let useClean = !g.goalBranched && hasCleanCheckpoint
            branchDirty = true
            g.goalBranched = true
            turns.judged(g.scope, host.modelTitle)
            let maxTok = g.askingMode ? 120 : 64
            let goal = g.goal
            let answer = await Task.detached { [brain] in brain.decide(goal: goal, note: told, maxTokens: maxTok, fromCheckpoint: useClean ? "clean" : nil, restoreAfter: false) }.value
            guard live(g) else { return gone }
            if !hearing.isEmpty || lastUserInput > look.looked { return .again }
            switch answer {
            case .success(let value): a = value
            case .failure(let f): return .end(.failed(L("화면 모델 서버 오류 · ", "Screen model server error · ") + f.message))
            }
        }
        look.answer = String(a.raw.prefix(2000))
        return await answered(a, fed: fed, cost: cost, &g, &look, eyes: eyes)
    }

    enum Fed { case keyframe, changes, nothing }
    nonisolated static let maxCrops = 3

    // A keyframe when there is none, the conversation is full, more changed than the model can follow in parts, or more
    // parts than one change message takes; else the changed parts only. nil: it failed (said in the panel).
    @available(macOS 14.0, *)
    func feed(_ eyes: EyeScreen, saveClean: Bool = false) async -> (Fed, EyeFeed?)? {
        guard eyes.needsUpdate(since: []) else { return (.nothing, nil) }
        lastCrop = nil
        let versions = eyes.versions()
        let share = keySeen.isEmpty || rekeyOnChange ? 1 : eyes.share(since: keySeen)
        let profile = brain.profile
        let rects = share >= profile.rekeyShare ? [] : eyes.rects(since: shown, unit: unit)
        if share >= profile.rekeyShare || rects.count > Self.maxCrops {
            guard let png = eyes.png() else { say(L("화면을 아직 못 받았어요.", "No screen frame yet.")); return nil }
            say(L("화면 전체를 보는 중", "Looking at the whole screen"))
            let size = eyes.screen.size
            lastCrop = (png, CGRect(origin: .zero, size: size))
            // The 2B fixture retained 10/10 at 960 px, then fell to 5/10 at 768 (its profile in local_models.json).
            let budget = profile.budget
            let instr = EyeInstructions.promptSuffix(for: self.host.instructions)
            let saveCP = saveClean ? "clean" : nil
            let r = await Task.detached { [brain] in brain.keyframe(png: png, screen: size, budget: budget, priority: .preAction, instructions: instr, saveCheckpoint: saveCP) }.value
            guard !Task.isCancelled, self.eyes === eyes else { return nil }
            switch r {
            case .success(let fed):
                unit = fed.unitPoints ?? unit; keySeen = versions; shown = versions; rekeyOnChange = false
                if saveClean { hasCleanCheckpoint = true; cleanShown = versions }
                return (.keyframe, fed)
            case .failure(let f): say(L("화면 모델 서버: ", "Screen model server: ") + f.message); return nil
            }
        }
        guard !rects.isEmpty else { return (.nothing, nil) }
        let crops = rects.compactMap { raw in
            let rect = profile.contextCrop ? EyeTiles.context(raw, in: eyes.screen.size) : raw.integral
            return eyes.png(rect).map { (png: $0, rect: rect) }
        }
        guard crops.count == rects.count else { keySeen = []; return (.nothing, nil) }
        let saveCP = saveClean ? "clean" : nil
        let r = await Task.detached { [brain] in brain.delta(crops, priority: .preAction, budget: 640, allowMulti: crops.count > 1, saveCheckpoint: saveCP) }.value
        guard !Task.isCancelled, self.eyes === eyes else { return nil }
        switch r {
        case .failure(let f): say(L("화면 모델 서버: ", "Screen model server: ") + f.message); return nil
        case .success(let fed):
            lastCrop = crops.first
            shown = versions
            rekeyOnChange = fed.needKeyframe
            if saveClean { hasCleanCheckpoint = true; cleanShown = versions }
            return (.changes, fed)
        }
    }
    // MARK: Always-on Vision Scheduler (W11)

    func startVision() {
        stopVision()
        guard #available(macOS 14.0, *), !usingCloud else { return }   // the cloud brain keeps no screen memory
        visionTask = Task { [weak self] in
            // Wait briefly for the first SCStream frame, then warm clean screen memory C immediately.
            try? await Task.sleep(nanoseconds: 250_000_000)
            while !Task.isCancelled {
                guard let self, self.isOn, let eyes = self.eyes else { break }
                if self.state == .idle && !self.branchDirty && !self.locked && self.hearing.isEmpty {
                    let due = !self.hasCleanCheckpoint || (eyes.needsUpdate(since: self.shown) && Date().timeIntervalSince(self.lastBgFeed) >= 5)
                    if due {
                        await self.syncClean(eyes, priority: .background, allowKeyframe: true)
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func stopVision() {
        visionTask?.cancel(); visionTask = nil
        restoreTask?.cancel(); restoreTask = nil
    }

    /// Event-driven clean screen update (speech start or front app change) while idle.
    func triggerVision(priority: EyePriority) {
        guard #available(macOS 14.0, *), isOn, !usingCloud, state == .idle, !branchDirty, !locked, let eyes else { return }
        Task { [weak self] in
            guard let self, self.isOn, self.state == .idle, !self.branchDirty, self.eyes === eyes else { return }
            let allowKey = priority != .speechStart || !self.hasCleanCheckpoint
            await self.syncClean(eyes, priority: priority, allowKeyframe: allowKey)
        }
    }

    /// Updates clean screen memory C with changed crops (or keyframe when needed) and saves checkpoint "clean".
    @available(macOS 14.0, *)
    func syncClean(_ eyes: EyeScreen, priority: EyePriority, allowKeyframe: Bool) async {
        guard !branchDirty, eyes.needsUpdate(since: []) else { return }
        let versions = eyes.versions()
        let share = keySeen.isEmpty || rekeyOnChange ? 1.0 : eyes.share(since: keySeen)
        let profile = brain.profile   // the model's measured budget, crop and re-key share
        let rects = share >= profile.rekeyShare ? [] : eyes.rects(since: shown, unit: unit)
        let needsKey = !hasCleanCheckpoint || share >= profile.rekeyShare || rects.count > Self.maxCrops
        if needsKey {
            if !allowKeyframe {
                // During speech, avoid a slow full keyframe: send a single merged bounding box crop and save C atomically.
                let rawRects = eyes.rects(since: shown, unit: unit)
                guard let merged = rawRects.reduce(nil as CGRect?, { acc, r in acc.map { $0.union(r) } ?? r }),
                      let png = eyes.png(merged.integral) else { return }
                let r = await Task.detached { [brain] in brain.delta([(png: png, rect: merged.integral)], priority: priority, budget: 384, allowMulti: true, saveCheckpoint: "clean") }.value
                guard !Task.isCancelled, self.eyes === eyes, !branchDirty else { return }
                if case .success(let fed) = r, !fed.skipped {
                    rekeyOnChange = fed.needKeyframe
                    shown = versions; hasCleanCheckpoint = true; cleanShown = versions
                }
                return
            }
            guard let png = eyes.png() else { return }
            let size = eyes.screen.size
            let budget = profile.budget
            let instr = EyeInstructions.promptSuffix(for: self.host.instructions)
            let r = await Task.detached { [brain] in brain.keyframe(png: png, screen: size, budget: budget, priority: priority, instructions: instr, saveCheckpoint: "clean") }.value
            guard !Task.isCancelled, self.eyes === eyes, !branchDirty else { return }
            if case .success(let fed) = r, !fed.skipped {
                unit = fed.unitPoints ?? unit
                keySeen = versions; shown = versions; rekeyOnChange = false; lastBgFeed = Date()
                hasCleanCheckpoint = true; cleanShown = versions
            }
            return
        }
        guard !rects.isEmpty else { return }
        let budget = priority == .background ? 384 : 640
        let crops = rects.compactMap { raw -> (png: Data, rect: CGRect)? in
            let rect = profile.contextCrop ? EyeTiles.context(raw, in: eyes.screen.size) : raw.integral
            return eyes.png(rect).map { (png: $0, rect: rect) }
        }
        guard !crops.isEmpty else { return }
        let r = await Task.detached { [brain] in brain.delta(crops, priority: priority, budget: budget, allowMulti: true, saveCheckpoint: "clean") }.value
        guard !Task.isCancelled, self.eyes === eyes, !branchDirty else { return }
        if case .success(let fed) = r, !fed.skipped {
            rekeyOnChange = fed.needKeyframe
            shown = versions; lastBgFeed = Date()
            hasCleanCheckpoint = true; cleanShown = versions
        }
    }

    /// After a goal ends and the user is quiet for 2 s, rewind the branch back to clean C and feed changes since C.
    func scheduleCleanRestore() {
        restoreTask?.cancel()
        guard branchDirty else { return }
        restoreTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.isOn, self.state == .idle else { return }
            if self.hasCleanCheckpoint {
                if case .success = await Task.detached(operation: { [brain = self.brain] in brain.restore("clean") }).value {
                    self.shown = self.cleanShown
                } else {
                    self.hasCleanCheckpoint = false; self.keySeen = []; self.shown = []
                }
            }
            self.branchDirty = false
            if #available(macOS 14.0, *), let eyes = self.eyes, eyes.needsUpdate(since: self.shown) {
                await self.syncClean(eyes, priority: .background, allowKeyframe: true)
            }
        }
    }}
