import AppKit
import AILocalization

// What a look does with its answer (split out of EyeRun.swift, P2): EyeGoalState turns the model's answer into an
// action or an end, a named click is checked against the screen, and the action runs through EyeHands' checks and
// card, is looked at once more (verifyStep) and told back to the model; a refusal goes to EyeRecovery.
extension EyeRun {
    /// The model's answer on this look: an action to run, or the goal's end, or look again.
    @available(macOS 14.0, *)
    func answered(_ a: EyeAnswer, fed: Fed, cost: EyeFeed?, _ g: inout Goal, _ look: inout Look, eyes: EyeScreen) async -> Next {
        let gone = Next.end(.stopped(""))
        let fresh = fed == .keyframe
        var verified: CGPoint?
        let label = EyeHands.clickLabel(g.goal)
        if label != nil, a.action == "click", let crop = lastCrop {
            verified = await EyeHands.namedPoint(g.goal, png: crop.png, rect: crop.rect)
            guard live(g) else { return gone }
        }
        lastCrop = nil
        let decision = Int(Date().timeIntervalSince(look.since) * 1000)
        let timing = look.timing(EyeTiming(kind: usingCloud ? "cloud" : fresh ? "keyframe" : fed == .changes ? "delta" : "warm",
                               visionMS: cost?.visionMS ?? 0,
                               prefillMS: (cost?.prefillMS ?? 0) + a.prefillMS, decodeMS: a.decodeMS,
                               tokens: cost?.tokens ?? 0, decisionMS: decision))
        rekeyOnChange = a.needKeyframe
        let next = g.tally.next(a, screen: eyes.screen, marks: look.marks, asking: g.askingMode, pointing: g.pointingMode,
                                cloud: usingCloud, limit: host.limit)
        let proposed: EyeHands.Action
        switch next {
        case .act(let first, let then): proposed = first; look.second = then
        case .point(let rect, let caption, let mark, let shown):
            timing.write()
            host.overlay?.showPointer(rect: rect, text: caption, mark: mark)
            return .end(.shown(shown))
        case .say(let text):
            timing.write()
            host.overlay?.showBubble(text: text, on: eyes.screen)
            if g.voiceTurn && host.speakAnswers { host.speakAnswer(text) }
            return .end(.answered(text))
        case .done(let text):
            timing.write()
            // 9/9: a cloud done after an action is looked at once more on the settled screen (twice a goal).
            switch g.tally.doneCheck(cloud: usingCloud, asking: g.askingMode, pointing: g.pointingMode, limit: host.limit) {
            case .believe: break
            case .unverified: return .end(.unverified(L("완료 근거를 확인할 수 없어.", "Could not confirm the result.")))
            case .check:
                dropCall(&g)                 // the done's call may still be writing: stop it before the check's
                await settle(longer: true)
                guard live(g) else { return gone }
                if let why = host.verifyBlocked() { return .end(.unverified(why)) }
                say("☁︎ " + L("끝났는지 확인하는 중", "Checking it is done"))
                var found: Result<EyeReached, EyeFailure>?
                if let png = eyes.png() { found = await host.verifyCloud(png: png, screen: eyes.screen.size, goal: g.goal, done: text) }
                guard live(g) else { return gone }
                switch g.tally.verdict(found) {
                case .confirmed: break
                case .retry: log(g.tally.note); keySeen = []; return .again
                case .unknown: return .end(.unverified(L("화면이나 확인 응답을 받지 못했어.", "No screen or valid verification reply.")))
                }
            }
            return .end(.done(text))
        case .ask(let question): timing.write(); return .end(.asked(question))
        case .stop(let why): timing.write(); return .end(.failed(why))
        case .cannot(let raw, let why):
            timing.write()
            switch g.recovery.next(.cannot(why), step: raw, before: g.tally.lastRan, isDirect: false, cloud: usingCloud) {
            case .retry(let note): g.tally.retry(note, forget: false); keySeen = []; return .again
            case .stop(let end): return .end(.failed(end == EyeRecovery.restless ? end : why))
            }
        case .wait(let invalid):
            timing.write()
            say(L("기다림", "Waiting") + (invalid ? L(" (해석 실패)", " (invalid answer)") : ""))
            if !fresh { keySeen = [] }
            return .again
        }
        let global = verified.map { CGPoint(x: eyes.screen.minX + $0.x, y: eyes.screen.minY + $0.y) }
        if case .mark = proposed {
            return .act(proposed, summary: Self.name(proposed), timing: timing)
        } else if let global, let label, EyeHands.matchesLabel(label, at: global) {
            let action = EyeHands.Action.click(global, right: false, double: false)
            return .act(action, summary: Self.name(action), timing: timing)
        } else if !fresh, a.point != nil {
            // A small model can repeat coordinates from a different picture. Reacquire the full view.
            timing.write()
            keySeen = []
            pendingSince = look.since
            return .again
        } else if label != nil {
            timing.write()
            return .end(.failed(L("눌러야 할 대상을 확인하지 못했어.", "Could not verify the requested control.")))
        } else {
            return .act(proposed, summary: a.raw, timing: timing)
        }
    }

