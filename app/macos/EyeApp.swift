import AppKit
import Combine
import Carbon.HIToolbox
import AIAccounts
import AILocalization
import AIModels
@preconcurrency import AIRuntime
import AIIntegrations

// Eye of Providence: ⌃Space anywhere (⌥⌘E too) opens a small panel at the top of the screen, as Skydive does; a goal
// said or typed there is done by a vision model looking at the screen (AIIntegrations' EyeScreen) and acting through
// MacControl's checks (EyeHands). This file only connects them: the goal's loop, the ears (EyeVoice) and the panel.
//
// The brain (Settings › Eye and the panel's menu, the eye.step role): a local model (the default) is the small model on
// this Mac (AIRuntime's EyeEngine), which keeps a warm memory of the screen. Auto · fast (Claude Haiku, then a small
// ChatGPT model) and Auto · accurate (Sonnet, then Terra or Sol), after the user agreed for those accounts, send the whole
// screen of each step to a personal cloud model that may see the screen (AIRuntime's EyeCloud) and need nothing
// installed; offline or with no such account they fall back to the local model. One account's model picked by the user
// stops when it cannot answer: nothing goes to another account or the local model. Rule steps (EyeIntents: open an app,
// scroll, keys, a unique label) need no model. While a cloud model decides the panel says to whom the screen goes.
//
// Voice: while the panel is up and Eye is on, the microphone listens unless muted (the mic button, ⌘D). A finished
// sentence is the goal; one said while a goal runs replaces it; "멈춰", "그만" or "stop" alone stops it. The user's own
// mouse pauses a goal until it has been still for 2 seconds.
//
// Every request, said or typed, is a turn (AIIntegrations' EyeTurns) and gets exactly one result, also when Eye is off,
// starting, locked or has its hands off: the panel's three lines show what was heard, what Eye understood and the
// result. There is no observe-only mode; Eye acts through MacControl's cards.

/// Adapts ModelHub.screenSession (the eye.pointer model) to Eye's own types (EyeFeed, EyeAnswer), with startup
/// cancellation serialized on the App side.
@MainActor final class LocalEyeBrain: EyeBrain {
    private let powerQueue = DispatchQueue(label: "eye.power")
    private let sessionLock = NSLock()
    private nonisolated(unsafe) var activeSession: ScreenModelSession?
    private var startup: RunCancellation?
    var starting: Bool { startup != nil }
    private nonisolated var currentSession: ScreenModelSession? { sessionLock.withLock { activeSession } }
    private nonisolated var session: ScreenModelSession? { currentSession ?? ModelHub.screenSession(ModelHub.screenModel) }
    nonisolated var isOn: Bool { currentSession?.isOn ?? ModelHub.screenIsOn }
    nonisolated var profile: EyeProfile {
        let p = session?.profile ?? ScreenProfile(budget: 1280, contextCrop: false, rekeyShare: 0.35, measured: false)
        return EyeProfile(budget: p.budget, contextCrop: p.contextCrop, rekeyShare: p.rekeyShare)
    }

    func start(progress: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (String?) -> Void) {
        let token = RunCancellation()
        startup = token
        let started = ModelHub.screenSession(ModelHub.screenModel)
        sessionLock.withLock { activeSession = started }
        powerQueue.async { [self] in
            let why = started?.start(cancel: token) { text in
                Task { @MainActor in if self.startup === token { progress(text) } }
            } ?? L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model.")
            Task { @MainActor in
                guard self.startup === token else { return }
                self.startup = nil
                if why != nil { self.sessionLock.withLock { self.activeSession = nil } }
                completion(why)
            }
        }
    }

    func stop() {
        startup?.cancel()
        startup = nil
        let target = sessionLock.withLock {
            let s = activeSession
            activeSession = nil
            return s
        } ?? ModelHub.screenSession(ModelHub.screenModel)
        powerQueue.async { target?.stop() }
    }

    private nonisolated func priority(_ value: EyePriority) -> ScreenPriority {
        switch value {
        case .speechStart: return .speechStart
        case .appChange: return .appChange
        case .background: return .background
        case .preAction: return .preAction
        }
    }

    private nonisolated func feed(_ f: ScreenFeed) -> EyeFeed {
        EyeFeed(tokens: f.tokens, visionMS: f.visionMS, prefillMS: f.prefillMS, unitPoints: f.unitPoints,
                needKeyframe: f.needKeyframe, skipped: f.skipped)
    }

