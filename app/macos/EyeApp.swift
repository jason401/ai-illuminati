import AppKit
import Combine
import Carbon.HIToolbox
import AIAccounts
import AILocalization
@preconcurrency import AIRuntime
import AIIntegrations

// Eye of Providence: ⌃Space anywhere (⌥⌘E too) opens a small panel at the top of the screen, as Skydive does; a goal
// said or typed there is done by a vision model looking at the screen (AIIntegrations' EyeScreen) and acting through
// MacControl's checks (EyeHands). This file only connects them: the goal's loop, the ears (EyeVoice) and the panel.
//
// The brain (Settings › Eye, `EyeBrainMode`): Local only (the default) is the small model on this Mac (AIRuntime's
// EyeEngine), which keeps a warm memory of the screen. Auto, after the user agreed once, sends the whole screen of each
// step to the cheapest personal cloud model that may see the screen (AIRuntime's EyeCloud: Claude Haiku, then a small
// ChatGPT model) and needs nothing installed; offline or with no such account it falls back to the local model. Rule
// steps (EyeIntents: open an app, scroll, keys, a unique label) need no model in either. While the cloud brain is on the
// panel says so and to whom the screen goes.
//
// Voice: while the panel is up and Eye is on, the microphone listens unless muted (the mic button, ⌘D). A finished
// sentence is the goal; one said while a goal runs replaces it; "멈춰", "그만" or "stop" alone stops it. The user's own
// mouse pauses a goal until it has been still for 2 seconds.
//
// Every request, said or typed, is a turn (AIIntegrations' EyeTurns) and gets exactly one result, also when Eye is off,
// starting, locked or has its hands off: the panel's three lines show what was heard, what Eye understood and the
// result. There is no observe-only mode; Eye acts through MacControl's cards.

/// Keep runtime types, startup cancellation and local model ownership on the App side.
@MainActor final class LocalEyeBrain: EyeBrain {
    private let powerQueue = DispatchQueue(label: "eye.power")
    private var startup: DebateCancellation?
    var starting: Bool { startup != nil }
    nonisolated var isOn: Bool { EyeEngine.isOn }
    nonisolated var profile: EyeProfile {
        let p = EyeEngine.profile(EyeEngine.model)
        return EyeProfile(budget: p.budget, contextCrop: p.contextCrop, rekeyShare: p.rekeyShare)
    }

    func start(progress: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (String?) -> Void) {
        let token = DebateCancellation()
        startup = token
        powerQueue.async { [self] in
            let why = EyeEngine.start(cancellation: token) { text in
                Task { @MainActor in if self.startup === token { progress(text) } }
            }
            Task { @MainActor in
                guard self.startup === token else { return }
                self.startup = nil
                completion(why)
            }
        }
    }

    func stop() {
        startup?.cancel()
        startup = nil
        powerQueue.async {
            if EyeEngine.isOn { EyeEngine.stop() }
            LocalWatch.shared.refresh()
        }
    }

    private nonisolated func priority(_ value: EyePriority) -> EyeEngine.Priority {
        switch value {
        case .speechStart: return .speechStart
        case .appChange: return .appChange
        case .background: return .background
        case .preAction: return .preAction
        }
    }

    private nonisolated func feed(_ f: EyeEngine.Fed) -> EyeFeed {
        EyeFeed(tokens: f.tokens, visionMS: f.visionMS, prefillMS: f.prefillMS, unitPoints: f.unitPoints,
                needKeyframe: f.needKeyframe, skipped: f.skipped)
    }

