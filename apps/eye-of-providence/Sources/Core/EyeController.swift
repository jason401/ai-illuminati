import AppKit
import Combine
import Carbon.HIToolbox

// Independent EyeController for Eye of Providence (/Applications/Eye of Providence.app).
// Owns voice, goal execution (EyeRun), Mac hands, local history (EyeHistoryStore), and idle auto-quit.
// Delegates all AI model discovery and inference exclusively to AI Illuminati over ModelHubClient (modelhub.sock).

/// Cloud screen consent stored under Eye's own Keychain seal ("eyeCloudConsent").
enum EyeConsent {
    static let key = "eyeCloudConsent"

    static func personal(_ accounts: [Account]) -> [Account] {
        accounts.filter { $0.provider.supportsEphemeralVision && !$0.isSchool }
    }

    static func read(defaults: UserDefaults = .app) -> [String: String] {
        let r = EyeSealedSettings.read(key, defaults: defaults)
        if r.broken { return [:] }
        return r.value as? [String: String] ?? [:]
    }

    static func covers(_ consent: [String: String], _ account: String, any: Bool) -> Bool {
        consent[account] == "any" || (!any && consent[account] == "small")
    }

    static func agree(_ accounts: [String], any: Bool, defaults: UserDefaults = .app) {
        var all = read(defaults: defaults)
        for id in accounts where all[id] != "any" { all[id] = any ? "any" : "small" }
        EyeSealedSettings.set(all, forKey: key, defaults: defaults)
    }
}

/// Lightweight UI delegate bridge so EyeController stays decoupled from AppKit panel internals in headless tests.
@MainActor protocol EyePanelSink: AnyObject {
    var isShown: Bool { get }
    var isPinned: Bool { get }
    var hasDraft: Bool { get }
    func refresh()
    func togglePinned()
    func show(pinned: Bool, focus: Bool)
    func hide()
    func voicePressed()
    func giveBackKeyboard()
    func isSubmitting(_ event: NSEvent) -> Bool
}

@MainActor final class EyeController: ObservableObject, EyeRunHost {
    static let shared = EyeController()
    typealias State = EyeRun.State

    let client: ModelHubClient
    let history: EyeHistoryStore
    let autoQuit: EyeAutoQuitController
    weak var panelSink: EyePanelSink?
    var overlayEnabled = false
    var openSettingsAction: (() -> Void)?
    var quitAppAction: (() -> Void)?

    private lazy var brain = RemoteScreenBrain(client: client, modelRefProvider: { [weak self] in
        self?.selectedScreenModelRef()
    })
    private(set) lazy var run = EyeRun(host: self, brain: brain)

    @Published var state = State.off {
        didSet {
            panelSink?.refresh()
            updateEars()
            bench.stateChanged()
            autoQuit.touch()
            if !isOn { dropCaller() }
        }
    }

    private lazy var bench = EyeBenchInbox(
        status: { [weak self] in self?.benchStatus ?? EyeBenchInbox.Status(eye: "off", state: "off", model: nil, why: nil, busy: false) },
        turnOn: { [weak self] in self?.turnOn(askHands: false) },
        beginModel: { [weak self] name in self?.beginBenchModel(name) },
        endModel: { [weak self] in self?.endBenchModel() },
        submit: { [weak self] text, voice in self?.submit(text, voice: voice) },
        turn: { [weak self] id in self?.run.turns.turn(id) }
    )

    var record: ((UUID, String?, String) -> UUID?)? {
        { [weak self] turnID, goal, line in
            guard let self else { return nil }
            return self.history.record(turnID: turnID, goal: goal, line: line, model: self.modelTitle)
        }
    }
    var chatBusy: (() -> Bool)? { nil }
    var overlay: EyeOverlay? { overlayEnabled ? EyeOverlay.shared : nil }

    var busy: Bool { state == .working || state == .loading || pulling != nil || installing }
    var isOn: Bool { state != .off && !{ if case .failed = state { return true }; return false }() }
    var status: String { run.status }
    var turns: EyeTurns { run.turns }
    var lagSummary: String { run.lagSummary }

    @Published private(set) var installing = false
    @Published private var pulling: RunCancellation?
    @Published var display = UserDefaults.app.integer(forKey: "eyeDisplay") {
        didSet { UserDefaults.app.set(display, forKey: "eyeDisplay") }
    }
    @Published var limit = EyeRun.actionLimit(UserDefaults.app.integer(forKey: "eyeLimit")) {
        didSet { UserDefaults.app.set(limit, forKey: "eyeLimit") }
    }
    nonisolated static let cloudLimit = EyeRun.cloudLimit

    nonisolated static let choiceKey = "eyeModelChoice"
    nonisolated static let screenModelKey = "eyeScreenModel"

    @Published private(set) var choice: ModelChoice = {
        if let raw = UserDefaults.app.string(forKey: EyeController.choiceKey), let parsed = ModelChoice(saved: raw) {
            return parsed
        }
        return .auto(.small)
    }()

    @Published private(set) var customScreenRepo: String = UserDefaults.app.string(forKey: EyeController.screenModelKey) ?? ""

    struct CloudStep: Equatable {
        let account: Account
        let model: String?
        let effort: String?
        var ref: ModelRef { .cloud(accountID: account.id, model: model, effort: effort) }
        func matches(_ row: ModelInfo) -> Bool {
            guard case .cloud(let id, let name, _) = row.ref else { return false }
            return id == account.id && name == model
        }
    }

    @Published private(set) var cloud: CloudStep?
    private var taskCloud: (step: CloudStep, tier: ModelTier)?
    private var activeCloud: CloudStep? { taskCloud?.step ?? cloud }
    @Published private(set) var broken: [String: String] = [:]
    private var cloudCancel: RunCancellation?
    private var previousCloudID: String?   // last Auto call, never a menu preview or warmup
    private var activeCallerID: String?
    private var activeCallerKey: String?
    private var switched: String?

