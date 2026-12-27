import AppKit
import Combine
import Carbon.HIToolbox
import AIAccounts
import AILocalization
import AIModels
@preconcurrency import AIRuntime

// Eye of Providence: ⌃Space anywhere (⌥⌘E too) opens a small panel at the top of the screen, as Skydive does; a goal
// said or typed there is done by a vision model looking at the screen (EyeScreen) and acting through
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
// Every request, said or typed, is a turn (EyeTurns) and gets exactly one result, also when Eye is off,
// starting, locked or has its hands off: the panel's three lines show what was heard, what Eye understood and the
// result. There is no observe-only mode; Eye acts through MacControl's cards.

/// Adapts ModelHub.screenSession (the eye.pointer model) to Eye's own types (EyeFeed, EyeAnswer), with startup
/// cancellation serialized on the main actor.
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
    nonisolated func score(_ candidates: [String], question: String) -> Result<ScreenScores, ScreenFailure> {
        guard let session else { return .failure(ScreenFailure(L("Eye 모델을 찾을 수 없어요.", "Could not find the Eye model."))) }
        return session.score(candidates, question: question, fromCheckpoint: nil)
    }
}

// Which model decides Eye's steps (Settings › Eye and the panel's menu) is the eye.step role's ModelChoice in models.json:
// .auto(.small) is Auto · fast (Claude Haiku, a small ChatGPT model, then local), .auto(.medium) Auto · accurate (Sonnet,
// then Terra or Sol, then local), .fixed(.cloud) one account's model and nothing else (it stops when that one cannot
// answer), .localOnly the eye.pointer role's model on this Mac. A cloud choice sends the screen out, so it is kept only
// after the user agreed (EyeConsent). A fixed one names the account's id, never its name, so a renamed account stays the
// same and a removed one shows as unusable instead of picking another. The old "eyeBrain" setting moves over once.