    nonisolated func keyframe(png: Data, screen: CGSize, budget: Int, priority: EyePriority, instructions: String,
                              saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure> {
        EyeEngine.keyframe(png: png, screen: screen, budget: budget, priority: self.priority(priority),
                           instructions: instructions, saveCheckpoint: saveCheckpoint).map(feed).mapError { EyeFailure($0.message) }
    }

    nonisolated func delta(_ crops: [(png: Data, rect: CGRect)], priority: EyePriority, budget: Int, allowMulti: Bool,
                           saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure> {
        EyeEngine.delta(crops, priority: self.priority(priority), budget: budget, allowMulti: allowMulti,
                        saveCheckpoint: saveCheckpoint).map(feed).mapError { EyeFailure($0.message) }
    }

    nonisolated static func answer(_ a: EyeEngine.Answer) -> EyeAnswer {
        EyeAnswer(action: a.action, mark: a.mark, point: a.point, destination: a.destination, direction: a.direction,
                  keys: a.keys, text: a.text, url: a.url, valid: a.valid, raw: a.raw, prefillMS: a.prefillMS,
                  decodeMS: a.decodeMS, needKeyframe: a.needKeyframe)
    }

    nonisolated func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<EyeAnswer, EyeFailure> {
        EyeEngine.decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint,
                         restoreAfter: restoreAfter).map(Self.answer).mapError { EyeFailure($0.message) }
    }

    nonisolated func checkpoint(_ name: String) -> Result<Int, EyeFailure> {
        EyeEngine.checkpoint(name).mapError { EyeFailure($0.message) }
    }
    nonisolated func restore(_ name: String) -> Result<Int, EyeFailure> {
        EyeEngine.restore(name).mapError { EyeFailure($0.message) }
    }
    nonisolated func reset() { EyeEngine.reset() }
}

/// Which model decides Eye's steps (Settings › Eye). Auto sends the screen out, so it starts only after the user agreed.
enum EyeBrainMode: String, CaseIterable {
    case local, auto
    var title: String {
        switch self {
        case .local: return L("로컬만 (화면을 밖으로 보내지 않음)", "Local only (the screen stays on this Mac)")
        case .auto: return L("자동 (경량 클라우드 우선 · 오프라인 시 로컬)", "Auto (small cloud model first · local when offline)")
        }
    }
}

@MainActor final class EyeController: ObservableObject, EyeRunHost {
    static let shared = EyeController()
    typealias State = EyeRun.State
    private lazy var run = EyeRun(host: self, brain: LocalEyeBrain())
    @Published var state = State.off { didSet { panel.refresh(); updateEars(); onState?(isOn) } }
    var record: ((UUID, String?, String) -> UUID?)?
    var onState: ((Bool) -> Void)?
    var busy: Bool { state == .working || state == .loading || pulling != nil || installing }
    @Published private(set) var installing = false
    @Published var display = UserDefaults.app.integer(forKey: "eyeDisplay") {
        didSet { UserDefaults.app.set(display, forKey: "eyeDisplay") }
    }
    @Published var limit = EyeRun.actionLimit(UserDefaults.app.integer(forKey: "eyeLimit")) {
        didSet { UserDefaults.app.set(limit, forKey: "eyeLimit") }
    }
    nonisolated static let cloudLimit = EyeRun.cloudLimit
    @Published private(set) var brainMode = EyeBrainMode(rawValue: UserDefaults.app.string(forKey: "eyeBrain") ?? "") ?? .local
    /// The cloud model this session's steps go to; nil: the local model.
    @Published private(set) var cloud: CloudPick.Pick?
    /// The app's accounts and their usage, for the cloud pick (set by the app).
    var cloudSource: (() -> (accounts: [Account], usage: [String: AIUsage]))?
    private var cloudCancel: DebateCancellation?
    @Published var voiceLanguage = UserDefaults.app.string(forKey: "eyeVoiceLanguage") ?? EyeSpeech.languages[0].id {
        didSet { UserDefaults.app.set(voiceLanguage, forKey: "eyeVoiceLanguage"); restartEars() }
    }
    @Published var shortcut = UserDefaults.app.integer(forKey: "eyeShortcut") {
        didSet {
            UserDefaults.app.set(shortcut, forKey: "eyeShortcut")
            hotKeys.forEach { UnregisterEventHotKey($0) }
            hotKeys.removeAll()
            installHotKey()
            panel.refresh()
        }
    }
    /// Eye's hands: its account's mouse-and-keyboard and apps rules in AI Settings; `.on` lets verified general actions run
    /// without a card while sensitive apps, risky buttons/keys/Return and unverified clicks still ask (W9).
    var handsOn: Bool { AICapabilities.rule(EyeHands.account, .input) != .off }
    var handsAskAlways: Bool { AICapabilities.rule(EyeHands.account, .input) == .ask }
    func setHands(_ on: Bool, askAlways: Bool = false) {
        let rule: CapabilityRule = on ? (askAlways ? .ask : .on) : .off
        AICapabilities.set(rule, for: EyeHands.account, .apps)
        AICapabilities.set(rule, for: EyeHands.account, .input)
        objectWillChange.send()
        panel.refresh()
    }
    /// W12: user custom instructions appended to the system prompt on the next keyframe (never weakens safety rules).
    @Published var instructions: String = EyeInstructions.text {
        didSet {
            EyeInstructions.text = instructions
            run.instructionsChanged()
        }
    }
    @Published var speed: EyeSpeed = EyeSpeed(rawValue: UserDefaults.app.string(forKey: "eyeSpeed") ?? "") ?? .balanced {
        didSet { UserDefaults.app.set(speed.rawValue, forKey: "eyeSpeed"); panel.refresh() }
    }
    @Published var sound = UserDefaults.app.object(forKey: "eyeSound") as? Bool ?? true {
        didSet { UserDefaults.app.set(sound, forKey: "eyeSound") }
    }
    @Published var speakAnswers = UserDefaults.app.object(forKey: "eyeSpeakAnswers") as? Bool ?? true {
        didSet { UserDefaults.app.set(speakAnswers, forKey: "eyeSpeakAnswers"); restartEars() }   // echo cancelling follows it
    }
    @Published var listenWhenMinimized = UserDefaults.app.object(forKey: "eyeListenMinimized") as? Bool ?? true {
        didSet { UserDefaults.app.set(listenWhenMinimized, forKey: "eyeListenMinimized"); updateEars() }
    }
    @Published var dockEdge: EyeDockEdge = EyeDockEdge(rawValue: UserDefaults.app.string(forKey: "eyeDockEdge") ?? "") ?? .center {
        didSet { UserDefaults.app.set(dockEdge.rawValue, forKey: "eyeDockEdge") }
    }
    /// Whether a chat is answering now; set by the app, for the main-thread measurement.
    var chatBusy: (() -> Bool)?
    private var handler: EventHandlerRef?
    private var escGuard = EyeEscGuard()
    private var escWatch: [Any] = []
    lazy var panel = EyePanel(controller: self)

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