    @Published var voiceLanguage = UserDefaults.app.string(forKey: "eyeVoiceLanguage") ?? EyeSpeech.languages[0].id {
        didSet { UserDefaults.app.set(voiceLanguage, forKey: "eyeVoiceLanguage"); restartEars() }
    }
    @Published var shortcut = UserDefaults.app.integer(forKey: "eyeShortcut") {
        didSet {
            UserDefaults.app.set(shortcut, forKey: "eyeShortcut")
            hotKeys.forEach { UnregisterEventHotKey($0) }
            hotKeys.removeAll()
            installHotKey()
            panelSink?.refresh()
        }
    }
    @Published var instructions: String = EyeInstructions.text {
        didSet { EyeInstructions.text = instructions; run.instructionsChanged() }
    }
    @Published var speed: EyeSpeed = EyeSpeed(rawValue: UserDefaults.app.string(forKey: "eyeSpeed") ?? "") ?? .balanced {
        didSet { UserDefaults.app.set(speed.rawValue, forKey: "eyeSpeed"); panelSink?.refresh() }
    }
    @Published var sound = UserDefaults.app.object(forKey: "eyeSound") as? Bool ?? true {
        didSet { UserDefaults.app.set(sound, forKey: "eyeSound") }
    }
    @Published var speakAnswers = UserDefaults.app.object(forKey: "eyeSpeakAnswers") as? Bool ?? true {
        didSet { UserDefaults.app.set(speakAnswers, forKey: "eyeSpeakAnswers"); restartEars() }
    }
    @Published var listenWhenClosed = UserDefaults.app.object(forKey: "eyeListenMinimized") as? Bool ?? true {
        didSet { UserDefaults.app.set(listenWhenClosed, forKey: "eyeListenMinimized"); updateEars() }
    }

    // MARK: Hands Mode

    enum HandsMode: String, CaseIterable { case off, askAlways, risky, full }
    var handsOn: Bool { AICapabilities.rule(EyeHands.account, .input) != .off }
    var handsAskAlways: Bool { AICapabilities.rule(EyeHands.account, .input) == .ask }
    var handsMode: HandsMode {
        switch AICapabilities.rule(EyeHands.account, .input) {
        case .off: return .off
        case .ask: return .askAlways
        case .on: return EyeHands.fullAccess ? .full : .risky
        }
    }

    func setHandsMode(_ mode: HandsMode) {
        let rule: CapabilityRule = mode == .off ? .off : (mode == .askAlways ? .ask : .on)
        AICapabilities.set(rule, for: EyeHands.account, .apps)
        AICapabilities.set(rule, for: EyeHands.account, .input)
        EyeHands.setFullAccess(mode == .full)
        EyeSealedSettings.set(mode.rawValue, forKey: "eyeHandsMode")
        objectWillChange.send()
        panelSink?.refresh()
    }

    static func handsTitle(_ mode: HandsMode) -> String {
        switch mode {
        case .off: return L("끔", "Off")
        case .askAlways: return L("모든 조작 매번 묻기", "Ask on every action")
        case .risky: return L("위험한 것만 묻기", "Ask only for risky actions")
        case .full: return L("전권", "Full access")
        }
    }

    // MARK: Init & ModelHub callbacks

    private var cancellables: Set<AnyCancellable> = []

