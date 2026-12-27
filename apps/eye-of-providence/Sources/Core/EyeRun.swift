import AppKit
// A goal's loop: wait for the screen to settle, show the model what changed (a keyframe when the model cannot point
// inside changes or much changed, else only the changed parts), take one action, repeat until done, ask, Esc, the
// action limit or the time limit. With no goal the model is not asked at all.
@MainActor public final class EyeRun {
    public enum State: Equatable { case off, loading, idle, working, failed(String) }

    unowned let host: any EyeRunHost
    let brain: any EyeBrain

    /// EyeController owns the run and outlives its callbacks.
    init(host: any EyeRunHost, brain: any EyeBrain) {
        self.host = host
        self.brain = brain
        EyeTiming.queue.async { EyeTrace.prune(in: EyeTrace.directory) }
    }

    var state: State {
        get { host.state }
        set { host.state = newValue }
    }
    var isOn: Bool { host.isOn }
    var hearing: String { host.hearing }
    var usingCloud: Bool { host.usingCloud }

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

    var hands: UUID?
    private var draining: Task<Void, Never>?
    func log(_ line: String) {
        if let scope { _ = host.record?(scope, nil, line) }
    }
    public internal(set) var status = ""
    /// Every request and its one result: the panel's three lines.
    public internal(set) var turns = EyeTurns()
    var room: UUID?                     // the Eye chat
    var goalText = ""
    private var asked: (goal: String, question: String, at: Date)?
    private var pendingHearing: (candidate: String, at: Date)?   // W10: ambiguous hearing confirmation ("Safari 말이야?")
    public internal(set) var lastVisibleLabels: [String] = []                 // W10: latest AX/OCR labels for hearing correction
    private var screen: AnyObject?              // EyeScreen (macOS 14+)
    var rekeyOnChange = false
    var lastCrop: (png: Data, rect: CGRect)?
    var keySeen: [Int] = []             // tile versions at the last keyframe
    var shown: [Int] = []               // tile versions of what the model has seen
    var hasCleanCheckpoint = false      // W11: clean screen-only memory C exists on the server
    var choiceUnsupported = false       // F8: the engine answered once that it has no multiple choice
    var branchDirty = false             // W11: a goal branch is active; pause background updates until C restores
    var cleanShown: [Int] = []          // tile versions stored inside clean checkpoint C
    var visionTask: Task<Void, Never>?  // W11: always-on background vision loop (<= 0.2 Hz + events)
    var restoreTask: Task<Void, Never>? // W11: restores clean C 2 s after a goal ends
    var lastBgFeed = Date.distantPast
    var unit: Double = 32               // points per model token side (keyframe)
    var pendingSince: Date?
    var cardOpen = false
    var lastChange = Date.distantPast
    private var goalTask: Task<Void, Never>?
    public internal(set) var scope: UUID?
    var generation = 0                  // W7: bumps on stop/replace/correction so stale inference is dropped
    var appendedClauses: [(text: String, intent: EyeIntent)] = []   // W7: mid-flight "그리고 ..." additions
    var lastDoneSummaries: [String] = []                            // W7: completed steps carried on steer
    var earlyDone: (turnID: UUID, intents: [EyeIntent], labels: [String], at: Date)? // W7: executed mid-speech
    var earlyTask: Task<Void, Never>?                                                // W7: in-flight early execution
    var activeVoiceTurnID: UUID?                                                     // W7: current voice turn ID
    var speculative: (turnID: UUID, text: String, answer: EyeAnswer, marks: EyeMarkSnapshot?, at: Date)?
    var specTask: Task<Void, Never>?
    var aheadTask: Task<Void, Never>?   // F10: the Mac's choice judged while the user still speaks (EyeAhead)
    var lastWords: Date?                // M2: when the words of the speech just heard last changed (its end)
    var recent: (goal: String, action: String, at: Date)?
    static func name(_ action: EyeHands.Action) -> String { EyeGoalState.name(action) }

