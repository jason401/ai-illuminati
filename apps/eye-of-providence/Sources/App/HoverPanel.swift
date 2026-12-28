import AppKit
import SwiftUI
import Carbon.HIToolbox

// Whole-frame clickable button style matching AI Illuminati's UI convention (min 22pt frame).
struct PlainHitButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.65 : 1.0)
    }
}

// Non-activating hover panel that accepts keyboard input when pinned (click or ⌃Space / ⌥⌘E).
private final class EyeHoverWindow: NSPanel {
    var onCommandD: (() -> Void)?
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "d" {
            onCommandD?()
            return true
        }
        if event.keyCode == UInt16(kVK_Escape), mods.isEmpty {
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class EyeHoverPanelController: NSObject, ObservableObject, EyePanelSink {
    static let shared = EyeHoverPanelController()

    private let eye = EyeController.shared
    private var statusItem: NSStatusItem?
    private var panel: EyeHoverWindow?
    private var hosting: NSHostingController<EyeHoverPanelView>?
    private var hover = EyeHoverMachine()
    private var hoverTimer: Timer?
    private var animTimer: Timer?
    private var clickOutsideMonitor: Any?
    private var animPhase: Double = 0
    private var historyWindow: NSWindow?

    @Published var draft = ""
    @Published var focusTrigger = 0
    @Published var showFullPopover = false

    var isShown: Bool { hover.shown && panel?.isVisible == true }
    var isPinned: Bool { hover.pinned }
    var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func install() {
        eye.panelSink = self
        EyeFullAccess.changed = { [weak self] in self?.refresh() }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(statusIconClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "The Eye (Eye of Providence)"
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            button.addTrackingArea(area)
        }
        updateStatusIcon()
        startAnimTimerIfNeeded()
    }

    @objc private func statusIconClicked() {
        if isShown && isPinned {
            hide()
        } else {
            show(pinned: true, focus: true)
        }
    }

    @objc func mouseEntered(with event: NSEvent) {
        startHoverTimer()
    }

    @objc func mouseExited(with event: NSEvent) {
        startHoverTimer()
    }

    func togglePinned() {
        if isShown && isPinned { hide() }
        else { show(pinned: true, focus: true) }
    }

    func show(pinned: Bool, focus: Bool) {
        if panel == nil { buildPanel() }
        EyeApps.shared.refresh()
        eye.checkControlSpace()
        eye.warmCloud()
        eye.autoQuit.touch()
        hover.opened(pinned: pinned)
        layoutPanel()
        if focus {
            panel?.makeKeyAndOrderFront(nil)
            focusTrigger += 1
        } else {
            panel?.orderFrontRegardless()
        }
        startHoverTimer()
        installOutsideClickMonitorIfNeeded()
        eye.updateEars()
        refresh()
    }

    func pinPanel() {
        hover.pin()
        panel?.makeKeyAndOrderFront(nil)
        installOutsideClickMonitorIfNeeded()
        eye.autoQuit.touch()
    }

    func hide() {
        let onIcon = iconScreenRect()?.contains(NSEvent.mouseLocation) == true
        hover.closed(pointerOnIcon: onIcon)
        panel?.orderOut(nil)
        removeOutsideClickMonitor()
        eye.updateEars()
        updateStatusIcon()
    }

    func voicePressed() {
        eye.toggleVoice()
    }

    func giveBackKeyboard() {
        refresh()
        guard let panel, panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        if !hover.pinned {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    func isSubmitting(_ event: NSEvent) -> Bool {
        event.window === panel && panel?.isKeyWindow == true && event.type == .keyDown
            && (event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter)
    }

    func refresh() {
        updateStatusIcon()
        startAnimTimerIfNeeded()
        if isShown { layoutPanel() }
        objectWillChange.send()
    }

    func submitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        _ = eye.submit(text, voice: false)
        giveBackKeyboard()
    }

    func openHistoryWindow() {
        if let w = historyWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = EyeHistoryWindowView(history: eye.history)
        let vc = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: vc)
        w.title = L("Eye of Providence 기록", "Eye of Providence History")
        w.setContentSize(NSSize(width: 480, height: 380))
        w.center()
        w.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        historyWindow = w
    }

    // MARK: - Private

    private func buildPanel() {
        let root = EyeHoverPanelView(controller: self, eye: eye, client: eye.client, history: eye.history)
        let vc = NSHostingController(rootView: root)
        hosting = vc
        let p = EyeHoverWindow(contentRect: NSRect(x: 0, y: 0, width: EyeHoverRules.panelWidth, height: 300),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentViewController = vc
        p.onCommandD = { [weak self] in self?.voicePressed() }
        p.onEscape = { [weak self] in self?.hide() }
        panel = p
    }

    private func iconScreenRect() -> NSRect? {
        guard let button = statusItem?.button, let win = button.window else { return nil }
        return win.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func layoutPanel() {
        guard let panel, let hosting else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let fit = hosting.view.fittingSize
        let size = NSSize(width: EyeHoverRules.panelWidth, height: max(220, min(fit.height, 560)))
        if let icon = iconScreenRect(),
           let screen = NSScreen.screens.first(where: { $0.frame.contains(icon.origin) }) ?? NSScreen.main {
            let frame = EyeHoverRules.panelFrame(size: size, icon: icon, screen: screen.visibleFrame)
            panel.setFrame(frame, display: true)
        } else if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let frame = NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 16, width: size.width, height: size.height)
            panel.setFrame(frame, display: true)
        }
    }

    private func startHoverTimer() {
        guard hoverTimer == nil else { return }
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.hoverTick() }
        }
    }

