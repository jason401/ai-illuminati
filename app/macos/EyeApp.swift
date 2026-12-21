import AppKit
import Combine
import Carbon.HIToolbox
import AIAccounts
import AILocalization
@preconcurrency import AIRuntime
import AIIntegrations

// Eye of Providence: ⌃Space anywhere (⌥⌘E too) opens a small panel at the top of the screen, as Skydive does; a goal
// said or typed there is done by the small vision model on this Mac (AIRuntime's EyeEngine) looking at the screen
// (AIIntegrations' EyeScreen) and acting through MacControl's checks (EyeHands). This file only connects them: the
// goal's loop, the ears (EyeVoice) and the panel.
//
// Voice: while the panel is up and Eye is on, the microphone listens unless muted (the mic button, ⌘D). A finished
// sentence is the goal; one said while a goal runs replaces it; "멈춰", "그만" or "stop" alone stops it. The user's own
// mouse pauses a goal until it has been still for 2 seconds.
//
// A goal's loop: wait for the screen to settle, show the model what changed (a keyframe when the model cannot point
// inside changes or much changed, else only the changed parts), take one action, repeat until done, ask, Esc, the
// action limit or the time limit. With no goal the model is not asked at all.
// No text, window metadata, audio, coordinates or images. Keep the current and previous 2 MiB on this Mac.
struct EyeTiming: Encodable {
    let kind: String
    let visionMS, prefillMS, decodeMS, tokens, decisionMS: Int
    var executionMS: Int?
    var approvalMS = 0
    var executed = false
    static let queue = DispatchQueue(label: "eye.timing", qos: .utility)
    func write() {
        Self.queue.async {
            let folder = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Logs/AI Illuminati")
            let file = folder.appendingPathComponent("eye.jsonl")
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 >= 2_097_152 {
                    let old = folder.appendingPathComponent("eye.previous.jsonl")
                    if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
                    try fm.moveItem(at: file, to: old)
                }
                if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: JSONEncoder().encode(self) + Data([10]))
            } catch { NSLog("Eye timing log unavailable") }
        }
    }
}

@MainActor final class EyeController: ObservableObject {
    static let shared = EyeController()
    enum State: Equatable { case off, loading, idle, working, failed(String) }
    @Published private(set) var state = State.off { didSet { panel.refresh(); updateEars(); onState?(isOn) } }
    var record: ((UUID, String?, String) -> UUID?)?
    var onState: ((Bool) -> Void)?
    var busy: Bool { state == .working || state == .loading || pulling != nil || installing }
    @Published private(set) var installing = false
    @Published private(set) var execute = false
    @Published var display = UserDefaults.app.integer(forKey: "eyeDisplay") {
        didSet { UserDefaults.app.set(display, forKey: "eyeDisplay") }
    }
    @Published var limit = EyeController.actionLimit(UserDefaults.app.integer(forKey: "eyeLimit")) {
        didSet { UserDefaults.app.set(limit, forKey: "eyeLimit") }
    }
    nonisolated static func actionLimit(_ n: Int) -> Int { (1...15).contains(n) ? n : 15 }
    @Published var shortcut = UserDefaults.app.integer(forKey: "eyeShortcut") {
        didSet {
            UserDefaults.app.set(shortcut, forKey: "eyeShortcut")
            hotKeys.forEach { UnregisterEventHotKey($0) }
            hotKeys.removeAll()
            installHotKey()
            panel.refresh()
        }
    }
    func setExecution(_ enabled: Bool) {
        guard state != .working else { return }
        execute = enabled
        AICapabilities.set(enabled ? .ask : .off, for: EyeHands.account, .input)
        panel.refresh()
    }
    private var hands: UUID?
    private var draining: Task<Void, Never>?
    private let powerQueue = DispatchQueue(label: "eye.power")
    private var startup: DebateCancellation?
    private var micKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private func log(_ line: String) {
        if let scope { _ = record?(scope, nil, line) }
    }
    private(set) var status = ""
    private(set) var last = ""
    private var screen: AnyObject?              // EyeScreen (macOS 14+)
    private var rekeyOnChange = false
    private var keySeen: [Int] = []             // tile versions at the last keyframe
    private var shown: [Int] = []               // tile versions of what the model has seen
    private var unit: Double = 32               // points per model token side (keyframe)
    private var pendingSince: Date?
    private var cardOpen = false
    private var lastChange = Date.distantPast
    private var goalTask: Task<Void, Never>?
    private var scope: UUID?
    private var lastPoint: CGPoint?             // display points the current action points at
    lazy var panel = EyePanel(controller: self)
    static let goalTime: TimeInterval = 180

