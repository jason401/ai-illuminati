import AppKit
import Carbon.HIToolbox
import AIAccounts
import AILocalization
import AIRuntime
import AIIntegrations

// Eye of Providence: ⌥⌘E anywhere opens a small panel; a goal typed there is done by the small vision model on this
// Mac (AIRuntime's EyeEngine) looking at the screen (AIIntegrations' EyeScreen) and acting through MacControl's checks
// (EyeHands). This file only connects them: the goal's loop and the panel.
//
// A goal's loop: wait for the screen to settle, show the model what changed (a keyframe when the model cannot point
// inside changes or much changed, else only the changed parts), take one action, repeat until done, ask, Esc, the
// action limit or the time limit. With no goal the model is not asked at all.
@MainActor final class EyeController {
    static let shared = EyeController()
    enum State: Equatable { case off, loading, idle, working, failed(String) }
    private(set) var state = State.off { didSet { panel.refresh() } }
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

    private var hotKey: EventHotKeyRef?
    func installHotKey() {
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { EyeController.shared.panel.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(cmdKey | optionKey), EventHotKeyID(signature: 0x4559_4550, id: 1),   // 'EYEP'
                            GetApplicationEventTarget(), 0, &hotKey)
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
                state = .idle
                say(L("준비됨 · 할 일을 쓰세요", "Ready · type a goal"))
            } catch {
                turnOff(why: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
    }

    func turnOff(why: String? = nil) {
        stopGoal(L("꺼짐", "Turned off"))
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        if EyeEngine.isOn { DispatchQueue.global(qos: .utility).async { EyeEngine.stop() } }
        state = why.map { .failed($0) } ?? .off
        say(why ?? L("꺼짐", "Off"))
    }

    // MARK: A goal

    func run(_ goal: String) {
        let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty, state == .idle, goalTask == nil else { return }
        guard EyeEngine.isOn else { return turnOff(why: L("Eye 모델이 꺼졌어요.", "The Eye model stopped.")) }
        state = .working
        last = ""
        let scope = EyeHands.begin(room: nil, stop: { Task { @MainActor in EyeController.shared.stopGoal(L("사용자가 멈춤", "Stopped by the user")) } },
                                   note: { line in Task { @MainActor in EyeController.shared.last = line; EyeController.shared.panel.refresh() } })
        self.scope = scope
        EyeHands.setRecheck(scope) { [weak self] in
            guard #available(macOS 14.0, *), let self, let point = self.lastPoint, let eyes = self.eyes else { return nil }
            return eyes.changed(at: point, since: self.shown)
                ? L("Eye가 본 뒤 그 자리 화면이 바뀌었어요. 다시 보고 정해요.", "The screen changed there after Eye looked. Look again.") : nil
        }
        goalTask = Task { await self.loop(goal, scope: scope) }
    }

    func stopGoal(_ why: String) {
        goalTask?.cancel()
        goalTask = nil
        if let scope { EyeHands.finish(scope) }
        scope = nil
        lastPoint = nil
        if state == .working { state = .idle; say(why) }
    }

    private func loop(_ goal: String, scope: UUID) async {
        guard #available(macOS 14.0, *), let eyes else { return }
        let started = Date()
        var note = "", waits = 0, actions = 0
        defer { if goalTask != nil { goalTask = nil; EyeHands.finish(scope); self.scope = nil; lastPoint = nil; if state == .working { state = .idle } } }
        while !Task.isCancelled {
            if Date().timeIntervalSince(started) > Self.goalTime { return say(L("시간이 다 됐어요 (3분).", "Out of time (3 min).")) }
            await settle()
            if Task.isCancelled { return }
            let fedOK = await feed(eyes, first: actions == 0 && waits == 0)
            guard fedOK else { return }
            say(L("생각하는 중", "Thinking"))
            let asked = actions == 0 && waits == 0 ? goal : nil, told = note
            let answer = await Task.detached { EyeEngine.decide(goal: asked, note: told) }.value
            if Task.isCancelled { return }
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
            guard actions < Self.maxActions else { return say(L("행동 \(Self.maxActions)번을 넘어서 멈췄어요.", "Stopped after \(Self.maxActions) actions.")) }
            guard let action = self.action(a, eyes) else {
                note = L("그 행동은 할 수 없어요.", "That action cannot be done.")
                continue
            }
            actions += 1
            say(a.raw + ms)
            let result = await EyeHands.perform(action, scope: scope)
            last = result.message
            panel.refresh()
            lastPoint = nil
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

    // Until the screen holds still for 0.4 s (at most 2.5 s): an action's result is shown once, not half-drawn.
    private func settle() async {
        let until = Date().addingTimeInterval(2.5)
        while Date() < until, Date().timeIntervalSince(lastChange) < 0.4, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // A keyframe when there is none, the conversation is full, or more changed than the model can follow in parts;
    // else the changed parts only.
    @available(macOS 14.0, *)
    private func feed(_ eyes: EyeScreen, first: Bool) async -> Bool {
        let versions = eyes.versions()
        let share = keySeen.isEmpty ? 1 : eyes.share(since: keySeen)
        if share >= EyeEngine.rekeyShare(EyeEngine.model) || (first && share > 0) {
            guard let png = eyes.png() else { say(L("화면을 아직 못 받았어요.", "No screen frame yet.")); return false }
            say(L("화면 전체를 보는 중", "Looking at the whole screen"))
            let size = eyes.screen.size
            let r = await Task.detached { EyeEngine.keyframe(png: png, screen: size) }.value
            switch r {
            case .success(let fed): unit = fed.unitPoints ?? unit; keySeen = versions; shown = versions; return true
            case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return false
            }
        }
        let rects = eyes.rects(since: shown, unit: unit).prefix(8)
        guard !rects.isEmpty else { return true }
        let crops = rects.compactMap { rect in eyes.png(rect).map { (png: $0, rect: rect) } }
        let r = await Task.detached { EyeEngine.delta(Array(crops)) }.value
        if case .failure(let f) = r { say(L("Eye 서버: ", "Eye server: ") + f.message); return false }
        shown = versions
        return true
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

// The panel: Spotlight-like, it takes typing without making AI Illuminati the front app, so the app the user was in
// stays in front for Eye to act on. AI Illuminati's windows are left out of Eye's screen, so the panel never counts as
// a change, and MacControl never clicks it.
@MainActor final class EyePanel: NSObject, NSTextFieldDelegate {
    private unowned let controller: EyeController
    private var window: NSPanel?
    private let goal = NSTextField()
    private let state = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let power = NSButton()
    private let setup = NSButton()
    private let model = NSPopUpButton()

    init(controller: EyeController) { self.controller = controller }

    func toggle() {
        if let window, window.isVisible, window.isKeyWindow { return hide() }
        show(focus: true)
    }

    func show(focus: Bool) {
        if window == nil { make() }
        refresh()
        place()
        if focus { window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(goal) } else { window?.orderFrontRegardless() }
    }

    func hide() { window?.orderOut(nil) }

    private func make() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 132), styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .hudWindow],
                            backing: .buffered, defer: false)
        panel.title = "Eye of Providence"
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        goal.placeholderString = L("할 일을 쓰고 Enter · Esc: 멈춤", "Type a goal, Enter · Esc: stop")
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
        let top = NSStackView(views: [state, NSView(), model, setup, power])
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

    private func place() {
        guard let window, let screen = NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: frame.maxX - window.frame.width - 12, y: frame.maxY - window.frame.height - 12))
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
        goal.isEnabled = c.state == .idle
        switch c.state {
        case .off: state.stringValue = "◯ " + L("꺼짐", "Off")
        case .loading: state.stringValue = "◐ " + L("켜는 중", "Starting")
        case .idle: state.stringValue = "◉ " + L("준비됨", "Ready")
        case .working: state.stringValue = "◉ " + L("하는 중", "Working")
        case .failed: state.stringValue = "⚠︎ " + L("멈춤", "Stopped")
        }
        detail.stringValue = [c.status, c.last].filter { !$0.isEmpty }.joined(separator: " · ")
        detail.toolTip = detail.stringValue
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
            if controller.state == .idle {
                controller.run(text)
                // Give the keyboard back to the app in front: Eye's typing must go there, not here.
                window?.orderOut(nil)
                window?.orderFrontRegardless()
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
