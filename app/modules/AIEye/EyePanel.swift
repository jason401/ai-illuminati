import AppKit
import Carbon.HIToolbox
import AILocalization
import AIModels
@preconcurrency import AIRuntime

// ⌘D while the panel has the keyboard: mic on or off (Skydive's voice ↔ typing).
private final class EyeWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers?.lowercased() == "d" {
            EyePanel.shared.voicePressed()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// The panel: Spotlight-like, it takes typing without making AI Illuminati the front app, so the app the user was in
// stays in front for Eye to act on. AI Illuminati's windows are left out of Eye's screen, so the panel never counts as
// a change, and MacControl never clicks it.
@MainActor final class EyePanel: NSObject, NSTextFieldDelegate, NSWindowDelegate, NSMenuDelegate {
    static let shared = EyePanel(controller: .shared)
    private unowned let controller: EyeController
    private var window: NSPanel?
    private var pill: NSPanel?
    private let pillDot = NSTextField(labelWithString: "◉")
    private let pillMic = NSButton()
    private let pillText = NSTextField(labelWithString: "")
    private var pillNote: String?
    private var snapping = false
    var isVisible: Bool { window?.isVisible == true }
    var isMinimized: Bool { pill?.isVisible == true }
    private let goal = NSTextField()
    private let state = NSTextField(labelWithString: "")
    // The last turn's three lines: heard, understood, result. They stay until the next request.
    private let heardLine = NSTextField(labelWithString: "")
    private let understoodLine = NSTextField(labelWithString: "")
    private let resultLine = NSTextField(labelWithString: "")
    private let power = NSButton()
    private let setup = NSButton()
    private let model = NSPopUpButton()
    private let speedPicker = NSPopUpButton()
    private let mic = NSButton()
    private let keys = NSButton()
    private let stop = NSButton()
    private let fullBadge = NSButton()   // red "전권" while full access is on; its menu lists what it did without a card

    init(controller: EyeController) { self.controller = controller }

    func isSubmitting(_ event: NSEvent) -> Bool {
        event.window === window && window?.isKeyWindow == true && event.type == .keyDown &&
            (event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter)
    }

    func toggle() {
        if isVisible { return minimize() }
        show(focus: true)
    }

    func show(focus: Bool) {
        if window == nil { make() }
        pill?.orderOut(nil)
        pillNote = nil
        EyeApps.shared.refresh()
        controller.checkControlSpace()
        refresh()
        place()
        if focus { window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(goal) } else { window?.orderFrontRegardless() }
        controller.updateEars()
    }

    enum Mode: Equatable { case hidden, expanded, minimized }
    enum Event { case show, minimize, hide, refresh, turnedOff, failed }

    /// Minimizing to the top pill only makes sense while Eye is on or busy; when off, closing hides everything.
    nonisolated static func shouldMinimize(isOn: Bool, busy: Bool) -> Bool { isOn || busy }

    /// Panel/pill visibility transitions: never leave a minimized pill on screen once Eye is off and idle.
    nonisolated static func nextMode(from current: Mode, isOn: Bool, busy: Bool, event: Event) -> Mode {
        switch event {
        case .show: return .expanded
        case .hide: return .hidden
        case .minimize: return shouldMinimize(isOn: isOn, busy: busy) ? .minimized : .hidden
        case .refresh: return current == .minimized && !shouldMinimize(isOn: isOn, busy: busy) ? .hidden : current
        case .turnedOff: return current == .minimized ? .hidden : current
        case .failed: return current == .minimized ? .expanded : current
        }
    }

    func finishTurnOff(wasVisible: Bool, wasMinimized: Bool, failed: Bool) {
        let before: Mode = wasVisible ? .expanded : wasMinimized ? .minimized : .hidden
        switch Self.nextMode(from: before, isOn: controller.isOn, busy: controller.busy, event: failed ? .failed : .turnedOff) {
        case .hidden where before != .hidden: hide()
        case .expanded where before != .expanded: show(focus: false)
        case .hidden, .expanded, .minimized: break
        }
    }