    init(client: ModelHubClient = .shared, history: EyeHistoryStore? = nil, autoQuit: EyeAutoQuitController? = nil) {
        self.client = client
        self.history = history ?? .shared
        self.autoQuit = autoQuit ?? EyeAutoQuitController()

        client.onDisconnect = { [weak self] why in
            guard let self else { return }
            self.cancelCloud()
            if self.isOn {
                self.stopGoal(L("ModelHub 연결 끊김", "Disconnected from ModelHub"))
                self.turnOff(why: why)
            }
            self.objectWillChange.send()
            self.panelSink?.refresh()
        }
        client.onConnected = { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            self.panelSink?.refresh()
        }
        client.$connectionState.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.panelSink?.refresh()
        }.store(in: &cancellables)
        client.$snapshot.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.panelSink?.refresh()
        }.store(in: &cancellables)
        client.$hubStatus.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.panelSink?.refresh()
        }.store(in: &cancellables)

        self.autoQuit.activityProvider = { [weak self] in
            guard let self else { return EyeAutoQuitPolicy.ActivitySnapshot() }
            return EyeAutoQuitPolicy.ActivitySnapshot(
                working: self.state == .working || self.state == .loading || self.installing || self.pulling != nil,
                speaking: !self.hearing.isEmpty,
                panelPinned: self.panelSink?.isPinned == true,
                hasDraft: self.panelSink?.hasDraft == true,
                approvalOpen: ApprovalCoordinator.shared.hasPending,
                benchWatching: self.bench.isWatching
            )
        }
        self.autoQuit.onQuit = { [weak self] in
            self?.turnOff()
            self?.quitAppAction?()
        }
    }

    // MARK: Hotkeys & Escape guard

    private var handler: EventHandlerRef?
    private var hotKeys: [EventHotKeyRef] = []
    private var controlSpaceRegistered = false
    private(set) var controlSpaceTaken = false
    private var escGuard = EyeEscGuard()
    private var escWatch: [Any] = []

    func installHotKey() {
        bench.update(watch: true)
        guard hotKeys.isEmpty else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        if handler == nil {
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var key = EventHotKeyID()
                guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                      key.signature == 0x4559_4550 else { return OSStatus(eventNotHandledErr) }
                let mic = key.id == 4
                DispatchQueue.main.async {
                    if mic { EyeController.shared.panelSink?.voicePressed() }
                    else { EyeController.shared.panelSink?.togglePinned() }
                }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let keys = [(kVK_Space, controlKey), (kVK_ANSI_E, cmdKey | optionKey), (kVK_Space, controlKey | optionKey)]
        for (id, (key, modifiers)) in keys.enumerated() where id == 1 || id == shortcut {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key), UInt32(modifiers),
                                             EventHotKeyID(signature: 0x4559_4550, id: UInt32(id + 1)),
                                             GetApplicationEventTarget(), 0, &ref)
            if let ref { hotKeys.append(ref) }
            if id == 0 { controlSpaceRegistered = status == noErr && ref != nil }
        }
        checkControlSpace()
    }

    func checkControlSpace() {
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

    // MARK: EyeRunHost

    func refreshPanel() { panelSink?.refresh() }
    func placePanel() {}
    func isSubmitting(_ event: NSEvent) -> Bool { panelSink?.isSubmitting(event) == true }
    func say(_ text: String) { run.say(text) }
    func stopGoal(_ why: String) { run.stopGoal(why) }

    @discardableResult
    func submit(_ text: String, voice: Bool, as given: EyeSpeech.Heard? = nil) -> UUID? {
        autoQuit.touch()
        if !isOn, client.isConnected {
            turnOn(askHands: false)
        }
        return run.submit(text, voice: voice, as: given)
    }

    func turnOn(askHands: Bool = false) {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        guard !run.locked else { return say(L("잠금 해제 후 켜세요.", "Unlock the screen first.")) }
        guard client.isConnected else {
            let msg = L("AI Illuminati ModelHub에 연결되지 않았어요.", "Not connected to AI Illuminati ModelHub.")
            state = .failed(msg); say(msg); return
        }
        if let task = taskCloud {
            if let why = benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read()) {
                state = .failed(why); say(why); return
            }
            run.start()
            return
        }
        if let why = pickForTurnOn() { state = .failed(why); say(why); return }
        run.start()
    }

    /// turnOn's pick before the loop starts: asks for consent when only that is missing, then sets `cloud` (nil:
    /// the local model). Gives why it cannot start.
    func pickForTurnOn() -> String? {
        if needsConsent { _ = agree(to: choice) }
        let found = brainPick(), pick = cloud(of: found)
        if let why = stopped(found) { return why }
        if pick == nil, isAuto, !localReady { return cloudMissing }
        cloud = pick
        return nil
    }

    func turnOff(why: String? = nil) {
        run.stop()
        previousCloudID = nil
        cloud = nil
        overlay?.hideCursor()
        state = why.map { .failed($0) } ?? .off
        if !bench.isBusy { taskCloud = nil }
        say(why ?? L("꺼짐", "Off"))
        if why == nil { _ = overlay?.clearAll() }
        panelSink?.refresh()
    }

    // MARK: Brain & Model selection (backed by ModelHubClient snapshot)

    nonisolated static func screenRepo(from ref: ModelRef?) -> String {
        let prefix = ModelRecord.id(.eye, "")
        guard case .local(let id)? = ref, id.hasPrefix(prefix) else { return "" }
        return String(id.dropFirst(prefix.count))
    }

    func currentScreenRepo() -> String {
        if !customScreenRepo.isEmpty { return customScreenRepo }
        let repo = Self.screenRepo(from: client.hubStatus.defaultScreenModel)
        return repo.isEmpty ? "mlx-community/Qwen3.5-2B-4bit" : repo
    }

    nonisolated func selectedScreenModelRef() -> ModelRef? {
        let saved = UserDefaults.app.string(forKey: Self.screenModelKey) ?? ""
        if !saved.isEmpty { return .local(recordID: ModelRecord.id(.eye, saved)) }
        return nil
    }

    var localModels: [String] {
        let prefix = ModelRecord.id(.eye, "")
        return client.snapshot.models.compactMap { row -> String? in
            guard case .local(let id) = row.ref, id.hasPrefix(prefix) else { return nil }
            return String(id.dropFirst(prefix.count))
        }
    }

    var localReady: Bool {
        client.isConnected && client.hubStatus.screenEngineReady && !localModels.isEmpty
    }

    var fixedCloud: (account: String, model: String)? {
        if case .fixed(.cloud(let id, let model, _)) = choice { return (id, model ?? "") }
        return nil
    }
    var isFixedCloud: Bool { fixedCloud != nil }
    var isAuto: Bool { if case .auto = choice { return true }; return false }
    var canSwitch: Bool { !busy && hearing.isEmpty && (!isOn || (state == .idle && run.quiet)) }

    nonisolated static func autoTitle(_ tier: ModelTier) -> String {
        tier == .medium ? L("자동 · 정확", "Auto · accurate") : L("자동 · 빠름", "Auto · fast")
    }
    nonisolated static func autoOrder(_ tier: ModelTier) -> String {
        tier == .medium ? L("Sonnet → Terra → 로컬", "Sonnet → Terra → local") : L("Haiku → ChatGPT 소형 → 로컬", "Haiku → small ChatGPT → local")
    }

    static func who(_ account: Account) -> String {
        account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
    }

    func modelTitle(_ account: Account, _ model: String) -> String {
        client.snapshot.models.first {
            if case .cloud(let aid, let m, _) = $0.ref { return aid == account.id && m == model }
            return false
        }?.shortTitle ?? model
    }

    func modelTitle(_ pick: CloudStep) -> String {
        pick.model.map { modelTitle(pick.account, $0) } ?? pick.account.provider.title
    }

    func title(_ pick: CloudStep) -> String {
        Self.who(pick.account) + (pick.model.map { " · " + modelTitle(pick.account, $0) } ?? "")
    }

    private func autoModels(_ tier: ModelTier) -> [ModelInfo] {
        let snap = client.snapshot, consent = EyeConsent.read()
        return snap.models.filter { row in
            guard case .cloud(let id, let model?, _) = row.ref, row.unusable == nil, row.tier == tier,
                  broken["\(id)|\(model)"] == nil, let account = snap.accounts.first(where: { $0.id == id }),
                  !account.isSchool else { return false }
            return EyeConsent.covers(consent, id, any: tier != .small)
        }
    }

    private func benchScore(_ row: ModelInfo) -> Double {
        guard case .cloud(_, let model?, _) = row.ref else { return -.infinity }
        return EyeBench.score(model, accurate: row.tier == .medium) ?? -.infinity
    }

    func brainPick() -> ModelPick {
        guard client.isConnected else {
            return .unavailable(L("AI Illuminati ModelHub에 연결되지 않았어요", "Not connected to AI Illuminati ModelHub"))
        }
        let snap = client.snapshot
        switch choice {
        case .localOnly, .fixed(.local):
            if let local = snap.models.first(where: { $0.kind == .local && $0.unusable == nil }) {
                return .picked(local, note: nil)
            }
            return .none(L("로컬 화면 모델이 설치되지 않았어요", "No local screen model installed"))
        case .fixed(.cloud(let id, let model, _)):
            let modelName = model ?? ""
            if let why = pickedProblem { return .unavailable(why) }
            if let row = snap.models.first(where: {
                if case .cloud(let aid, let m, _) = $0.ref { return aid == id && m == modelName && $0.unusable == nil }
                return false
            }) {
                return .picked(row, note: nil)
            }
            return .unavailable(pickedProblem ?? L("선택한 모델을 쓸 수 없어요", "Selected model is unavailable"))
        case .auto(let tier):
            // A synchronous preview for the menu and warmup. The hub picks again before a paid step.
            let rows = autoModels(tier)
            if let cloud, cloud.account.id == previousCloudID, let current = rows.first(where: cloud.matches) {
                return .picked(current, note: nil)
            }
            if let best = rows.max(by: { benchScore($0) < benchScore($1) }) { return .picked(best, note: nil) }
            if localReady, let local = snap.models.first(where: { $0.kind == .local && $0.unusable == nil }) {
                return .picked(local, note: nil)
            }
            return .none(cloudMissing)
        }
    }

    private func cloud(of pick: ModelPick) -> CloudStep? {
        guard case .picked(let info, _) = pick, case .cloud(let id, let model, let effort) = info.ref,
              let acc = client.snapshot.accounts.first(where: { $0.id == id }) else { return nil }
        return CloudStep(account: acc, model: model, effort: effort)
    }

    func cloudPick() -> CloudStep? { cloud(of: brainPick()) }

    private func stopped(_ pick: ModelPick) -> String? {
        guard isFixedCloud, cloud(of: pick) == nil else { return nil }
        if case .unavailable(let why) = pick { return pickedProblem ?? why }
        return pickedProblem ?? cloudMissing
    }

    func unusable(_ account: Account?, _ model: String) -> String? {
        guard let account else { return L("계정이 없어요 (삭제됨)", "The account is gone") }
        if account.isSchool { return L("학교·회사 계정은 화면을 받지 않아요", "School and work accounts never get the screen") }
        if let reason = broken["\(account.id)|\(model)"] { return reason }
        if let row = client.snapshot.models.first(where: {
            if case .cloud(let aid, let m, _) = $0.ref { return aid == account.id && m == model }
            return false
        }) {
            return row.unusable
        }
        return L("ModelHub 목록에서 모델을 찾지 못했어요", "Model not found in ModelHub")
    }

    var pickedProblem: String? {
        guard let (id, model) = fixedCloud else { return nil }
        let acc = client.snapshot.accounts.first { $0.id == id }
        if let why = unusable(acc, model) { return why }
        if let acc, !EyeConsent.covers(EyeConsent.read(), acc.id, any: true) {
            return L("이 계정으로 화면을 보내는 데 동의하지 않았어요", "You have not agreed to send the screen to this account")
        }
        return nil
    }

    var cloudMissing: String {
        guard client.isConnected else {
            return L("AI Illuminati가 꺼져 있어 ModelHub에 연결되지 않았어요. AI Illuminati를 열어 주세요.",
                     "AI Illuminati is not running, so ModelHub is disconnected. Open AI Illuminati.")
        }
        if needsConsent {
            return L("개인 계정으로 화면을 보내는 데 아직 동의하지 않았고 로컬 화면 모델도 없어요. 켜서 동의하거나 판단 모델을 다시 골라 주세요.",
                     "You have not agreed to send the screen to a personal account, and no local screen model is installed. Turn on and agree, or pick the model again.")
        }
        return client.hubStatus.online
            ? L("화면을 볼 수 있는 개인 Claude·ChatGPT 계정이 없고 로컬 화면 모델도 없어요. AI Illuminati에서 계정을 연결하거나 화면 모델을 받아 주세요.",
                "No personal Claude or ChatGPT account is available for screen access, and no local screen model is installed. Configure an account or install a screen model in AI Illuminati.")
            : L("오프라인이고 로컬 화면 모델이 없어요. 연결을 확인하거나 AI Illuminati에서 화면 모델을 받아 주세요.",
                "Offline, and no local screen model is installed. Check connection or install a screen model in AI Illuminati.")
    }

    var brainLine: String {
        guard client.isConnected else { return client.connectionState.label }
        let goes = L(" · 화면을 이 계정으로 보내요", " · screen goes to this account")
        if let cloud, isOn { return L("지금 사용: ", "Now: ") + title(cloud) + goes + stopsLine }
        if let pick = cloudPick() { return L("켜면 사용: ", "When on: ") + title(pick) + goes + stopsLine }
        if let why = pickedProblem { return L("지금 못 씀: ", "Cannot use now: ") + why + stopsLine }
        let local = L("로컬: ", "Local: ") + ModelRecord.shortTitle(currentScreenRepo()) + (localReady ? "" : L(" (받지 않음)", " (not installed)"))
        if needsConsent { return local + " · " + L("클라우드 동의 필요: 켜면 물어봐요", "cloud consent needed: asked when you turn on") }
        return isAuto ? local + " · " + (client.hubStatus.online ? L("사용 가능한 개인 클라우드 계정이 없어요", "no personal cloud account available") : L("오프라인", "offline"))
            : local + L(" · 화면이 이 Mac 밖으로 나가지 않아요", " · screen never leaves this Mac")
    }

    private var stopsLine: String {
        isFixedCloud ? "\n" + L("못 쓰면 멈춤 · 다른 계정·모델로 보내지 않아요", "Stops when unavailable · never sent to another account or model") : ""
    }

    func setChoice(_ new: ModelChoice, local repo: String? = nil) {
        let oldRepo = currentScreenRepo(), newRepo = repo ?? oldRepo
        if new == choice, newRepo == oldRepo {
            guard isAuto, canSwitch, agree(to: new) else { return }
            if isOn, cloud == nil, let pick = cloudPick() {
                cloud = pick
                run.leaveLocal()
                say(L("준비됨 · ☁︎ ", "Ready · ☁︎ ") + title(pick))
            }
            objectWillChange.send(); panelSink?.refresh()
            return
        }
        guard canSwitch else {
            objectWillChange.send(); panelSink?.refresh()
            return say(L("작업이 끝난 뒤에 모델을 바꿀 수 있어요", "Change the model once the work is done"))
        }
        guard agree(to: new) else { objectWillChange.send(); panelSink?.refresh(); return }
        let old = choice
        if !isOn {
            if newRepo != oldRepo { setScreenRepo(newRepo) }
            choice = new
            saveChoice()
            return
        }
        choice = new
        let found = brainPick(), pick = cloud(of: found)
        if let why = stopped(found) {
            choice = old
            objectWillChange.send(); panelSink?.refresh()
            return say(why)
        }
        cancelCloud()
        let wasLocal = cloud == nil
        if newRepo != oldRepo { setScreenRepo(newRepo) }
        if let pick {
            cloud = pick
            if wasLocal { run.leaveLocal() }
            say(L("준비됨 · ☁︎ ", "Ready · ☁︎ ") + title(pick))
            saveChoice()
            return
        }
        guard localReady else {
            choice = old
            if newRepo != oldRepo { setScreenRepo(oldRepo) }
            objectWillChange.send(); panelSink?.refresh()
            return say(cloudMissing)
        }
        cloud = nil
        run.startLocalEngine(restart: wasLocal && newRepo != oldRepo) { [weak self] why in
            guard let self else { return }
            guard let why else { self.saveChoice(); return }
            self.choice = old
            self.setScreenRepo(oldRepo)
            self.turnOff(why: L("모델을 바꾸지 못했어요: ", "Could not change the model: ") + why)
        }
        panelSink?.refresh()
    }

    private func setScreenRepo(_ repo: String) {
        customScreenRepo = repo
        UserDefaults.app.set(repo, forKey: Self.screenModelKey)
    }

    private func saveChoice() {
        UserDefaults.app.set(choice.saved, forKey: Self.choiceKey)
        objectWillChange.send()
        panelSink?.refresh()
    }

    private func agree(to new: ModelChoice) -> Bool {
        let accounts = client.snapshot.accounts
        let consent = EyeConsent.read()
        let any = new != .auto(.small)
        let neededAccounts: [Account]
        let modelLabel: String
        switch new {
        case .localOnly, .fixed(.local): return true
        case .auto(.small):
            neededAccounts = EyeConsent.personal(accounts)
            modelLabel = L("가장 작은 모델(Claude Haiku, ChatGPT 소형)", "smallest model (Claude Haiku, small ChatGPT)")
        case .auto:
            neededAccounts = EyeConsent.personal(accounts)
            modelLabel = L("중형 모델(Claude Sonnet, ChatGPT Terra 또는 Sol)", "mid model (Claude Sonnet, ChatGPT Terra or Sol)")
        case .fixed(.cloud(let id, let picked, _)):
            let picked = picked ?? ""
            neededAccounts = accounts.filter { $0.id == id }
            modelLabel = neededAccounts.first.map { modelTitle($0, picked) } ?? picked
        }
        let missing = neededAccounts.filter { !EyeConsent.covers(consent, $0.id, any: any) }
        guard !missing.isEmpty else { return true }
        let names = missing.map(Self.who).joined(separator: ", ")
        let info = L(
            "The Eye가 모델이 필요한 단계마다 화면 전체와 버튼 이름을 아래 계정의 \(modelLabel)로 보내요. 한 목표에 최대 \(Self.cloudLimit)번 보내고, 끝났는지 확인할 때도 보내요. 기록을 남기지 않는 방식으로 호출하고 임시 사진은 바로 지워요. 학교·회사 계정은 제외돼요.\n\n계정: \(names)",
            "Each step of The Eye that needs a model sends the screen and button labels to \(modelLabel) on the accounts below: up to \(Self.cloudLimit) times per goal plus a completion check. Calls keep no transcript and temporary images are deleted immediately. School and work accounts are excluded.\n\nAccounts: \(names)"
        )
        guard confirmConsent(info) else { return false }
        EyeConsent.agree(missing.map(\.id), any: any)
        return true
    }

    /// The consent question; tests answer it instead of a modal alert.
    var confirmConsent: (String) -> Bool = { info in
        let alert = NSAlert()
        alert.messageText = L("화면을 클라우드 AI로 보낼까요?", "Send the screen to a cloud AI?")
        alert.informativeText = info
        alert.addButton(withTitle: L("동의하고 사용", "Agree and Use"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Auto finds no cloud model only because this app has no screen consent yet (the in-app Eye's is not copied):
    /// Eye of Providence must say so and ask, not claim there is no account.
    var needsConsent: Bool {
        guard case .auto(let tier) = choice, client.isConnected, client.hubStatus.online else { return false }
        let consent = EyeConsent.read(), any = tier != .small, snap = client.snapshot
        // Not through brainPick(): its "none" message (cloudMissing) asks this.
        let rows = snap.models.filter { row in
            guard case .cloud(let aid, let m?, _) = row.ref, row.unusable == nil, row.tier == tier, broken["\(aid)|\(m)"] == nil,
                  let acc = snap.accounts.first(where: { $0.id == aid }), !acc.isSchool else { return false }
            return true
        }
        return !rows.isEmpty && !rows.contains { row in
            if case .cloud(let aid, _, _) = row.ref { return EyeConsent.covers(consent, aid, any: any) }
            return false
        }
    }

    // MARK: Cloud Inference via ModelHubClient (infer.warm / infer.run / infer.dropCaller)

    nonisolated static func needsCredits(_ text: String) -> Bool { text.lowercased().contains("usage credits") }

    var usingCloud: Bool { activeCloud != nil }
    var cloudTitle: String? { activeCloud.map { title($0) } }
    var cloudMarks: Int { EyePrompt.marks }
    var cloudOnline: Bool { client.isConnected && client.hubStatus.online }

    var modelTitle: String {
        if let task = taskCloud { return modelTitle(task.step) }
        return switched ?? cloud.map { modelTitle($0) } ?? ModelRecord.shortTitle(currentScreenRepo())
    }

    private func stepPick() async -> CloudStep? {
        guard case .auto(let tier) = choice else { return cloudPick() }
        let rows = autoModels(tier)
        guard !rows.isEmpty else { return nil }
        var allowed = Set<String>(), scores: [String: Double] = [:]
        for row in rows {
            guard case .cloud(let id, let model?, _) = row.ref else { continue }
            allowed.insert(id)
            let score = benchScore(row)
            if score.isFinite { scores[model] = score }
        }
        let hub = client, previous = previousCloudID, skip = Array(broken.keys)
        let result = await Task.detached { [allowed, scores] in
            hub.pickModel(choice: .auto(tier), skip: skip, previous: previous, allowed: Array(allowed), scores: scores)
        }.value
        // Consent, the catalog or the active task may have changed while the socket was answering.
        guard !Task.isCancelled, choice == .auto(tier), taskCloud == nil, hub.isConnected,
              case .success(let found) = result, let step = cloud(of: found), allowed.contains(step.account.id),
              autoModels(tier).contains(where: step.matches) else { return nil }
        return step
    }

    func selectCloud() async -> String? {
        switched = nil
        if let task = taskCloud {
            guard benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read()) == nil else { return nil }
            return title(task.step)
        }
        guard let pick = await stepPick() else { return nil }
        let before = cloud
        cloud = pick
        guard isAuto, let before, before != pick else { return title(pick) }
        guard let why = unusable(client.snapshot.accounts.first { $0.id == before.account.id }, before.model ?? "") else {
            return title(pick)
        }
        let note = modelTitle(before) + L(" 못 씀(", " unavailable (") + why + ") → " + modelTitle(pick)
        switched = note
        return note
    }

    private func callerID(for pick: CloudStep) -> String {
        let key = "\(pick.account.id)|\(pick.model ?? "")|\(pick.effort ?? "")"
        if let existing = activeCallerID, activeCallerKey == key { return existing }
        if let old = activeCallerID {
            let hub = client
            Task.detached { _ = hub.inferDropCaller(callerId: old) }
        }
        let cid = "eye-slot-" + UUID().uuidString.prefix(8)
        activeCallerID = cid
        activeCallerKey = key
        return cid
    }

    func warmCloud() {
        guard isOn, client.isConnected, let pick = taskCloud?.step ?? cloudPick() else { return }
        let cid = callerID(for: pick)
        let ref = pick.ref
        let hub = client
        Task.detached { _ = hub.inferWarm(callerId: cid, ref: ref, purpose: "screen") }
    }

    func dropCaller() {
        guard let old = activeCallerID else { return }
        activeCallerID = nil
        activeCallerKey = nil
        let hub = client
        Task.detached { _ = hub.inferDropCaller(callerId: old) }
    }

    func decideCloud(png: Data, screen: CGSize, goal: String, note: String, stepID: UUID = UUID()) -> AsyncStream<EyeCloudEvent> {
        var out: AsyncStream<EyeCloudEvent>.Continuation!
        let events = AsyncStream<EyeCloudEvent> { out = $0 }
        guard let pick = activeCloud else { out.yield(.end(nil)); out.finish(); return events }
        let token = RunCancellation()
        cloudCancel = token
        if isAuto && taskCloud == nil { previousCloudID = pick.account.id }
        let instr = EyeInstructions.promptSuffix(for: instructions), sink = out!
        let ref = pick.ref
        let cid = callerID(for: pick)
        let hub = client
        let ended: @MainActor @Sendable () -> Void = { [weak self] in if self?.cloudCancel === token { self?.cloudCancel = nil } }
        Task.detached {
            let feed = EyePrompt.LineFeed(screen: screen) { sink.yield(.lines($0)) }
            let prompt = EyePrompt.prompt(goal: goal, note: note, screen: screen, instructions: instr)
            EyeTrace.sent(stepID, prompt: prompt)
            let clock = EyeCallTiming(stepID)
            defer { EyeTiming.append(clock.value) }
            let shrunk = EyePrompt.shrunk(png)
            let res = hub.inferRun(ref: ref, callerId: cid, prompt: prompt, images: [shrunk],
                                   ephemeral: true, stream: true, purpose: "screen",
                                   timeoutSec: EyePrompt.timeout, cancel: token,
                                   onEvent: clock.event, onChunk: feed.read)
            let answer: Result<[EyeAnswer], EyeFailure>
            switch res {
            case .success(let text) where Self.needsCredits(text) && !EyePrompt.fits(text):
                answer = .failure(EyeFailure(L("이 모델은 usage credits가 필요해요", "This model needs usage credits")))
            case .success(let text):
                answer = .success(feed.whole(text))
            case .failure(let err) where err.code == ModelHubErrorCode.timeout:
                answer = .failure(EyeFailure(L("클라우드 답이 늦어요.", "The cloud model did not answer in time.")))
            case .failure(let err):
                answer = .failure(EyeFailure(err.message))
            }
            sink.yield(.end(token.isCancelled ? nil : answer))
            sink.finish()
            await ended()
        }
        return events
    }

    func verifyCloud(png: Data, screen: CGSize, goal: String, done: String) async -> Result<EyeReached, EyeFailure>? {
        guard let pick = activeCloud, verifyBlocked() == nil, cloudOnline else { return nil }
        let token = RunCancellation()
        cloudCancel = token
        let ref = pick.ref, cid = callerID(for: pick), hub = client
        let found: Result<EyeReached, EyeFailure> = await Task.detached {
            let prompt = EyePrompt.checkPrompt(goal: goal, done: done, screen: screen)
            let res = hub.inferRun(ref: ref, callerId: cid, prompt: prompt, images: [EyePrompt.shrunk(png)],
                                   ephemeral: true, stream: false, purpose: "screen",
                                   timeoutSec: EyePrompt.checkTimeout, cancel: token)
            switch res {
            case .success(let text):
                return EyePrompt.reached(text).map { .success($0) }
                    ?? .failure(EyeFailure(L("확인 답을 읽지 못했어요.", "Could not read the check's answer.")))
            case .failure(let err):
                return .failure(EyeFailure(err.message))
            }
        }.value
        if cloudCancel === token { cloudCancel = nil }
        guard !token.isCancelled else { return nil }
        return found
    }

    func cancelCloud() {
        cloudCancel?.cancel()
        cloudCancel = nil
    }

    func verifyBlocked() -> String? {
        if let task = taskCloud {
            return benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read())
        }
        guard let pick = cloud else { return L("클라우드 모델이 아니에요", "Not a cloud model") }
        if isFixedCloud, let why = pickedProblem { return why }
        guard let now = client.snapshot.accounts.first(where: { $0.id == pick.account.id }) else {
            return L("계정이 없어요 (삭제됨)", "The account is gone")
        }
        return !now.isSchool ? nil : L("학교·회사 계정은 화면을 받지 않아요", "School and work accounts never get the screen")
    }

    func recheck() {
        broken = [:]
        let hub = client
        Task.detached {
            _ = hub.refreshModels()
            _ = hub.refreshAll()
            await MainActor.run {
                EyeController.shared.objectWillChange.send()
                EyeController.shared.panelSink?.refresh()
                EyeController.shared.say(EyeController.shared.pickedProblem.map { L("아직 못 씀: ", "Still unavailable: ") + $0 } ?? L("다시 확인했어요", "Checked again"))
            }
        }
    }

    func cloudFailed(_ why: String) -> Bool {
        guard Self.needsCredits(why), let pick = activeCloud, let model = pick.model else { return false }
        broken["\(pick.account.id)|\(model)"] = L("usage credits가 필요해요", "Needs usage credits")
        panelSink?.refresh()
        if taskCloud != nil { return false }
        return isAuto && cloudPick() != nil
    }

    func cloudUnavailable(_ why: String) -> String {
        if let task = taskCloud {
            let problem = benchCloudProblem(task.step, tier: task.tier, consent: EyeConsent.read())
            return why + " · " + (problem ?? cloudMissing)
        }
        if isFixedCloud {
            return why + " · " + (pickedProblem ?? cloudMissing) + " · "
                + L("다른 계정·모델로 보내지 않았어요. 패널의 모델 메뉴에서 [다시 확인]하거나 모델을 바꿔 주세요.",
                    "Nothing was sent to another account or model. Use Check Again or pick another model in the panel.")
        }
        guard localReady else { return why + " · " + cloudMissing }
        cloud = nil
        Task { @MainActor in self.run.startLocalEngine() }
        return why + " · " + L("로컬 모델로 바꾸는 중이에요. 준비되면 다시 말해 주세요.", "Switching to the local model. Say it again once ready.")
    }

    // MARK: Bench helpers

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
        if let pick = activeCloud { return modelTitle(pick) }
        if isOn { return ModelRecord.shortTitle(currentScreenRepo()) }
        if let pick = cloudPick() { return modelTitle(pick) }
        if isFixedCloud || (isAuto && !localReady) { return nil }
        return localReady ? ModelRecord.shortTitle(currentScreenRepo()) : nil
    }

    private func benchCloudProblem(_ step: CloudStep, tier: ModelTier, consent: [String: String]) -> String? {
        let acc = client.snapshot.accounts.first { $0.id == step.account.id }
        if let why = unusable(acc, step.model ?? "") { return why }
        if let acc, !EyeConsent.covers(consent, acc.id, any: tier != .small) {
            return L("이 계정으로 화면을 보내는 데 동의하지 않았어요", "You have not agreed to send the screen to this account")
        }
        return nil
    }

    func beginBenchModel(_ raw: String) -> String? {
        let wanted = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return L("모델 이름이 비어 있어요", "Model name is empty") }
        let snap = client.snapshot, consent = EyeConsent.read()
        let wantedParts = EyeBench.parts(wanted)
        for row in snap.models {
            guard case .cloud(let id, let model?, _) = row.ref,
                  let acc = snap.accounts.first(where: { $0.id == id }) else { continue }
            let exact = model.lowercased() == wanted
            let word = !exact && wantedParts.count == 1 && EyeBench.parts(model).contains(wantedParts[0])
            guard exact || word else { continue }
            let step = CloudStep(account: acc, model: model, effort: "low")
            if let why = benchCloudProblem(step, tier: row.tier, consent: consent) { return why }
            taskCloud = (step, row.tier)
            return nil
        }
        return L("The Eye 메뉴에 없는 모델이에요: \(raw)", "Model not available in The Eye's menu: \(raw)")
    }

    func endBenchModel() {
        guard taskCloud != nil else { return }
        taskCloud = nil
        if isOn, cloud == nil, let pick = cloudPick() { cloud = pick }
    }

    // MARK: Voice

    private(set) var voiceWanted = true
    private(set) var hearing = ""
    private var ears: AnyObject?
    var listening: Bool { ears != nil }
    var voiceAvailable: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    func toggleVoice() {
        voiceWanted.toggle()
        updateEars()
        say(voiceWanted ? L("듣는 중", "Listening") : L("마이크 끔 · 할 일을 쓰세요", "Mic off · type a goal"))
    }

    func updateEars() {
        guard #available(macOS 26.0, *) else { return }
        let shown = panelSink?.isShown == true
        let want = voiceWanted && (shown || listenWhenClosed) && (state == .idle || state == .working)
        if want, ears == nil {
            let voice = EyeVoice(language: voiceLanguage, echo: speakAnswers)
            voice.hearing = { [weak voice, weak self] text in
                guard let self, let voice, self.ears === voice else { return }
                let started = self.hearing.isEmpty && !text.isEmpty
                if text != self.hearing {
                    self.run.cancelSpeculation(discard: true)
                    if !text.isEmpty { self.run.lastWords = Date(); self.autoQuit.touch() }
                }
                self.hearing = text
                self.panelSink?.refresh()
                if started { self.run.speechStarted(); self.warmCloud() }
            }
            voice.clause = { [weak voice, weak self] turnID, clauseText in
                guard let self, let voice, self.ears === voice else { return }
                self.run.handleEarlyClause(turnID: turnID, text: clauseText)
            }
            voice.paused = { [weak voice, weak self] turnID, text in
                guard let self, let voice, self.ears === voice else { return }
                self.run.startSpeculativeDecide(turnID: turnID, text: text)
                if self.run.judgeAhead(text) == .cloud { self.warmCloud() }
            }
            voice.heard = { [weak voice, weak self] heard in
                guard let self, let voice, self.ears === voice else { return }
                self.heard(heard)
            }
            voice.said = { [weak voice, weak self] text in
                guard let self, let voice, self.ears === voice else { return }
                self.say(text)
            }
            voice.failed = { [weak voice, weak self] why in
                guard let self, let voice, self.ears === voice else { return }
                self.voiceWanted = false
                self.updateEars()
                self.say(why)
            }
            ears = voice
            if !run.lastVisibleLabels.isEmpty { voice.setContextWords(run.lastVisibleLabels) }
            Task { if self.ears === voice { await voice.start() } }
        } else if !want, let voice = ears as? EyeVoice {
            ears = nil
            voice.stop()
            hearing = ""
        }
        panelSink?.refresh()
    }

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
        let open = panelSink?.isShown == true
        guard open || listenWhenClosed else { return updateEars() }
        if !open {
            switch heard {
            case .nothing: return
            case .stop: submit(L("멈춰", "stop"), voice: true, as: .stop)
            case .goal(let text):
                if EyeMinimizedFilter.allow(text, isApp: { EyeApps.shared.knows($0) }) {
                    submit(text, voice: true, as: .goal(text))
                }
            case .reply, .unclear: return
            }
            return
        }
        switch heard {
        case .nothing: return
        case .stop: submit(L("멈춰", "stop"), voice: true, as: .stop)
        case .goal(let text), .reply(let text), .unclear(let text): submit(text, voice: true, as: heard)
        }
        panelSink?.giveBackKeyboard()
    }

    func speakAnswer(_ text: String) {
        guard #available(macOS 26.0, *), let voice = ears as? EyeVoice else { return }
        if !voice.aecActive {
            say(L("에코 제거 미지원 장치 · 말하는 중 받아쓰기 일시 차단", "No AEC on this audio device · mic paused while speaking"))
        }
        voice.speak(text)
    }

    // MARK: Engine install / pull via ModelHubClient

    func installEngine() {
        guard !busy, !isOn, client.isConnected else { return }
        installing = true
        say(L("화면 모델 엔진 설치 중", "Installing screen model engine"))
        let hub = client
        Task.detached {
            let res = hub.screenEngineInstall { text in Task { @MainActor in EyeController.shared.say(text) } }
            _ = hub.refreshAll()
            await MainActor.run {
                EyeController.shared.installing = false
                switch res {
                case .success: EyeController.shared.say(L("엔진 설치 끝", "Engine installed"))
                case .failure(let err): EyeController.shared.say(err.message)
                }
            }
        }
    }

    func pullModel() {
        guard !busy, !isOn, client.isConnected else { return }
        let token = RunCancellation()
        pulling = token
        let ref = selectedScreenModelRef()
        let hub = client
        say(L("화면 모델 받는 중", "Getting screen model"))
        Task.detached {
            let res = hub.screenModelPull(ref: ref, cancel: token) { fraction in
                Task { @MainActor in
                    EyeController.shared.say(L("화면 모델 받는 중 ", "Getting screen model ") + "\(Int((fraction ?? 0) * 100))%")
                }
            }
            _ = hub.refreshAll()
            await MainActor.run {
                EyeController.shared.pulling = nil
                switch res {
                case .success: EyeController.shared.say(L("화면 모델 받음", "Screen model ready"))
                case .failure(let err): EyeController.shared.say(err.message)
                }
            }
        }
    }

    func openAIIlluminati() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: EyeStore.illuminatiBundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