    private func hoverTick() {
        let mouse = NSEvent.mouseLocation
        let icon = iconScreenRect() ?? .zero
        let panelRect = panel?.isVisible == true ? (panel?.frame ?? .zero) : .zero
        let blocked = NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
        let suppress = eye.state == .working
        let step = hover.tick(now: ProcessInfo.processInfo.systemUptime, mouse: mouse,
                              icon: icon, panel: panelRect, blocked: blocked, suppressAutoOpen: suppress)
        switch step {
        case .open: show(pinned: false, focus: false)
        case .close: hide()
        case .stop:
            hoverTimer?.invalidate()
            hoverTimer = nil
        case .wait: break
        }
    }

    private func installOutsideClickMonitorIfNeeded() {
        guard clickOutsideMonitor == nil else { return }
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isShown else { return }
                let mouse = NSEvent.mouseLocation
                let inPanel = self.panel?.frame.contains(mouse) == true
                let inIcon = self.iconScreenRect()?.contains(mouse) == true
                if !inPanel && !inIcon { self.hide() }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let m = clickOutsideMonitor { NSEvent.removeMonitor(m); clickOutsideMonitor = nil }
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let iconState: EyeMenuIconState
        if !eye.client.isConnected {
            iconState = .disconnected
        } else {
            switch eye.state {
            case .off: iconState = .ready
            case .loading, .working: iconState = .working(phase: animPhase)
            case .idle: iconState = eye.listening ? .listening : .ready
            case .failed: iconState = .stopped
            }
        }
        button.image = eyeMenuBarIcon(state: iconState, fullAccess: EyeHands.fullAccess)
    }

    private func startAnimTimerIfNeeded() {
        let shouldAnimate = eye.state == .working || eye.state == .loading
        if shouldAnimate, animTimer == nil {
            animTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.animPhase += 0.45
                    self.updateStatusIcon()
                }
            }
        } else if !shouldAnimate, let t = animTimer {
            t.invalidate()
            animTimer = nil
        }
    }
}

// MARK: - 400pt Hover Panel SwiftUI View