    /// Compact pill status without repeating the leading dot or mic icon already shown beside it.
    nonisolated static func pillTitle(state: EyeController.State, listening: Bool) -> String {
        switch state {
        case .off: return L("꺼짐", "Off")
        case .loading: return L("켜는 중", "Starting")
        case .idle: return listening ? L("듣는 중", "Listening") : L("준비됨", "Ready")
        case .working: return L("하는 중", "Working")
        case .failed: return L("멈춤", "Stopped")
        }
    }

    /// W8: minimizes to a compact top pill while keeping any active goal and (if allowed) listening running.
    /// When Eye is off and idle, hides both panel and pill so no stale "Off" pill remains on screen.
    func minimize() {
        let before: Mode = isVisible ? .expanded : isMinimized ? .minimized : .hidden
        guard Self.nextMode(from: before, isOn: controller.isOn, busy: controller.busy, event: .minimize) == .minimized else {
            hide()
            return
        }
        window?.orderOut(nil)
        if pill == nil { makePill() }
        refresh()
        placePill()
        pill?.orderFrontRegardless()
        controller.updateEars()
    }

    /// Fully hides both panel and pill (used when turning Eye off).
    func hide() {
        window?.orderOut(nil)
        pill?.orderOut(nil)
        pillNote = nil
        controller.updateEars()
    }

    func showPillNote(_ text: String) {
        pillNote = text
        refresh()
    }

    // W8: clicking the close button (X) minimizes to the pill instead of stopping Eye.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        minimize()
        return false
    }