    public func instructionsChanged() { rekeyOnChange = true }
    public func speechStarted() { refreshHints(); triggerVision(priority: .speechStart) }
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
    var eyes: EyeScreen? { screen as? EyeScreen }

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
                // V8: the hints 300 ms after the switch, when the new window has drawn its controls.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self?.refreshHints()
                }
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
        if state == .idle, !usingCloud, !brain.isOn { host.turnOff(why: L("화면 모델이 꺼졌어요.", "The screen model stopped.")) }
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
        case .off: return L("The Eye가 꺼져 있어요. 패널의 켜기를 눌러 주세요.", "The Eye is off. Press Turn On in the panel.")
        case .failed(let why): return L("The Eye가 멈춰 있어요: ", "The Eye stopped: ") + why
        case .loading: return L("아직 켜는 중이에요. 준비되면 다시 말해 주세요.", "Still starting. Say it again once ready.")
        case .idle, .working: break
        }
        if locked { return L("화면이 잠겨 있어요.", "The screen is locked.") }
        if !host.handsOn { return L("The Eye의 손(마우스·키보드)이 꺼져 있어요. Eye of Providence 설정에서 켜 주세요.", "The Eye's hands (mouse and keyboard) are off. Turn them on in Eye of Providence Settings.") }
        if room == nil { return L("The Eye 기록을 열지 못했어요.", "The Eye history is unavailable.") }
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
            case .failed, .stopped, .partial, .unverified, .waitingForUser: good = false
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
        case .siteSearch(let words, let site): return L("\(site)에서 검색 ", "Search \(site) for ") + "\"" + words + "\""
        case .toggle(let name, let on): return EyeSystem.title(name) + (on ? L(" 켜기", " on") : L(" 끄기", " off"))
        case .again: return L("한 번 더", "Once more")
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
        case .answer, .ask: return L("답하기", "Answer")
        case .clear: return L("지우기", "Clear")
        case .styleOverlay: return L("표시 색 변경", "Change overlay color")
        case .stop: return L("멈추기", "Stop")
        case .declined: return L("안 함", "Not doing it")
        case .model(let text): return L("화면 보고: ", "From the screen: ") + String(text.prefix(40))
        }
    }

    private func run(_ goal: String, turn scope: UUID, context: String, voiceTurnID: UUID? = nil) {
        var initialClauses = EyeIntents.parse(goal, isApp: { EyeApps.shared.knows($0) })
        // F3: "한 번 더" repeats the last request the rules did alone, within a minute; else the model reads it.
        if initialClauses.count == 1, case .again = initialClauses[0].intent {
            initialClauses = lastRule.flatMap { Date().timeIntervalSince($0.at) < 60 ? $0.clauses : nil } ?? [(goal, .model(goal))]
        } else if Self.repeatable(initialClauses) {
            lastRule = (initialClauses, Date())
        }
        if let only = initialClauses.first, initialClauses.count == 1 {
            switch only.intent {
            case .answer(let value):
                earlyDone = nil; speculative = nil
                let answer = value == "time" ? DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short) : value
                turns.understood(scope, [EyeStep(Self.describe(only.intent), .done)])
                if turns.turn(scope)?.voice == true, host.speakAnswers { host.speakAnswer(answer) }
                return finish(scope, .answered(answer))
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
        pointer.release()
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
        case .setting(let name, let on): return EyeSystem.title(name) + (on ? L(" 켜기", " on") : L(" 끄기", " off"))
        case .media(let key): return EyeSystem.title(key)
        }
    }

    // MARK: The user's mouse (watched in EyeSettle.swift)

    // The user's own mouse pauses a goal; Eye's own events carry MacControl's marker and do not count.
    var mouseWatch: [Any] = []
    var lastRule: (clauses: [(text: String, intent: EyeIntent)], at: Date)?
    /// A request the rules do alone and that may run twice: no quitting, closing, typing or answering.
    nonisolated static func repeatable(_ clauses: [(text: String, intent: EyeIntent)]) -> Bool {
        !clauses.isEmpty && clauses.allSatisfy {
            switch $0.intent {
            case .key, .scroll, .newTab, .back, .forward, .reload, .open, .switchTo, .url, .search, .siteSearch: return true
            default: return false
            }
        }
    }
    var pointer = EyePointer()
    var lastUserInput = Date.distantPast
    var lastUserPress = Date.distantPast      // the same without plain mouse moves
}
