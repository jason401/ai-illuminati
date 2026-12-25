import AppKit
import AIAccounts
import AILocalization

// A goal's loop: wait for the screen to settle, show the model what changed (a keyframe when the model cannot point
// inside changes or much changed, else only the changed parts), take one action, repeat until done, ask, Esc, the
// action limit or the time limit. With no goal the model is not asked at all.
@MainActor public final class EyeRun {
    public enum State: Equatable { case off, loading, idle, working, failed(String) }

    private unowned let host: any EyeRunHost
    private let brain: any EyeBrain

    /// EyeController owns the run and outlives its callbacks.
    init(host: any EyeRunHost, brain: any EyeBrain) {
        self.host = host
        self.brain = brain
    }

    private var state: State {
        get { host.state }
        set { host.state = newValue }
    }
    private var isOn: Bool { host.isOn }
    private var hearing: String { host.hearing }
    private var usingCloud: Bool { host.usingCloud }

    public nonisolated static func actionLimit(_ n: Int) -> Int { (1...15).contains(n) ? n : 15 }
    /// A cloud call costs seconds and quota: at most this many calls and 2 waits per goal. One call may carry up to
    /// EyePrompt.most actions (6/9), so a cloud goal acts up to 20 times at the setting's 15 (a lower setting is its own
    /// cap). The local model: the setting's actions and 6 waits, its calls uncounted. Settings shows the cloud's.
    public nonisolated static let cloudLimit = 8
    private nonisolated static let cloudActions = 20, cloudWaits = 2, localWaits = 6
    public nonisolated static func goalLimits(cloud: Bool, limit: Int) -> (actions: Int, waits: Int, calls: Int) {
        cloud ? (limit >= 15 ? cloudActions : limit, cloudWaits, cloudLimit) : (limit, localWaits, .max)
    }
    static let goalTime: TimeInterval = 180

    private var hands: UUID?
    private var draining: Task<Void, Never>?
    private func log(_ line: String) {
        if let scope { _ = host.record?(scope, nil, line) }
    }
    public private(set) var status = ""
    /// Every request and its one result: the panel's three lines.
    public private(set) var turns = EyeTurns()
    private var room: UUID?                     // the Eye chat
    private var goalText = ""
    private var asked: (goal: String, question: String, at: Date)?
    private var pendingHearing: (candidate: String, at: Date)?   // W10: ambiguous hearing confirmation ("Safari 말이야?")
    public private(set) var lastVisibleLabels: [String] = []                 // W10: latest AX/OCR labels for hearing correction
    private var screen: AnyObject?              // EyeScreen (macOS 14+)
    private var rekeyOnChange = false
    private var lastCrop: (png: Data, rect: CGRect)?
    private var keySeen: [Int] = []             // tile versions at the last keyframe
    private var shown: [Int] = []               // tile versions of what the model has seen
    private var hasCleanCheckpoint = false      // W11: clean screen-only memory C exists on the server
    private var branchDirty = false             // W11: a goal branch is active; pause background updates until C restores
    private var cleanShown: [Int] = []          // tile versions stored inside clean checkpoint C
    private var visionTask: Task<Void, Never>?  // W11: always-on background vision loop (<= 0.2 Hz + events)
    private var restoreTask: Task<Void, Never>? // W11: restores clean C 2 s after a goal ends
    private var lastBgFeed = Date.distantPast
    private var unit: Double = 32               // points per model token side (keyframe)
    private var pendingSince: Date?
    private var cardOpen = false
    private var lastChange = Date.distantPast
    private var goalTask: Task<Void, Never>?
    public private(set) var scope: UUID?
    private var generation = 0                  // W7: bumps on stop/replace/correction so stale inference is dropped
    private var appendedClauses: [(text: String, intent: EyeIntent)] = []   // W7: mid-flight "그리고 ..." additions
    private var lastDoneSummaries: [String] = []                            // W7: completed steps carried on steer
    private var earlyDone: (turnID: UUID, intents: [EyeIntent], labels: [String], at: Date)? // W7: executed mid-speech
    private var earlyTask: Task<Void, Never>?                                                // W7: in-flight early execution
    private var activeVoiceTurnID: UUID?                                                     // W7: current voice turn ID
    private var speculative: (turnID: UUID, text: String, answer: EyeAnswer, marks: EyeMarkSnapshot?, at: Date)?
    private var specTask: Task<Void, Never>?
    private var recent: (goal: String, action: String, at: Date)?
    private static func name(_ action: EyeHands.Action) -> String { EyeGoalState.name(action) }

    public func instructionsChanged() { rekeyOnChange = true }
    public func speechStarted() { triggerVision(priority: .speechStart) }
    public func cancelSpeculation(discard: Bool) {
        specTask?.cancel(); specTask = nil
        if discard { speculative = nil }
    }

    // MARK: On and off

    /// What Eye is doing now: the running turn's third line, else beside the state.
    public func say(_ text: String) {
        status = text
        if let scope { turns.progress(scope, .working(text)) }
        host.refreshPanel()
    }

    // MARK: Main-thread lag

