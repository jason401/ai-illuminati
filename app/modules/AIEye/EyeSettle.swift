import AppKit
import AIAccounts
import AILocalization

// EyeRun's waits (split out of EyeRun.swift, P3): the user's own input pauses a goal, the screen settles before the
// next look, an opened app comes to the front; and what runs while the user still speaks (early clause, speculation).
/// H11 · Kamil K11 / josh J11: pure notification-based settle decision of (AX event times, screen-change times, now).
/// After the first AX notification: wait until 80 ms without one (and without a screen change), at most 600 ms after
/// the first notification. Without any AX notification: fall back to screen-change quietness, capped at 1.5 s.
struct EyeSettleRule {
    static let quiet: TimeInterval = 0.08
    static let maxAfterAX: TimeInterval = 0.60
    static let maxFallback: TimeInterval = 1.50
    static let initialWait: TimeInterval = 0.15
    static let poll: TimeInterval = 0.015

    enum Reason: String, Equatable { case axQuiet, axCap, screenQuiet, timeout }
    enum Decision: Equatable { case wait, settled(Reason) }

    static func decide(eventTimes: [TimeInterval], screenChangeTimes: [TimeInterval], now: TimeInterval,
                       started: TimeInterval = 0, initialWait: TimeInterval = initialWait,
                       quiet: TimeInterval = quiet, maxAfterAX: TimeInterval = maxAfterAX,
                       maxWait: TimeInterval = maxFallback) -> Decision {
        let eps: TimeInterval = 1e-9
        if now - started + eps >= maxWait { return .settled(.timeout) }
        let ax = eventTimes.filter { $0 >= started - eps && $0 <= now + eps }
        let screen = screenChangeTimes.filter { $0 <= now + eps && $0 >= started - quiet - eps }
        if let firstAX = ax.first, let lastAX = ax.last {
            if now - firstAX + eps >= maxAfterAX { return .settled(.axCap) }
            let lastActivity = max(lastAX, screen.last ?? lastAX)
            return now - lastActivity + eps >= quiet ? .settled(.axQuiet) : .wait
        }
        if let lastScreen = screen.last {
            if now - lastScreen + eps >= quiet && (lastScreen > started + eps || now - started + eps >= initialWait) {
                return .settled(.screenQuiet)
            }
            return .wait
        }
        return now - started + eps >= initialWait ? .settled(.screenQuiet) : .wait
    }
}

/// H13: whose the pointer is (josh J14). Eye takes it at its first action of a goal and gives it back at the end.
struct EyePointer {
    static let travel: CGFloat = 6
    private(set) var owned = false
    private var moved: CGFloat = 0
    /// One user event (`move` for a plain mouse move): whether it counts as the user's input.
    mutating func user(move: CGVector?) -> Bool {
        guard let move else { return true }
        guard owned else { return false }
        moved += hypot(move.dx, move.dy)
        guard moved >= Self.travel else { return false }
        moved = 0
        return true
    }
    mutating func take() { owned = true; moved = 0 }
    mutating func release() { owned = false; moved = 0 }
}

extension EyeRun {
    // MARK: The user's mouse

    /// Whether the user took over since `looked`: any input for the local model's quarter-second steps; for a cloud step
    /// (seconds of waiting, paid) a click, a key or a scroll only (B2).
    func userActed(since looked: Date) -> Bool { (usingCloud ? lastUserPress : lastUserInput) > looked }
    func watchInput() {
        guard mouseWatch.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .otherMouseDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        let seen: (NSEvent, Bool) -> Void = { [weak self] event, local in
            guard let c = self, !EyeHands.isOwn(event) else { return }
            // A click in the app's approval window belongs to the card. Other apps' input still invalidates the action.
            if c.cardOpen && (local || event.type == .mouseMoved) { return }
            if local, c.host.isSubmitting(event) { c.lastUserInput = .distantPast; c.lastUserPress = .distantPast; return }
            // H13: before Eye's first action the mouse is the user's and moving it pauses nothing; from it on, a move
            // of 6 pt is the user taking over. A press, a key or a scroll always is.
            let move = event.type == .mouseMoved ? CGVector(dx: event.deltaX, dy: event.deltaY) : nil
            guard c.pointer.user(move: move) else { return }
            c.lastUserInput = Date()
            if move == nil || c.pointer.owned { c.lastUserPress = c.lastUserInput }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { seen($0, false) }) { mouseWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { seen($0, true); return $0 }) { mouseWatch.append(local) }
    }
    func stopWatchingInput() { mouseWatch.forEach(NSEvent.removeMonitor); mouseWatch = [] }