@MainActor struct EyeHoverPanelView: View {
    @ObservedObject var controller: EyeHoverPanelController
    @ObservedObject var eye: EyeController
    @ObservedObject var client: ModelHubClient
    @ObservedObject var history: EyeHistoryStore
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if EyeHands.fullAccess {
                fullAccessBanner
            }
            statusRow
            inputRow
            turnLinesBox
            controlsRow
            if !history.entries.isEmpty {
                Divider()
                recentHistoryBox
            }
            Divider()
            footerRow
        }
        .padding(12)
        .frame(width: EyeHoverRules.panelWidth)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.14), lineWidth: 1))
        )
        .onTapGesture { controller.pinPanel() }
        .onChange(of: controller.focusTrigger) { inputFocused = true }
    }

    private var fullAccessBanner: some View {
        HStack(spacing: 6) {
            Button {
                controller.pinPanel()
                controller.showFullPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(L("The Eye 전권 · 카드 없이 한 일 \(EyeFullAccess.recent.count)",
                           "The Eye full access · \(EyeFullAccess.recent.count) without card"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                .frame(minHeight: 22)
            }
            .buttonStyle(PlainHitButtonStyle())
            .popover(isPresented: $controller.showFullPopover) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("전권으로 바로 실행한 최근 작업", "Recent actions run under full access"))
                        .font(.system(size: 12, weight: .semibold))
                    if EyeFullAccess.recent.isEmpty {
                        Text(L("아직 없어요", "None yet")).font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(EyeFullAccess.recent.reversed().enumerated()), id: \.offset) { _, line in
                                    Text(line).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }.frame(maxHeight: 180)
                    }
                }
                .padding(10)
                .frame(width: 300)
            }
            Spacer()
            Button {
                eye.setHandsMode(.risky)
            } label: {
                Text(L("끄기", "Turn Off"))
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8).frame(minHeight: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.red.opacity(0.14)))
                    .foregroundStyle(.red)
            }.buttonStyle(PlainHitButtonStyle())
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.08)))
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            Text(statusDot).font(.system(size: 12))
            // Not connected: the reason says what fixes it, so it gets up to three lines (all of it on hover).
            Text(statusSummary)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(client.isConnected ? 1 : 3)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .help(statusSummary)
            Spacer()
            if !client.isConnected {
                // AI Illuminati off: open it. Running but refusing: just try again (after the fix the text names).
                let running = FileManager.default.fileExists(atPath: client.socketPath())
                Button {
                    if !running { eye.openAIIlluminati() }
                    client.triggerReconnect()
                } label: {
                    Text(running ? L("다시 연결", "Reconnect") : L("AI Illuminati 열기", "Open AI Illuminati"))
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).frame(minHeight: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.16)))
                }.buttonStyle(PlainHitButtonStyle())
            } else {
                Button {
                    if eye.isOn { eye.turnOff() } else { eye.turnOn(askHands: false) }
                } label: {
                    Text(eye.isOn ? L("대기 끄기", "Standby Off") : L("켜기", "Turn On"))
                        .font(.system(size: 11))
                        .padding(.horizontal, 8).frame(minHeight: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                }.buttonStyle(PlainHitButtonStyle())
            }
        }
        .frame(minHeight: 24)
    }

    private var statusDot: String {
        if !client.isConnected { return "◯" }
        switch eye.state {
        case .off: return "◉"
        case .loading, .working: return "◉"
        case .idle: return eye.listening ? "🎙" : "◉"
        case .failed: return "⚠︎"
        }
    }

    private var statusSummary: String {
        if !client.isConnected { return client.connectionState.label }
        let stateWord: String
        switch eye.state {
        case .off: stateWord = L("준비됨", "Ready")
        case .loading: stateWord = L("켜는 중", "Starting")
        case .idle: stateWord = eye.listening ? L("듣는 중", "Listening") : L("준비됨", "Ready")
        case .working: stateWord = L("하는 중", "Working")
        case .failed: stateWord = L("멈춤", "Stopped")
        }
        if let cloud = eye.cloudTitle {
            return "\(stateWord) · ☁︎ " + L("화면 전송: ", "Screen: ") + cloud
        }
        return "\(stateWord) · " + L("외부 전송 없음", "Local only")
    }

    private var inputRow: some View {
        TextField(L("말하거나 쓰고 Enter · Esc×2: 멈춤", "Speak or type & Enter · Esc×2: stop"), text: $controller.draft)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 13))
            .focused($inputFocused)
            .onTapGesture { controller.pinPanel() }
            .onSubmit { controller.submitDraft() }
    }

    private var turnLinesBox: some View {
        let lines = EyePanelLines.compute(hearing: eye.hearing, turns: eye.turns, status: eye.status)
        // Idle (nothing heard or understood yet): only the hint, not two blank lines above it.
        let idle = lines.heard.isEmpty && lines.understood.isEmpty
        return VStack(alignment: .leading, spacing: 3) {
            if !idle {
                Text(lines.heard.isEmpty ? " " : lines.heard)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Text(lines.understood.isEmpty ? " " : lines.understood)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(lines.result.isEmpty ? L("할 일을 말하거나 입력해 주세요", "Say or type a goal") : lines.result)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }

    private var controlsRow: some View {
        HStack(spacing: 6) {
            EyeModelMenuButton(eye: eye)
                .controlSize(.small)
                .frame(maxWidth: 190, alignment: .leading)
            Picker("", selection: $eye.speed) {
                ForEach(EyeSpeed.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 78)
            Spacer()
            Button {
                eye.toggleVoice()
            } label: {
                Image(systemName: eye.voiceWanted ? "mic.fill" : "mic.slash")
                    .font(.system(size: 12))
                    .frame(width: 26, height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(eye.listening ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.07)))
            }
            .buttonStyle(PlainHitButtonStyle())
            .help(L("마이크 켜기·끄기 (⌘D)", "Toggle mic (⌘D)"))
            Button {
                eye.stopGoal(L("사용자가 멈춤", "Stopped by the user"))
            } label: {
                Text(L("멈춤", "Stop"))
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8).frame(minHeight: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(PlainHitButtonStyle())
            .disabled(eye.state != .working && eye.state != .loading)
        }
        .frame(minHeight: 26)
    }

    private var recentHistoryBox: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(L("최근 기록", "Recent")).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    controller.openHistoryWindow()
                } label: {
                    Text(L("전체 보기", "Show All")).font(.system(size: 10)).foregroundStyle(.secondary)
                        .frame(minHeight: 20)
                }.buttonStyle(PlainHitButtonStyle())
            }
            ForEach(Array(history.entries.suffix(3).reversed())) { entry in
                Button {
                    controller.openHistoryWindow()
                } label: {
                    HStack(spacing: 6) {
                        Text(entry.goal.isEmpty ? (entry.lines.first ?? "") : entry.goal)
                            .font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                        Spacer()
                        Text(entry.lines.last ?? "")
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .frame(minHeight: 20)
                }.buttonStyle(PlainHitButtonStyle())
            }
        }
    }

    private var footerRow: some View {
        HStack(spacing: 8) {
            if eye.controlSpaceTaken {
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Text(L("⌃Space 풀기…", "Free ⌃Space…"))
                        .font(.system(size: 11)).foregroundStyle(.orange)
                        .frame(minHeight: 24)
                }.buttonStyle(PlainHitButtonStyle())
            }
            Spacer()
            Button {
                controller.hide()
                eye.openSettingsAction?()
            } label: {
                Label(L("설정", "Settings"), systemImage: "gearshape")
                    .font(.system(size: 11))
                    .padding(.horizontal, 8).frame(minHeight: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
            }.buttonStyle(PlainHitButtonStyle())
            Button {
                eye.turnOff()
                eye.quitAppAction?()
            } label: {
                Label(L("종료", "Quit"), systemImage: "power")
                    .font(.system(size: 11))
                    .padding(.horizontal, 8).frame(minHeight: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
            }.buttonStyle(PlainHitButtonStyle())
        }
        .frame(minHeight: 26)
    }
}