    // A probe 4 times a second while Eye is on: how late the main thread runs it, apart while a chat streams. Every
    // minute the last 5 minutes go to eye.jsonl (numbers only); the panel's state shows them. Above 100 ms at p95, Eye
    // gets an app of its own (the plan's §13).
    private(set) var lag = EyeLag(), chatLag = EyeLag()
    private var lagTimer: DispatchSourceTimer?
    private var lagWritten = Date()
    private var silentShown = false
    private func watchLag() {
        guard lagTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            let sent = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async { [weak self] in
                let ms = Double(DispatchTime.now().uptimeNanoseconds - sent) / 1_000_000
                MainActor.assumeIsolated { self?.lagged(ms) }
            }
        }
        timer.resume()
        lagTimer = timer
        lagWritten = Date()
    }
    private func stopLag() { lagTimer?.cancel(); lagTimer = nil }
    private func lagged(_ ms: Double) {
        if host.chatBusy?() == true { chatLag.add(ms) } else { lag.add(ms) }
        if Date().timeIntervalSince(lagWritten) >= 60 {
            lagWritten = Date()
            EyeTiming.append(EyeLagRow(p50MS: Int(lag.percentile(0.5)), p95MS: Int(lag.percentile(0.95)), maxMS: Int(lag.max), samples: lag.count,
                                       chatP95MS: Int(chatLag.percentile(0.95)), chatMaxMS: Int(chatLag.max), chatSamples: chatLag.count))
        }
        let silent = turns.silent(now: Date())
        if silent != silentShown { silentShown = silent; host.refreshPanel() }
    }
    public var lagSummary: String {
        L("메인 스레드 지연", "Main-thread lag") + String(format: " p50 %.0f · p95 %.0f ms", lag.percentile(0.5), lag.percentile(0.95))
            + (chatLag.count > 0 ? String(format: L(" · 채팅 중 p95 %.0f ms", " · while chatting p95 %.0f ms"), chatLag.percentile(0.95)) : "")
    }

    public var locked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
            || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
    }

    public func start() {
        state = .loading
        say(L("켜는 중", "Starting"))
        watchLag()
        watchDisplay()
        // The cloud brain needs nothing on this Mac: no engine, no model, no local model place.
        if usingCloud { return startScreen() }
        brain.start(progress: say) { [self] why in
            if let why { host.turnOff(why: why); return }
            startScreen()
        }
    }

    /// The local model takes over (Auto's cloud fell away, or the user picked it while Eye was on). `restart`: another
    /// local model was picked, so the running one stops first. `done` gets why it failed (nil: ready); without it a
    /// failure turns Eye off. New goals wait while it loads (the state is loading); a draft in the panel stays.
    public func startLocalEngine(restart: Bool = false, done: (@MainActor (String?) -> Void)? = nil) {
        guard isOn, !usingCloud, !brain.starting else { return }
        func ready() {
            keySeen = []; shown = []; cleanShown = []; hasCleanCheckpoint = false; branchDirty = false
            // The display changed while it loaded (resetDisplay waits for a start): capture again, which goes idle itself.
            if screen == nil { if suspended.isEmpty { startScreen() } } else {
                state = .idle
                startVision()
                say(L("로컬 모델로 준비됨", "Ready with the local model"))
            }
            done?(nil)
        }
        if brain.isOn, !restart { return ready() }
        if restart { stopVision(); brain.stop() }   // the brain's stop and start run in order on its queue
        state = .loading
        brain.start(progress: say) { [self] why in
            guard let why else { return ready() }
            guard let done else { host.turnOff(why: why); return }
            state = .idle
            done(why)
        }
    }

    /// A cloud model takes over from the local one while Eye is on: the local engine Eye started stops, with its screen
    /// memory (the cloud model keeps none).
    public func leaveLocal() {
        stopVision()
        brain.stop()
        keySeen = []; shown = []; cleanShown = []; hasCleanCheckpoint = false; branchDirty = false
    }

    /// Nothing is going on that a model change would cut: no goal, no question or hearing check waiting for its answer
    /// (they expire after 2 minutes), nothing starting.
    public var quiet: Bool {
        let now = Date()
        return scope == nil && state != .working && state != .loading && !brain.starting && turns.open.isEmpty
            && asked.map { now.timeIntervalSince($0.at) >= 120 } != false && pendingHearing.map { now.timeIntervalSince($0.at) >= 120 } != false
    }

    @available(macOS 14.0, *)
    private var eyes: EyeScreen? { screen as? EyeScreen }

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var suspended = Set<String>()
    private func watchDisplay() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ reason: String = "", _ block: Bool = false) {
            let handler: @Sendable (Notification) -> Void = { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isOn else { return }
                    if block { self.suspended.insert(reason) } else { self.suspended.remove(reason) }
                    self.resetDisplay()
                }
            }
            let token = center.addObserver(forName: name, object: nil, queue: .main, using: handler)
            observers.append((center, token))
        }
        watch(.default, NSApplication.didChangeScreenParametersNotification)
        watch(ws, NSWorkspace.activeSpaceDidChangeNotification)
        watch(ws, NSWorkspace.willSleepNotification, "sleep", true)
        watch(ws, NSWorkspace.didWakeNotification, "sleep")
        watch(ws, NSWorkspace.sessionDidResignActiveNotification, "session", true)
        watch(ws, NSWorkspace.sessionDidBecomeActiveNotification, "session")
        watch(distributed, .init("com.apple.screenIsLocked"), "lock", true)
        watch(distributed, .init("com.apple.screenIsUnlocked"), "lock")
        // W11: front app switch triggers a fast clean-memory screen update (without resetting the session).
        let appToken = ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                self.refreshHints()
                guard self.state == .idle, !self.branchDirty else { return }
                self.triggerVision(priority: .appChange)
            }
        }
        observers.append((ws, appToken))
    }

    private func resetDisplay() {
        stopGoal(L("화면 환경이 바뀌어 목표를 중단했어요.", "Display environment changed. Goal stopped."))
        stopVision()
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        recent = nil
        shown = []; keySeen = []; cleanShown = []
        hasCleanCheckpoint = false; branchDirty = false
        if !usingCloud { Task.detached { [brain] in brain.reset() } }
        state = .loading
        guard suspended.isEmpty else { return say(L("화면을 기다리는 중", "Waiting for display")) }
        if !brain.starting { startScreen() }
    }

    private func startScreen() {
        guard #available(macOS 14.0, *), suspended.isEmpty else { return }
        let eyes = EyeScreen()
        eyes.changed = { [weak self, weak eyes] _ in
            let at = Date()
            Task { @MainActor in
                guard let c = self, let eyes, c.eyes === eyes else { return }
                if c.pendingSince == nil { c.pendingSince = at }
                c.lastChange = at
            }
        }
        eyes.ended = { [weak self, weak eyes] why in Task { @MainActor in
            guard let self, let eyes, self.eyes === eyes else { return }
            self.host.turnOff(why: L("화면 캡처가 멈췄어요: ", "Screen capture stopped: ") + why)
        } }
        screen = eyes
        Task {
            do {
                let id = host.display == 0 ? CGMainDisplayID() : CGDirectDisplayID(clamping: host.display)
                try await eyes.start(displayID: id)
                guard self.eyes === eyes else { eyes.stop(); return }
                keySeen = []; shown = []; cleanShown = []; pendingSince = nil
                hasCleanCheckpoint = false; branchDirty = false
                watchInput()
                state = .idle
                host.placePanel()
                if let title = host.cloudTitle {
                    say(L("준비됨 · ☁︎ ", "Ready · ☁︎ ") + title)
                } else {
                    startVision()
                    say(L("준비됨 · 할 일을 말하거나 쓰세요", "Ready · say or type a goal"))
                }
                refreshHints()
            } catch {
                guard self.eyes === eyes else { return }
                host.turnOff(why: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
    }

    public func stop() {
        stopGoal(L("꺼짐", "Turned off"))
        stopVision()
        stopWatchingInput()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        suspended.removeAll()
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        recent = nil
        shown = []; keySeen = []; cleanShown = []
        hasCleanCheckpoint = false; branchDirty = false
        host.cancelCloud()
        stopLag()
        brain.stop()
    }

    // MARK: Always-on Vision Scheduler (W11)

    private func startVision() {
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

    private func stopVision() {
        visionTask?.cancel(); visionTask = nil
        restoreTask?.cancel(); restoreTask = nil
    }

    /// Event-driven clean screen update (speech start or front app change) while idle.
    private func triggerVision(priority: EyePriority) {
        guard #available(macOS 14.0, *), isOn, !usingCloud, state == .idle, !branchDirty, !locked, let eyes else { return }
        Task { [weak self] in
            guard let self, self.isOn, self.state == .idle, !self.branchDirty, self.eyes === eyes else { return }
            let allowKey = priority != .speechStart || !self.hasCleanCheckpoint
            await self.syncClean(eyes, priority: priority, allowKeyframe: allowKey)
        }
    }

    /// Updates clean screen memory C with changed crops (or keyframe when needed) and saves checkpoint "clean".
    @available(macOS 14.0, *)
    private func syncClean(_ eyes: EyeScreen, priority: EyePriority, allowKeyframe: Bool) async {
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
    private func scheduleCleanRestore() {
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
    }

    // MARK: Turns

    /// A said or typed request. It always gets a turn and the turn always gets one result, also when Eye cannot start
    /// (off, starting, locked, hands off): then the result says why. nil: nothing to answer (a cough, an empty Enter).
    @discardableResult
    public func submit(_ text: String, voice: Bool, as given: EyeSpeech.Heard? = nil) -> UUID? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = given ?? EyeSpeech.heard(words)
        let voiceTurnID = voice ? activeVoiceTurnID : nil
        activeVoiceTurnID = nil
        if !voice { earlyTask?.cancel(); earlyTask = nil; earlyDone = nil; speculative = nil }
        if case .nothing = heard, voice || words.isEmpty { earlyDone = nil; speculative = nil; return nil }
        let id = turns.begin(words, voice: voice)
        room = host.record?(id, words, voice ? "🎙" : "⌨︎") ?? room
        host.refreshPanel()
        switch heard {
        case .nothing:
            earlyDone = nil; speculative = nil
            finish(id, .failed(L("무슨 뜻인지 모르겠어. 할 일을 써줘.", "I did not get that. Type a goal.")))
        case .unclear:
            earlyDone = nil; speculative = nil
            finish(id, .failed(L("잘 안 들렸어. 다시 말해줘.", "I could not hear that well. Say it again.")))
        case .stop:
            earlyTask?.cancel(); earlyTask = nil; earlyDone = nil; speculative = nil
            turns.understood(id, [EyeStep(L("멈추기", "Stop"), .done)])
            if scope == nil { finish(id, .answered(L("멈출 일이 없어.", "Nothing to stop."))); break }
            stopGoal(voice ? L("말로 멈춤", "Stopped by voice") : L("사용자가 멈춤", "Stopped by the user"))
            finish(id, .stopped(""))
        case .reply(let answer):
            earlyDone = nil; speculative = nil
            // W10: yes/no reply to an ambiguous hearing confirmation ("Safari 말이야?").
            if let ph = pendingHearing, Date().timeIntervalSince(ph.at) < 120 {
                pendingHearing = nil
                let lower = answer.lowercased()
                let isYes = ["응", "어응", "네", "예", "넵", "넹", "ㅇㅇ", "그래", "맞아", "ok", "okay", "yes", "yeah", "yep"].contains(lower)
                if isYes {
                    turns.corrected(id, ph.candidate)
                    start(ph.candidate, turn: id, context: "", voiceTurnID: nil)
                } else {
                    finish(id, .answered(L("알았어, 취소할게. 다시 말해줘.", "OK, cancelled. Say it again.")))
                }
                break
            }
            guard let q = asked, Date().timeIntervalSince(q.at) < 120 else {
                finish(id, .failed(L("물어본 게 없어. 할 일을 말해줘.", "I asked nothing. Say a goal.")))
                break
            }
            asked = nil
            start(q.goal, turn: id, context: "You asked: \(q.question)\nThe user answered: \(answer)\n", voiceTurnID: nil)
        case .goal(let rawGoal):
            var goal = rawGoal
            // W10: correct spoken mishearings using installed apps & visible UI labels, showing "→ 고침: ..." on line 1.
            if voice {
                switch EyeHearing.correct(rawGoal, apps: EyeApps.shared.all, visibleLabels: lastVisibleLabels) {
                case .unchanged: break
                case .corrected(let fixed, _):
                    goal = fixed
                    turns.corrected(id, fixed)
                    host.refreshPanel()
                case .ask(let question, let candidate):
                    earlyDone = nil; speculative = nil
                    pendingHearing = (candidate, Date())
                    finish(id, .asked(question))
                    return id
                }
            }
            pendingHearing = nil
            var context = ""
            if let q = asked, Date().timeIntervalSince(q.at) < 120 {
                context = "Earlier request: \(q.goal)\nYou asked: \(q.question)\nThis may be the user's answer.\n"
            }
            asked = nil
            start(goal, turn: id, context: context, voiceTurnID: voiceTurnID)
        }
        return id
    }

    private func start(_ goal: String, turn id: UUID, context: String, voiceTurnID: UUID? = nil) {
        if state == .idle, !usingCloud, !brain.isOn { host.turnOff(why: L("Eye 모델이 꺼졌어요.", "The Eye model stopped.")) }
        if let why = cannotStart() { earlyDone = nil; speculative = nil; return finish(id, .failed(why)) }
        // W7: classify mid-flight steering (correct / append / replace) when a goal is already running.
        if let activeScope = scope {
            earlyDone = nil; speculative = nil
            let steer = EyeSteer.classify(goal, running: true)
            switch steer {
            case .append(let extra):
                let more = EyeIntents.parse(extra, isApp: { EyeApps.shared.knows($0) })
                appendedClauses.append(contentsOf: more)
                for c in more { turns.add(activeScope, EyeStep(Self.describe(c.intent))) }
                turns.understood(id, more.map { EyeStep(Self.describe($0.intent), .done) })
                finish(id, .done(L("현재 작업 뒤에 추가했어.", "Added after the current steps.")))
                return
            case .correct(let fixed):
                let prefix = lastDoneSummaries.isEmpty ? "" : "Already completed (do not repeat): " + lastDoneSummaries.joined(separator: "; ") + "\n"
                stopGoal(L("방향 수정으로 바꿈", "Redirected by correction"))
                run(fixed, turn: id, context: prefix + context, voiceTurnID: nil)
                return
            case .replace:
                let prefix = lastDoneSummaries.isEmpty ? "" : "Earlier completed steps (reference only): " + lastDoneSummaries.joined(separator: "; ") + "\n"
                stopGoal(L("새 말로 바꿈", "Replaced by a new request"))
                run(goal, turn: id, context: prefix + context, voiceTurnID: nil)
                return
            }
        }
        run(goal, turn: id, context: context, voiceTurnID: voiceTurnID)
    }

    /// Why a goal cannot start now, in the panel's words; nil when it can.
    private func cannotStart() -> String? {
        switch state {
        case .off: return L("Eye가 꺼져 있어. 패널의 켜기를 눌러줘.", "Eye is off. Press Turn On in the panel.")
        case .failed(let why): return L("Eye가 멈춰 있어: ", "Eye stopped: ") + why
        case .loading: return L("아직 켜는 중이야. 준비되면 다시 말해줘.", "Still starting. Say it again once ready.")
        case .idle, .working: break
        }
        if locked { return L("화면이 잠겨 있어.", "The screen is locked.") }
        if !host.handsOn { return L("Eye의 손(마우스·키보드)이 꺼져 있어. 설정 › Eye에서 켜줘.", "Eye's hands (mouse and keyboard) are off. Turn them on in Settings › Eye.") }
        if room == nil { return L("Eye 기록을 열지 못했어.", "The Eye history is unavailable.") }
        return nil
    }

    /// The turn's one result: in the panel, the Eye chat and a short sound. A turn that already ended keeps its result.
    private func finish(_ id: UUID, _ outcome: EyeOutcome) {
        guard turns.finish(id, outcome) else { return }
        if case .asked(let question) = outcome { asked = (goalText, question, Date()) }
        _ = host.record?(id, nil, outcome.line)
        if host.sound, NSApp?.isRunning == true {
            let good: Bool
            switch outcome {
            case .failed, .stopped: good = false
            default: good = true
            }
            NSSound(named: good ? "Pop" : "Basso")?.play()
        }
        host.refreshPanel()
    }

    // MARK: A goal

    /// A clause's words for the panel's second line, before it runs.
    static func describe(_ intent: EyeIntent) -> String {
        switch intent {
        case .open(let name), .switchTo(let name):
            let label = EyeHands.app(named: name).map { EyeApps.shared.name(for: $0) } ?? name
            return L("\(label) 열기", "Open \(label)")
        case .url(let address): return L("열기 ", "Open ") + (URL(string: address)?.host ?? address)
        case .search(let words): return L("검색 ", "Search ") + "\"" + words + "\""
        case .type(let text): return L("입력", "Type") + " \"" + String(text.prefix(24)) + "\""
        case .key(let keys): return L("키 ", "Key ") + keys
        case .closeWindow: return L("창 닫기", "Close window")
        case .quit(let name): return L("끄기", "Quit") + (name.map { " " + $0 } ?? "")
        case .newTab: return L("새 탭", "New tab")
        case .back: return L("뒤로", "Back")
        case .forward: return L("앞으로", "Forward")
        case .reload: return L("새로고침", "Reload")
        case .scroll(let up, let edge): return edge ? (up ? L("맨 위로", "To the top") : L("맨 아래로", "To the bottom")) : up ? L("위로 스크롤", "Scroll up") : L("아래로 스크롤", "Scroll down")
        case .click(let label): return L("누르기 ", "Click ") + "\"" + label + "\""
        case .locate(let label): return L("가리키기 ", "Point at ") + "\"" + label + "\""
        case .ask: return L("답하기", "Answer")
        case .clear: return L("지우기", "Clear")
        case .styleOverlay: return L("표시 색 변경", "Change overlay color")
        case .stop: return L("멈추기", "Stop")
        case .declined: return L("안 함", "Not doing it")
        case .model(let text): return L("화면 보고: ", "From the screen: ") + String(text.prefix(40))
        }
    }

    private func run(_ goal: String, turn scope: UUID, context: String, voiceTurnID: UUID? = nil) {
        let initialClauses = EyeIntents.parse(goal, isApp: { EyeApps.shared.knows($0) })
        if let only = initialClauses.first, initialClauses.count == 1 {
            switch only.intent {
            case .declined:
                earlyDone = nil; speculative = nil
                turns.understood(scope, [EyeStep(Self.describe(only.intent))])
                return finish(scope, .answered(L("알았어, 안 할게.", "OK, not doing it.")))
            case .clear:
                earlyDone = nil; speculative = nil
                turns.understood(scope, [EyeStep(Self.describe(only.intent))])
                let n = host.overlay?.clearAll() ?? 0
                return finish(scope, n > 0 ? .done(L("표시 \(n)개를 지웠어.", "Cleared \(n) overlay(s).")) : .answered(L("지울 표시가 없어.", "Nothing to clear.")))
            case .styleOverlay(let text):
                earlyDone = nil; speculative = nil
                turns.understood(scope, [EyeStep(Self.describe(only.intent))])
                if host.overlay?.applyStyle(from: text) == true {
                    return finish(scope, .done(L("오버레이 색을 바꿨어.", "Updated overlay color.")))
                }
                return finish(scope, .failed(L("알아볼 수 있는 색 이름이 없어.", "Could not find a recognized color name.")))
            default: break
            }
        }
        turns.understood(scope, initialClauses.map { EyeStep(Self.describe($0.intent)) })
        generation += 1
        let gen = generation
        appendedClauses = []
        lastDoneSummaries = []
        state = .working
        self.scope = scope
        goalText = goal
        pendingSince = nil
        say(L("화면 보는 중", "Looking at the screen"))
        // Wait for any in-flight early clause execution BEFORE starting the goal's MacControl session so two sessions never overlap.
        let pending = draining
        let inFlightEarly = earlyTask
        earlyTask = nil
        // Esc twice within 1.0 s stops the goal from the start (W8: single Esc never stops Eye).
        host.watchEscape(scope: scope)
        restoreTask?.cancel(); restoreTask = nil
        goalTask = Task {
            await pending?.value
            await inFlightEarly?.value
            guard self.scope == scope, !Task.isCancelled else { return }
            self.draining = nil
            // Reconcile early-started clauses strictly matching this voice turnID and within 15 s; always clear earlyDone.
            var clauses = initialClauses
            var earlySteps: [EyeStep] = []
            if let early = self.earlyDone {
                self.earlyDone = nil
                if let vid = voiceTurnID, early.turnID == vid, Date().timeIntervalSince(early.at) < 15 {
                    if case .correct(let fixed) = EyeSteer.classify(goal, running: true) {
                        self.say(early.labels.joined(separator: ", ") + L("는 이미 열었어 → ", " already opened → "))
                        clauses = EyeIntents.parse(fixed, isApp: { EyeApps.shared.knows($0) })
                    } else {
                        let remaining = EyeSteer.droppingEarly(clauses, early: early.intents)
                        let droppedCount = clauses.count - remaining.count
                        if droppedCount > 0 {
                            earlySteps = early.labels.prefix(droppedCount).map {
                                EyeStep($0 + L("(말하는 중 실행)", " (ran while speaking)"), .done)
                            }
                            clauses = remaining
                        }
                    }
                    self.turns.understood(scope, earlySteps + clauses.map { EyeStep(Self.describe($0.intent)) })
                    if clauses.isEmpty && !earlySteps.isEmpty {
                        self.end(scope, .done(earlySteps.map(\.text).joined(separator: ", ")))
                        return
                    }
                }
            }
            self.hands = EyeHands.begin(room: self.room, speed: self.host.speed, cursorMove: { pt in
                Task { @MainActor in self.host.overlay?.showCursor(at: pt) }
            }, stop: { Task { @MainActor in
                if self.scope == scope { self.stopGoal(L("사용자가 멈춤", "Stopped by the user")) }
            } }, note: { line in Task { @MainActor in
                if self.scope == scope { self.say(line) }
            } })
            // W11: keep warm screen memory C instead of resetting keySeen/shown on every goal.
            if self.branchDirty && self.hasCleanCheckpoint {
                if case .success = await Task.detached(operation: { [brain = self.brain] in brain.restore("clean") }).value {
                    self.shown = self.cleanShown
                    self.branchDirty = false
                } else {
                    self.hasCleanCheckpoint = false; self.keySeen = []; self.shown = []; self.branchDirty = false
                }
            }
            let outcome = await self.loop(clauses, scope: scope, generation: gen, stepOffset: earlySteps.count, context: context, voiceTurnID: voiceTurnID)
            self.end(scope, outcome)
        }
    }

    public func stopGoal(_ why: String) {
        guard let scope else { return }
        recent = nil
        end(scope, .stopped(why))
    }

    // The goal's end, whoever comes first (its loop, Esc, Off); a later goal's scope is never touched.
    private func end(_ scope: UUID, _ outcome: EyeOutcome) {
        guard self.scope == scope else { return }
        generation += 1
        draining = goalTask
        goalTask?.cancel()
        goalTask = nil
        host.cancelCloud()   // "멈춰", a new request or Off stops a cloud step's CLI at once
        appendedClauses = []
        if let hands { EyeHands.finish(hands) }
        hands = nil
        host.overlay?.hideCursor()
        cardOpen = false
        self.scope = nil
        lastCrop = nil
        host.stopWatchingEscape()
        if state == .working { state = .idle }
        finish(scope, outcome)
        scheduleCleanRestore()
    }

    /// What the panel's second line calls an action.
    static func describe(_ action: EyeHands.Action) -> String {
        switch action {
        case .openApp(let bundle):
            let label = EyeApps.shared.name(for: bundle)
            return L("\(label) 열기", "Open \(label)")
        case .openURL(let address): return L("열기 ", "Open ") + (URL(string: address)?.host ?? address)
        case .click(_, let right, let twice), .unverifiedClick(_, let right, let twice):
            return right ? L("오른쪽 클릭", "Right-click") : twice ? L("두 번 클릭", "Double-click") : L("누르기", "Click")
        case .mark(let n, let label, let right, let twice):
            let kind = right ? L("오른쪽 클릭", "Right-click") : twice ? L("두 번 클릭", "Double-click") : L("누르기", "Click")
            return kind + " #\(n)" + (label.isEmpty ? "" : " \"\(label.prefix(24))\"")
        case .drag: return L("끌기", "Drag")
        case .scroll(_, let up): return up ? L("위로 스크롤", "Scroll up") : L("아래로 스크롤", "Scroll down")
        case .type(let text): return L("입력", "Type") + " \"" + String(text.prefix(24)) + "\""
        case .key(let keys): return L("키 ", "Key ") + keys
        case .quitApp(let bundle):
            return L("끄기", "Quit") + (bundle.map { " " + EyeApps.shared.name(for: $0) } ?? "")
        }
    }

    // Every way out returns the turn's result; `gone` only when the goal already ended elsewhere (Esc, a new request, Off).
    // The rule steps run first, in order, through the same checks as the model's; from the first step only the model
    // can do, the model gets the rest of the request as its goal (EyeIntents.parse).
    private func loop(_ initialSteps: [(text: String, intent: EyeIntent)], scope: UUID, generation gen: Int, stepOffset: Int = 0, context extra: String, voiceTurnID: UUID? = nil) async -> EyeOutcome {
        let gone = EyeOutcome.stopped("")
        var steps = initialSteps
        var step = 0                                  // the next rule step
        var ruled = steps.prefix { if case .model = $0.intent { return false }; return true }.count
        var goal: String = steps.last.flatMap { if case .model(let rest) = $0.intent { return rest }; return nil } ?? goalText
        var modelled = ruled < steps.count
        guard #available(macOS 14.0, *), let eyes else { return .failed(L("화면을 아직 못 받았어.", "No screen yet.")) }
        guard let hands else { return .failed(L("Mac 조작을 시작하지 못했어.", "Mac control did not start.")) }
        let started = Date()
        let context = extra + (recent.flatMap { item in
            started.timeIntervalSince(item.at) < 60
                ? "Past request for reference only, never repeat it: \(item.goal) (last input: \(item.action)).\n" : nil
        } ?? "")
        var tally = EyeGoalState()                  // answers to actions, limits and what the model reads next
        var recovery = EyeRecovery()                  // 3/9: a cloud step the model can fix goes back to it, 3 times a goal
        func staleAgain() -> Bool { usingCloud && !recovery.spend() }   // a paid answer thrown away counts too
        let restless = L("화면이 계속 바뀌어 멈췄어.", "The screen kept changing, so I stopped.")
        var goalBranched = false
        var askingMode = false
        var pointingMode = false
        let voiceTurn = turns.turn(scope)?.voice == true
        var live: Bool { self.scope == scope && self.generation == gen && !Task.isCancelled }
        var paused: TimeInterval = 0
        var previousTick = Date.distantPast
        var settleMore = false                      // 4/9: a cloud action ran; its next look waits for a finished screen
        var callMarks: EyeMarkSnapshot?              // 6/9: the marks the last cloud call saw, for its later lines
        var lineCheck: EyeLineCheck?                 // 6/9: what the line that just ran expected to change
        var cloudCall: EyeCloudCall?                 // 7/9: the last call, its lines still coming while it runs
        var acted = false                            // 7/9: the goal's first action (TTFA) began
        var switched: String?                        // Auto moved to another model this goal (the result line's note)
        func dropCall() { if cloudCall?.running == true { host.cancelCloud() }; cloudCall = nil }
        while live {
            if Date().timeIntervalSince(started) - paused > Self.goalTime { return .failed(L("시간이 다 됐어 (3분).", "Out of time (3 min).")) }
            paused += await waitForQuiet()
            guard live else { return gone }
            // W11: a brand-new goal (or rule step) decides immediately on warm screen memory even if nothing changed.
            let firstDecision = tally.actions == 0 && tally.waits == 0 && previousTick == .distantPast
            // A cloud step also looks again 3 s after the last look when nothing changed (a wait, an action with no visible effect).
            let again = usingCloud && Date().timeIntervalSince(previousTick) >= 3
            guard firstDecision || step < ruled || lineCheck != nil || (Date().timeIntervalSince(previousTick) >= 1 && (eyes.needsUpdate(since: shown) || keySeen.isEmpty || again)) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            let looked = Date()
            await settle(longer: settleMore)
            settleMore = false
            guard live else { return gone }
            if !hearing.isEmpty || lastUserInput > looked { continue }
            let before = eyes.versions()
            var observed = EyeHands.observe(display: eyes.screen)
            let since = tally.actions == 0 && tally.waits == 0 && previousTick == .distantPast ? started : max(started, pendingSince ?? looked)
            pendingSince = nil
            var action: EyeHands.Action
            var timing: EyeTiming
            var summary: String
            guard eyes.needsUpdate(since: []) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            var direct: EyeHands.Action?
            var bundledSecond: EyeHands.Action?
            var currentMarks: EyeMarkSnapshot?
            var lineSeen: [Int]?                    // a queued line's screen from now; its points keep the call's picture
            // Pull in any mid-flight appended clauses ("그리고 새 탭도").
            if !appendedClauses.isEmpty {
                let extraClauses = appendedClauses
                appendedClauses = []
                steps.append(contentsOf: extraClauses)
                if !modelled {
                    ruled = steps.prefix { if case .model = $0.intent { return false }; return true }.count
                    modelled = ruled < steps.count
                    if modelled, let last = steps.last, case .model(let rest) = last.intent { goal = rest }
                }
            }
            if step < ruled {
                turns.mark(scope, step: stepOffset + step, .doing)
                // W5: guidance ("어디 있어 / 보여줘") points with an overlay and NEVER clicks.
                if case .locate(let label) = steps[step].intent {
                    if let snap = await EyeMarks.collect(display: eyes.screen, goal: steps[step].text, png: eyes.png()) {
                        currentMarks = snap
                        if let hit = EyeMarks.directMatch(label: label, in: snap.marks) {
                            host.overlay?.showPointer(rect: hit.box, text: hit.label, mark: hit)
                            turns.mark(scope, step: stepOffset + step, .done)
                            return .shown(hit.label)
                        }
                    }
                    pointingMode = true
                    goal = "Point (do not click) at: \(label). Answer with {\"action\": \"point\", ...}."
                    ruled = step; modelled = true
                }
                // W6: questions about the screen ("뭐야 / 요약해 / 읽어줘") gather AX/OCR context and ask 2B for `say`.
                else if case .ask(let question) = steps[step].intent {
                    askingMode = true
                    goal = "Answer this question strictly from what is visible on screen or the text below (if unsure, say you could not find it on screen). Use {\"action\": \"say\", \"text\": \"...\"}. Question: \(question)"
                    ruled = step; modelled = true
                }
                // W5: "그거 눌러" acts on the last pointed target through normal EyeHands checks.
                else if case .click(let label) = steps[step].intent, label == "__pointed__" {
                    if let pointed = host.overlay?.lastPointed {
                        if let m = pointed.mark, let snap = await EyeMarks.collect(display: eyes.screen, goal: m.label, png: eyes.png()) {
                            currentMarks = snap
                            EyeHands.registerMarks(snap, scope: hands)
                            if let liveMark = EyeMarks.directMatch(label: m.label, in: snap.marks) {
                                direct = .mark(liveMark.number, label: liveMark.label, right: false, double: false)
                            } else {
                                direct = .unverifiedClick(pointed.point, right: false, double: false)
                            }
                        } else {
                            direct = .unverifiedClick(pointed.point, right: false, double: false)
                        }
                    } else {
                        turns.mark(scope, step: stepOffset + step, .failed)
                        return .failed(L("아직 가리킨 대상이 없어.", "Nothing has been pointed at yet."))
                    }
                }
                // W4: for named clicks, try numbered AX marks (off-main 0.4s read, loose non-risky match) before the model.
                else if case .click(let label) = steps[step].intent {
                    if let snap = await EyeMarks.collect(display: eyes.screen, goal: steps[step].text, png: eyes.png()) {
                        currentMarks = snap
                        EyeHands.registerMarks(snap, scope: hands)
                        if let hit = EyeMarks.directMatch(label: label, in: snap.marks) {
                            direct = .mark(hit.number, label: hit.label, right: false, double: false)
                        }
                    }
                }
                if direct == nil && step < ruled {
                    switch EyeHands.plan(steps[step].intent, display: eyes.screen) {
                    case .act(let a): direct = a
                    case .ask(let question): turns.mark(scope, step: stepOffset + step, .cancelled); return .asked(question)
                    case .refuse(let why): turns.mark(scope, step: stepOffset + step, .failed); return .failed(why)
                    case .look:
                        // A rule step the rules could not place (no unique label): the model does it and what follows.
                        goal = steps[step...].map(\.text).joined(separator: " ")
                        let kept = turns.turn(scope)?.understood.prefix(stepOffset + step) ?? []
                        turns.understood(scope, Array(kept) + [EyeStep(Self.describe(.model(goal)), .doing)])
                        ruled = step
                        modelled = true
                    }
                }
            }
            if let direct {
                action = direct
                summary = Self.name(action)
                timing = EyeTiming(kind: "direct", visionMS: 0, prefillMS: 0, decodeMS: 0, tokens: 0,
                                   decisionMS: Int(Date().timeIntervalSince(since) * 1000))
            } else {
                // W7: reuse a matching speculative decide ONLY for the same voice turn, empty context, fresh (<10s), unchanged screen.
                // 6/9: the last call's next line runs at once, unless the line before changed the screen beyond what it
                // expected, its check failed or the user acted since: then the rest is dropped and the model looks again.
                var line: EyeAnswer?
                if let check = lineCheck {
                    lineCheck = nil
                    // 7/9: a line still being written is waited for while the screen stays as the line before expected.
                    if usingCloud, let call = cloudCall {
                        let fits = { EyeGoalState.fits(outside: eyes.share(since: check.versions, outside: check.expected),
                                                       unconfirmed: check.unconfirmed || self.userActed(since: check.at)) }
                        let next = await call.nextLine(&tally, fits: fits, cancel: { host.cancelCloud() })
                        guard live else { return gone }
                        switch next {
                        case .line(let queued): line = queued
                        case .dropped: log(L("화면이 바뀌어 남은 줄을 버렸어", "Screen changed; the answer's other lines dropped")); cloudCall = nil
                        case .none: break
                        }
                    }
                }
                let specHit: (answer: EyeAnswer, marks: EyeMarkSnapshot?)?
                if !goalBranched, let spec = speculative {
                    speculative = nil
                    if voiceTurn, context.isEmpty, let vid = voiceTurnID, spec.turnID == vid,
                       Date().timeIntervalSince(spec.at) < 10, spec.text == goal, !eyes.needsUpdate(since: cleanShown) {
                        specHit = (spec.answer, spec.marks)
                    } else {
                        specHit = nil
                    }
                } else {
                    specHit = nil
                }
                let a: EyeAnswer
                let fed: Fed
                let cost: EyeFeed?
                if let line {
                    // Its marks and points are the call's: the mark is found again below (4/9), the checks compare from now.
                    fed = .keyframe; cost = nil
                    previousTick = looked
                    currentMarks = callMarks
                    if let callMarks { EyeHands.registerMarks(callMarks, scope: hands) }
                    lastCrop = eyes.png().map { ($0, CGRect(origin: .zero, size: eyes.screen.size)) }
                    keySeen = eyes.versions(); lineSeen = keySeen
                    a = line
                } else if let specHit {
                    fed = .nothing; cost = nil
                    currentMarks = specHit.marks
                    if let currentMarks { EyeHands.registerMarks(currentMarks, scope: hands) }
                    a = specHit.answer
                    goalBranched = true
                } else if usingCloud {
                    // C2: the cloud brain sees the whole screen each step and keeps no memory: none of the local model's
                    // checkpoint, warm memory or speculation. keySeen and shown only mark what this look saw.
                    previousTick = looked
                    // Always its own 60 marks with the text read (a rule step's 25 were for a direct match).
                    currentMarks = await EyeMarks.collect(display: eyes.screen, goal: goal, png: eyes.png(), limit: host.cloudMarks, unnamed: true)
                    guard live else { return gone }
                    if let currentMarks {
                        EyeHands.registerMarks(currentMarks, scope: hands)
                        lastVisibleLabels = currentMarks.marks.map(\.label)
                        host.setContextWords(lastVisibleLabels)
                    }
                    let versions = eyes.versions()
                    guard let png = eyes.png() else { return .failed(L("화면을 아직 못 받았어.", "No screen yet.")) }
                    // Offline now, or the account ran out: the local model takes over (rule steps never needed either).
                    // A model the user picked stops here instead (cloudUnavailable): nothing else is called.
                    guard let title = host.selectCloud() else { return .failed(host.cloudUnavailable(L("클라우드 모델을 쓸 수 없어", "No cloud model now"))) }
                    let judge = host.modelTitle
                    if judge.contains(" → ") { switched = judge }   // Auto moved on: the result line keeps saying so
                    turns.judged(scope, switched ?? judge)
                    let size = eyes.screen.size
                    lastCrop = (png, CGRect(origin: .zero, size: size))
                    keySeen = versions; shown = versions
                    fed = .keyframe; cost = nil
                    let markNote = currentMarks.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
                    let told = tally.told(context: context, marks: markNote)
                    say("☁︎ " + L("판단하는 중 · ", "Deciding · ") + title)
                    guard live else { return gone }
                    if !hearing.isEmpty || userActed(since: looked) { continue }   // nothing paid yet: look again once quiet
                    if let why = tally.call(cloud: true, limit: host.limit) { return .failed(why) }
                    dropCall()                       // a call still writing lines planned on a screen that went wrong
                    let call = EyeCloudCall(host.decideCloud(png: png, screen: size, goal: goal, note: told))
                    cloudCall = call
                    let arrival = await call.next()   // 7/9: the first finished line, while the model writes on
                    guard live else { return gone }
                    // B2: only a click, a key or a scroll of the user throws away a paid answer, not a hand resting on the mouse.
                    if !hearing.isEmpty || userActed(since: looked) {
                        dropCall()
                        if staleAgain() { return .failed(restless) }   // each thrown-away answer was paid for
                        continue
                    }
                    switch arrival {
                    case .lines(let lines):
                        guard let first = tally.plan(lines) else { continue }
                        a = first
                        callMarks = currentMarks
                    case .failed(let f):
                        if !host.cloudOnline { return .failed(host.cloudUnavailable(L("오프라인이 됐어", "Went offline"))) }
                        if host.cloudFailed(f.message) { continue }   // Auto: that model is greyed out, the next one answers
                        return .failed(L("클라우드 오류 · ", "Cloud error · ") + f.message)
                    case .cancelled: return gone
                    case .over, .stopped: continue
                    }
                } else {
                    guard let fedRes = await feed(eyes, saveClean: !goalBranched) else { return live ? .failed(status) : gone }
                    fed = fedRes.0; cost = fedRes.1
                    guard live else { return gone }
                    guard fed != .nothing || hasCleanCheckpoint else {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        continue
                    }
                    previousTick = looked
                    // W11: never throw away screen memory while speaking — only defer the decision.
                    if !hearing.isEmpty || lastUserInput > looked { continue }
                    if currentMarks == nil {
                        currentMarks = await EyeMarks.collect(display: eyes.screen, goal: goal, png: eyes.png())
                        guard live else { return gone }
                        if let currentMarks {
                            EyeHands.registerMarks(currentMarks, scope: hands)
                            lastVisibleLabels = currentMarks.marks.map(\.label)
                            host.setContextWords(lastVisibleLabels)
                        }
                    }
                    let markNote = currentMarks.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
                    say(L("판단하는 중", "Deciding"))
                    let fresh = fed == .keyframe
                    let told = tally.told(context: context, marks: markNote, full: fresh || !goalBranched)
                    let useClean = !goalBranched && hasCleanCheckpoint
                    branchDirty = true
                    goalBranched = true
                    turns.judged(scope, host.modelTitle)
                    let maxTok = askingMode ? 120 : 64
                    let answer = await Task.detached { [brain] in brain.decide(goal: goal, note: told, maxTokens: maxTok, fromCheckpoint: useClean ? "clean" : nil, restoreAfter: false) }.value
                    guard live else { return gone }
                    if !hearing.isEmpty || lastUserInput > looked { continue }
                    switch answer {
                    case .success(let value): a = value
                    case .failure(let f): return .failed(L("Eye 서버 오류 · ", "Eye server error · ") + f.message)
                    }
                }
                let fresh = fed == .keyframe
                var verified: CGPoint?
                let label = EyeHands.clickLabel(goal)
                if label != nil, a.action == "click", let crop = lastCrop {
                    verified = await EyeHands.namedPoint(goal, png: crop.png, rect: crop.rect)
                    guard live else { return gone }
                }
                lastCrop = nil
                let decision = Int(Date().timeIntervalSince(since) * 1000)
                timing = EyeTiming(kind: usingCloud ? "cloud" : fresh ? "keyframe" : fed == .changes ? "delta" : "warm",
                                   visionMS: cost?.visionMS ?? 0,
                                   prefillMS: (cost?.prefillMS ?? 0) + a.prefillMS, decodeMS: a.decodeMS,
                                   tokens: cost?.tokens ?? 0, decisionMS: decision)
                rekeyOnChange = a.needKeyframe
                let next = tally.next(a, screen: eyes.screen, marks: currentMarks, asking: askingMode, pointing: pointingMode,
                                      cloud: usingCloud, limit: host.limit)
                let proposed: EyeHands.Action
                switch next {
                case .act(let first, let then): proposed = first; bundledSecond = then
                case .point(let rect, let caption, let mark, let shown):
                    timing.write()
                    host.overlay?.showPointer(rect: rect, text: caption, mark: mark)
                    return .shown(shown)
                case .say(let text):
                    timing.write()
                    host.overlay?.showBubble(text: text, on: eyes.screen)
                    if voiceTurn && host.speakAnswers { host.speakAnswer(text) }
                    return .answered(text)
                case .done(let text):
                    timing.write()
                    // 9/9: a cloud done after an action is looked at once more on the settled screen (twice a goal).
                    if usingCloud, tally.check(cloud: true, asking: askingMode, pointing: pointingMode, limit: host.limit) {
                        dropCall()                   // the done's call may still be writing: stop it before the check's
                        await settle(longer: true)
                        guard live else { return gone }
                        if let why = host.verifyBlocked() { return .failed(L("완료 확인 불가 · ", "Could not check it is done · ") + why) }
                        say("☁︎ " + L("끝났는지 확인하는 중", "Checking it is done"))
                        var found: Result<EyeReached, EyeFailure>?   // no picture: the done is believed
                        if let png = eyes.png() { found = await host.verifyCloud(png: png, screen: eyes.screen.size, goal: goal, done: text) }
                        guard live else { return gone }
                        if tally.checked(found) { log(tally.note); keySeen = []; continue }
                    }
                    return .done(text)
                case .ask(let question): timing.write(); return .asked(question)
                case .stop(let why): timing.write(); return .failed(why)
                case .cannot(let raw, let why):
                    timing.write()
                    switch recovery.next(.cannot(why), step: raw, before: tally.lastRan, isDirect: false, cloud: usingCloud) {
                    case .retry(let note): tally.retry(note, forget: false); keySeen = []; continue
                    case .stop(let end): return .failed(end == EyeRecovery.restless ? end : why)
                    }
                case .wait(let invalid):
                    timing.write()
                    say(L("기다림", "Waiting") + (invalid ? L(" (해석 실패)", " (invalid answer)") : ""))
                    if !fresh { keySeen = [] }
                    continue
                }
                let global = verified.map { CGPoint(x: eyes.screen.minX + $0.x, y: eyes.screen.minY + $0.y) }
                if case .mark = proposed {
                    action = proposed
                    summary = Self.name(action)
                } else if let global, let label, EyeHands.matchesLabel(label, at: global) {
                    action = .click(global, right: false, double: false)
                    summary = Self.name(action)
                } else if !fresh, a.point != nil {
                    // A small model can repeat coordinates from a different picture. Reacquire the full view.
                    timing.write()
                    keySeen = []
                    pendingSince = since
                    continue
                } else if label != nil {
                    timing.write()
                    return .failed(L("눌러야 할 대상을 확인하지 못했어.", "Could not verify the requested control."))
                } else {
                    action = proposed
                    summary = a.raw
                }
            }
            // 4/9: a cloud answer comes seconds after the look. The marks are read again just before acting and the chosen
            // one found by its label and role; its new number and box, and the screen from now, are what the checks compare.
            var looks: [Int]?
            if usingCloud, direct == nil, case .mark(let n, _, let right, let double) = action, let seenMarks = currentMarks, let old = seenMarks.mark(n) {
                let now = eyes.versions()
                let latest = await EyeMarks.collect(display: eyes.screen, goal: goal, png: eyes.png(), limit: host.cloudMarks, unnamed: true)
                guard live else { return gone }
                guard let latest, latest.appPID == seenMarks.appPID, let hit = EyeMarks.relocate(old, in: latest) else {
                    timing.write()
                    // No Accessibility access reads no marks either: that ends the goal, as in guardAction (3/9).
                    let why = Self.unsafeStale(action, EyeRecovery.targetChanged) ?? EyeRecovery.targetGone
                    switch recovery.next(.guarded(why), step: EyeRecovery.describe(action), before: tally.lastRan, isDirect: false, cloud: true) {
                    case .retry(let note): tally.retry(note, forget: true); keySeen = []; continue
                    case .stop(let end): return .failed(end)
                    }
                }
                currentMarks = latest
                EyeHands.registerMarks(latest, scope: hands)
                action = .mark(hit.number, label: hit.label, right: right, double: double)
                summary = Self.name(action)
                observed = EyeHands.observe(display: eyes.screen)
                looks = now
            }
            defer { timing.write() }
            let ms = " · \(timing.decisionMS) ms"
            let name = Self.name(action)
            if let why = tally.begin(action, cloud: usingCloud, limit: host.limit) {
                guard why == EyeRecovery.repeating else { return .failed(why) }
                // The same input again: not done twice; the model hears it was done (once, then the goal ends).
                switch recovery.next(.repeated, step: EyeRecovery.describe(action), before: tally.lastRan, isDirect: direct != nil, cloud: usingCloud) {
                case .retry(let note): tally.retry(note, forget: false); keySeen = []; continue
                case .stop(let end): return .failed(end)
                }
            }
            // A rule step is already on the second line; the model's actions add theirs.
            let index = direct != nil ? (stepOffset + step) : (turns.turn(scope)?.understood.count ?? 0)
            if direct == nil { turns.add(scope, EyeStep(Self.describe(action), .doing)) }
            say(Self.describe(action))
            let points: [CGPoint]
            switch action {
            case .drag(let p, let q): points = [p, q]
            case .click(let p, _, _), .unverifiedClick(let p, _, _), .scroll(let p, _): points = [p]
            case .mark(let n, _, _, _):
                if let box = currentMarks?.mark(n)?.box { points = [CGPoint(x: box.midX, y: box.midY)] } else { points = [] }
            default: points = []
            }
            let local = points.map { CGPoint(x: $0.x - eyes.screen.minX, y: $0.y - eyes.screen.minY) }
            let versions = looks ?? (direct == nil ? (local.isEmpty ? lineSeen ?? shown : shown) : before)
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
            if let reason = EyeHands.guardAction(action, scope: hands, seen: observed, check: check, card: { [weak self] open in
                guard let self, self.scope == scope else { return }
                self.cardOpen = open
                if open {
                    cardStart = Date()
                    self.log(L("승인 요청", "Approval requested") + " · " + name)
                    self.turns.progress(scope, .card(Self.describe(action)))
                    self.host.refreshPanel()
                } else if let cardStart { cardTime += Date().timeIntervalSince(cardStart) }
            }) {
                if reason == stale && direct != nil {
                    turns.mark(scope, step: index, .cancelled)
                    return .failed(L("화면이 바뀌어 입력을 취소했어.", "Screen changed. Input cancelled."))
                }
                let reason = usingCloud ? Self.unsafeStale(action, reason) ?? reason : reason
                switch recovery.next(.guarded(reason), step: EyeRecovery.describe(action), before: tally.lastRan, isDirect: direct != nil, cloud: usingCloud) {
                case .retry(let note):
                    turns.mark(scope, step: index, .cancelled)
                    tally.retry(note, forget: usingCloud)
                    keySeen = []
                    continue
                case .stop(let end):
                    turns.mark(scope, step: index, reason == stale ? .cancelled : .failed)
                    if end == EyeRecovery.restless { return .failed(reason == stale ? restless : end) }
                    return .failed(EyeStepCheck.failureLine(stepIndex: index, label: Self.describe(action), why: reason))
                }
            }
            let beforeState = EyeStepCheck.capture(screenChanged: false)
            // 6/9: only before a cloud line with more to come (the local model and rule steps do as before).
            let lineStart = Date()
            let coming = !tally.queue.isEmpty || cloudCall?.more == true   // 7/9: lines still coming count too
            let lineFrom = usingCloud && direct == nil && coming ? eyes.versions() : nil
            let focusBefore = lineFrom != nil ? EyeStepCheck.focusFrame() : nil
            if !acted { acted = true; timing.ttfaMS = Int(Date().timeIntervalSince(started) * 1000) }
            if usingCloud, direct == nil, let call = cloudCall, call.firstActionMS == nil {
                call.firstActionMS = Int(Date().timeIntervalSince(call.started) * 1000); timing.callTTFAMS = call.firstActionMS
            }
            let firstNote = timing.ttfaMS.map { L(" · 첫 행동 \($0) ms", " · first action \($0) ms") } ?? ""
            let result = await EyeHands.perform(action, scope: hands)
            guard self.scope == scope else { return gone }
            timing.approvalMS = Int(cardTime * 1000)
            timing.executed = result.done
            settleMore = usingCloud && result.done
            if result.done { timing.executionMS = Int(Date().timeIntervalSince(since) * 1000) - timing.approvalMS }
            turns.mark(scope, step: index, result.done ? .done : .failed)
            // W13: verify expected post-step signal (app/title/focus/value/screen) within 1.5 s.
            var stepVerificationNote = ""
            var lineUnconfirmed = false
            if result.done {
                let verified = await verifyStep(action, before: beforeState, sinceVersions: looks ?? before, eyes: eyes)
                if case .unconfirmed = verified {
                    stepVerificationNote = L(" (확인 못 함)", " (unconfirmed)")
                    currentMarks = nil
                }
            }
            // Wait for the UI to settle before another decision.
            lastChange = Date()
            log(result.message + stepVerificationNote + ms + firstNote)
            say(result.message + stepVerificationNote + firstNote)
            if result.done {
                recent = (String(goal.prefix(160)), name, Date())
                lastDoneSummaries.append(summary)
                // W13: if this action was the first half of a validated same-target bundle (click/mark+type or cmd+l/cmd+f+type),
                // re-observe fresh AX focus and run full guardAction + perform on sub-step 2 without weakening any safety check.
                // The second half only after the first was confirmed and the user took nothing over meanwhile; it counts
                // as an action of its own.
                if let second = bundledSecond, stepVerificationNote.isEmpty, !userActed(since: looked), tally.beginSecond() {
                    // The first half is recorded as done before the model hears why the second was not.
                    func secondFailed(_ failure: EyeRecovery.Failure) -> EyeRecovery.Verdict {
                        tally.did(action, summary: summary, message: result.message, ran: true, checked: stepVerificationNote)
                        let verdict = recovery.next(failure, step: EyeRecovery.describe(second), before: tally.lastRan, isDirect: false, cloud: true)
                        if case .retry(let note) = verdict { tally.retry(note, forget: true) }
                        return verdict
                    }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard live else { return gone }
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
                            turns.mark(scope, step: secondIdx, .cancelled); keySeen = []; continue
                        }
                        turns.mark(scope, step: secondIdx, .failed)
                        return .failed(EyeStepCheck.failureLine(stepIndex: secondIdx, label: Self.describe(second), why: why2))
                    }
                    let res2 = await EyeHands.perform(second, scope: hands)
                    guard self.scope == scope else { return gone }
                    timing.approvalMS += Int(card2Time * 1000)
                    turns.mark(scope, step: secondIdx, res2.done ? .done : .failed)
                    if !res2.done {
                        if usingCloud, case .retry = secondFailed(.notDone(res2.message, partial: EyeRecovery.midway(second, res2.message))) { keySeen = []; continue }
                        return .failed(EyeStepCheck.failureLine(stepIndex: secondIdx, label: Self.describe(second), why: res2.message))
                    }
                    let verified2 = await verifyStep(second, before: beforeSecondState, sinceVersions: beforeSecond, eyes: eyes)
                    lastDoneSummaries.append(Self.name(second))
                    if case .unconfirmed = verified2 { tally.didSecond(second, checked: L(" (확인 못 함)", " (unconfirmed)")); lineUnconfirmed = true } else { tally.didSecond(second) }
                }
                if direct != nil {
                    step += 1
                    if step >= ruled && !modelled && appendedClauses.isEmpty { return .done(result.message) }
                    if case .openApp(let app) = action { await waitForFront(app) }
                    tally.didRule(action, summary: summary, message: result.message, checked: stepVerificationNote)
                    continue
                }
                if EyeHands.clickLabel(goal) != nil && appendedClauses.isEmpty { return .done(result.message) }
            }
            // 6/9: more lines of this call wait; the next look first compares the screen with what this one expected.
            if result.done, let lineFrom, !tally.queue.isEmpty || cloudCall?.more == true {
                let box = { () -> CGRect? in if case .mark(let n, _, _, _) = action { return currentMarks?.mark(n)?.box }; return nil }()
                lineCheck = EyeLineCheck(versions: lineFrom, at: lineStart, unconfirmed: lineUnconfirmed || !stepVerificationNote.isEmpty,
                                         expected: EyeLineCheck.expected(points: local, box: box, focus: [focusBefore, EyeStepCheck.focusFrame()], screen: eyes.screen))
            }
            // The model hears what happened; a refusal by the user or Esc ends the goal.
            tally.did(action, summary: summary, message: result.message, ran: result.done, checked: stepVerificationNote)
            if !result.done {
                switch recovery.next(.notDone(result.message, partial: EyeRecovery.midway(action, result.message)), step: EyeRecovery.describe(action), before: tally.lastRan,
                                     isDirect: direct != nil, cloud: usingCloud) {
                case .retry(let note): tally.retry(note, forget: usingCloud); keySeen = []; continue
                case .stop(let end):
                    if end == EyeRecovery.restless { return .failed(result.message == stale ? restless : end) }
                    return .failed(EyeStepCheck.failureLine(stepIndex: index, label: Self.describe(action), why: result.message))
                }
            }
        }
        return gone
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
    private func verifyStep(_ action: EyeHands.Action, before: EyeStepState, sinceVersions: [Int], eyes: EyeScreen) async -> EyeStepOutcome {
        let deadline = Date().addingTimeInterval(EyeStepCheck.timeout)
        while Date() < deadline && !Task.isCancelled {
            let after = EyeStepCheck.capture(screenChanged: eyes.needsUpdate(since: sinceVersions))
            let outcome = EyeStepCheck.verify(action: action, before: before, after: after)
            if case .verified = outcome { return outcome }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let final = EyeStepCheck.capture(screenChanged: eyes.needsUpdate(since: sinceVersions))
        return EyeStepCheck.verify(action: action, before: before, after: final)
    }

    // MARK: The user's mouse

    // The user's own mouse pauses a goal; Eye's own events carry MacControl's marker and do not count.
    private var mouseWatch: [Any] = []
    private var lastUserInput = Date.distantPast
    private var lastUserPress = Date.distantPast      // the same without plain mouse moves
    /// Whether the user took over since `looked`: any input for the local model's quarter-second steps; for a cloud step
    /// (seconds of waiting, paid) a click, a key or a scroll only (B2).
    private func userActed(since looked: Date) -> Bool { (usingCloud ? lastUserPress : lastUserInput) > looked }
    private func watchInput() {
        guard mouseWatch.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .otherMouseDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        let seen: (NSEvent, Bool) -> Void = { [weak self] event, local in
            guard let c = self, !EyeHands.isOwn(event) else { return }
            // A click in the app's approval window belongs to the card. Other apps' input still invalidates the action.
            if c.cardOpen && (local || event.type == .mouseMoved) { return }
            if local, c.host.isSubmitting(event) { c.lastUserInput = .distantPast; c.lastUserPress = .distantPast; return }
            c.lastUserInput = Date()
            if event.type != .mouseMoved { c.lastUserPress = c.lastUserInput }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { seen($0, false) }) { mouseWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { seen($0, true); return $0 }) { mouseWatch.append(local) }
    }
    private func stopWatchingInput() { mouseWatch.forEach(NSEvent.removeMonitor); mouseWatch = [] }

    // Until the mouse has been still for 2 s; returns how long it waited (not counted in the goal's time).
    private func waitForQuiet() async -> TimeInterval {
        let start = Date()
        var told = false
        while !hearing.isEmpty || Date().timeIntervalSince(lastUserInput) < EyeHands.resumeAfter {
            if Task.isCancelled { break }
            if !told { say(L("일시정지 · 입력이 끝나면 이어서 해요", "Paused · waiting for input to stop")); told = true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return Date().timeIntervalSince(start)
    }

    /// The front window's control names as the transcriber's hints and hearing correction's words, also between goals.
    private func refreshHints() {
        guard #available(macOS 14.0, *), isOn, let eyes else { return }
        Task { [weak self] in
            guard let snap = await EyeMarks.collect(display: eyes.screen), let self, self.isOn else { return }
            self.lastVisibleLabels = snap.marks.map(\.label)
            self.host.setContextWords(self.lastVisibleLabels)
        }
    }

    // W7: mid-speech early execution of positive, reversible connecting clauses ("사파리 열고 ...") ONLY when card-free
    // (never triggers an approval card mid-speech for sensitive apps) and the user did not type in the last 2 seconds.
    public func handleEarlyClause(turnID: UUID, text: String) {
        activeVoiceTurnID = turnID
        guard #available(macOS 14.0, *), state == .idle, !locked, earlyTask == nil, let eyes,
              AICapabilities.rule(EyeHands.account, .apps) == .on,
              Date().timeIntervalSince(lastUserInput) >= 2.0 else { return }
        guard let intent = EyeSpeech.earlyAction(clause: text, isApp: { EyeApps.shared.knows($0) }) else { return }
        if let prev = earlyDone, prev.turnID == turnID, prev.intents.contains(intent) { return }
        guard case .act(let act) = EyeHands.plan(intent, display: eyes.screen) else { return }
        // Never trigger a mid-speech approval card: skip sensitive/blocked apps or non-card-free actions.
        guard EyeHands.isCardFreeEarly(act) else { return }
        let label = Self.describe(intent)
        earlyTask = Task { [weak self] in
            defer { Task { @MainActor in self?.earlyTask = nil } }
            guard let self, self.state == .idle else { return }
            let earlyScope = EyeHands.begin(room: self.room, speed: self.host.speed, stop: {}, note: { _ in })
            defer { EyeHands.finish(earlyScope) }
            let obs = EyeHands.observe(display: eyes.screen)
            guard EyeHands.guardAction(act, scope: earlyScope, seen: obs, check: { nil }, card: { _ in }) == nil else { return }
            let res = await EyeHands.perform(act, scope: earlyScope)
            guard res.done else { return }
            if var prev = self.earlyDone, prev.turnID == turnID {
                prev.intents.append(intent); prev.labels.append(label); prev.at = Date(); self.earlyDone = prev
            } else {
                self.earlyDone = (turnID, [intent], [label], Date())
            }
            if case .openApp(let app) = act { await self.waitForFront(app); self.triggerVision(priority: .appChange) }
        }
    }

    // W7: speculative decide on clean checkpoint C (restore_after=true, never executes) when speech pauses briefly.
    public func startSpeculativeDecide(turnID: UUID, text: String) {
        activeVoiceTurnID = turnID
        guard #available(macOS 14.0, *), !usingCloud, state == .idle, hasCleanCheckpoint, !branchDirty, !locked, let eyes else { return }
        let clauses = EyeIntents.parse(text, isApp: { EyeApps.shared.knows($0) })
        guard clauses.contains(where: { if case .model = $0.intent { return true }; return false }) else { return }
        specTask?.cancel()
        specTask = Task { [weak self] in
            guard let self, self.state == .idle, self.hasCleanCheckpoint, !self.branchDirty else { return }
            let snap = await EyeMarks.collect(display: eyes.screen, goal: text, png: eyes.png())
            guard !Task.isCancelled, self.state == .idle else { return }
            let markNote = snap.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
            let ans = await Task.detached { [brain = self.brain] in
                brain.decide(goal: text, note: markNote, maxTokens: 64, fromCheckpoint: "clean", restoreAfter: true)
            }.value
            guard !Task.isCancelled, self.state == .idle, case .success(let value) = ans else { return }
            self.speculative = (turnID, text, value, snap, Date())
        }
    }

    // After opening an app the next step waits for it in front (at most 3 s), then for its window to be drawn.
    private func waitForFront(_ app: String) async {
        let until = Date().addingTimeInterval(3)
        while Date() < until, !Task.isCancelled, !EyeHands.isFront(app) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let drawn = Date().addingTimeInterval(1.5)
        while Date() < drawn, !Task.isCancelled, Date().timeIntervalSince(lastChange) < 0.3 { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    // Briefly settle (at most one capture interval): an action's result is shown once, not half-drawn. After a cloud
    // action (4/9) up to 1.5 s more while the screen still changes: its next answer takes seconds and should see the end.
    private func settle(longer: Bool = false) async {
        let until = Date().addingTimeInterval(longer ? 1.75 : 0.25)
        while Date() < until, Date().timeIntervalSince(lastChange) < 0.12, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    enum Fed { case keyframe, changes, nothing }
    nonisolated static let maxCrops = 3

    // A keyframe when there is none, the conversation is full, more changed than the model can follow in parts, or more
    // parts than one change message takes; else the changed parts only. nil: it failed (said in the panel).
    @available(macOS 14.0, *)
    private func feed(_ eyes: EyeScreen, saveClean: Bool = false) async -> (Fed, EyeFeed?)? {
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
            case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return nil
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
        case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return nil
        case .success(let fed):
            lastCrop = crops.first
            shown = versions
            rekeyOnChange = fed.needKeyframe
            if saveClean { hasCleanCheckpoint = true; cleanShown = versions }
            return (.changes, fed)
        }
    }
}