    /// Runs one action: the cloud's mark found again, EyeHands' checks and card, the action, its check, a bundle's
    /// second half, and what the model hears. nil: look again.
    @available(macOS 14.0, *)
    func act(_ chosen: EyeHands.Action, summary said: String, timing first: EyeTiming, _ g: inout Goal, _ look: inout Look,
             eyes: EyeScreen, hands: UUID) async -> EyeOutcome? {
        let gone = EyeOutcome.stopped("")
        var action = chosen
        var summary = said
        var timing = look.timing(first)
        let direct = look.direct
        if let prior = g.prior {
            g.prior = nil
            // H12: typing or Return after a click only when the focus went to the field the click aimed at. The
            // call's other lines are dropped; the model hears it was not done and looks again, a rule step ends.
            if EyeFocus.needsField(after: prior.action, next: action),
               !EyeFocus.accepts(prior.action, seen: prior.seen, marks: prior.marks) {
                dropCall(&g)
                g.tally.drop()
                let why = L("입력할 칸에 포커스가 없어요.", "The focus is not on the field the click aimed at.")
                if usingCloud, direct == nil,
                   case .retry(let note) = g.recovery.next(.guarded(why), step: EyeRecovery.describe(action), before: g.tally.lastRan,
                                                           isDirect: false, cloud: true) {
                    g.tally.retry(note, forget: true); keySeen = []; return nil
                }
                return g.step > 0 || g.tally.lastRan != nil ? .partial(why) : .unverified(why)
            }
        }
        // 4/9: a cloud answer comes seconds after the look. The marks are read again just before acting and the chosen
        // one found by its label and role; its new number and box, and the screen from now, are what the checks compare.
        var looks: [Int]?
        if usingCloud, direct == nil, !look.oneShot,
           case .mark(let n, _, let right, let double) = action, let seenMarks = look.marks, let old = seenMarks.mark(n) {
            let now = eyes.versions()
            // V4: the model may have picked from a later batch (more_marks): look in that batch first, then the others.
            let batches = await EyeMarks.collectBatches(display: eyes.screen, goal: g.goal, png: eyes.png(), limit: host.cloudMarks,
                                                        unnamed: true, maxOverflow: EyeMarks.maxOverflowBatches)
            guard live(g) else { return gone }
            let order = batches.indices.sorted { ($0 == g.markPager.index ? 0 : 1, $0) < ($1 == g.markPager.index ? 0 : 1, $1) }
            let found = order.lazy.compactMap { i in EyeMarks.relocate(old, in: batches[i]).map { (batches[i], $0) } }.first
            guard let (latest, hit) = found, latest.appPID == seenMarks.appPID else {
                timing.write()
                // No Accessibility access reads no marks either: that ends the goal, as in guardAction (3/9).
                let why = Self.unsafeStale(action, EyeRecovery.targetChanged) ?? EyeRecovery.targetGone
                switch g.recovery.next(.guarded(why), step: EyeRecovery.describe(action), before: g.tally.lastRan, isDirect: false, cloud: true) {
                case .retry(let note): g.tally.retry(note, forget: true); keySeen = []; return nil
                case .stop(let end): return .failed(end)
                }
            }
            look.marks = latest
            EyeHands.registerMarks(latest, scope: hands)
            action = .mark(hit.number, label: hit.label, right: right, double: double)
            summary = Self.name(action)
            look.observed = EyeHands.observe(display: eyes.screen)
            looks = now
        }
        var traceResult = "blocked"
        defer {
            timing.write()
            var mark: Int?
            if case .mark(let n, _, _, _) = action { mark = n }
            if !look.traceBlocked { EyeTrace.record(EyeTrace(id: look.id, goal: String(g.goal.prefix(200)), route: timing.route,
                                     action: String(Self.name(action).prefix { $0 != " " }), result: traceResult,
                                     why: look.routeWhy, mark: mark, display: eyes.screen, marks: EyeTrace.marks(look.marks),
                                     note: look.sent.map { String($0.note.prefix(8000)) }, answer: look.answer,
                                     prompt: EyeTrace.takePrompt(look.id), elapsedMS: Int(Date().timeIntervalSince(look.looked) * 1000)),
                            png: look.sent?.png, snapshot: look.marks, front: look.observed.front) }
        }
        let scope = g.scope, started = g.started, paused = g.paused, looked = look.looked
        let ms = " · \(timing.decisionMS) ms"
        let name = Self.name(action)
        if let why = g.tally.begin(action, cloud: usingCloud, limit: host.limit) {
            guard why == EyeRecovery.repeating else { return .failed(why) }
            // The same input again: not done twice; the model hears it was done (once, then the goal ends).
            switch g.recovery.next(.repeated, step: EyeRecovery.describe(action), before: g.tally.lastRan, isDirect: direct != nil, cloud: usingCloud) {
            case .retry(let note): g.tally.retry(note, forget: false); keySeen = []; return nil
            case .stop(let end): return .failed(end)
            }
        }
        // A rule step is already on the second line; the model's actions add theirs.
        let index = direct != nil ? (g.stepOffset + g.step) : (turns.turn(scope)?.understood.count ?? 0)
        if direct == nil { turns.add(scope, EyeStep(Self.describe(action), .doing)) }
        say(Self.describe(action))
        let points: [CGPoint]
        switch action {
        case .drag(let p, let q): points = [p, q]
        case .click(let p, _, _), .unverifiedClick(let p, _, _), .scroll(let p, _): points = [p]
        case .mark(let n, _, _, _):
            if let box = look.marks?.mark(n)?.box { points = [CGPoint(x: box.midX, y: box.midY)] } else { points = [] }
        default: points = []
        }
        let local = points.map { CGPoint(x: $0.x - eyes.screen.minX, y: $0.y - eyes.screen.minY) }
        let versions = looks ?? (direct == nil ? (local.isEmpty ? look.lineSeen ?? shown : shown) : look.before)
        let stale = EyeRecovery.screenChanged
        var cardStart: Date?
        var cardTime: TimeInterval = 0
        let check: () -> String? = { [weak self] in
            guard let self, self.scope == scope, self.eyes === eyes, !self.locked,
                  self.hearing.isEmpty, !self.userActed(since: looked), Date().timeIntervalSince(started) - paused < Self.goalTime else { return stale }
            // The first keystroke changes the field. Mouse-down highlights the source.
            // Continue checking AX identity at both points and the drop target's pixels.
            if EyeHands.isPosting(hands) {
                if case .type = action { return nil }
                if case .drag = action, let end = local.last {
                    return eyes.changed(at: end, since: versions) ? stale : nil
                }
            }
            if !local.isEmpty { return local.contains { eyes.changed(at: $0, since: versions) } ? stale : nil }
            switch action { case .openApp, .openURL, .quitApp: return nil; default: break }
            return eyes.share(since: versions) > 0.02 ? stale : nil
        }
        if let reason = EyeHands.guardAction(action, scope: hands, seen: look.observed, check: check, card: { [weak self] open in
            guard let self, self.scope == scope else { return }
            self.cardOpen = open
            if open {
                cardStart = Date()
                self.log(L("승인 요청", "Approval requested") + " · " + name)
                self.turns.progress(scope, .card(Self.describe(action)))
                self.host.refreshPanel()
            } else if let cardStart { cardTime += Date().timeIntervalSince(cardStart) }
        }) {
            // V6: a named rule click found neither in Accessibility nor as one line of text goes to the model, as before.
            if direct != nil, case .mark(MacOCRClick.unresolved, _, _, _) = action { handToModel(&g); return nil }
            if reason == stale && direct != nil {
                turns.mark(scope, step: index, .cancelled)
                return .failed(L("화면이 바뀌어 입력을 취소했어.", "Screen changed. Input cancelled."))
            }
            let reason = usingCloud ? Self.unsafeStale(action, reason) ?? reason : reason
            switch g.recovery.next(.guarded(reason), step: EyeRecovery.describe(action), before: g.tally.lastRan, isDirect: direct != nil, cloud: usingCloud) {
            case .retry(let note):
                turns.mark(scope, step: index, .cancelled)
                g.tally.retry(note, forget: usingCloud)
                keySeen = []
                return nil
            case .stop(let end):
                turns.mark(scope, step: index, reason == stale ? .cancelled : .failed)
                if end == EyeRecovery.restless { return .failed(reason == stale ? restless : end) }
                return .failed(EyeStepCheck.failureLine(stepIndex: index, label: Self.describe(action), why: reason))
            }
        }
        let beforeState = EyeStepCheck.capture(screenChanged: false)
        // 6/9: only before a cloud line with more to come (the local model and rule steps do as before).
        let lineStart = Date()
        let coming = !g.tally.queue.isEmpty || g.cloudCall?.more == true   // 7/9: lines still coming count too
        let lineFrom = usingCloud && direct == nil && coming ? eyes.versions() : nil
        let focusBefore = lineFrom != nil ? EyeStepCheck.focusFrame() : nil
        if !g.acted {
            g.acted = true
            timing.ttfaMS = Int(Date().timeIntervalSince(started) * 1000)
            // M2: speech end → lane → action. Only for the goal the speech started (not one a minute later).
            if g.voiceTurn, let end = lastWords, started.timeIntervalSince(end) < 30 {
                timing.speechMS = Int(Date().timeIntervalSince(end) * 1000)
                timing.heardMS = Int(started.timeIntervalSince(end) * 1000)
                lastWords = nil
            }
        }
        if usingCloud, direct == nil, let call = g.cloudCall, call.firstActionMS == nil {
            call.firstActionMS = Int(Date().timeIntervalSince(call.started) * 1000); timing.callTTFAMS = call.firstActionMS
        }
        let firstNote = timing.ttfaMS.map { L(" · 첫 행동 \($0) ms", " · first action \($0) ms") } ?? ""
        pointer.take()
        var known: [String]?
        if direct == nil, case .openURL = action { known = [goalText, g.goal, g.context] + (look.marks?.marks.map(\.label) ?? []) }
        let result = await EyeHands.perform(action, scope: hands, known: known)
        guard self.scope == scope else { return gone }
        if !result.done, direct != nil, result.message == MacOCRClick.noMatch, case .mark(MacOCRClick.unresolved, _, _, _) = action {
            handToModel(&g); return nil
        }
        timing.approvalMS = Int(cardTime * 1000)
        timing.executed = result.done
        if result.done { g.prior = (action, look.observed, look.marks) }
        g.settleMore = usingCloud && result.done
        timing.executionMS = max(0, Int(Date().timeIntervalSince(lineStart) * 1000) - timing.approvalMS)
        traceResult = result.done ? "confirmed" : "failed"
        turns.mark(scope, step: index, result.done ? .done : .failed)
        // W13: verify expected post-step signal (app/title/focus/value/screen) within 1.5 s.
        var stepVerificationNote = ""
        if result.done {
            let verified = await verifyStep(action, before: beforeState, sinceVersions: looks ?? look.before, eyes: eyes)
            if case .unconfirmed = verified {
                traceResult = "unconfirmed"
                stepVerificationNote = L(" (확인 못 함)", " (unconfirmed)")
                look.marks = nil
            }
        }
        // Wait for the UI to settle before another decision.
        lastChange = Date()
        log(result.message + stepVerificationNote + ms + firstNote)
        say(result.message + stepVerificationNote + firstNote)
        if result.done {
            if !stepVerificationNote.isEmpty {
                dropCall(&g)
                g.tally.drop()
                turns.mark(scope, step: index, .cancelled)
                if direct != nil || look.second != nil || EyeHands.clickLabel(g.goal) != nil || look.oneShot {
                    let why = L("실행 후 반응을 확인하지 못해 다음 행동을 취소했어.", "No confirmed response. Cancelled the next actions.")
                    return g.step > 0 ? .partial(why) : .unverified(why)
                }
            }
            recent = (String(g.goal.prefix(160)), name, Date())
            lastDoneSummaries.append(summary)
            // W13: if this action was the first half of a validated same-target bundle (click/mark+type or cmd+l/cmd+f+type),
            // re-observe fresh AX focus and run full guardAction + perform on sub-step 2 without weakening any safety check.
            // The second half only after the first was confirmed and the user took nothing over meanwhile; it counts
            // as an action of its own.
            if let second = look.second, stepVerificationNote.isEmpty, !userActed(since: looked), g.tally.beginSecond() {
                // The first half is recorded as done before the model hears why the second was not.
                func secondFailed(_ failure: EyeRecovery.Failure) -> EyeRecovery.Verdict {
                    g.tally.did(action, summary: summary, message: result.message, ran: true, checked: stepVerificationNote)
                    let verdict = g.recovery.next(failure, step: EyeRecovery.describe(second), before: g.tally.lastRan, isDirect: false, cloud: true)
                    if case .retry(let note) = verdict { g.tally.retry(note, forget: true) }
                    return verdict
                }
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard live(g) else { return gone }
                guard !userActed(since: looked), hearing.isEmpty, appendedClauses.isEmpty,
                      EyeFocus.accepts(action, seen: look.observed, marks: look.marks) else {
                    dropCall(&g)
                    let why = L("입력할 칸을 확인하지 못해 입력을 취소했어.", "Could not verify the field. Typing cancelled.")
                    if usingCloud, case .retry = secondFailed(.guarded(why)) { keySeen = []; return nil }
                    return .partial(why)
                }
                let secondLooked = Date()
                let secondIdx = turns.turn(scope)?.understood.count ?? (index + 1)
                turns.add(scope, EyeStep(Self.describe(second), .doing))
                let freshObs = EyeHands.observe(display: eyes.screen)
                let beforeSecond = eyes.versions()
                let beforeSecondState = EyeStepCheck.capture(screenChanged: false)
                var card2Start: Date?
                var card2Time: TimeInterval = 0
                let secondCheck: () -> String? = { [weak self] in
                    guard let self, self.scope == scope, self.eyes === eyes, !self.locked,
                          self.hearing.isEmpty, !self.userActed(since: secondLooked),
                          Date().timeIntervalSince(started) - paused < Self.goalTime else { return stale }
                    if EyeHands.isPosting(hands) { return nil }
                    return eyes.share(since: beforeSecond) > 0.02 ? stale : nil
                }
                if let why2 = EyeHands.guardAction(second, scope: hands, seen: freshObs, check: secondCheck, card: { [weak self] open in
                    guard let self, self.scope == scope else { return }
                    self.cardOpen = open
                    if open {
                        card2Start = Date()
                        self.log(L("승인 요청", "Approval requested") + " · " + Self.name(second))
                        self.turns.progress(scope, .card(Self.describe(second)))
                        self.host.refreshPanel()
                    } else if let card2Start { card2Time += Date().timeIntervalSince(card2Start) }
                }) {
                    // Cloud: the first half stays done; nothing was typed yet, so the model looks again (3/9).
                    if usingCloud, case .retry = secondFailed(.guarded(Self.unsafeStale(second, why2) ?? why2)) {
                        turns.mark(scope, step: secondIdx, .cancelled); keySeen = []; return nil
                    }
                    turns.mark(scope, step: secondIdx, .failed)
                    return .failed(EyeStepCheck.failureLine(stepIndex: secondIdx, label: Self.describe(second), why: why2))
                }
                let res2 = await EyeHands.perform(second, scope: hands)
                guard self.scope == scope else { return gone }
                timing.approvalMS += Int(card2Time * 1000)
                turns.mark(scope, step: secondIdx, res2.done ? .done : .failed)
                if !res2.done {
                    if usingCloud, case .retry = secondFailed(.notDone(res2.message, partial: EyeRecovery.midway(second, res2.message))) { keySeen = []; return nil }
                    return .failed(EyeStepCheck.failureLine(stepIndex: secondIdx, label: Self.describe(second), why: res2.message))
                }
                let verified2 = await verifyStep(second, before: beforeSecondState, sinceVersions: beforeSecond, eyes: eyes)
                lastDoneSummaries.append(Self.name(second))
                if case .unconfirmed = verified2 {
                    traceResult = "unconfirmed"
                    turns.mark(scope, step: secondIdx, .cancelled)
                    dropCall(&g)
                    return .partial(L("입력 결과를 확인하지 못했어.", "Could not verify the typed text."))
                }
                g.prior = (second, freshObs, nil)
                g.tally.didSecond(second)
            }
            if direct != nil {
                g.step += 1
                if g.step >= g.ruled && !g.modelled && appendedClauses.isEmpty { return .done(result.message) }
                if case .openApp(let app) = action { await waitForFront(app) }
                g.tally.didRule(action, summary: summary, message: result.message, checked: stepVerificationNote)
                return nil
            }
            if (EyeHands.clickLabel(g.goal) != nil || look.oneShot) && appendedClauses.isEmpty { return .done(result.message) }
        }
        // 6/9: more lines of this call wait; the next look first compares the screen with what this one expected.
        if result.done, let lineFrom, !g.tally.queue.isEmpty || g.cloudCall?.more == true {
            let marks = look.marks
            let box = { () -> CGRect? in if case .mark(let n, _, _, _) = action { return marks?.mark(n)?.box }; return nil }()
            g.lineCheck = EyeLineCheck(versions: lineFrom, at: lineStart, unconfirmed: !stepVerificationNote.isEmpty,
                                       expected: EyeLineCheck.expected(points: local, box: box, focus: [focusBefore, EyeStepCheck.focusFrame()], screen: eyes.screen))
        }
        // The model hears what happened; a refusal by the user or Esc ends the goal.
        g.tally.did(action, summary: summary, message: result.message, ran: result.done, checked: stepVerificationNote)
        if !result.done {
            switch g.recovery.next(.notDone(result.message, partial: EyeRecovery.midway(action, result.message)), step: EyeRecovery.describe(action), before: g.tally.lastRan,
                                   isDirect: direct != nil, cloud: usingCloud) {
            case .retry(let note): g.tally.retry(note, forget: usingCloud); keySeen = []; return nil
            case .stop(let end):
                if end == EyeRecovery.restless { return .failed(result.message == stale ? restless : end) }
                return .failed(EyeStepCheck.failureLine(stepIndex: index, label: Self.describe(action), why: result.message))
            }
        }
        return nil
    }