    // W8: dragging snaps the panel to top-left / top-center / top-right and remembers the edge.
    func windowDidMove(_ notification: Notification) {
        guard !snapping, let window, window.isVisible, let screen = window.screen ?? NSScreen.screens.first else { return }
        let edge = EyeDockEdge.snap(panelMidX: window.frame.midX, screenMinX: screen.visibleFrame.minX, screenWidth: screen.visibleFrame.width)
        if edge != controller.dockEdge { controller.dockEdge = edge }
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
        let panel = EyeWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 200), styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .hudWindow],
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
        for (line, size, weight) in [(heardLine, 12.0, NSFont.Weight.regular), (understoodLine, 12, .regular), (resultLine, 13, .semibold)] {
            line.font = .systemFont(ofSize: size, weight: weight)
            line.lineBreakMode = .byTruncatingTail
            line.maximumNumberOfLines = line === resultLine ? 2 : 1
            line.cell?.wraps = line === resultLine
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        understoodLine.textColor = .secondaryLabelColor
        power.bezelStyle = .rounded; power.controlSize = .small; power.target = self; power.action = #selector(powerPressed)
        setup.bezelStyle = .rounded; setup.controlSize = .small; setup.target = self; setup.action = #selector(setupPressed)
        // One menu for every model (EyeModelMenu.swift): rebuilt each time it opens, its button names the choice.
        model.controlSize = .small
        model.pullsDown = true
        model.menu?.delegate = self
        model.cell?.lineBreakMode = .byTruncatingMiddle
        model.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        model.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
        model.setAccessibilityLabel(L("판단 모델", "Model"))
        speedPicker.controlSize = .small
        speedPicker.addItems(withTitles: EyeSpeed.allCases.map(\.title))
        speedPicker.target = self; speedPicker.action = #selector(speedPicked)
        speedPicker.toolTip = L("동작 속도 (천천히 / 보통 / 빠르게)", "Action speed (Deliberate / Balanced / Fast)")
        mic.bezelStyle = .rounded; mic.controlSize = .small; mic.target = self; mic.action = #selector(voicePressed)
        mic.toolTip = L("마이크 켜기·끄기 (⌘D)", "Mic on or off (⌘D)")
        keys.bezelStyle = .rounded; keys.controlSize = .small; keys.target = self; keys.action = #selector(keysPressed)
        keys.title = L("⌃Space 풀기…", "Free ⌃Space…")
        keys.toolTip = L("macOS가 ⌃Space를 '이전 입력 소스 선택'에 쓰고 있어요. 키보드 단축키 › 입력 소스에서 끄면 ⌃Space로 Eye를 열어요. 그 전에는 ⌥⌘E.",
                         "macOS uses ⌃Space for \"Select the previous input source\". Turn it off in Keyboard Shortcuts › Input Sources to open Eye with ⌃Space; until then ⌥⌘E.")
        stop.title = L("멈춤", "Stop")
        stop.bezelStyle = .rounded; stop.target = self; stop.action = #selector(stopPressed)
        fullBadge.bezelStyle = .rounded; fullBadge.controlSize = .small; fullBadge.target = self; fullBadge.action = #selector(fullPressed)
        fullBadge.attributedTitle = NSAttributedString(string: "● " + L("전권", "Full access"),
                                                       attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 11, weight: .bold)])
        fullBadge.toolTip = L("전권: 카드 없이 해요(암호 관리 앱만 물음). 누르면 카드 대신 허용한 것과 끄기가 보여요.",
                              "Full access: no cards (only password apps ask). Click for what it allowed instead of a card, and to turn it off.")
        fullBadge.setContentHuggingPriority(.required, for: .horizontal)
        EyeFullAccess.changed = { [weak self] in self?.refresh() }
        state.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [fullBadge, state, NSView(), keys, mic, stop, power])
        let options = NSStackView(views: [model, speedPicker, setup])
        top.spacing = 6
        let stack = NSStackView(views: [top, options, goal, heardLine, understoodLine, resultLine])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                                     top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24), goal.widthAnchor.constraint(equalTo: top.widthAnchor),
                                     heardLine.widthAnchor.constraint(equalTo: top.widthAnchor), understoodLine.widthAnchor.constraint(equalTo: top.widthAnchor),
                                     resultLine.widthAnchor.constraint(equalTo: top.widthAnchor)])
        panel.contentView = content
        window = panel
    }

    private func makePill() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 290, height: 32), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 16
        pillDot.font = .systemFont(ofSize: 12, weight: .semibold)
        pillDot.setContentHuggingPriority(.required, for: .horizontal)
        pillMic.bezelStyle = .inline; pillMic.isBordered = false; pillMic.target = self; pillMic.action = #selector(voicePressed)
        pillMic.toolTip = L("마이크 켜기·끄기", "Toggle mic")
        pillMic.setContentHuggingPriority(.required, for: .horizontal)
        pillText.font = .systemFont(ofSize: 12, weight: .medium)
        pillText.lineBreakMode = .byTruncatingTail
        pillText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pillText.setContentHuggingPriority(.init(10), for: .horizontal)
        let expand = NSButton(title: L("열기", "Open"), target: self, action: #selector(expandPressed))
        expand.bezelStyle = .rounded; expand.controlSize = .mini
        expand.setContentHuggingPriority(.required, for: .horizontal)
        expand.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [pillDot, pillMic, pillText, expand])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: bg.leadingAnchor), row.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: bg.topAnchor), row.bottomAnchor.constraint(equalTo: bg.bottomAnchor)])
        p.contentView = bg
        pill = p
    }

    private func targetScreen() -> (NSScreen, EyeDockEdge)? {
        if let saved = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue == controller.display
        }) { return (saved, controller.dockEdge) }
        guard let primary = NSScreen.screens.first else { return nil }
        return (primary, controller.display == 0 ? controller.dockEdge : .center)
    }

    // Top left / center / right as remembered (falls back to primary top center when display disappears).
    func place() {
        guard let window, let (screen, edge) = targetScreen() else { return }
        snapping = true
        window.setFrameOrigin(edge.origin(panelSize: window.frame.size, visibleFrame: screen.visibleFrame))
        snapping = false
    }

    private func placePill() {
        guard let pill, let (screen, edge) = targetScreen() else { return }
        pill.setFrameOrigin(edge.origin(panelSize: pill.frame.size, visibleFrame: screen.visibleFrame))
    }

    func refresh() {
        let c = controller
        let mode: Mode = isVisible ? .expanded : isMinimized ? .minimized : .hidden
        if Self.nextMode(from: mode, isOn: c.isOn, busy: c.busy, event: .refresh) == .hidden, isMinimized {
            hide()
            return
        }
        guard window != nil else { return }
        let engine = ModelHub.screenEngineReady, have = ModelHub.screenModelReady(ModelHub.screenModel)
        let cloudReady = c.cloud != nil || (!c.isOn && c.cloudPick() != nil)
        if model.numberOfItems == 0 { model.addItem(withTitle: "") }
        model.setTitle(c.choiceTitle)
        model.toolTip = c.canSwitch ? c.brainLine : L("작업 중에는 모델을 바꿀 수 없어요", "The model is locked while Eye works")
        speedPicker.selectItem(at: EyeSpeed.allCases.firstIndex(of: c.speed) ?? 1)
        stop.isEnabled = c.state == .working
        fullBadge.isHidden = c.handsMode != .full
        setup.isEnabled = !c.busy && !c.isOn
        model.isEnabled = c.canSwitch
        setup.isHidden = (engine && have) || cloudReady || c.isFixedCloud   // the local model is then only the offline fallback
        setup.title = !engine ? L("엔진 설치", "Install Engine") : L("모델 받기", "Get Model")
        power.title = c.isOn ? L("끄기", "Turn Off") : L("켜기", "Turn On")
        // A picked cloud model that cannot answer still turns on far enough to say why.
        power.isEnabled = c.isOn || ((engine && have) || cloudReady || c.isFixedCloud) && !c.busy
        goal.isEnabled = true
        mic.isHidden = !c.voiceAvailable
        mic.image = NSImage(systemSymbolName: c.voiceWanted ? "mic.fill" : "mic.slash", accessibilityDescription: L("마이크", "Mic"))
        mic.contentTintColor = c.listening ? .systemRed : nil
        keys.isHidden = !c.controlSpaceTaken
        let typed = c.voiceWanted && c.voiceAvailable ? L("말하거나 쓰고 Enter · Esc×2: 멈춤", "Say or type a goal, Enter · Esc×2: stop")
                                                       : L("할 일을 쓰고 Enter · Esc×2: 멈춤", "Type a goal, Enter · Esc×2: stop")
        goal.placeholderString = !c.hearing.isEmpty ? c.hearing : c.listening ? "🎙 " + L("듣는 중… ", "Listening… ") + typed : typed
        let title: String
        switch c.state {
        case .off: title = "◯ " + L("꺼짐", "Off")
        case .loading: title = "◐ " + L("켜는 중", "Starting")
        case .idle: title = "◉ " + (c.listening ? L("듣는 중", "Listening") : L("준비됨", "Ready"))
        case .working: title = "◉ " + L("하는 중", "Working") + (c.listening ? " · 🎙" : "")
        case .failed: title = "⚠︎ " + L("멈춤", "Stopped")
        }
        let open = c.turns.last.map { !$0.outcome.terminal } ?? false
        // B1: while the cloud brain is on, the panel always says the screen leaves this Mac and to whom (the model is
        // on the second line); a local model says nothing leaves.
        let sent = c.isOn ? c.cloud.map { "☁︎ " + L("화면 전송: ", "Screen to: ") + EyeController.who($0.account) } : nil
        let kept = c.isOn && c.cloud == nil ? L("외부 전송 없음", "Stays on this Mac") : nil
        state.stringValue = title + ((sent ?? kept).map { " · " + $0 } ?? "") + (open || c.status.isEmpty ? "" : " · " + c.status)
        state.toolTip = [sent ?? "", c.status, c.lagSummary].filter { !$0.isEmpty }.joined(separator: "\n")
        let lines = Self.lines(c.turns.last, hearing: c.hearing, silent: c.turns.silent(now: Date()))
        heardLine.stringValue = lines.heard
        heardLine.textColor = c.hearing.isEmpty ? .labelColor : .secondaryLabelColor
        understoodLine.stringValue = lines.understood
        resultLine.stringValue = lines.result
        resultLine.textColor = c.turns.last.map { switch $0.outcome {
            case .failed, .partial, .unverified, .waitingForUser: return NSColor.systemOrange
            default: return NSColor.labelColor
            } } ?? .labelColor
        [heardLine, understoodLine, resultLine].forEach { $0.toolTip = $0.stringValue }
        if pill != nil {
            pillDot.textColor = c.state == .working ? .systemBlue : c.isOn ? .systemGreen : .secondaryLabelColor
            pillMic.isHidden = !c.voiceAvailable
            pillMic.image = NSImage(systemSymbolName: c.voiceWanted ? "mic.fill" : "mic.slash", accessibilityDescription: L("마이크", "Mic"))
            pillMic.contentTintColor = c.listening ? .systemRed : nil
            let summary = (c.handsMode == .full ? "● " + L("전권 · ", "Full access · ") : "") + (sent == nil ? "" : "☁︎ " + L("외부 전송 · ", "Sent out · ")) + (pillNote ?? (!c.hearing.isEmpty ? "🎙 " + c.hearing : (!lines.result.isEmpty ? lines.result : Self.pillTitle(state: c.state, listening: c.listening))))
            pillText.stringValue = summary
            pillText.toolTip = [sent ?? "", summary].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    /// The three lines for a turn: what was heard (with W10 correction if any; gray while live), the steps, the result.
    nonisolated static func lines(_ turn: EyeTurn?, hearing: String, silent: Bool) -> (heard: String, understood: String, result: String) {
        let heard: String
        if !hearing.isEmpty {
            heard = "🎙 " + hearing
        } else if let turn {
            let base = (turn.voice ? "🎙 " : "⌨︎ ") + turn.heard
            heard = turn.corrected.map { base + " → " + L("고침: ", "corrected: ") + $0 } ?? base
        } else {
            heard = ""
        }
        guard let turn else { return (heard, "", "") }
        let understood = !turn.understood.isEmpty ? turn.steps
            : turn.outcome.terminal ? "" : "→ " + L("화면을 보고 판단", "Deciding from the screen")
        let result = turn.outcome.line + (turn.model.map { " · " + $0 } ?? "") + (silent ? " · " + L("생각하는 중", "still thinking") : "")
        return (heard, understood, result)
    }

    @objc func voicePressed() {
        controller.toggleVoice()
        if !isMinimized {
            if controller.voiceWanted { giveBackKeyboard() } else { show(focus: true) }
        }
    }
    @objc private func expandPressed() { show(focus: true) }
    @objc private func fullPressed() {
        let menu = NSMenu()
        let done = EyeFullAccess.recent
        let head = NSMenuItem(title: L("카드 없이 허용한 것 (\(done.count))", "Allowed without a card (\(done.count))"), action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        for line in done.reversed() {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if done.isEmpty {
            let none = NSMenuItem(title: L("아직 없어요", "Nothing yet"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        menu.addItem(.separator())
        let off = NSMenuItem(title: L("전권 끄기 (위험한 것만 묻기로)", "Turn off full access (ask for risky actions)"), action: #selector(fullOff), keyEquivalent: "")
        off.target = self
        menu.addItem(off)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: fullBadge.bounds.height + 4), in: fullBadge)
    }
    @objc private func fullOff() { controller.setHandsMode(.risky); refresh() }
    @objc private func stopPressed() { controller.stopGoal(L("사용자가 멈춤", "Stopped by the user")) }
    @objc private func keysPressed() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
    @objc private func powerPressed() { controller.isOn ? controller.turnOff() : controller.turnOn() }
    @objc private func setupPressed() { ModelHub.screenEngineReady ? controller.pullModel() : controller.install() }
    func menuNeedsUpdate(_ menu: NSMenu) {
        EyeModelMenu.fill(menu, rows: controller.menuRows(), title: controller.choiceTitle, target: self, action: #selector(modelPicked(_:)))
    }
    @objc private func modelPicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let row = controller.menuRows().first(where: { $0.id == id }) else { return }
        controller.picked(row)
        refresh()
    }
    @objc private func speedPicked() {
        let i = speedPicker.indexOfSelectedItem
        if EyeSpeed.allCases.indices.contains(i) { controller.speed = EyeSpeed.allCases[i] }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let text = goal.stringValue
            goal.stringValue = ""
            // Any state: a request that cannot start still gets its result (Eye is off, starting, …).
            if controller.submit(text, voice: false) != nil, controller.state == .working { giveBackKeyboard() }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            // W8: Esc in input clears draft first; if empty, minimizes (never stops a goal on one Esc).
            if !goal.stringValue.isEmpty { goal.stringValue = "" } else { minimize() }
            return true
        }
        return false
    }
}