    // Until the mouse has been still for 2 s; returns how long it waited (not counted in the goal's time).
    func waitForQuiet() async -> TimeInterval {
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
    func refreshHints() {
        guard #available(macOS 14.0, *), isOn, let eyes else { return }
        Task { [weak self] in
            guard let snap = await EyeMarks.collect(display: eyes.screen), let self, self.isOn else { return }
            self.lastVisibleLabels = snap.marks.map(\.label)
            self.host.setContextWords(EyeHints.words(labels: self.lastVisibleLabels, apps: EyeHints.apps()))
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

    // After opening an app the next step waits for it in front (at most 3 s), then settles via AX notifications + screen watch.
    func waitForFront(_ app: String) async {
        let until = Date().addingTimeInterval(3)
        while Date() < until, !Task.isCancelled, !EyeHands.isFront(app) { try? await Task.sleep(nanoseconds: 50_000_000) }
        guard !Task.isCancelled else { return }
        _ = await settleWithObserver(longer: true)
    }

    // H11: notification-based settle (AXObserver on the front app: 80 ms quiet after first event, at most 600 ms;
    // with no AX notifications, fall back to screen-change watch up to 1.5 s). Keeps the cloud's 1.5 s cap.
    func settle(longer: Bool = false) async {
        _ = await settleWithObserver(longer: longer)
    }

    /// Runs H11 settle and reports whether any AX event or screen change was observed while settling.
    @discardableResult
    func settleWithObserver(longer: Bool = false) async -> Bool {
        let observer = MacAXObserver()
        defer { observer.stop() }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { _ = observer.watch(pid: pid) }
        let started = ProcessInfo.processInfo.systemUptime
        let startDate = Date()
        var prevScreen = lastChange
        var prevWebAX = MacWebAX.shared.lastChange
        var screenTimes: [TimeInterval] = []
        let sinceLast = startDate.timeIntervalSince(max(prevScreen, prevWebAX))
        if sinceLast < EyeSettleRule.quiet {
            screenTimes.append(started - max(0, sinceLast))
        }
        let initialWait: TimeInterval = longer ? EyeSettleRule.initialWait : (sinceLast < EyeSettleRule.quiet ? EyeSettleRule.quiet : 0)
        var sawChange = false
        while !Task.isCancelled {
            if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != observer.watchedPID {
                _ = observer.watch(pid: pid)
            }
            let now = ProcessInfo.processInfo.systemUptime
            if lastChange != prevScreen {
                prevScreen = lastChange
                screenTimes.append(now)
                sawChange = true
            }
            if MacWebAX.shared.lastChange != prevWebAX {
                prevWebAX = MacWebAX.shared.lastChange
                observer.record(now)
                sawChange = true
            }
            if !observer.eventTimes.isEmpty { sawChange = true }
            if case .settled = EyeSettleRule.decide(eventTimes: observer.eventTimes, screenChangeTimes: screenTimes,
                                                    now: now, started: started, initialWait: initialWait,
                                                    maxWait: EyeSettleRule.maxFallback) {
                break
            }
            try? await Task.sleep(nanoseconds: UInt64(EyeSettleRule.poll * 1_000_000_000))
        }
        return sawChange
    }
}