/// Pure formatting helper for the 3 turn lines in the hover panel (testable without AppKit windows).
enum EyePanelLines {
    static func compute(hearing: String, turns: EyeTurns, status: String) -> (heard: String, understood: String, result: String) {
        let turn = turns.last
        let heard: String
        if !hearing.isEmpty {
            heard = "🎙 " + hearing
        } else if let turn {
            let base = (turn.voice ? "🎙 " : "⌨︎ ") + turn.heard
            heard = turn.corrected.map { base + " → " + L("고침: ", "corrected: ") + $0 } ?? base
        } else {
            heard = ""
        }
        guard let turn else { return (heard, "", status) }
        let understood = !turn.understood.isEmpty ? turn.steps
            : turn.outcome.terminal ? "" : "→ " + L("화면을 보고 판단", "Deciding from the screen")
        let silent = turns.silent(now: Date())
        let result = turn.outcome.line + (turn.model.map { " · " + $0 } ?? "") + (silent ? " · " + L("생각하는 중", "still thinking") : "")
        return (heard, understood, result)
    }
}

// MARK: - Full History Window

@MainActor private struct EyeHistoryWindowView: View {
    @ObservedObject var history: EyeHistoryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("실행 기록 (\(history.entries.count))", "Execution History (\(history.entries.count))"))
                    .font(.headline)
                Spacer()
                Button(L("지우기", "Clear")) { history.clear() }.disabled(history.entries.isEmpty)
            }
            if history.entries.isEmpty {
                Spacer()
                Text(L("아직 실행한 작업이 없어요.", "No recorded tasks yet."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
            } else {
                List(history.entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(entry.goal.isEmpty ? L("(목표 없음)", "(No goal)") : entry.goal).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if let model = entry.model {
                                Text(model).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            Text(entry.at.formatted(date: .omitted, time: .shortened))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
    }
}