    nonisolated func keyframe(png: Data, screen: CGSize, budget: Int, priority: EyePriority, instructions: String,
                              saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure> {
        guard let session else { return .failure(EyeFailure(L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model."))) }
        return session.keyframe(png: png, screen: screen, budget: budget, priority: self.priority(priority),
                                instructions: instructions, saveCheckpoint: saveCheckpoint).map(feed).mapError { EyeFailure($0.message) }
    }

    nonisolated func delta(_ crops: [(png: Data, rect: CGRect)], priority: EyePriority, budget: Int, allowMulti: Bool,
                           saveCheckpoint: String?) -> Result<EyeFeed, EyeFailure> {
        guard let session else { return .failure(EyeFailure(L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model."))) }
        return session.delta(crops, priority: self.priority(priority), budget: budget, allowMulti: allowMulti,
                             saveCheckpoint: saveCheckpoint).map(feed).mapError { EyeFailure($0.message) }
    }

    nonisolated static func answer(_ a: ScreenAnswer) -> EyeAnswer {
        EyeAnswer(action: a.action, mark: a.mark, point: a.point, destination: a.destination, direction: a.direction,
                  keys: a.keys, text: a.text, url: a.url, valid: a.valid, raw: a.raw, prefillMS: a.prefillMS,
                  decodeMS: a.decodeMS, needKeyframe: a.needKeyframe)
    }

    nonisolated func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<EyeAnswer, EyeFailure> {
        guard let session else { return .failure(EyeFailure(L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model."))) }
        return session.decide(goal: goal, note: note, maxTokens: maxTokens, fromCheckpoint: fromCheckpoint,
                              restoreAfter: restoreAfter).map(Self.answer).mapError { EyeFailure($0.message) }
    }

    nonisolated func checkpoint(_ name: String) -> Result<Int, EyeFailure> {
        guard let session else { return .failure(EyeFailure(L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model."))) }
        return session.checkpoint(name).mapError { EyeFailure($0.message) }
    }
    nonisolated func restore(_ name: String) -> Result<Int, EyeFailure> {
        guard let session else { return .failure(EyeFailure(L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model."))) }
        return session.restore(name).mapError { EyeFailure($0.message) }
    }
    nonisolated func reset() { session?.reset() }
}

// Which model decides Eye's steps (Settings › Eye and the panel's menu) is the eye.step role's ModelChoice in models.json:
// .auto(.small) is Auto · fast (Claude Haiku, a small ChatGPT model, then local), .auto(.medium) Auto · accurate (Sonnet,
// then Terra or Sol, then local), .fixed(.cloud) one account's model and nothing else (it stops when that one cannot
// answer), .localOnly the eye.pointer role's model on this Mac. A cloud choice sends the screen out, so it is kept only
// after the user agreed (EyeConsent). A fixed one names the account's id, never its name, so a renamed account stays the
// same and a removed one shows as unusable instead of picking another. The old "eyeBrain" setting moves over once.

@MainActor final class EyeController: ObservableObject, EyeRunHost {
    static let shared = EyeController()
    typealias State = EyeRun.State
    private lazy var run = EyeRun(host: self, brain: LocalEyeBrain())
    @Published var state = State.off { didSet { panel.refresh(); updateEars(); link?.eyeChanged(on: isOn) } }
    /// The app around Eye (set at start; nil in tests): accounts and usage, the chat record, chat busy, the models window.
    var link: (any EyeAppLink<[String: AIUsage], RunConditions>)?
    var record: ((UUID, String?, String) -> UUID?)? { link.map { link in { link.recordEye($0, goal: $1, line: $2) } } }
    var busy: Bool { state == .working || state == .loading || pulling != nil || installing }
    @Published private(set) var installing = false
    @Published var display = UserDefaults.app.integer(forKey: "eyeDisplay") {
        didSet { UserDefaults.app.set(display, forKey: "eyeDisplay") }
    }
    @Published var limit = EyeRun.actionLimit(UserDefaults.app.integer(forKey: "eyeLimit")) {
        didSet { UserDefaults.app.set(limit, forKey: "eyeLimit") }
    }
    nonisolated static let cloudLimit = EyeRun.cloudLimit
    @Published private(set) var choice = EyeController.savedChoice()
    /// One cloud model selected for Eye steps: its account, model id and effort.
    struct CloudStep: Equatable {
        let account: Account
        let model: String?
        let effort: String?
        var ref: ModelRef { .cloud(accountID: account.id, model: model, effort: effort) }
        static func == (a: CloudStep, b: CloudStep) -> Bool {
            a.account.id == b.account.id && a.model == b.model && a.effort == b.effort
        }
    }
    /// The cloud model this session's steps go to; nil: the local model.
    @Published private(set) var cloud: CloudStep?
    /// Models that refused a call this session ("<account id>|<model>" → why), grey in the menu (Fable's usage credits).
    @Published private(set) var broken: [String: String] = [:]
    private var cloudCancel: RunCancellation?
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
    /// Whether a chat is answering now, for the main-thread measurement.
    var chatBusy: (() -> Bool)? { link.map { link in { link.eyeChatBusy } } }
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
        let found = brainPick(), pick = cloud(of: found)
        // A model the user picked that cannot answer: stop with why, never another account or the local model.
        if let why = stopped(found) { state = .failed(why); say(why); return }
        if pick == nil, isAuto, !localReady { state = .failed(cloudMissing); say(cloudMissing); return }
        cloud = pick
        run.start()
    }

    // MARK: The brain

    nonisolated static func screenRepo(_ ref: ModelRef = ModelHub.screenModel) -> String {
        let prefix = ModelRecord.id(.eye, "")
        guard case .local(let id) = ref, id.hasPrefix(prefix) else { return "" }
        return String(id.dropFirst(prefix.count))
    }
    nonisolated static func screenRef(_ repo: String) -> ModelRef { .local(recordID: ModelRecord.id(.eye, repo)) }
    var localReady: Bool { ModelHub.screenEngineReady && ModelHub.screenModelReady(ModelHub.screenModel) }
    private var source: (accounts: [Account], usage: [String: AIUsage]) { link?.eyeSource ?? ([], [:]) }

    /// The old "eyeBrain" setting as the eye.step role's choice: "auto" Auto · fast, "accurate" Auto · accurate,
    /// "cloud:<account id>|<model>" that model at low effort (as every step called it); a new install or an unknown value
    /// is local (nothing leaves this Mac).
    nonisolated static func brainChoice(_ saved: String?) -> ModelChoice {
        switch saved ?? "" {
        case "auto": return .auto(.small)
        case "accurate": return .auto(.medium)
        case let s where s.hasPrefix("cloud:"):
            let rest = s.dropFirst("cloud:".count)
            guard let bar = rest.lastIndex(of: "|"), !rest[..<bar].isEmpty else { return .localOnly }
            let model = String(rest[rest.index(after: bar)...])
            return ModelHub.isModelName(model) ? .fixed(.cloud(accountID: String(rest[..<bar]), model: model, effort: "low")) : .localOnly
        default: return .localOnly
        }
    }
    nonisolated static let brainKey = "eyeBrain"
    /// The saved choice: the eye.step role, with "eyeBrain" moved into it once as ModelStore.migrate moves "eyeModel" (the
    /// key stays for an older app on this Mac; after this the role wins).
    nonisolated static func savedChoice(defaults: UserDefaults = .app) -> ModelChoice {
        if !ModelStore.choices.migrated.contains(brainKey) {
            let old = defaults.string(forKey: brainKey)
            ModelStore.change { c in
                if let old, !old.isEmpty, c.roles[ModelRole.eyeStep.id] == nil { c.roles[ModelRole.eyeStep.id] = brainChoice(old).saved }
                c.migrated.insert(brainKey)
            }
        }
        return ModelHub.choice(.eyeStep)
    }
    /// The one account's model a choice names; nil for Auto and local.
    nonisolated static func fixedCloud(_ choice: ModelChoice) -> (account: String, model: String)? {
        if case .fixed(.cloud(let id, let model, _)) = choice { return (id, model ?? "") }
        return nil
    }
    var fixedCloud: (account: String, model: String)? { Self.fixedCloud(choice) }
    var isFixedCloud: Bool { fixedCloud != nil }
    var isAuto: Bool { if case .auto = choice { return true }; return false }
    nonisolated static func autoTitle(_ tier: ModelTier) -> String { tier == .medium ? L("자동 · 정확", "Auto · accurate") : L("자동 · 빠름", "Auto · fast") }
    /// The order an Auto choice tries, as the menu shows it.
    nonisolated static func autoOrder(_ tier: ModelTier) -> String {
        tier == .medium ? L("Sonnet → Terra → 로컬", "Sonnet → Terra → local") : L("Haiku → ChatGPT 소형 → 로컬", "Haiku → small ChatGPT → local")
    }

    /// What Eye asks the model hub for: the screen and no transcript; accounts the user agreed to send the screen to
    /// (Auto · fast's small agreement covers only it) whose screen rule is on; the bench's order; not the models that
    /// refused a call this session. The hub adds the rest (personal accounts of kinds that keep no transcript).
    private func ask(_ s: (accounts: [Account], usage: [String: AIUsage]), for choice: ModelChoice) -> ModelAsk {
        let consent = EyeConsent.read(accounts: s.accounts), any = choice != .auto(.small), accurate = choice == .auto(.medium)
        return ModelAsk(need: [.vision, .ephemeral],
                        allowed: { $0.isLocal || (AICapabilities.rule($0, .screen) != .off && EyeConsent.covers(consent, $0.id, any: any)) },
                        score: { info in Self.model(info).flatMap { EyeBench.score($0, accurate: accurate) } },
                        skip: Set(broken.keys))
    }
    /// A row's model id or local record id, for the bench.
    nonisolated static func model(_ info: ModelInfo) -> String? {
        switch info.ref {
        case .cloud(_, let model, _): return model
        case .local(let id): return id
        }
    }
    /// The step model the choice gives now (ModelHub's eye.step pick; no network probe, as before). A model the user picked
    /// is also checked as the menu checks it (`pickedProblem`), so the menu and each step never disagree; it is never
    /// replaced (.unavailable). The hub keeps no earlier pick, so Auto's note on a move is selectCloud's (`switched`).
    func brainPick() -> ModelPick {
        let s = source
        let pick = ModelHub.pick(.eyeStep, ask(s, for: choice), accounts: s.accounts, usage: s.usage, probe: false, choice: choice)
        if isFixedCloud, let why = pickedProblem { return .unavailable(why) }
        return pick
    }
    /// The cloud model of a pick; nil when it is local, none, or the picked model cannot answer.
    private func cloud(of pick: ModelPick) -> CloudStep? {
        guard case .picked(let info, _) = pick, case .cloud(let id, let model, let effort) = info.ref,
              let account = source.accounts.first(where: { $0.id == id }) else { return nil }
        return CloudStep(account: account, model: model, effort: effort)
    }
    /// The cloud model the choice would use now; nil when local, offline, no account may see the screen, or the picked
    /// model cannot answer (`pickedProblem` says why).
    func cloudPick() -> CloudStep? { cloud(of: brainPick()) }
    /// Why a model the user picked stops: the hub's .unavailable, in the menu's words when it has them. nil for Auto and
    /// local, and for a picked model that can answer.
    private func stopped(_ pick: ModelPick) -> String? {
        guard isFixedCloud, cloud(of: pick) == nil else { return nil }
        if case .unavailable(let why) = pick { return pickedProblem ?? why }
        return pickedProblem ?? cloudMissing
    }
    /// Why this account's model cannot take the screen now (the menu's rows and a picked model ask the same).
    func unusable(_ account: Account?, _ model: String) -> String? {
        ModelHub.unusable(account, model: model, need: [.vision, .ephemeral], personal: true, usage: source.usage, broken: broken) {
            AICapabilities.rule($0, .screen) == .off ? L("AI별 권한에서 '화면'이 꺼져 있어요", "Screen is off in AI Settings") : nil
        }
    }
    /// Why the model the user picked cannot take the screen now (the same check as the menu's); nil when it can or the
    /// choice is not one model.
    var pickedProblem: String? {
        guard let (id, model) = fixedCloud else { return nil }
        let s = source, account = s.accounts.first { $0.id == id }
        if let why = unusable(account, model) { return why }
        if let account, !EyeConsent.covers(EyeConsent.read(accounts: s.accounts), account.id, any: true) {
            return L("이 계정으로 화면을 보내는 데 동의하지 않았어요", "You have not agreed to send the screen to this account")
        }
        return nil
    }
    var canTurnOn: Bool { localReady || cloudPick() != nil }
    /// Why Auto has no cloud model now.
    var cloudMissing: String {
        ModelHub.online ? L("화면을 볼 수 있는 개인 Claude·ChatGPT 계정이 없고 로컬 모델도 없어요. 설정 › AI별 권한에서 그 계정의 '화면'을 켜거나 설정 › Eye에서 로컬 모델을 받아 주세요.",
                            "No personal Claude or ChatGPT account may see the screen, and no local model is installed. Turn on Screen for that account in AI Settings, or get the local model in Settings › Eye.")
            : L("오프라인이고 로컬 모델이 없어요. 연결을 확인하거나 설정 › Eye에서 로컬 모델을 받아 주세요.",
                "Offline, and no local model is installed. Check the connection or get the local model in Settings › Eye.")
    }
    /// The settings line: who decides now, and what happens when it cannot.
    var brainLine: String {
        let goes = L(" · 화면을 이 계정으로 보내요", " · the screen goes to this account")
        if let cloud, isOn { return L("지금 사용: ", "Now: ") + Self.title(cloud) + goes + stopsLine }
        if let pick = cloudPick() { return L("켜면 사용: ", "When on: ") + Self.title(pick) + goes + stopsLine }
        if let why = pickedProblem { return L("지금 못 씀: ", "Cannot use now: ") + why + stopsLine }
        let local = L("로컬: ", "Local: ") + ModelRecord.shortTitle(Self.screenRepo()) + (localReady ? "" : L(" (받지 않음)", " (not installed)"))
        return isAuto ? local + " · " + (ModelHub.online ? L("화면을 볼 수 있는 개인 계정이 없어요", "no personal account may see the screen") : L("오프라인", "offline"))
            : local + L(" · 화면이 Mac 밖으로 나가지 않아요", " · the screen never leaves this Mac")
    }
    private var stopsLine: String {
        isFixedCloud ? "\n" + L("못 쓰면 멈춤 · 다른 계정·모델로 보내지 않아요", "Stops when it cannot answer · never sent to another account or model") : ""
    }
    /// The menu may change the model now: Eye is off, or on with nothing going on (no goal, no voice being heard, no
    /// card or question waiting, nothing starting or installing).
    var canSwitch: Bool { !busy && hearing.isEmpty && (!isOn || (state == .idle && run.quiet)) }

    /// The menu's pick (the panel's or the settings card's). A cloud choice first asks the accounts it may send the
    /// screen to that the user has not agreed to (cancel keeps the old choice). While Eye is on and quiet it switches at
    /// once: a late answer is dropped, the local engine starts or stops, and the choice is saved only once that worked;
    /// a failure goes back to the old choice (`revert`). `repo` is a local model of the menu (the eye.pointer role).
    func setChoice(_ new: ModelChoice, local repo: String? = nil) {
        let oldRepo = Self.screenRepo(), newRepo = repo ?? oldRepo
        // The same choice again: asks the accounts added since, and Auto that fell back to local tries the cloud again.
        if new == choice, newRepo == oldRepo {
            guard isAuto, canSwitch, agree(to: new) else { return }
            if isOn, cloud == nil, let pick = cloudPick() {
                cloud = pick
                run.leaveLocal()
                say(L("준비됨 · ☁︎ ", "Ready · ☁︎ ") + Self.title(pick))
            }
            objectWillChange.send(); panel.refresh()
            return
        }
        guard canSwitch else {
            objectWillChange.send(); panel.refresh()
            return say(L("작업이 끝난 뒤에 모델을 바꿀 수 있어요", "Change the model once the work is done"))
        }
        guard agree(to: new) else { objectWillChange.send(); panel.refresh(); return }
        let old = choice
        guard isOn else {
            if newRepo != oldRepo { ModelHub.screenModel = Self.screenRef(newRepo) }
            choice = new
            return save()
        }
        // On a model the user picked that cannot answer now: not switched, the old one stays.
        let before = choice
        choice = new
        let found = brainPick(), pick = cloud(of: found)
        if let why = stopped(found) {
            choice = before
            objectWillChange.send(); panel.refresh()
            return say(why)
        }
        cancelCloud()
        let wasLocal = cloud == nil
        if newRepo != oldRepo { ModelHub.screenModel = Self.screenRef(newRepo) }
        if let pick {
            cloud = pick
            if wasLocal { run.leaveLocal() }
            say(L("준비됨 · ☁︎ ", "Ready · ☁︎ ") + Self.title(pick))
            return save()
        }
        // To the local model (picked, or Auto with no cloud model now): the engine starts (again with a new model).
        guard localReady else {
            choice = before
            if newRepo != oldRepo { ModelHub.screenModel = Self.screenRef(oldRepo) }
            objectWillChange.send(); panel.refresh()
            return say(cloudMissing)
        }
        cloud = nil
        let restart = wasLocal && newRepo != oldRepo
        run.startLocalEngine(restart: restart) { [weak self] why in
            guard let self else { return }
            guard let why else { return self.save() }
            self.revert(to: old, repo: oldRepo, why: why)
        }
        panel.refresh()
    }
    private func save() {
        ModelHub.set(.eyeStep, choice)
        objectWillChange.send()
        panel.refresh()
    }
    /// The local model did not start: back to the old choice; when that fails too, Eye turns off with why.
    private func revert(to old: ModelChoice, repo oldRepo: String, why: String) {
        let failed = L("모델을 바꾸지 못했어요: ", "Could not change the model: ") + why
        choice = old
        if Self.screenRepo() != oldRepo { ModelHub.screenModel = Self.screenRef(oldRepo) }
        if let pick = cloudPick() {
            cloud = pick
            state = .idle
            say(failed + " · " + L("이전 선택으로 돌아갔어요", "Back to the previous choice"))
        } else if Self.fixedCloud(old) == nil, localReady {
            run.startLocalEngine(restart: true) { [weak self] again in
                guard let self else { return }
                if let again { self.turnOff(why: failed + " · " + again) } else { self.say(failed + " · " + L("이전 모델로 돌아갔어요", "Back to the previous model")) }
            }
        } else {
            turnOff(why: failed)
        }
        objectWillChange.send()
        panel.refresh()
    }

    /// The accounts a cloud choice may send the screen to that the user has not agreed to yet, asked once for all of them,
    /// with the model, that every step sends it again and that it uses the subscription. True when nothing is missing or
    /// the user agreed.
    private func agree(to new: ModelChoice) -> Bool {
        let s = source, consent = EyeConsent.read(accounts: s.accounts)
        let any = new != .auto(.small)
        let accounts: [Account]
        let model: String
        switch new {
        case .localOnly, .fixed(.local): return true
        case .auto(.small):
            accounts = EyeConsent.personal(s.accounts)
            model = L("가장 작은 모델(Claude Haiku, ChatGPT 소형)", "smallest model (Claude Haiku, a small ChatGPT model)")
        case .auto:
            accounts = EyeConsent.personal(s.accounts)
            model = L("중형 모델(Claude Sonnet, ChatGPT Terra 또는 Sol)", "mid model (Claude Sonnet, ChatGPT Terra or Sol)")
        case .fixed(.cloud(let id, let picked, _)):
            let picked = picked ?? ""
            accounts = s.accounts.filter { $0.id == id }
            model = accounts.first.map { Self.modelTitle($0, picked) } ?? picked
        }
        let missing = accounts.filter { !EyeConsent.covers(consent, $0.id, any: any) }
        guard !missing.isEmpty else { return true }
        let names = missing.map(Self.who).joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = L("화면을 클라우드 AI로 보낼까요?", "Send the screen to a cloud AI?")
        alert.informativeText = L("모델이 필요한 단계마다 화면 전체(열려 있는 메일·메신저·문서 포함)와 화면의 버튼 이름을 아래 계정의 \(model)로 보내요. 한 목표에 최대 \(Self.cloudLimit)번 보내고, 끝났는지 확인할 때도 보내요. 기록을 남기지 않는 방식으로 부르고 보낸 사진은 바로 지워요. 구독 사용량이 쓰이고, 큰 모델일수록 많이 써요. 학교·회사 계정과 AI별 권한에서 '화면'이 꺼진 계정은 쓰지 않아요.\n\n계정: \(names)",
                                  "Each step that needs a model sends the whole screen (open mail, messages and documents included) and its button names to the \(model) of the accounts below: up to \(Self.cloudLimit) times a goal, and once more to check it is done. The call keeps no session and the picture is deleted at once. It uses your subscription, a bigger model more. School or work accounts and accounts whose Screen permission is off are never used.\n\nAccounts: \(names)")
        alert.addButton(withTitle: L("동의하고 사용", "Agree and Use"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        EyeConsent.agree(missing.map(\.id), any: any)
        return true
    }
    /// "Claude (개인)": an account as the panel names it.
    nonisolated static func who(_ account: Account) -> String {
        account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
    }
    /// "Sonnet 5.5": a model id as its account's list names it.
    nonisolated static func modelTitle(_ account: Account, _ model: String) -> String {
        ModelHub.models(for: account).first { Self.model($0) == model }?.shortTitle ?? model
    }
    /// "Sonnet 5.5": a pick's model as its account's list names it.
    nonisolated static func modelTitle(_ pick: CloudStep) -> String {
        pick.model.map { modelTitle(pick.account, $0) } ?? pick.account.provider.title
    }
    /// "Claude (개인) · Haiku": who answers, as the settings line and Eye's panel name it.
    nonisolated static func title(_ pick: CloudStep) -> String {
        who(pick.account) + (pick.model.map { " · " + modelTitle(pick.account, $0) } ?? "")
    }
    /// The run conditions of a cloud step: the app's plain ones (`base`: no folders, no Mac tools), and for Codex no shell
    /// and no web either, so one answer is one model reply.
    nonisolated static func cloudRun(_ account: Account, base: RunConditions) -> RunConditions {
        var run = base
        run.prefix += ModelHub.plainPrefix(account)
        return run
    }
    nonisolated static func needsCredits(_ text: String) -> Bool { text.lowercased().contains("usage credits") }

    /// One stateless cloud call with the screen (0600 PNG in a 0700 folder, removed when done) through ModelHub.
    /// `onText` given: streams Claude's reply as written (`ModelHub.stream`), else reads the whole reply (`ModelHub.ask`).
    nonisolated static func sendCloud(_ ref: ModelRef, accountTitle: String, png: Data, prompt: String, run: RunConditions,
                                      cancel: RunCancellation, wait: TimeInterval,
                                      onText: ((String) -> Void)?) -> Result<String, EyeFailure> {
        let result: Result<String, ModelFailure>
        do {
            result = try ModelHub.withTemporaryImage(EyePrompt.shrunk(png)) { file in
                let request = ModelRequest(prompt: prompt, images: [file], timeout: wait, run: run.tagged("eye"), ephemeral: true)
                return onText.map { ModelHub.stream(ref, request, cancel: cancel, onText: $0) }
                    ?? ModelHub.ask(ref, request, cancel: cancel)
            }
        } catch { return .failure(EyeFailure(L("화면을 보낼 준비를 못 했어요.", "Could not prepare the screen to send."))) }
        switch result {
        // Fable on a subscription answers this as its reply: a failure, so the App greys the model out.
        case .success(let text) where needsCredits(text) && !EyePrompt.fits(text):
            return .failure(EyeFailure(L("이 모델은 usage credits가 필요해요", "This model needs usage credits")))
        case .success(let text): return .success(text)
        case .failure(.timedOut): return .failure(EyeFailure(L("클라우드 답이 늦어요.", "The cloud model did not answer in time.")))
        case .failure(.missingTool): return .failure(EyeFailure(L("\(accountTitle) 도구가 없어요.", "\(accountTitle)'s tool is missing.")))
        case .failure(.failed(let why)): return .failure(EyeFailure(why))
        }
    }

    // One stateless full-screen call per step through ModelHub.stream/ask, with EyePrompt's prompt and line reader.
    // Pick again before each paid request.
    var usingCloud: Bool { cloud != nil }
    var cloudTitle: String? { cloud.map { Self.title($0) } }
    var cloudMarks: Int { EyePrompt.marks }
    var cloudOnline: Bool { ModelHub.online }
    /// Who decides the next step: Auto picks again before each paid call (usage, sign-in, permission may have changed) and
    /// says when it moved on ("Haiku 못 씀(사용량 0) → Luna"); a picked model is checked again, never replaced.
    func selectCloud() -> String? {
        switched = nil
        guard let pick = cloudPick() else { return nil }
        let before = cloud
        cloud = pick
        guard isAuto, let before, before != pick else { return Self.title(pick) }
        // The pick's note: the one it moved on from; back to an earlier one of the order (its usage came back): none.
        guard let why = unusable(source.accounts.first { $0.id == before.account.id }, before.model ?? "") else { return Self.title(pick) }
        switched = Self.modelTitle(before) + L(" 못 씀(", " unavailable (") + why + ") → " + Self.modelTitle(pick)
        return Self.modelTitle(before) + L(" 못 씀(", " unavailable (") + why + ") → " + Self.title(pick)
    }
    /// Auto moved on at the last selectCloud: "Haiku 5.5 못 씀(사용량이 남지 않았어요) → GPT-6-Luna".
    private var switched: String?
    /// The model of this step, for the turn's result line ("Sonnet 5.5", "Qwen3.5 4B"), or Auto's move.
    var modelTitle: String { switched ?? cloud.map(Self.modelTitle) ?? ModelRecord.shortTitle(Self.screenRepo()) }
    /// 7/9: Claude's lines go to the loop as each is written (`ModelHub.stream`); ChatGPT's come whole at the end.
    func decideCloud(png: Data, screen: CGSize, goal: String, note: String) -> AsyncStream<EyeCloudEvent> {
        var out: AsyncStream<EyeCloudEvent>.Continuation!
        let events = AsyncStream<EyeCloudEvent> { out = $0 }
        guard let pick = cloud else { out.yield(.end(nil)); out.finish(); return events }
        let token = RunCancellation()
        cloudCancel = token
        let run = Self.cloudRun(pick.account, base: link?.eyeRun(pick.account) ?? RunConditions())
        let instr = EyeInstructions.promptSuffix(for: instructions), sink = out!
        let ref = pick.ref, accountTitle = pick.account.provider.title
        let ended: @MainActor @Sendable () -> Void = { [weak self] in if self?.cloudCancel === token { self?.cloudCancel = nil } }
        Task.detached {
            let feed = EyePrompt.LineFeed(screen: screen) { sink.yield(.lines($0)) }
            let prompt = EyePrompt.prompt(goal: goal, note: note, screen: screen, instructions: instr)
            let answer = Self.sendCloud(ref, accountTitle: accountTitle, png: png, prompt: prompt, run: run,
                                        cancel: token, wait: EyePrompt.timeout, onText: feed.read).map(feed.whole)
            sink.yield(.end(token.isCancelled ? nil : answer))
            sink.finish()
            await ended()
        }
        return events
    }
    /// 9/9: the same account, model and run conditions look at the settled screen once more after a `done` (`ModelHub.ask`).
    func verifyCloud(png: Data, screen: CGSize, goal: String, done: String) async -> Result<EyeReached, EyeFailure>? {
        // Offline: no check (the done is believed, as before). Lost permission stops before this (verifyBlocked).
        guard let pick = cloud, verifyBlocked() == nil, ModelHub.online else { return nil }   // Auto offline: believed
        let token = RunCancellation()
        cloudCancel = token
        let run = Self.cloudRun(pick.account, base: link?.eyeRun(pick.account) ?? RunConditions())
        let ref = pick.ref, accountTitle = pick.account.provider.title
        let found = await Task.detached {
            let prompt = EyePrompt.checkPrompt(goal: goal, done: done, screen: screen)
            return Self.sendCloud(ref, accountTitle: accountTitle, png: png, prompt: prompt, run: run,
                                  cancel: token, wait: EyePrompt.checkTimeout, onText: nil).flatMap { text in
                EyePrompt.reached(text).map { .success($0) }
                    ?? .failure(EyeFailure(L("확인 답을 읽지 못했어요.", "Could not read the check's answer.")))
            }
        }.value
        if cloudCancel === token { cloudCancel = nil }
        guard !token.isCancelled else { return nil }
        return found
    }
    func cancelCloud() {
        cloudCancel?.cancel(); cloudCancel = nil
    }
    /// 9/9: the step's model must check its own done; the account lost the screen since the step (its rule turned off,
    /// removed) or the user moved to the local model: why no check may run, so the done is not believed.
    func verifyBlocked() -> String? {
        guard let pick = cloud else { return L("클라우드 모델이 아니에요", "Not a cloud model") }
        // A picked model checks its own done or none does: offline, no usage or signed out ends here too.
        if isFixedCloud, let why = pickedProblem { return why }
        guard let now = source.accounts.first(where: { $0.id == pick.account.id }) else { return L("계정이 없어요 (삭제됨)", "The account is gone") }
        let allowed = !EyeConsent.personal([now]).isEmpty && AICapabilities.rule(now, .screen) != .off
        return allowed ? nil : L("AI별 권한에서 '화면'이 꺼졌어요", "Screen was turned off in AI Settings")
    }
    /// The menu's Check Again: models greyed out by a refused call get another try, and the lists are read again;
    /// nothing is sent (the next step checks connection, permission and usage).
    func recheck() {
        broken = [:]
        for account in EyeConsent.personal(source.accounts) { ModelHub.refreshModels(account) }
        objectWillChange.send(); panel.refresh()
        say(pickedProblem.map { L("아직 못 씀: ", "Still unavailable: ") + $0 } ?? L("다시 확인했어요", "Checked again"))
    }
    /// A cloud call failed: a model that needs usage credits is greyed out. True when Auto has another model to try now.
    func cloudFailed(_ why: String) -> Bool {
        guard Self.needsCredits(why), let pick = cloud, let model = pick.model else { return false }
        broken[pick.account.id + "|" + model] = L("usage credits가 필요해요", "Needs usage credits")
        panel.refresh()
        return isAuto && cloudPick() != nil
    }
    /// The cloud brain cannot answer (offline, no account left). Auto: the local model takes over when installed. A
    /// model the user picked: it stops with why, nothing else is called. The words for the turn's result.
    func cloudUnavailable(_ why: String) -> String {
        if isFixedCloud {
            return why + " · " + (pickedProblem ?? cloudMissing) + " · "
                + L("다른 계정·모델로 보내지 않았어. 패널의 모델 메뉴에서 [다시 확인]하거나 모델을 바꿔줘.", "Nothing was sent to another account or model. Use Check Again or pick another model in the panel's model menu.")
        }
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
            let why = ModelHub.installScreenEngine { text in Task { @MainActor in EyeController.shared.say(text) } }
            await MainActor.run { EyeController.shared.installing = false; EyeController.shared.link?.eyeChanged(on: false); EyeController.shared.say(why ?? L("엔진 설치 끝", "Engine installed")) }
        }
    }

    @Published private var pulling: RunCancellation?
    func pullModel() {
        guard !busy, !isOn else { return }
        let ref = ModelHub.screenModel, token = RunCancellation()
        pulling = token
        say(L("모델 받는 중", "Getting the model"))
        Task.detached {
            let why = ModelHub.pullScreenModel(ref, cancel: token) { fraction in
                Task { @MainActor in EyeController.shared.say(L("모델 받는 중 ", "Getting the model ") + "\(Int((fraction ?? 0) * 100))%") }
            }
            await MainActor.run {
                EyeController.shared.pulling = nil
                EyeController.shared.link?.eyeChanged(on: false)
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
@MainActor final class EyePanel: NSObject, NSTextFieldDelegate, NSWindowDelegate, NSMenuDelegate {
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
        // One menu for every model (EyeModelSettings.swift): rebuilt each time it opens, its button names the choice.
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
        let engine = ModelHub.screenEngineReady, have = ModelHub.screenModelReady(ModelHub.screenModel)
        let cloudReady = c.cloud != nil || (!c.isOn && c.cloudPick() != nil)
        if model.numberOfItems == 0 { model.addItem(withTitle: "") }
        model.setTitle(c.choiceTitle)
        model.toolTip = c.canSwitch ? c.brainLine : L("작업 중에는 모델을 바꿀 수 없어요", "The model is locked while Eye works")
        speedPicker.selectItem(at: EyeSpeed.allCases.firstIndex(of: c.speed) ?? 1)
        stop.isEnabled = c.state == .working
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
