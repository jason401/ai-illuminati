import AppKit
import Carbon.HIToolbox
import AIAccounts
import AILocalization
import AIRuntime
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
@MainActor final class EyeController {
    static let shared = EyeController()
    enum State: Equatable { case off, loading, idle, working, failed(String) }
    private(set) var state = State.off { didSet { panel.refresh(); updateEars() } }
    private(set) var status = ""
    private(set) var last = ""
    private var screen: AnyObject?              // EyeScreen (macOS 14+)
    private var keySeen: [Int] = []             // tile versions at the last keyframe
    private var shown: [Int] = []               // tile versions of what the model has seen
    private var unit: Double = 32               // points per model token side (keyframe)
    private var lastChange = Date.distantPast
    private var goalTask: Task<Void, Never>?
    private var scope: UUID?
    private var lastPoint: CGPoint?             // display points the current action points at
    lazy var panel = EyePanel(controller: self)
    static let maxActions = 15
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
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { EyeController.shared.panel.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        for (id, (key, modifiers)) in [(kVK_Space, controlKey), (kVK_ANSI_E, cmdKey | optionKey)].enumerated() {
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
        controlSpaceTaken = !controlSpaceRegistered || EyeHands.systemTakesControlSpace(symbolic)
    }

    // MARK: On and off

    func say(_ text: String) { status = text; panel.refresh() }

    func turnOn() {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        guard #available(macOS 14.0, *) else { state = .failed(L("Eye of Providence는 macOS 14 이상에서 쓸 수 있어요.", "Eye of Providence needs macOS 14 or later.")); return }
        state = .loading
        say(L("켜는 중", "Starting"))
        // Turning it on is the user's yes to Mac control for Eye, asked per app (AI Settings may make it On or Off later).
        if AICapabilities.rule(EyeHands.account, .input) == .off { AICapabilities.set(.ask, for: EyeHands.account, .input) }
        Task.detached {
            let why = EyeEngine.start(cancellation: nil) { text in Task { @MainActor in EyeController.shared.say(text) } }
            await MainActor.run {
                let me = EyeController.shared
                if let why { me.state = .failed(why); me.say(why); return }
                me.startScreen()
            }
        }
    }

    @available(macOS 14.0, *)
    private var eyes: EyeScreen? { screen as? EyeScreen }

    private func startScreen() {
        guard #available(macOS 14.0, *) else { return }
        let eyes = EyeScreen()
        eyes.changed = { _ in Task { @MainActor in EyeController.shared.lastChange = Date() } }
        eyes.ended = { why in Task { @MainActor in EyeController.shared.turnOff(why: L("화면 캡처가 멈췄어요: ", "Screen capture stopped: ") + why) } }
        screen = eyes
        Task {
            do {
                try await eyes.start()
                keySeen = []; shown = []
                watchMouse()
                state = .idle
                say(L("준비됨 · 할 일을 말하거나 쓰세요", "Ready · say or type a goal"))
            } catch {
                turnOff(why: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
    }

    func turnOff(why: String? = nil) {
        stopGoal(L("꺼짐", "Turned off"))
        stopWatchingMouse()
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        if EyeEngine.isOn { DispatchQueue.global(qos: .utility).async { EyeEngine.stop() } }
        state = why.map { .failed($0) } ?? .off
        say(why ?? L("꺼짐", "Off"))
    }

    // MARK: A goal

    func run(_ goal: String, after previous: Task<Void, Never>? = nil, fresh: Bool = false) {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, state == .idle, goalTask == nil, scope == nil else { return }
        guard EyeEngine.isOn else { return turnOff(why: L("Eye 모델이 꺼졌어요.", "The Eye model stopped.")) }
        state = .working
        last = ""
        let scope = EyeHands.begin(room: nil, stop: { Task { @MainActor in EyeController.shared.stopGoal(L("사용자가 멈춤", "Stopped by the user")) } },
                                   note: { line in Task { @MainActor in EyeController.shared.last = line; EyeController.shared.panel.refresh() } })
        self.scope = scope
        // Before every event, also after a card: a click's place must look as the model saw it; typing and keys need the
        // same front app and a screen that did not change meanwhile (another field may have the focus now).
        EyeHands.setRecheck(scope) { [weak self] in
            guard #available(macOS 14.0, *), let self, let eyes = self.eyes else { return nil }
            if let point = self.lastPoint {
                return eyes.changed(at: point, since: self.shown) ? L("Eye가 본 뒤 그 자리 화면이 바뀌었어요. 다시 보고 정해요.", "The screen changed there after Eye looked. Look again.") : nil
            }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != self.decidedApp || eyes.share(since: self.shown) > 0.02 {
                return L("Eye가 본 뒤 화면이나 앞의 앱이 바뀌었어요. 다시 보고 정해요.", "The screen or the front app changed after Eye looked. Look again.")
            }
            return nil
        }
        // Esc stops the goal from the start, not only once MacControl holds the mouse (its own Esc watch begins with the first action).
        let esc: (NSEvent) -> Void = { event in
            if event.keyCode == UInt16(kVK_Escape) { Task { @MainActor in EyeController.shared.stopGoal(L("사용자가 멈춤", "Stopped by the user")) } }
        }
        escWatch = [NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: esc) as Any,
                    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { esc($0); return $0 } as Any]
        // A replaced goal's last request to the engine finishes first, so the two never mix in the model's conversation.
        goalTask = Task {
            await previous?.value
            if fresh { self.keySeen = [] }   // after the old loop's last keyframe, which would fill it again
            await self.loop(goal, scope: scope)
        }
    }

    /// A sentence said while a goal runs replaces it; the model starts again from a keyframe, without the old goal.
    func replace(with goal: String) {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }
        guard state == .working, let old = goalTask else { return run(goal) }
        stopGoal(L("새 목표로 바꿈", "Replaced by a new goal"))
        run(goal, after: old, fresh: true)
    }

    private var escWatch: [Any] = []
    private var decidedApp: pid_t?             // the front app when the model decided (typing and keys go there)

    func stopGoal(_ why: String) {
        guard let scope else { return }
        end(scope)
        say(why)
    }

    // The goal's end, whoever comes first (its loop, Esc, Off); a later goal's scope is never touched.
    private func end(_ scope: UUID) {
        guard self.scope == scope else { return }
        goalTask?.cancel()
        goalTask = nil
        EyeHands.finish(scope)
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
        while live {
            if Date().timeIntervalSince(started) - paused > Self.goalTime { return say(L("시간이 다 됐어요 (3분).", "Out of time (3 min).")) }
            paused += await waitForStillMouse()
            guard live else { return }
            let looked = Date()
            await settle()
            guard live else { return }
            guard let fed = await feed(eyes), live else { return }
            say(L("생각하는 중", "Thinking"))
            // A keyframe starts the model's conversation again: the goal and what was done so far go with it.
            let fresh = fed == .keyframe
            let asked = fresh || (actions == 0 && waits == 0) ? goal : nil
            let told = (fresh && !done.isEmpty ? "Done so far: " + done.joined(separator: "; ") + "\n" : "") + note
            decidedApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let answer = await Task.detached { EyeEngine.decide(goal: asked, note: told) }.value
            guard live else { return }
            guard case .success(let a) = answer else {
                if case .failure(let f) = answer { say(L("Eye 서버: ", "Eye server: ") + f.message) }
                return
            }
            if a.needKeyframe { keySeen = [] }
            let ms = " · \(a.totalMS) ms"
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
            // The user took the mouse while Eye looked or thought: wait for them and look again rather than act on it.
            if lastUserMouse > looked {
                lastPoint = nil
                note = "Not done: the user moved the mouse; look again."
                continue
            }
            guard actions < Self.maxActions else { return say(L("행동 \(Self.maxActions)번을 넘어서 멈췄어요.", "Stopped after \(Self.maxActions) actions.")) }
            guard let action = self.action(a, eyes) else {
                note = L("그 행동은 할 수 없어요.", "That action cannot be done.")
                continue
            }
            actions += 1
            say(a.raw + ms)
            let result = await EyeHands.perform(action, scope: scope)
            guard self.scope == scope else { return }
            // Its result is drawn in a frame that may come up to half a second later (2 frames a second): settle waits for it.
            lastChange = Date().addingTimeInterval(0.3)
            last = result.message
            panel.refresh()
            lastPoint = nil
            done = Array((done + [a.raw + (result.done ? "" : " (not done)")]).suffix(6))
            // The model hears what happened; a refusal by the user or Esc ends the goal.
            note = (result.done ? "Done: " : "Not done: ") + result.message
            if !result.done, result.message.contains(L("허락", "allow")) || result.message.contains(L("멈췄", "stopped")) { return say(result.message) }
        }
    }

    private func action(_ a: EyeEngine.Answer, _ eyes: AnyObject) -> EyeHands.Action? {
        guard #available(macOS 14.0, *), let eyes = eyes as? EyeScreen else { return nil }
        if let p = a.point {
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
    private var lastUserMouse = Date.distantPast
    private func watchMouse() {
        guard mouseWatch.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        let seen: (NSEvent) -> Void = { event in
            guard !EyeHands.isOwn(event) else { return }
            Task { @MainActor in EyeController.shared.lastUserMouse = Date() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: seen) { mouseWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { seen($0); return $0 }) { mouseWatch.append(local) }
    }
    private func stopWatchingMouse() { mouseWatch.forEach(NSEvent.removeMonitor); mouseWatch = [] }

    // Until the mouse has been still for 2 s; returns how long it waited (not counted in the goal's time).
    private func waitForStillMouse() async -> TimeInterval {
        let start = Date()
        var told = false
        while Date().timeIntervalSince(lastUserMouse) < EyeHands.resumeAfter, !Task.isCancelled {
            if !told { say(L("일시정지 · 마우스를 놓으면 이어서 해요", "Paused · let go of the mouse to go on")); told = true }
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
        let want = voiceWanted && panel.isVisible && (state == .idle || state == .working)
        if want, ears == nil {
            let voice = EyeVoice()
            voice.hearing = { text in EyeController.shared.hearing = text; EyeController.shared.panel.refresh() }
            voice.heard = { heard in EyeController.shared.heard(heard) }
            voice.said = { text in EyeController.shared.say(text) }
            voice.failed = { why in
                let me = EyeController.shared
                me.voiceWanted = false
                me.updateEars()
                me.say(why)
            }
            ears = voice
            Task { await voice.start() }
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

    // Until the screen holds still for 0.4 s (at most 2.5 s): an action's result is shown once, not half-drawn.
    private func settle() async {
        let until = Date().addingTimeInterval(2.5)
        while Date() < until, Date().timeIntervalSince(lastChange) < 0.4, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    enum Fed { case keyframe, changes, nothing }
    static let maxCrops = 8

    // A keyframe when there is none, the conversation is full, more changed than the model can follow in parts, or more
    // parts than one change message takes; else the changed parts only. nil: it failed (said in the panel).
    @available(macOS 14.0, *)
    private func feed(_ eyes: EyeScreen) async -> Fed? {
        let versions = eyes.versions()
        let share = keySeen.isEmpty ? 1 : eyes.share(since: keySeen)
        let rects = share >= EyeEngine.rekeyShare(EyeEngine.model) ? [] : eyes.rects(since: shown, unit: unit)
        if share >= EyeEngine.rekeyShare(EyeEngine.model) || rects.count > Self.maxCrops {
            guard let png = eyes.png() else { say(L("화면을 아직 못 받았어요.", "No screen frame yet.")); return nil }
            say(L("화면 전체를 보는 중", "Looking at the whole screen"))
            let size = eyes.screen.size
            let r = await Task.detached { EyeEngine.keyframe(png: png, screen: size) }.value
            switch r {
            case .success(let fed): unit = fed.unitPoints ?? unit; keySeen = versions; shown = versions; return .keyframe
            case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return nil
            }
        }
        guard !rects.isEmpty else { return .nothing }
        let crops = rects.compactMap { rect in eyes.png(rect).map { (png: $0, rect: rect) } }
        let r = await Task.detached { EyeEngine.delta(crops) }.value
        if case .failure(let f) = r { say(L("Eye 서버: ", "Eye server: ") + f.message); return nil }
        shown = versions
        return .changes
    }

    // MARK: Setup from the panel

    func install() {
        say(L("엔진 설치 중", "Installing the engine"))
        Task.detached {
            let why = EyeEngine.install { text in Task { @MainActor in EyeController.shared.say(text) } }
            await MainActor.run { EyeController.shared.say(why ?? L("엔진 설치 끝", "Engine installed")) }
        }
    }

    private var pulling: DebateCancellation?
    func pullModel() {
        guard pulling == nil else { return }
        let repo = EyeEngine.model, token = DebateCancellation()
        pulling = token
        say(L("모델 받는 중", "Getting the model"))
        Task.detached {
            let why = EyeEngine.pull(repo, cancellation: token) { fraction in
                Task { @MainActor in EyeController.shared.say(L("모델 받는 중 ", "Getting the model ") + "\(Int((fraction ?? 0) * 100))%") }
            }
            await MainActor.run {
                EyeController.shared.pulling = nil
                EyeController.shared.say(why ?? L("모델 받음", "Model ready"))
            }
        }
    }
}

// ⌘D while the panel has the keyboard: mic on or off (Skydive's voice ↔ typing).
private final class EyeWindow: NSPanel {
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

    init(controller: EyeController) { self.controller = controller }

    func toggle() {
        if let window, window.isVisible, window.isKeyWindow { return hide() }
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
        window.orderOut(nil)
        window.orderFrontRegardless()
    }

    private func make() {
        let panel = EyeWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 132), styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .hudWindow],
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
        let top = NSStackView(views: [state, NSView(), keys, mic, model, setup, power])
        top.spacing = 6
        let stack = NSStackView(views: [top, goal, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                                     top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24), goal.widthAnchor.constraint(equalTo: top.widthAnchor)])
        panel.contentView = content
        window = panel
    }

    // Top center as Skydive's, under the band MacControl shows there while Eye acts.
    private func place() {
        guard let window, let screen = NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.maxY - window.frame.height - 46))
    }

    func refresh() {
        guard window != nil else { return }
        let c = controller
        let engine = EyeEngine.engineReady, repo = EyeEngine.model, have = EyeEngine.modelReady(repo)
        model.selectItem(at: EyeEngine.models.firstIndex(of: repo) ?? 0)
        model.isEnabled = c.state == .off || { if case .failed = c.state { return true }; return false }()
        setup.isHidden = engine && have
        setup.title = !engine ? L("엔진 설치", "Install Engine") : L("모델 받기", "Get Model")
        power.title = c.isOn ? L("끄기", "Turn Off") : L("켜기", "Turn On")
        power.isEnabled = engine && have && c.state != .loading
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
        if !controller.voiceWanted { window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(goal) }
    }
    @objc private func keysPressed() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
    @objc private func powerPressed() { controller.isOn ? controller.turnOff() : controller.turnOn() }
    @objc private func setupPressed() { EyeEngine.engineReady ? controller.pullModel() : controller.install() }
    @objc private func modelPicked() {
        let i = model.indexOfSelectedItem
        if EyeEngine.models.indices.contains(i) { EyeEngine.model = EyeEngine.models[i] }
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