@MainActor public final class EyeController: ObservableObject, EyeRunHost {
    public static let shared = EyeController()
    public typealias State = EyeRun.State
    private lazy var run = EyeRun(host: self, brain: LocalEyeBrain())
    @Published public internal(set) var state = State.off { didSet { panel?.refresh(); updateEars(); link?.eyeChanged(on: isOn); bench.stateChanged(); if !isOn { dropCaller() } } }
    /// M8: the 40-task runner's folder, watched even while Eye is off when `eyeBenchInbox` names a safe folder.
    private lazy var bench = EyeBenchInbox(status: { [weak self] in self?.benchStatus ?? EyeBenchInbox.Status(eye: "off", state: "off", model: nil, why: nil, busy: false) },
                                           turnOn: { [weak self] in self?.turnOn(askHands: false) },
                                           beginModel: { [weak self] name in self?.beginBenchModel(name) },
                                           endModel: { [weak self] in self?.endBenchModel() },
                                           submit: { [weak self] text, voice in self?.submit(text, voice: voice) },
                                           turn: { [weak self] id in self?.run.turns.turn(id) })
    /// The app around Eye (set at start; nil in tests): accounts and usage, the chat record, chat busy, the models window.
    public var link: (any EyeAppLink<[String: AIUsage], RunConditions>)?
    var record: ((UUID, String?, String) -> UUID?)? { link.map { link in { link.recordEye($0, goal: $1, line: $2) } } }
    public var busy: Bool { state == .working || state == .loading || pulling != nil || installing }
    @Published private(set) var installing = false
    @Published public var display = UserDefaults.app.integer(forKey: "eyeDisplay") {
        didSet { UserDefaults.app.set(display, forKey: "eyeDisplay") }
    }
    @Published public var limit = EyeRun.actionLimit(UserDefaults.app.integer(forKey: "eyeLimit")) {
        didSet { UserDefaults.app.set(limit, forKey: "eyeLimit") }
    }
    public nonisolated static let cloudLimit = EyeRun.cloudLimit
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
    /// Per-request bench step model override (never written to `choice` or `models.json`).
    private var taskCloud: (step: CloudStep, tier: ModelTier)?
    private var activeCloud: CloudStep? { taskCloud?.step ?? cloud }
    /// Models that refused a call this session ("<account id>|<model>" → why), grey in the menu (Fable's usage credits).
    @Published private(set) var broken: [String: String] = [:]
    private var cloudCancel: RunCancellation?
    @Published public var voiceLanguage = UserDefaults.app.string(forKey: "eyeVoiceLanguage") ?? EyeSpeech.languages[0].id {
        didSet { UserDefaults.app.set(voiceLanguage, forKey: "eyeVoiceLanguage"); restartEars() }
    }
    @Published public var shortcut = UserDefaults.app.integer(forKey: "eyeShortcut") {
        didSet {
            UserDefaults.app.set(shortcut, forKey: "eyeShortcut")
            hotKeys.forEach { UnregisterEventHotKey($0) }
            hotKeys.removeAll()
            installHotKey()
            panel?.refresh()
        }
    }
    /// Eye's hands: its account's mouse-and-keyboard and apps rules in AI Settings; `.on` lets verified general actions run
    /// without a card while sensitive apps, risky buttons/keys/Return and unverified clicks still ask (W9).
    public var handsOn: Bool { AICapabilities.rule(EyeHands.account, .input) != .off }
    public var handsAskAlways: Bool { AICapabilities.rule(EyeHands.account, .input) == .ask }
    public func setHands(_ on: Bool, askAlways: Bool = false) {
        let rule: CapabilityRule = on ? (askAlways ? .ask : .on) : .off
        AICapabilities.set(rule, for: EyeHands.account, .apps)
        AICapabilities.set(rule, for: EyeHands.account, .input)
        if rule != .on { EyeHands.setFullAccess(false) }
        objectWillChange.send()
        panel?.refresh()
    }
    /// Settings › Eye › Hands and the first Turn On: off, a card for every action, a card only for risky ones, or full access.
    public enum HandsMode: String, CaseIterable { case off, askAlways, risky, full }
    public var handsMode: HandsMode {
        switch AICapabilities.rule(EyeHands.account, .input) {
        case .off: return .off
        case .ask: return .askAlways
        case .on: return EyeHands.fullAccess ? .full : .risky
        }
    }
    public func setHandsMode(_ mode: HandsMode) {
        setHands(mode != .off, askAlways: mode == .askAlways)
        EyeHands.setFullAccess(mode == .full)
        objectWillChange.send()
        panel?.refresh()
    }
    public static func handsTitle(_ mode: HandsMode) -> String {
        switch mode {
        case .off: return L("끔", "Off")
        case .askAlways: return L("모든 조작 매번 묻기", "Ask on every action")
        case .risky: return L("위험한 것만 묻기", "Ask only for risky actions")
        case .full: return L("전권", "Full access")
        }
    }