    var isOn: Bool { state != .off && !{ if case .failed = state { return true }; return false }() }

    // MARK: Hot key

    // ⌃Space as Skydive; ⌥⌘E stays for a Mac where ⌃Space is another app's or macOS's (the input source shortcut).
    private var hotKeys: [EventHotKeyRef] = []
    private var controlSpaceRegistered = false
    private(set) var controlSpaceTaken = false
    func installHotKey() {
        guard hotKeys.isEmpty else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        if handler == nil {
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var key = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x4559_4550 else { return OSStatus(eventNotHandledErr) }
                let mic = key.id == 4
                DispatchQueue.main.async {
                    let panel = EyeController.shared.panel
                    if mic { if panel.isVisible { panel.voicePressed() } } else { panel.toggle() }
                }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let keys = [(kVK_Space, controlKey), (kVK_ANSI_E, cmdKey | optionKey), (kVK_Space, controlKey | optionKey)]
        for (id, (key, modifiers)) in keys.enumerated() where id == 1 || id == shortcut {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: 0x4559_4550, id: UInt32(id + 1)),   // 'EYEP'
                                             GetApplicationEventTarget(), 0, &ref)
            if let ref { hotKeys.append(ref) }
            if id == 0 { controlSpaceRegistered = status == noErr && ref != nil }
        }
        checkControlSpace()
    }

    /// macOS takes ⌃Space before any app while "Select the previous input source" is on; the panel then says so.
    func checkControlSpace() {
        // Read only, from macOS's own settings (not the app's): no UserDefaults suite.
        let symbolic = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        controlSpaceTaken = shortcut == 0 && (!controlSpaceRegistered || EyeHands.systemTakesControlSpace(symbolic))
    }

    // MARK: On and off

    func say(_ text: String) { status = text; panel.refresh() }

    func turnOn() {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        guard #available(macOS 14.0, *) else { state = .failed(L("Eye of Providence는 macOS 14 이상에서 쓸 수 있어요.", "Eye of Providence needs macOS 14 or later.")); return }
        state = .loading
        say(L("켜는 중", "Starting"))
        let token = DebateCancellation()
        startup = token
        watchDisplay()
        powerQueue.async {
            let why = EyeEngine.start(cancellation: token) { text in
                Task { @MainActor in if EyeController.shared.startup === token { EyeController.shared.say(text) } }
            }
            Task { @MainActor in
                let me = EyeController.shared
                guard me.startup === token else { return }
                me.startup = nil
                if let why { me.turnOff(why: why); return }
                me.startScreen()
            }
        }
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
    }

    private func resetDisplay() {
        stopGoal(L("화면 환경이 바뀌어 목표를 중단했어요.", "Display environment changed. Goal stopped."))
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        shown = []; keySeen = []
        state = .loading
        guard suspended.isEmpty else { return say(L("화면을 기다리는 중", "Waiting for display")) }
        if startup == nil { startScreen() }
    }

    private func startScreen() {
        guard #available(macOS 14.0, *), suspended.isEmpty else { return }
        let eyes = EyeScreen()
        eyes.changed = { [weak eyes] _ in
            let at = Date()
            Task { @MainActor in
                let c = EyeController.shared
                guard let eyes, c.eyes === eyes else { return }
                if c.pendingSince == nil { c.pendingSince = at }
                c.lastChange = at
            }
        }
        eyes.ended = { [weak eyes] why in Task { @MainActor in
            guard let eyes, EyeController.shared.eyes === eyes else { return }
            EyeController.shared.turnOff(why: L("화면 캡처가 멈췄어요: ", "Screen capture stopped: ") + why)
        } }
        screen = eyes
        Task {
            do {
                let id = display == 0 ? CGMainDisplayID() : CGDirectDisplayID(clamping: display)
                try await eyes.start(displayID: id)
                guard self.eyes === eyes else { eyes.stop(); return }
                keySeen = []; shown = []; pendingSince = nil
                watchInput()
                state = .idle
                panel.place()
                say(L("준비됨 · 할 일을 말하거나 쓰세요", "Ready · say or type a goal"))
            } catch {
                guard self.eyes === eyes else { return }
                turnOff(why: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
    }

    func turnOff(why: String? = nil) {
        stopGoal(L("꺼짐", "Turned off"))
        stopWatchingInput()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        suspended.removeAll()
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        startup?.cancel()
        startup = nil
        powerQueue.async {
            if EyeEngine.isOn { EyeEngine.stop() }
            LocalWatch.shared.refresh()
        }
        state = why.map { .failed($0) } ?? .off
        say(why ?? L("꺼짐", "Off"))
    }

    // MARK: A goal

    func run(_ goal: String) {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, state == .idle, goalTask == nil, scope == nil else { return }
        guard EyeEngine.isOn else { return turnOff(why: L("Eye 모델이 꺼졌어요.", "The Eye model stopped.")) }
        state = .working
        last = ""
        let scope = UUID()
        self.scope = scope
        pendingSince = nil
        let room = record?(scope, goal, execute ? L("실행", "Execute") : L("보기만", "Observe only"))
        if execute {
            guard let room else { return stopGoal(L("기록을 열지 못했어요.", "History unavailable.")) }
            hands = EyeHands.begin(room: room, stop: { Task { @MainActor in
                let c = EyeController.shared
                if c.scope == scope { c.stopGoal(L("사용자가 멈춤", "Stopped by the user")) }
            } }, note: { line in Task { @MainActor in
                let c = EyeController.shared
                guard c.scope == scope else { return }
                c.last = line
                c.panel.refresh()
            } })
        }
        // Esc stops the goal from the start, not only once MacControl holds the mouse (its own Esc watch begins with the first action).
        let esc: (NSEvent) -> Void = { event in
            if event.keyCode == UInt16(kVK_Escape), !EyeHands.isOwn(event), EyeController.shared.scope == scope {
                EyeController.shared.stopGoal(L("사용자가 멈춤", "Stopped by the user"))
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: esc) { escWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { esc($0); return $0 }) { escWatch.append(local) }
        // A replaced goal's last request to the engine finishes first, so the two never mix in the model's conversation.
        let pending = draining
        goalTask = Task {
            await pending?.value
            guard self.scope == scope, !Task.isCancelled else { return }
            self.draining = nil
            self.keySeen = []
            self.shown = []
            self.rekeyOnChange = false
            await self.loop(goal, scope: scope)
        }
    }

    /// A sentence said while a goal runs replaces it; the model starts again from a keyframe, without the old goal.
    func replace(with goal: String) {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }
        guard state == .working, goalTask != nil else { return run(goal) }
        stopGoal(L("새 목표로 바꿈", "Replaced by a new goal"))
        run(goal)
    }

    private var escWatch: [Any] = []
    func stopGoal(_ why: String) {
        guard let scope else { return }
        say(why)
        end(scope)
    }

    // The goal's end, whoever comes first (its loop, Esc, Off); a later goal's scope is never touched.
    private func end(_ scope: UUID) {
        guard self.scope == scope else { return }
        log(status)
        draining = goalTask
        goalTask?.cancel()
        goalTask = nil
        if let hands { EyeHands.finish(hands) }
        hands = nil
        cardOpen = false
        self.scope = nil
        lastPoint = nil
        escWatch.forEach(NSEvent.removeMonitor)
        escWatch = []
        if state == .working { state = .idle }
    }

    private func loop(_ goal: String, scope: UUID) async {
        guard #available(macOS 14.0, *), let eyes else { return end(scope) }
        let started = Date()
        var note = "", waits = 0, actions = 0, done: [String] = []
        defer { end(scope) }
        var live: Bool { self.scope == scope && !Task.isCancelled }
        var paused: TimeInterval = 0
        var previousTick = Date.distantPast
        while live {
            if Date().timeIntervalSince(started) - paused > Self.goalTime { return say(L("시간이 다 됐어요 (3분).", "Out of time (3 min).")) }
            paused += await waitForQuiet()
            guard live else { return }
            guard Date().timeIntervalSince(previousTick) >= 1, eyes.needsUpdate(since: shown) || keySeen.isEmpty else {
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }
            let looked = Date()
            await settle()
            guard live else { return }
            if lastUserInput > looked { continue }
            let observed = hands == nil ? nil : EyeHands.observe(display: eyes.screen)
            let since = max(started, pendingSince ?? looked)
            pendingSince = nil
            guard let (fed, cost) = await feed(eyes), live else { return }
            guard let cost, fed != .nothing else {
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }
            previousTick = looked
            if lastUserInput > looked { keySeen = []; continue }
            say(L("생각하는 중", "Thinking"))
            // A keyframe starts the model's conversation again: the goal and what was done so far go with it.
            let fresh = fed == .keyframe
            let asked = fresh || (actions == 0 && waits == 0) ? goal : nil
            let told = (fresh && !done.isEmpty ? "Done so far: " + done.joined(separator: "; ") + "\n" : "") + note
            let answer = await Task.detached { EyeEngine.decide(goal: asked, note: told) }.value
            guard live else { return }
            if lastUserInput > looked { keySeen = []; continue }
            guard case .success(let a) = answer else {
                if case .failure(let f) = answer { say(L("Eye 서버: ", "Eye server: ") + f.message) }
                return
            }
            let decision = Int(Date().timeIntervalSince(since) * 1000)
            var timing = EyeTiming(kind: fresh ? "keyframe" : "delta", visionMS: cost.visionMS,
                                   prefillMS: cost.prefillMS + a.prefillMS, decodeMS: a.decodeMS,
                                   tokens: cost.tokens, decisionMS: decision)
            defer { timing.write() }
            rekeyOnChange = a.needKeyframe
            let ms = " · \(decision) ms"
            switch a.action {
            case "done": return say(L("끝: ", "Done: ") + (a.text ?? "") + ms)
            case "ask": return say(L("질문: ", "Question: ") + (a.text ?? "") + ms)
            case "wait":
                waits += 1
                say(L("기다림", "Waiting") + (a.valid ? "" : L(" (알아들을 수 없는 답)", " (an answer that did not fit)")) + ms)
                if waits > 6 { return say(L("할 일을 찾지 못해 멈췄어요.", "Found nothing to do; stopped.")) }
                try? await Task.sleep(nanoseconds: 600_000_000)
                note = ""
                continue
            default: break
            }
            guard actions < limit else { return say(L("행동 \(limit)번을 넘어서 멈췄어요.", "Stopped after \(limit) actions.")) }
            guard let action = self.action(a, eyes) else {
                note = L("그 행동은 할 수 없어요.", "That action cannot be done.")
                continue
            }
            actions += 1
            say(a.raw + ms)
            guard let hands else {
                last = L("제안", "Proposed") + " · " + a.raw
                log(L("제안", "Proposed") + " · " + a.action + ms)
                return say(L("보기만 · 실행하지 않았어요", "Observe only · no input sent"))
            }
            guard let observed else { return }
            let point = lastPoint
            let stale = L("화면이 바뀌어 다시 확인해요.", "Screen changed. Checking again.")
            var cardStart: Date?
            var cardTime: TimeInterval = 0
            let check: () -> String? = { [weak self] in
                guard let self, self.scope == scope, self.eyes === eyes,
                      self.lastUserInput <= looked, Date().timeIntervalSince(started) - paused < Self.goalTime else { return stale }
                if let point { return eyes.changed(at: point, since: self.shown) ? stale : nil }
                return eyes.share(since: self.shown) > 0.02 ? stale : nil
            }
            if let reason = EyeHands.guardAction(action, scope: hands, seen: observed, check: check, card: { [weak self] open in
                guard let self, self.scope == scope else { return }
                self.cardOpen = open
                if open {
                    cardStart = Date()
                    self.log(L("승인 요청", "Approval requested") + " · " + a.action)
                    self.say(L("승인 대기 중", "Waiting for approval"))
                } else if let cardStart { cardTime += Date().timeIntervalSince(cardStart) }
            }) {
                if reason == stale { keySeen = []; lastPoint = nil; continue }
                return say(reason)
            }
            let result = await EyeHands.perform(action, scope: hands)
            guard self.scope == scope else { return }
            timing.approvalMS = Int(cardTime * 1000)
            timing.executed = result.done
            if result.done { timing.executionMS = Int(Date().timeIntervalSince(since) * 1000) - timing.approvalMS }
            // Its result is drawn in a frame that may come up to half a second later (2 frames a second): settle waits for it.
            lastChange = Date().addingTimeInterval(0.3)
            log(result.message + ms)
            last = result.message
            panel.refresh()
            lastPoint = nil
            done = Array((done + [a.raw + (result.done ? "" : " (not done)")]).suffix(6))
            // The model hears what happened; a refusal by the user or Esc ends the goal.
            note = (result.done ? "Done: " : "Not done: ") + result.message
            if !result.done {
                if result.message == stale, a.action != "type" { keySeen = []; continue }
                return say(result.message)
            }
        }
    }

    private func action(_ a: EyeEngine.Answer, _ eyes: AnyObject) -> EyeHands.Action? {
        guard #available(macOS 14.0, *), let eyes = eyes as? EyeScreen else { return nil }
        lastPoint = nil
        if let p = a.point {
            guard CGRect(origin: .zero, size: eyes.screen.size).contains(p) else { return nil }
            lastPoint = p
            let global = CGPoint(x: eyes.screen.minX + p.x, y: eyes.screen.minY + p.y)
            switch a.action {
            case "click": return .click(global, right: false, double: false)
            case "double_click": return .click(global, right: false, double: true)
            case "right_click": return .click(global, right: true, double: false)
            case "scroll": return .scroll(global, up: a.direction == "up")
            default: return nil
            }
        }
        switch a.action {
        case "type": return a.text.map { .type($0) }
        case "key": return a.text.map { .key($0) }
        default: return nil
        }
    }

    // MARK: The user's mouse

    // The user's own mouse pauses a goal; Eye's own events carry MacControl's marker and do not count.
    private var mouseWatch: [Any] = []
    private var lastUserInput = Date.distantPast
    private func watchInput() {
        guard mouseWatch.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .otherMouseDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        let seen: (NSEvent, Bool) -> Void = { event, local in
            guard !EyeHands.isOwn(event) else { return }
            let c = EyeController.shared
            // A click in the app's approval window belongs to the card. Other apps' input still invalidates the action.
            if c.cardOpen && (local || event.type == .mouseMoved) { return }
            c.lastUserInput = Date()
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { seen($0, false) }) { mouseWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { seen($0, true); return $0 }) { mouseWatch.append(local) }
    }
    private func stopWatchingInput() { mouseWatch.forEach(NSEvent.removeMonitor); mouseWatch = [] }

    // Until the mouse has been still for 2 s; returns how long it waited (not counted in the goal's time).
    private func waitForQuiet() async -> TimeInterval {
        let start = Date()
        var told = false
        while Date().timeIntervalSince(lastUserInput) < EyeHands.resumeAfter, !Task.isCancelled {
            if !told { say(L("일시정지 · 입력이 끝나면 이어서 해요", "Paused · waiting for input to stop")); told = true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return Date().timeIntervalSince(start)
    }

    // MARK: Voice

    /// The user's mic button and ⌘D: listening is wanted (it runs only while the panel is up and Eye is on).
    private(set) var voiceWanted = true
    /// What is being heard right now, gray in the panel.
    private(set) var hearing = ""
    private var ears: AnyObject?                    // EyeVoice (macOS 26+)
    var listening: Bool { ears != nil }
    var voiceAvailable: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    func toggleVoice() {
        voiceWanted.toggle()
        updateEars()
        say(voiceWanted ? L("듣는 중", "Listening") : L("마이크 끔 · 할 일을 쓰세요", "Mic off · type a goal"))
    }

    // Listen exactly while the panel is up, Eye is on and the mic is not muted; nothing is heard otherwise.
    func updateEars() {
        guard #available(macOS 26.0, *) else { return }
        if panel.isVisible && isOn, micKey == nil {
            RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(cmdKey), EventHotKeyID(signature: 0x4559_4550, id: 4),
                                GetApplicationEventTarget(), 0, &micKey)
        } else if (!panel.isVisible || !isOn), let micKey {
            UnregisterEventHotKey(micKey)
            self.micKey = nil
        }
        let want = voiceWanted && panel.isVisible && (state == .idle || state == .working)
        if want, ears == nil {
            let voice = EyeVoice()
            voice.hearing = { [weak voice] text in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.hearing = text
                EyeController.shared.panel.refresh()
            }
            voice.heard = { [weak voice] heard in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.heard(heard)
            }
            voice.said = { [weak voice] text in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.say(text)
            }
            voice.failed = { [weak voice] why in
                guard let voice, EyeController.shared.ears === voice else { return }
                let me = EyeController.shared
                me.voiceWanted = false
                me.updateEars()
                me.say(why)
            }
            ears = voice
            Task { if self.ears === voice { await voice.start() } }
        } else if !want, let voice = ears as? EyeVoice {
            ears = nil
            voice.stop()
            hearing = ""
        }
        panel.refresh()
    }

    private func heard(_ heard: EyeSpeech.Heard) {
        guard panel.isVisible else { return updateEars() }
        switch heard {
        case .nothing: return
        case .stop: stopGoal(L("말로 멈춤", "Stopped by voice"))
        case .goal(let text):
            if state == .working { replace(with: text) } else if state == .idle { run(text) } else { return }
            last = "🎙 " + text
            panel.giveBackKeyboard()
        }
    }

    // Briefly settle (at most one capture interval): an action's result is shown once, not half-drawn.
    private func settle() async {
        let until = Date().addingTimeInterval(0.5)
        while Date() < until, Date().timeIntervalSince(lastChange) < 0.12, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    enum Fed { case keyframe, changes, nothing }
    static let maxCrops = 8

    // A keyframe when there is none, the conversation is full, more changed than the model can follow in parts, or more
    // parts than one change message takes; else the changed parts only. nil: it failed (said in the panel).
    @available(macOS 14.0, *)
    private func feed(_ eyes: EyeScreen) async -> (Fed, EyeEngine.Fed?)? {
        guard eyes.needsUpdate(since: []) else { return (.nothing, nil) }
        let versions = eyes.versions()
        let share = keySeen.isEmpty || rekeyOnChange ? 1 : eyes.share(since: keySeen)
        let rects = share >= EyeEngine.rekeyShare(EyeEngine.model) ? [] : eyes.rects(since: shown, unit: unit)
        if share >= EyeEngine.rekeyShare(EyeEngine.model) || rects.count > Self.maxCrops {
            guard let png = eyes.png() else { say(L("화면을 아직 못 받았어요.", "No screen frame yet.")); return nil }
            say(L("화면 전체를 보는 중", "Looking at the whole screen"))
            let size = eyes.screen.size
            let r = await Task.detached { EyeEngine.keyframe(png: png, screen: size) }.value
            guard !Task.isCancelled, self.eyes === eyes else { return nil }
            switch r {
            case .success(let fed): unit = fed.unitPoints ?? unit; keySeen = versions; shown = versions; return (.keyframe, fed)
            case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return nil
            }
        }
        guard !rects.isEmpty else { return (.nothing, nil) }
        let crops = rects.compactMap { rect in eyes.png(rect).map { (png: $0, rect: rect) } }
        guard crops.count == rects.count else { keySeen = []; return (.nothing, nil) }
        let r = await Task.detached { EyeEngine.delta(crops) }.value
        guard !Task.isCancelled, self.eyes === eyes else { return nil }
        if case .failure(let f) = r { say(L("Eye 서버: ", "Eye server: ") + f.message); return nil }
        shown = versions
        return (.changes, try? r.get())
    }

    // MARK: Setup from the panel

    func install() {
        guard !busy, !isOn else { return }
        installing = true
        say(L("엔진 설치 중", "Installing the engine"))
        Task.detached {
            let why = EyeEngine.install { text in Task { @MainActor in EyeController.shared.say(text) } }
            await MainActor.run { EyeController.shared.installing = false; EyeController.shared.onState?(false); EyeController.shared.say(why ?? L("엔진 설치 끝", "Engine installed")) }
        }
    }

    @Published private var pulling: DebateCancellation?
    func pullModel() {
        guard !busy, !isOn else { return }
        let repo = EyeEngine.model, token = DebateCancellation()
        pulling = token
        say(L("모델 받는 중", "Getting the model"))
        Task.detached {
            let why = EyeEngine.pull(repo, cancellation: token) { fraction in
                Task { @MainActor in EyeController.shared.say(L("모델 받는 중 ", "Getting the model ") + "\(Int((fraction ?? 0) * 100))%") }
            }
            await MainActor.run {
                EyeController.shared.pulling = nil
                EyeController.shared.onState?(false)
                EyeController.shared.say(why ?? L("모델 받음", "Model ready"))
            }
        }
    }
}

// ⌘D while the panel has the keyboard: mic on or off (Skydive's voice ↔ typing).
private final class EyeWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers?.lowercased() == "d" {
            EyeController.shared.panel.voicePressed()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// The panel: Spotlight-like, it takes typing without making AI Illuminati the front app, so the app the user was in
// stays in front for Eye to act on. AI Illuminati's windows are left out of Eye's screen, so the panel never counts as
// a change, and MacControl never clicks it.
@MainActor final class EyePanel: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private unowned let controller: EyeController
    private var window: NSPanel?
    var isVisible: Bool { window?.isVisible == true }
    private let goal = NSTextField()
    private let state = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let power = NSButton()
    private let setup = NSButton()
    private let model = NSPopUpButton()
    private let mic = NSButton()
    private let keys = NSButton()
    private let stop = NSButton()
    private let mode = NSPopUpButton()

    init(controller: EyeController) { self.controller = controller }

    func toggle() {
        if isVisible { return hide() }
        show(focus: true)
    }

    func show(focus: Bool) {
        if window == nil { make() }
        controller.checkControlSpace()
        refresh()
        place()
        if focus { window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(goal) } else { window?.orderFrontRegardless() }
        controller.updateEars()
    }

    func hide() {
        window?.orderOut(nil)
        controller.updateEars()
    }

    // The close button too: the microphone stops with the panel (it is still visible while closing).
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { EyeController.shared.updateEars() }
    }

    /// Back to the app in front once a goal starts: Eye's typing and keys must go there, not into this panel.
    func giveBackKeyboard() {
        refresh()
        guard let window, window.isKeyWindow else { return }
        window.makeFirstResponder(nil)
        window.orderOut(nil)
        window.orderFrontRegardless()
    }

    private func make() {
        let panel = EyeWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 148), styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .hudWindow],
                            backing: .buffered, defer: false)
        panel.title = "Eye of Providence"
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        goal.delegate = self
        goal.font = .systemFont(ofSize: 14)
        state.font = .systemFont(ofSize: 12, weight: .semibold)
        state.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        power.bezelStyle = .rounded; power.controlSize = .small; power.target = self; power.action = #selector(powerPressed)
        setup.bezelStyle = .rounded; setup.controlSize = .small; setup.target = self; setup.action = #selector(setupPressed)
        model.controlSize = .small
        model.addItems(withTitles: EyeEngine.models.map { LocalServer.title(for: $0) })
        model.target = self; model.action = #selector(modelPicked)
        mic.bezelStyle = .rounded; mic.controlSize = .small; mic.target = self; mic.action = #selector(voicePressed)
        mic.toolTip = L("마이크 켜기·끄기 (⌘D)", "Mic on or off (⌘D)")
        keys.bezelStyle = .rounded; keys.controlSize = .small; keys.target = self; keys.action = #selector(keysPressed)
        keys.title = L("⌃Space 풀기…", "Free ⌃Space…")
        keys.toolTip = L("macOS가 ⌃Space를 '이전 입력 소스 선택'에 쓰고 있어요. 키보드 단축키 › 입력 소스에서 끄면 ⌃Space로 Eye를 열어요. 그 전에는 ⌥⌘E.",
                         "macOS uses ⌃Space for \"Select the previous input source\". Turn it off in Keyboard Shortcuts › Input Sources to open Eye with ⌃Space; until then ⌥⌘E.")
        stop.title = L("멈춤", "Stop")
        stop.bezelStyle = .rounded; stop.target = self; stop.action = #selector(stopPressed)
        mode.addItems(withTitles: [L("보기만", "Observe only"), L("실행", "Execute")])
        mode.controlSize = .small; mode.target = self; mode.action = #selector(modePicked)
        let top = NSStackView(views: [state, NSView(), keys, mic, stop, power])
        let options = NSStackView(views: [mode, model, setup])
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        top.spacing = 6
        let stack = NSStackView(views: [top, options, goal, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                                     top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24), goal.widthAnchor.constraint(equalTo: top.widthAnchor), detail.widthAnchor.constraint(equalTo: top.widthAnchor)])
        panel.contentView = content
        window = panel
    }

    // Top center as Skydive's, under the band MacControl shows there while Eye acts.
    func place() {
        guard let window, let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue == controller.display
        }) ?? NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.maxY - window.frame.height - 46))
    }

    func refresh() {
        guard window != nil else { return }
        let c = controller
        let engine = EyeEngine.engineReady, repo = EyeEngine.model, have = EyeEngine.modelReady(repo)
        model.selectItem(at: EyeEngine.models.firstIndex(of: repo) ?? 0)
        stop.isEnabled = c.state == .working
        mode.selectItem(at: c.execute ? 1 : 0)
        mode.isEnabled = c.state != .working
        setup.isEnabled = !c.busy && !c.isOn
        model.isEnabled = setup.isEnabled
        setup.isHidden = engine && have
        setup.title = !engine ? L("엔진 설치", "Install Engine") : L("모델 받기", "Get Model")
        power.title = c.isOn ? L("끄기", "Turn Off") : L("켜기", "Turn On")
        power.isEnabled = c.isOn || (engine && have && !c.busy)
        goal.isEnabled = c.state == .idle || c.state == .working
        mic.isHidden = !c.voiceAvailable
        mic.image = NSImage(systemSymbolName: c.voiceWanted ? "mic.fill" : "mic.slash", accessibilityDescription: L("마이크", "Mic"))
        mic.contentTintColor = c.listening ? .systemRed : nil
        keys.isHidden = !c.controlSpaceTaken
        let typed = c.voiceWanted && c.voiceAvailable ? L("말하거나 쓰고 Enter · Esc: 멈춤", "Say or type a goal, Enter · Esc: stop")
                                                       : L("할 일을 쓰고 Enter · Esc: 멈춤", "Type a goal, Enter · Esc: stop")
        goal.placeholderString = !c.hearing.isEmpty ? c.hearing : c.listening ? "🎙 " + L("듣는 중… ", "Listening… ") + typed : typed
        switch c.state {
        case .off: state.stringValue = "◯ " + L("꺼짐", "Off")
        case .loading: state.stringValue = "◐ " + L("켜는 중", "Starting")
        case .idle: state.stringValue = "◉ " + (c.listening ? L("듣는 중", "Listening") : L("준비됨", "Ready"))
        case .working: state.stringValue = "◉ " + L("하는 중", "Working") + (c.listening ? " · 🎙" : "")
        case .failed: state.stringValue = "⚠︎ " + L("멈춤", "Stopped")
        }
        detail.stringValue = [c.status, c.last].filter { !$0.isEmpty }.joined(separator: " · ")
        detail.toolTip = detail.stringValue
    }

    @objc func voicePressed() {
        controller.toggleVoice()
        if controller.voiceWanted { giveBackKeyboard() } else { show(focus: true) }
    }
    @objc private func stopPressed() { controller.stopGoal(L("사용자가 멈춤", "Stopped by the user")) }
    @objc private func modePicked() { controller.setExecution(mode.indexOfSelectedItem == 1) }
    @objc private func keysPressed() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
    @objc private func powerPressed() { controller.isOn ? controller.turnOff() : controller.turnOn() }
    @objc private func setupPressed() { EyeEngine.engineReady ? controller.pullModel() : controller.install() }
    @objc private func modelPicked() {
        let i = model.indexOfSelectedItem
        if EyeEngine.models.indices.contains(i) { controller.objectWillChange.send(); EyeEngine.model = EyeEngine.models[i] }
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let text = goal.stringValue
            goal.stringValue = ""
            if controller.state == .idle || controller.state == .working {
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
                controller.state == .working ? controller.replace(with: text) : controller.run(text)
                giveBackKeyboard()
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            controller.state == .working ? controller.stopGoal(L("사용자가 멈춤", "Stopped by the user")) : hide()
            return true
        }
        return false
    }
}