    func watchEscape(scope: UUID) {
        escGuard.reset()
        let esc: (NSEvent) -> Void = { event in
            if event.keyCode == UInt16(kVK_Escape), !EyeHands.isOwn(event), EyeController.shared.run.scope == scope {
                let c = EyeController.shared
                if c.escGuard.press(at: Date()) {
                    c.stopGoal(L("사용자가 멈춤", "Stopped by the user"))
                } else {
                    c.say(L("Esc를 한 번 더 누르면 멈춰요", "Press Esc again to stop"))
                }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: esc) { escWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { esc($0); return $0 }) { escWatch.append(local) }
    }

    func stopWatchingEscape() {
        escWatch.forEach(NSEvent.removeMonitor)
        escWatch = []
        escGuard.reset()
    }

    // MARK: EyeRun wiring

    var overlay: any EyeRunOverlay { EyeOverlay.shared }
    var status: String { run.status }
    var turns: EyeTurns { run.turns }
    var lagSummary: String { run.lagSummary }
    func refreshPanel() { panel.refresh() }
    func placePanel() { panel.place() }
    func isSubmitting(_ event: NSEvent) -> Bool { panel.isSubmitting(event) }
    func say(_ text: String) { run.say(text) }
    func stopGoal(_ why: String) { run.stopGoal(why) }
    @discardableResult
    func submit(_ text: String, voice: Bool, as given: EyeSpeech.Heard? = nil) -> UUID? {
        run.submit(text, voice: voice, as: given)
    }

    func turnOn() {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        guard !run.locked else { return say(L("잠금 해제 후 켜세요.", "Unlock the screen first.")) }
        askHandsOnce()
        guard #available(macOS 14.0, *) else { state = .failed(L("Eye of Providence는 macOS 14 이상에서 쓸 수 있어요.", "Eye of Providence needs macOS 14 or later.")); return }
        let pick = cloudPick()
        if pick == nil, brainMode == .auto, !localReady { state = .failed(cloudMissing); say(cloudMissing); return }
        cloud = pick
        run.start()
    }

    // MARK: The brain

    var localReady: Bool { EyeEngine.engineReady && EyeEngine.modelReady(EyeEngine.model) }
    /// The cloud model Auto would use now; nil when Local only, offline or no account may see the screen.
    func cloudPick() -> CloudPick.Pick? {
        guard brainMode == .auto, let source = cloudSource?() else { return nil }
        return EyeCloud.pick(source.accounts, usage: source.usage)
    }
    var canTurnOn: Bool { localReady || cloudPick() != nil }
    /// Why Auto has no cloud model now.
    var cloudMissing: String {
        CloudPick.online ? L("화면을 볼 수 있는 개인 Claude·ChatGPT 계정이 없고 로컬 모델도 없어요. 설정 › AI별 권한에서 그 계정의 '화면'을 켜거나 설정 › Eye에서 로컬 모델을 받아 주세요.",
                             "No personal Claude or ChatGPT account may see the screen, and no local model is installed. Turn on Screen for that account in AI Settings, or get the local model in Settings › Eye.")
            : L("오프라인이고 로컬 모델이 없어요. 연결을 확인하거나 설정 › Eye에서 로컬 모델을 받아 주세요.",
                "Offline, and no local model is installed. Check the connection or get the local model in Settings › Eye.")
    }
    /// The settings line: who decides now.
    var brainLine: String {
        if let cloud, isOn { return L("지금 사용: ", "Now: ") + CloudPick.title(cloud) + L(" · 화면을 이 계정으로 보내요", " · the screen goes to this account") }
        if brainMode == .auto, let pick = cloudPick() { return L("켜면 사용: ", "When on: ") + CloudPick.title(pick) + L(" · 화면을 이 계정으로 보내요", " · the screen goes to this account") }
        let local = L("로컬: ", "Local: ") + LocalServer.title(for: EyeEngine.model) + (localReady ? "" : L(" (받지 않음)", " (not installed)"))
        return brainMode == .auto ? local + " · " + (CloudPick.online ? L("화면을 볼 수 있는 개인 계정이 없어요", "no personal account may see the screen") : L("오프라인", "offline")) : local
    }
    /// Auto sends the screen out: the first time it asks, and Auto stays off unless the user agrees.
    func setBrainMode(_ mode: EyeBrainMode) {
        guard mode != brainMode, !isOn, !busy else { return }
        if mode == .auto, !UserDefaults.app.bool(forKey: "eyeCloudAgreed") {
            let alert = NSAlert()
            alert.messageText = L("화면을 클라우드 AI로 보낼까요?", "Send the screen to a cloud AI?")
            alert.informativeText = L("자동에서는 모델이 필요한 단계마다 화면 전체(열려 있는 메일·메신저·문서 포함)와 화면의 버튼 이름을 개인 Claude 또는 ChatGPT 계정의 가장 작은 모델로 보내요. 학교·회사(Enterprise) 계정과 AI별 권한에서 '화면'이 꺼진 계정은 쓰지 않고, 기록을 남기지 않는 방식으로 부르며, 보낸 사진은 바로 지워요. 구독 사용량이 쓰여요. 오프라인이면 로컬 모델을 써요.",
                                      "In Auto, each step that needs a model sends the whole screen (open mail, messages and documents included) and its button names to the smallest model of a personal Claude or ChatGPT account. Enterprise (school or work) accounts and accounts whose Screen permission is off are never used; the call keeps no session and the picture is deleted at once. It uses your subscription. Offline, the local model answers.")
            alert.addButton(withTitle: L("동의하고 자동 사용", "Agree and use Auto"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { objectWillChange.send(); return }
            UserDefaults.app.set(true, forKey: "eyeCloudAgreed")
        }
        brainMode = mode
        UserDefaults.app.set(mode.rawValue, forKey: "eyeBrain")
        panel.refresh()
    }
    /// The run conditions of a cloud step: the app's plain ones (no folders, no Mac tools), and for Codex no shell and
    /// no web either, so one answer is one model reply.
    private static func cloudRun(_ account: Account) -> RunConditions {
        var run = RunConditions.app(account)
        if account.provider == .codex { run.prefix += ["-c", "features.shell_tool=false", "-c", "web_search=\"disabled\""] }
        return run
    }

    // EyeCloud is one stateless full-screen CLI call per step. Pick again before each paid request.
    var usingCloud: Bool { cloud != nil }
    var cloudTitle: String? { cloud.map { CloudPick.title($0) } }
    var cloudMarks: Int { EyeCloud.marks }
    var cloudOnline: Bool { CloudPick.online }
    func selectCloud() -> String? {
        guard let pick = cloudPick() else { return nil }
        cloud = pick
        return CloudPick.title(pick)
    }
    /// 7/9: Claude's lines go to the loop as each is written (EyeCloud.decideStreaming); ChatGPT's come whole at the end.
    func decideCloud(png: Data, screen: CGSize, goal: String, note: String) -> AsyncStream<EyeCloudEvent> {
        var out: AsyncStream<EyeCloudEvent>.Continuation!
        let events = AsyncStream<EyeCloudEvent> { out = $0 }
        guard let pick = cloud else { out.yield(.end(nil)); out.finish(); return events }
        let token = DebateCancellation()
        cloudCancel = token
        let run = Self.cloudRun(pick.account), instr = EyeInstructions.promptSuffix(for: instructions), sink = out!
        let ended: @MainActor @Sendable () -> Void = { [weak self] in if self?.cloudCancel === token { self?.cloudCancel = nil } }
        Task.detached {
            let answer = EyeCloud.decideStreaming(pick, png: png, screen: screen, goal: goal, note: note, instructions: instr, run: run,
                                                  cancellation: token) { sink.yield(.lines($0.map(LocalEyeBrain.answer))) }
            sink.yield(.end(token.isCancelled ? nil : answer.map { $0.map(LocalEyeBrain.answer) }.mapError { EyeFailure($0.message) }))
            sink.finish()
            await ended()
        }
        return events
    }
    /// 9/9: the same account, model and run conditions look at the settled screen once more after a `done` (EyeCloud.check).
    func verifyCloud(png: Data, screen: CGSize, goal: String, done: String) async -> Result<EyeReached, EyeFailure>? {
        // The account may have lost the screen (its rule turned off, removed, Auto left) since the step: then no check.
        guard let pick = cloud, brainMode == .auto, CloudPick.online,
              let now = cloudSource?().accounts.first(where: { $0.id == pick.account.id }), EyeCloud.allowed(now) else { return nil }
        let token = DebateCancellation()
        cloudCancel = token
        let run = Self.cloudRun(pick.account)
        let found = await Task.detached { EyeCloud.check(pick, png: png, screen: screen, goal: goal, done: done, run: run, cancellation: token) }.value
        if cloudCancel === token { cloudCancel = nil }
        guard !token.isCancelled else { return nil }
        return found.map { EyeReached(reached: $0.reached, why: $0.why) }.mapError { EyeFailure($0.message) }
    }
    func cancelCloud() {
        cloudCancel?.cancel(); cloudCancel = nil
    }
    /// The cloud brain cannot answer (offline, no account left): the local model takes over when installed. The words for
    /// the turn's result.
    func fallBackToLocal(_ why: String) -> String {
        // No local model: Auto stays, and the next request tries the cloud again (back online, usage reset).
        guard localReady else { return why + " · " + cloudMissing }
        cloud = nil
        Task { @MainActor in EyeController.shared.run.startLocalEngine() }
        return why + " · " + L("로컬 모델로 바꾸는 중이야. 준비되면 다시 말해줘.", "Switching to the local model. Say it again once ready.")
    }

    // Eye always acts (no observe-only mode). A new install's hands are off: the first Turn On asks once, in one sheet.
    private func askHandsOnce() {
        guard !handsOn, !UserDefaults.app.bool(forKey: "eyeHandsAsked") else { return }
        UserDefaults.app.set(true, forKey: "eyeHandsAsked")
        let alert = NSAlert()
        alert.messageText = L("Eye가 직접 해요", "Eye does it for you")
        alert.informativeText = L("일반 앱 열기·확인된 버튼 누르기는 바로 하고, 보내기·삭제·결제·알림 확인·Return·민감한 앱(설정·터미널·암호 관리자)·미확인 좌표는 매번 카드로 물어요. 설정 › AI별 권한에서 '묻기'로 바꿀 수 있어요.",
                                  "Verified general actions run right away. Sending, deleting, paying, alert confirmations, Return, sensitive apps (Settings, Terminal, password managers) and unverified coordinates always show an approval card. Change to Ask in AI Settings any time.")
        alert.addButton(withTitle: L("켜기", "Turn On"))
        alert.addButton(withTitle: L("나중에", "Not Now"))
        if alert.runModal() == .alertFirstButtonReturn { setHands(true) }
    }

    func turnOff(why: String? = nil) {
        run.stop()
        cloud = nil
        let before: EyePanel.Mode = panel.isVisible ? .expanded : panel.isMinimized ? .minimized : .hidden
        EyeOverlay.shared.hideCursor()
        state = why.map { .failed($0) } ?? .off
        say(why ?? L("꺼짐", "Off"))
        if why == nil { _ = EyeOverlay.shared.clearAll() }
        switch EyePanel.nextMode(from: before, isOn: isOn, busy: busy, event: why == nil ? .turnedOff : .failed) {
        case .hidden where before != .hidden: panel.hide()
        case .expanded where before != .expanded: panel.show(focus: false)
        case .hidden, .expanded, .minimized: break
        }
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

    // Listen while expanded (or minimized when listenWhenMinimized is on), Eye is on and mic is not muted.
    // ⌘D is handled ONLY by EyeWindow.performKeyEquivalent when the panel is key window — never globally (W8).
    func updateEars() {
        guard #available(macOS 26.0, *) else { return }
        let shown = panel.isVisible || (panel.isMinimized && listenWhenMinimized)
        let want = voiceWanted && shown && (state == .idle || state == .working)
        if want, ears == nil {
            let voice = EyeVoice(language: voiceLanguage, echo: speakAnswers)
            voice.hearing = { [weak voice] text in
                guard let voice, EyeController.shared.ears === voice else { return }
                let me = EyeController.shared
                let startedSpeaking = me.hearing.isEmpty && !text.isEmpty
                // Speech continued: cancel any pending speculative decide and discard stale speculation.
                if text != me.hearing { me.run.cancelSpeculation(discard: true) }
                me.hearing = text
                me.panel.refresh()
                // W11: on the first volatile words, update clean screen memory so vision finishes while the user speaks.
                if startedSpeaking { me.run.speechStarted() }
            }
            voice.clause = { [weak voice] turnID, clauseText in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.run.handleEarlyClause(turnID: turnID, text: clauseText)
            }
            voice.paused = { [weak voice] turnID, text in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.run.startSpeculativeDecide(turnID: turnID, text: text)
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
            if !run.lastVisibleLabels.isEmpty { voice.setContextWords(run.lastVisibleLabels) }
            Task { if self.ears === voice { await voice.start() } }
        } else if !want, let voice = ears as? EyeVoice {
            ears = nil
            voice.stop()
            hearing = ""
        }
        panel.refresh()
    }

    /// A new language or echo setting: listen again with it.
    private func restartEars() {
        guard #available(macOS 26.0, *), let voice = ears as? EyeVoice else { return }
        ears = nil
        voice.stop()
        hearing = ""
        updateEars()
    }

    func setContextWords(_ labels: [String]) {
        if #available(macOS 26.0, *), let voice = ears as? EyeVoice { voice.setContextWords(labels) }
    }

    private func heard(_ heard: EyeSpeech.Heard) {
        run.cancelSpeculation(discard: false)
        let active = panel.isVisible || (panel.isMinimized && listenWhenMinimized)
        guard active else { return updateEars() }
        // W8: while minimized, ambient chatter never goes to the model; only explicit stop or parsed commands execute.
        if panel.isMinimized {
            switch heard {
            case .nothing: return
            case .stop:
                submit(L("멈춰", "stop"), voice: true, as: .stop)
            case .goal(let text):
                if EyeMinimizedFilter.allow(text, isApp: { EyeApps.shared.knows($0) }) {
                    submit(text, voice: true, as: .goal(text))
                } else {
                    panel.showPillNote("🎙 \(text) · " + L("명령 아님", "Not a command"))
                }
            case .reply(let text), .unclear(let text):
                panel.showPillNote("🎙 \(text) · " + L("명령 아님", "Not a command"))
            }
            return
        }
        switch heard {
        case .nothing: return
        case .stop: submit(L("멈춰", "stop"), voice: true, as: .stop)
        case .goal(let text), .reply(let text), .unclear(let text): submit(text, voice: true, as: heard)
        }
        panel.giveBackKeyboard()
    }

    // W6: speaks an answer via EyeVoice's AEC-enabled audio engine; warns if device lacks AEC.
    func speakAnswer(_ text: String) {
        guard #available(macOS 26.0, *), let voice = ears as? EyeVoice else { return }
        if !voice.aecActive {
            say(L("에코 제거 미지원 장치 · 말하는 중 받아쓰기 일시 차단", "No AEC on this audio device · mic paused while speaking"))
        }
        voice.speak(text)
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

extension EyeOverlay: EyeRunOverlay {}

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
        model.controlSize = .small
        model.addItems(withTitles: EyeEngine.choices.map { LocalServer.title(for: $0) })
        model.target = self; model.action = #selector(modelPicked)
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
        state.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = NSStackView(views: [state, NSView(), keys, mic, stop, power])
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
        let engine = EyeEngine.engineReady, repo = EyeEngine.model, have = EyeEngine.modelReady(repo)
        let cloudReady = c.cloud != nil || (!c.isOn && c.cloudPick() != nil)
        // The list grows when a vision model is added for Eye in the models window.
        let choices = EyeEngine.choices, titles = choices.map { LocalServer.title(for: $0) }
        if model.itemTitles != titles { model.removeAllItems(); model.addItems(withTitles: titles) }
        model.selectItem(at: choices.firstIndex(of: repo) ?? 0)
        speedPicker.selectItem(at: EyeSpeed.allCases.firstIndex(of: c.speed) ?? 1)
        stop.isEnabled = c.state == .working
        setup.isEnabled = !c.busy && !c.isOn
        model.isEnabled = setup.isEnabled
        setup.isHidden = (engine && have) || cloudReady   // the local model is then only the offline fallback
        setup.title = !engine ? L("엔진 설치", "Install Engine") : L("모델 받기", "Get Model")
        power.title = c.isOn ? L("끄기", "Turn Off") : L("켜기", "Turn On")
        power.isEnabled = c.isOn || ((engine && have) || cloudReady) && !c.busy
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
        // B1: while the cloud brain is on, the panel always says the screen leaves this Mac and to whom.
        let sent = c.isOn ? c.cloud.map { "☁︎ " + L("외부 전송 · ", "Sent out · ") + CloudPick.title($0) } : nil
        state.stringValue = title + (sent.map { " · " + $0 } ?? "") + (open || c.status.isEmpty ? "" : " · " + c.status)
        state.toolTip = [sent ?? "", c.status, c.lagSummary].filter { !$0.isEmpty }.joined(separator: "\n")
        let lines = Self.lines(c.turns.last, hearing: c.hearing, silent: c.turns.silent(now: Date()))
        heardLine.stringValue = lines.heard
        heardLine.textColor = c.hearing.isEmpty ? .labelColor : .secondaryLabelColor
        understoodLine.stringValue = lines.understood
        resultLine.stringValue = lines.result
        resultLine.textColor = c.turns.last.map { if case .failed = $0.outcome { return NSColor.systemOrange }; return NSColor.labelColor } ?? .labelColor
        [heardLine, understoodLine, resultLine].forEach { $0.toolTip = $0.stringValue }
        if pill != nil {
            pillDot.textColor = c.state == .working ? .systemBlue : c.isOn ? .systemGreen : .secondaryLabelColor
            pillMic.isHidden = !c.voiceAvailable
            pillMic.image = NSImage(systemSymbolName: c.voiceWanted ? "mic.fill" : "mic.slash", accessibilityDescription: L("마이크", "Mic"))
            pillMic.contentTintColor = c.listening ? .systemRed : nil
            let summary = (sent == nil ? "" : "☁︎ " + L("외부 전송 · ", "Sent out · ")) + (pillNote ?? (!c.hearing.isEmpty ? "🎙 " + c.hearing : (!lines.result.isEmpty ? lines.result : Self.pillTitle(state: c.state, listening: c.listening))))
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
        let result = turn.outcome.line + (silent ? " · " + L("생각하는 중", "still thinking") : "")
        return (heard, understood, result)
    }

    @objc func voicePressed() {
        controller.toggleVoice()
        if !isMinimized {
            if controller.voiceWanted { giveBackKeyboard() } else { show(focus: true) }
        }
    }
    @objc private func expandPressed() { show(focus: true) }
    @objc private func stopPressed() { controller.stopGoal(L("사용자가 멈춤", "Stopped by the user")) }
    @objc private func keysPressed() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
    }
    @objc private func powerPressed() { controller.isOn ? controller.turnOff() : controller.turnOn() }
    @objc private func setupPressed() { EyeEngine.engineReady ? controller.pullModel() : controller.install() }
    @objc private func modelPicked() {
        let i = model.indexOfSelectedItem
        let choices = EyeEngine.choices
        if choices.indices.contains(i) { controller.objectWillChange.send(); EyeEngine.model = choices[i] }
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