    /// W12: user custom instructions appended to the system prompt on the next keyframe (never weakens safety rules).
    @Published public var instructions: String = EyeInstructions.text {
        didSet {
            EyeInstructions.text = instructions
            run.instructionsChanged()
        }
    }
    @Published public var speed: EyeSpeed = EyeSpeed(rawValue: UserDefaults.app.string(forKey: "eyeSpeed") ?? "") ?? .balanced {
        didSet { UserDefaults.app.set(speed.rawValue, forKey: "eyeSpeed"); panel?.refresh() }
    }
    @Published public var sound = UserDefaults.app.object(forKey: "eyeSound") as? Bool ?? true {
        didSet { UserDefaults.app.set(sound, forKey: "eyeSound") }
    }
    @Published public var speakAnswers = UserDefaults.app.object(forKey: "eyeSpeakAnswers") as? Bool ?? true {
        didSet { UserDefaults.app.set(speakAnswers, forKey: "eyeSpeakAnswers"); restartEars() }   // echo cancelling follows it
    }
    @Published public var listenWhenMinimized = UserDefaults.app.object(forKey: "eyeListenMinimized") as? Bool ?? true {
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
    // The windows come with the app's link: a controller without one (tests between their links) shows none.
    private var panel: EyePanel? { link == nil ? nil : EyePanel.shared }

    public var isOn: Bool { state != .off && !{ if case .failed = state { return true }; return false }() }

    // MARK: Hot key

    // ⌃Space as Skydive; ⌥⌘E stays for a Mac where ⌃Space is another app's or macOS's (the input source shortcut).
    private var hotKeys: [EventHotKeyRef] = []
    private var controlSpaceRegistered = false
    private(set) var controlSpaceTaken = false
    public func installHotKey() {
        bench.update(watch: true)
        guard hotKeys.isEmpty else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        if handler == nil {
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var key = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr, key.signature == 0x4559_4550 else { return OSStatus(eventNotHandledErr) }
                let mic = key.id == 4
                DispatchQueue.main.async {
                    guard let panel = EyeController.shared.panel else { return }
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

    var overlay: EyeOverlay? { link == nil ? nil : EyeOverlay.shared }
    var status: String { run.status }
    var turns: EyeTurns { run.turns }
    var lagSummary: String { run.lagSummary }
    func refreshPanel() { panel?.refresh() }
    /// The app's menu item and Settings' Open Panel button (the panel itself stays inside: its delegates are AppKit's).
    public func showPanel(focus: Bool) { EyePanel.shared.show(focus: focus); warmCloud() }
    public func hidePanel() { EyePanel.shared.hide() }
    func placePanel() { panel?.place() }
    func isSubmitting(_ event: NSEvent) -> Bool { panel?.isSubmitting(event) == true }
    func say(_ text: String) { run.say(text) }
    func stopGoal(_ why: String) { run.stopGoal(why) }
    @discardableResult
    func submit(_ text: String, voice: Bool, as given: EyeSpeech.Heard? = nil) -> UUID? {
        run.submit(text, voice: voice, as: given)
    }

    public func turnOn() { turnOn(askHands: true) }

    func turnOn(askHands: Bool) {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        guard !run.locked else { return say(L("잠금 해제 후 켜세요.", "Unlock the screen first.")) }
        if askHands { askHandsOnce() }
        guard #available(macOS 14.0, *) else { state = .failed(L("Eye of Providence는 macOS 14 이상에서 쓸 수 있어요.", "Eye of Providence needs macOS 14 or later.")); return }
        if let task = taskCloud {
            if let why = benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read(accounts: source.accounts)) {
                state = .failed(why); say(why); return
            }
            run.start()
            return
        }
        let found = brainPick(), pick = cloud(of: found)
        // A model the user picked that cannot answer: stop with why, never another account or the local model.
        if let why = stopped(found) { state = .failed(why); say(why); return }
        if pick == nil, isAuto, !localReady { state = .failed(cloudMissing); say(cloudMissing); return }
        cloud = pick
        run.start()
    }

    var benchStatus: EyeBenchInbox.Status {
        let eye: String, why: String?
        switch state {
        case .off: eye = "off"; why = nil
        case .loading: eye = "loading"; why = nil
        case .idle, .working: eye = "on"; why = nil
        case .failed(let reason): eye = "failed"; why = reason
        }
        return EyeBenchInbox.Status(eye: eye, state: status.isEmpty ? eye : status, model: benchModelTitle, why: why, busy: busy)
    }

    var benchModelTitle: String? {
        if let pick = activeCloud { return Self.modelTitle(pick) }
        if isOn { return ModelRecord.shortTitle(Self.screenRepo()) }
        if let pick = cloudPick() { return Self.modelTitle(pick) }
        if isFixedCloud || (isAuto && !localReady) { return nil }
        return localReady ? ModelRecord.shortTitle(Self.screenRepo()) : nil
    }

    func resolveBenchModel(_ raw: String) -> Result<(step: CloudStep, tier: ModelTier), EyeFailure> {
        let wanted = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return .failure(EyeFailure(L("모델 이름이 비어 있어요", "Model name is empty"))) }
        let s = source, consent = EyeConsent.read(accounts: s.accounts)
        let listed = ModelHub.candidates(.eyeStep, ModelAsk(need: [.vision, .ephemeral], skip: Set(broken.keys)),
                                         accounts: s.accounts, usage: s.usage)
        let wantedParts = EyeBench.parts(wanted)
        struct Match { let exact: Bool; let step: CloudStep; let tier: ModelTier; let problem: String? }
        var matches: [Match] = []
        for row in listed {
            guard case .cloud(let id, let model?, _) = row.ref,
                  let account = s.accounts.first(where: { $0.id == id }) else { continue }
            let exact = model.lowercased() == wanted
            let word = !exact && wantedParts.count == 1 && EyeBench.parts(model).contains(wantedParts[0])
            guard exact || word else { continue }
            let step = CloudStep(account: account, model: model, effort: "low")
            matches.append(Match(exact: exact, step: step, tier: row.tier, problem: benchCloudProblem(step, tier: row.tier, consent: consent)))
        }
        guard !matches.isEmpty else {
            return .failure(EyeFailure(L("Eye 메뉴에 없는 모델이에요: \(raw)", "Model not available in Eye's menu: \(raw)")))
        }
        if let ok = matches.first(where: { $0.exact && $0.problem == nil }) ?? matches.first(where: { $0.problem == nil }) {
            return .success((ok.step, ok.tier))
        }
        let best = matches.first(where: { $0.exact }) ?? matches[0]
        return .failure(EyeFailure(best.problem ?? cloudMissing))
    }

    private func benchCloudProblem(_ step: CloudStep, tier: ModelTier, consent: [String: String]) -> String? {
        let s = source, account = s.accounts.first { $0.id == step.account.id }
        if let why = unusable(account, step.model ?? "") { return why }
        if let account, !EyeConsent.covers(consent, account.id, any: tier != .small) {
            return L("이 계정으로 화면을 보내는 데 동의하지 않았어요", "You have not agreed to send the screen to this account")
        }
        return nil
    }

    func beginBenchModel(_ raw: String) -> String? {
        switch resolveBenchModel(raw) {
        case .success(let resolved):
            taskCloud = resolved
            return nil
        case .failure(let why):
            return why.message
        }
    }

    func endBenchModel() {
        guard taskCloud != nil else { return }
        taskCloud = nil
        if isOn, cloud == nil, let pick = cloudPick() { cloud = pick }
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
    public var isFixedCloud: Bool { fixedCloud != nil }
    public var isAuto: Bool { if case .auto = choice { return true }; return false }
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
    public var canTurnOn: Bool { localReady || cloudPick() != nil }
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
            objectWillChange.send(); panel?.refresh()
            return
        }
        guard canSwitch else {
            objectWillChange.send(); panel?.refresh()
            return say(L("작업이 끝난 뒤에 모델을 바꿀 수 있어요", "Change the model once the work is done"))
        }
        guard agree(to: new) else { objectWillChange.send(); panel?.refresh(); return }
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
            objectWillChange.send(); panel?.refresh()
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
            objectWillChange.send(); panel?.refresh()
            return say(cloudMissing)
        }
        cloud = nil
        let restart = wasLocal && newRepo != oldRepo
        run.startLocalEngine(restart: restart) { [weak self] why in
            guard let self else { return }
            guard let why else { return self.save() }
            self.revert(to: old, repo: oldRepo, why: why)
        }
        panel?.refresh()
    }
    private func save() {
        ModelHub.set(.eyeStep, choice)
        objectWillChange.send()
        panel?.refresh()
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
        panel?.refresh()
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
                                      cancel: RunCancellation, wait: TimeInterval, caller: (any ScreenCloudCall)? = nil,
                                      onText: ((String) -> Void)?, stepID: UUID = UUID()) -> Result<String, EyeFailure> {
        let result: Result<String, ModelFailure>
        let clock = EyeCallTiming(stepID)
        defer { EyeTiming.append(clock.value) }
        do {
            result = try (caller ?? ModelHub.screenCaller(ref, run: run)).send(prompt: prompt, images: [EyePrompt.shrunk(png)],
                                                                               timeout: wait, cancel: cancel, event: clock.event, onText: onText)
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
    var usingCloud: Bool { activeCloud != nil }
    var cloudTitle: String? { activeCloud.map { Self.title($0) } }
    var cloudMarks: Int { EyePrompt.marks }
    var cloudOnline: Bool { ModelHub.online }
    /// Who decides the next step: Auto picks again before each paid call (usage, sign-in, permission may have changed) and
    /// says when it moved on ("Haiku 못 씀(사용량 0) → Luna"); a picked model is checked again, never replaced.
    func selectCloud() -> String? {
        switched = nil
        if let task = taskCloud {
            guard benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read(accounts: source.accounts)) == nil else { return nil }
            return Self.title(task.step)
        }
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
    var modelTitle: String {
        if let task = taskCloud { return Self.modelTitle(task.step) }
        return switched ?? cloud.map(Self.modelTitle) ?? ModelRecord.shortTitle(Self.screenRepo())
    }
    /// 7/9: Claude's lines go to the loop as each is written (`ModelHub.stream`); ChatGPT's come whole at the end.
    func decideCloud(png: Data, screen: CGSize, goal: String, note: String, stepID: UUID = UUID()) -> AsyncStream<EyeCloudEvent> {
        var out: AsyncStream<EyeCloudEvent>.Continuation!
        let events = AsyncStream<EyeCloudEvent> { out = $0 }
        guard let pick = activeCloud else { out.yield(.end(nil)); out.finish(); return events }
        let token = RunCancellation()
        cloudCancel = token
        let run = Self.cloudRun(pick.account, base: link?.eyeRun(pick.account) ?? RunConditions())
        let instr = EyeInstructions.promptSuffix(for: instructions), sink = out!
        let ref = pick.ref, accountTitle = pick.account.provider.title, caller = cloudCaller(pick, run: run)
        let ended: @MainActor @Sendable () -> Void = { [weak self] in if self?.cloudCancel === token { self?.cloudCancel = nil } }
        Task.detached {
            let feed = EyePrompt.LineFeed(screen: screen) { sink.yield(.lines($0)) }
            let prompt = EyePrompt.prompt(goal: goal, note: note, screen: screen, instructions: instr)
            EyeTrace.sent(stepID, prompt: prompt)
            let answer = Self.sendCloud(ref, accountTitle: accountTitle, png: png, prompt: prompt, run: run,
                                        cancel: token, wait: EyePrompt.timeout, caller: caller, onText: feed.read, stepID: stepID).map(feed.whole)
            sink.yield(.end(token.isCancelled ? nil : answer))
            sink.finish()
            await ended()
        }
        return events
    }
    /// 9/9: the same account, model and run conditions look at the settled screen once more after a `done` (`ModelHub.ask`).
    func verifyCloud(png: Data, screen: CGSize, goal: String, done: String) async -> Result<EyeReached, EyeFailure>? {
        // Offline: no check (the done is believed, as before). Lost permission stops before this (verifyBlocked).
        guard let pick = activeCloud, verifyBlocked() == nil, ModelHub.online else { return nil }   // Auto offline: believed
        let token = RunCancellation()
        cloudCancel = token
        let run = Self.cloudRun(pick.account, base: link?.eyeRun(pick.account) ?? RunConditions())
        let ref = pick.ref, accountTitle = pick.account.provider.title, caller = cloudCaller(pick, run: run)
        let found = await Task.detached {
            let prompt = EyePrompt.checkPrompt(goal: goal, done: done, screen: screen)
            return Self.sendCloud(ref, accountTitle: accountTitle, png: png, prompt: prompt, run: run,
                                  cancel: token, wait: EyePrompt.checkTimeout, caller: caller, onText: nil).flatMap { text in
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
    /// B2/B3: one caller per picked model and run conditions (its spare process, if it keeps one), replaced when either
    /// changes and dropped when Eye turns off.
    private var caller: (key: String, call: any ScreenCloudCall)?
    func cloudCaller(_ pick: CloudStep, run: RunConditions) -> any ScreenCloudCall {
        let key = "\(pick.ref)|\(run.prefix)"
        if let caller, caller.key == key { return caller.call }
        caller?.call.cancel()
        let made = ModelHub.screenCaller(pick.ref, run: run)
        caller = (key, made)
        return made
    }
    /// B3: the panel opened or the user began to speak: the cloud model a step would ask now gets its next process ready.
    /// Nothing is sent; only a model the user agreed to send the screen to (cloudPick checks consent and the rule).
    func warmCloud() {
        guard isOn, let pick = taskCloud?.step ?? cloudPick() else { return }
        let run = Self.cloudRun(pick.account, base: link?.eyeRun(pick.account) ?? RunConditions())
        let call = cloudCaller(pick, run: run)
        Task.detached { call.warm() }
    }
    func dropCaller() { caller?.call.cancel(); caller = nil }
    /// 9/9: the step's model must check its own done; the account lost the screen since the step (its rule turned off,
    /// removed) or the user moved to the local model: why no check may run, so the done is not believed.
    func verifyBlocked() -> String? {
        if let task = taskCloud {
            return benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read(accounts: source.accounts))
        }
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
        objectWillChange.send(); panel?.refresh()
        say(pickedProblem.map { L("아직 못 씀: ", "Still unavailable: ") + $0 } ?? L("다시 확인했어요", "Checked again"))
    }
    /// A cloud call failed: a model that needs usage credits is greyed out. True when Auto has another model to try now.
    func cloudFailed(_ why: String) -> Bool {
        guard Self.needsCredits(why), let pick = activeCloud, let model = pick.model else { return false }
        broken[pick.account.id + "|" + model] = L("usage credits가 필요해요", "Needs usage credits")
        panel?.refresh()
        if taskCloud != nil { return false }
        return isAuto && cloudPick() != nil
    }
    /// The cloud brain cannot answer (offline, no account left). Auto: the local model takes over when installed. A
    /// model the user picked: it stops with why, nothing else is called. The words for the turn's result.
    func cloudUnavailable(_ why: String) -> String {
        if let task = taskCloud {
            let problem = benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read(accounts: source.accounts))
            return why + " · " + (problem ?? cloudMissing)
        }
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

    // Eye always acts (no observe-only mode). The first Turn On asks once how much Eye may do (2026-12-26: also who answered
    // the older on/off question, once): full access, a card only for risky actions, or not now (the hands stay as they are).
    static let handsAskedKey = "eyeHandsAskedFull"
    private func askHandsOnce() {
        guard handsMode != .full, !UserDefaults.app.bool(forKey: Self.handsAskedKey) else { return }
        UserDefaults.app.set(true, forKey: Self.handsAskedKey)
        UserDefaults.app.set(true, forKey: "eyeHandsAsked")
        let alert = NSAlert()
        alert.messageText = L("Eye에게 얼마나 맡길까요?", "How much should Eye do on its own?")
        alert.informativeText = L("""
            전권: 카드 없이 보내기·삭제·결제·Return·터미널·설정 앱까지 바로 해요. 비밀번호 칸과 AI Illuminati 창은 계속 막고, 암호 관리 앱만 물어요. 카드 대신 한 일은 패널의 빨간 '전권'에 모여요. Eye가 착각하면 확인 없이 보내거나 지울 수 있어요.
            위험한 것만 묻기: 일반 동작은 바로, 보내기·삭제·결제·Return·민감한 앱·미확인 좌표는 카드로 물어요.
            멈추기: Esc 두 번 · "멈춰" · 패널의 멈춤·끄기 · 메뉴바의 Eye 끄기
            설정 › Eye › 손에서 언제든 바꿀 수 있어요.
            """, """
            Full access: sends, deletes, pays, presses Return and uses Terminal or Settings without a card. Password fields and AI Illuminati's windows stay refused; only password apps are asked. What it did instead of a card is listed under the red Full access badge in the panel. If Eye is wrong, it may send or delete without a check.
            Ask only for risky actions: general actions run at once; sending, deleting, paying, Return, sensitive apps and unverified coordinates ask on a card.
            Stop: Esc twice · "stop" · the panel's Stop or Turn Off · Turn Off Eye in the menu bar
            Change it any time in Settings › Eye › Hands.
            """)
        alert.addButton(withTitle: L("전권으로 켜기", "Full Access"))
        alert.addButton(withTitle: L("위험한 것만 묻기", "Ask Only for Risky Actions"))
        alert.addButton(withTitle: L("나중에", "Not Now"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: setHandsMode(.full)
        case .alertSecondButtonReturn: setHandsMode(.risky)
        default: break
        }
    }

    public func turnOff(why: String? = nil) {
        run.stop()
        cloud = nil
        let wasVisible = panel?.isVisible == true, wasMinimized = panel?.isMinimized == true
        overlay?.hideCursor()
        state = why.map { .failed($0) } ?? .off
        if !bench.isBusy { taskCloud = nil }
        say(why ?? L("꺼짐", "Off"))
        if why == nil { _ = overlay?.clearAll() }
        panel?.finishTurnOff(wasVisible: wasVisible, wasMinimized: wasMinimized, failed: why != nil)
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
        let shown = panel?.isVisible == true || (panel?.isMinimized == true && listenWhenMinimized)
        let want = voiceWanted && shown && (state == .idle || state == .working)
        if want, ears == nil {
            let voice = EyeVoice(language: voiceLanguage, echo: speakAnswers)
            voice.hearing = { [weak voice] text in
                guard let voice, EyeController.shared.ears === voice else { return }
                let me = EyeController.shared
                let startedSpeaking = me.hearing.isEmpty && !text.isEmpty
                // Speech continued: cancel any pending speculative decide and discard stale speculation.
                if text != me.hearing { me.run.cancelSpeculation(discard: true); if !text.isEmpty { me.run.lastWords = Date() } }
                me.hearing = text
                me.panel?.refresh()
                // W11: on the first volatile words, update clean screen memory so vision finishes while the user speaks.
                if startedSpeaking { me.run.speechStarted(); me.warmCloud() }
            }
            voice.clause = { [weak voice] turnID, clauseText in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.run.handleEarlyClause(turnID: turnID, text: clauseText)
            }
            voice.paused = { [weak voice] turnID, text in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.run.startSpeculativeDecide(turnID: turnID, text: text)
                if EyeController.shared.run.judgeAhead(text) == .cloud { EyeController.shared.warmCloud() }   // F10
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
        panel?.refresh()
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
        let active = panel?.isVisible == true || (panel?.isMinimized == true && listenWhenMinimized)
        guard active else { return updateEars() }
        // W8: while minimized, ambient chatter never goes to the model; only explicit stop or parsed commands execute.
        if panel?.isMinimized == true {
            switch heard {
            case .nothing: return
            case .stop:
                submit(L("멈춰", "stop"), voice: true, as: .stop)
            case .goal(let text):
                if EyeMinimizedFilter.allow(text, isApp: { EyeApps.shared.knows($0) }) {
                    submit(text, voice: true, as: .goal(text))
                } else {
                    panel?.showPillNote("🎙 \(text) · " + L("명령 아님", "Not a command"))
                }
            case .reply(let text), .unclear(let text):
                panel?.showPillNote("🎙 \(text) · " + L("명령 아님", "Not a command"))
            }
            return
        }
        switch heard {
        case .nothing: return
        case .stop: submit(L("멈춰", "stop"), voice: true, as: .stop)
        case .goal(let text), .reply(let text), .unclear(let text): submit(text, voice: true, as: heard)
        }
        panel?.giveBackKeyboard()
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