    /// guardAction says "target changed" also when Accessibility access went away or typing would go into a password
    /// field: those are no target change to look at again, so their own (final) reason.
    @MainActor static func unsafeStale(_ action: EyeHands.Action, _ why: String) -> String? {
        guard why == EyeRecovery.targetChanged else { return nil }
        if !AXIsProcessTrusted() { return L("손쉬운 사용 권한과 앞의 앱을 확인하세요.", "Check Accessibility access and the front app.") }
        switch action {
        case .type, .key:
            if MacControl.secureFocus() { return L("비밀번호 칸에는 입력할 수 없어요.", "Password fields cannot be typed into.") }
        default: break
        }
        return nil
    }

    /// W13: polls up to 1.5 s after a step for the expected signal (front app, window title, AX focus/value, or screen).
    @available(macOS 14.0, *)
    func verifyStep(_ action: EyeHands.Action, before: EyeStepState, sinceVersions: [Int], eyes: EyeScreen) async -> EyeStepOutcome {
        let deadline = Date().addingTimeInterval(EyeFocus.isClick(action) ? 0.6 : EyeStepCheck.timeout)
        var lastAX = MacWebAX.shared.lastChange
        while Date() < deadline && !Task.isCancelled {
            let after = EyeStepCheck.capture(screenChanged: eyes.needsUpdate(since: sinceVersions))
            let outcome = EyeStepCheck.verify(action: action, before: before, after: after)
            if case .verified = outcome { return outcome }
            for _ in 0..<5 {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if Task.isCancelled || MacWebAX.shared.lastChange != lastAX || eyes.needsUpdate(since: sinceVersions) { break }
            }
            lastAX = MacWebAX.shared.lastChange
        }
        let final = EyeStepCheck.capture(screenChanged: eyes.needsUpdate(since: sinceVersions))
        return EyeStepCheck.verify(action: action, before: before, after: final)
    }}
