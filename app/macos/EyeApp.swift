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
    func write() { Self.append(self) }
    static func append<Row: Encodable>(_ row: Row) {
        queue.async {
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
                try handle.write(contentsOf: JSONEncoder().encode(row) + Data([10]))
            } catch { NSLog("Eye timing log unavailable") }
        }
    }
}

/// How late the main thread ran Eye's probe, over the last 5 minutes, alone and while a chat streams (the plan's §13).
struct EyeLagRow: Encodable {
    var kind = "main_lag"
    let p50MS, p95MS, maxMS, samples: Int
    let chatP95MS, chatMaxMS, chatSamples: Int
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

@MainActor final class EyeController: ObservableObject {
    static let shared = EyeController()
    enum State: Equatable { case off, loading, idle, working, failed(String) }
    @Published private(set) var state = State.off { didSet { panel.refresh(); updateEars(); onState?(isOn) } }
    var record: ((UUID, String?, String) -> UUID?)?
    var onState: ((Bool) -> Void)?
    var busy: Bool { state == .working || state == .loading || pulling != nil || installing }
    @Published private(set) var installing = false
    @Published var display = UserDefaults.app.integer(forKey: "eyeDisplay") {
        didSet { UserDefaults.app.set(display, forKey: "eyeDisplay") }
    }
    @Published var limit = EyeController.actionLimit(UserDefaults.app.integer(forKey: "eyeLimit")) {
        didSet { UserDefaults.app.set(limit, forKey: "eyeLimit") }
    }
    nonisolated static func actionLimit(_ n: Int) -> Int { (1...15).contains(n) ? n : 15 }
    /// A cloud step costs seconds and quota: at most this many actions and 2 waits per goal (the local model 15 and 6).
    nonisolated static let cloudLimit = 8, cloudWaits = 2, localWaits = 6
    nonisolated static func goalLimits(cloud: Bool, limit: Int) -> (actions: Int, waits: Int) {
        cloud ? (min(limit, cloudLimit), cloudWaits) : (limit, localWaits)
    }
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
            rekeyOnChange = true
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
    private var hands: UUID?
    private var draining: Task<Void, Never>?
    private let powerQueue = DispatchQueue(label: "eye.power")
    private var startup: DebateCancellation?
    private var handler: EventHandlerRef?
    private var escGuard = EyeEscGuard()
    private func log(_ line: String) {
        if let scope { _ = record?(scope, nil, line) }
    }
    private(set) var status = ""
    /// Every request and its one result: the panel's three lines.
    private(set) var turns = EyeTurns()
    private var room: UUID?                     // the Eye chat
    private var goalText = ""
    private var asked: (goal: String, question: String, at: Date)?
    private var pendingHearing: (candidate: String, at: Date)?   // W10: ambiguous hearing confirmation ("Safari 말이야?")
    private var lastVisibleLabels: [String] = []                 // W10: latest AX/OCR labels for hearing correction
    private var screen: AnyObject?              // EyeScreen (macOS 14+)
    private var rekeyOnChange = false
    private var lastCrop: (png: Data, rect: CGRect)?
    private var keySeen: [Int] = []             // tile versions at the last keyframe
    private var shown: [Int] = []               // tile versions of what the model has seen
    private var hasCleanCheckpoint = false      // W11: clean screen-only memory C exists on the server
    private var branchDirty = false             // W11: a goal branch is active; pause background updates until C restores
    private var cleanShown: [Int] = []          // tile versions stored inside clean checkpoint C
    private var visionTask: Task<Void, Never>?  // W11: always-on background vision loop (<= 0.2 Hz + events)
    private var restoreTask: Task<Void, Never>? // W11: restores clean C 2 s after a goal ends
    private var lastBgFeed = Date.distantPast
    private var unit: Double = 32               // points per model token side (keyframe)
    private var pendingSince: Date?
    private var cardOpen = false
    private var lastChange = Date.distantPast
    private var goalTask: Task<Void, Never>?
    private var scope: UUID?
    private var generation = 0                  // W7: bumps on stop/replace/correction so stale inference is dropped
    private var appendedClauses: [(text: String, intent: EyeIntent)] = []   // W7: mid-flight "그리고 ..." additions
    private var lastDoneSummaries: [String] = []                            // W7: completed steps carried on steer
    private var earlyDone: (turnID: UUID, intents: [EyeIntent], labels: [String], at: Date)? // W7: executed mid-speech
    private var earlyTask: Task<Void, Never>?                                                // W7: in-flight early execution
    private var activeVoiceTurnID: UUID?                                                     // W7: current voice turn ID
    private var speculative: (turnID: UUID, text: String, answer: EyeEngine.Answer, marks: EyeMarkSnapshot?, at: Date)?
    private var specTask: Task<Void, Never>?
    private var recent: (goal: String, action: String, at: Date)?
    private static func name(_ action: EyeHands.Action) -> String {
        switch action {
        case .click(_, let right, let twice): return right ? "right_click" : twice ? "double_click" : "click"
        case .unverifiedClick(_, let right, let twice): return right ? "right_click" : twice ? "double_click" : "click_unverified"
        case .mark(let n, _, let right, let twice): return (right ? "right_click" : twice ? "double_click" : "click") + " #\(n)"
        case .drag: return "drag"
        case .openApp(let name): return "open_app " + name
        case .openURL: return "open_url"
        case .scroll(_, let up): return up ? "scroll up" : "scroll down"
        case .type: return "type"
        case .key(let keys): return "key " + keys
        case .quitApp: return "quit_app"
        }
    }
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

    /// What Eye is doing now: the running turn's third line, else beside the state.
    func say(_ text: String) {
        status = text
        if let scope { turns.progress(scope, .working(text)) }
        panel.refresh()
    }

    // MARK: Main-thread lag

    // A probe 4 times a second while Eye is on: how late the main thread runs it, apart while a chat streams. Every
    // minute the last 5 minutes go to eye.jsonl (numbers only); the panel's state shows them. Above 100 ms at p95, Eye
    // gets an app of its own (the plan's §13).
    private(set) var lag = EyeLag(), chatLag = EyeLag()
    private var lagTimer: DispatchSourceTimer?
    private var lagWritten = Date()
    private var silentShown = false
    private func watchLag() {
        guard lagTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler {
            let sent = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                let ms = Double(DispatchTime.now().uptimeNanoseconds - sent) / 1_000_000
                MainActor.assumeIsolated { EyeController.shared.lagged(ms) }
            }
        }
        timer.resume()
        lagTimer = timer
        lagWritten = Date()
    }
    private func stopLag() { lagTimer?.cancel(); lagTimer = nil }
    private func lagged(_ ms: Double) {
        if chatBusy?() == true { chatLag.add(ms) } else { lag.add(ms) }
        if Date().timeIntervalSince(lagWritten) >= 60 {
            lagWritten = Date()
            EyeTiming.append(EyeLagRow(p50MS: Int(lag.percentile(0.5)), p95MS: Int(lag.percentile(0.95)), maxMS: Int(lag.max), samples: lag.count,
                                       chatP95MS: Int(chatLag.percentile(0.95)), chatMaxMS: Int(chatLag.max), chatSamples: chatLag.count))
        }
        let silent = turns.silent(now: Date())
        if silent != silentShown { silentShown = silent; panel.refresh() }
    }
    var lagSummary: String {
        L("메인 스레드 지연", "Main-thread lag") + String(format: " p50 %.0f · p95 %.0f ms", lag.percentile(0.5), lag.percentile(0.95))
            + (chatLag.count > 0 ? String(format: L(" · 채팅 중 p95 %.0f ms", " · while chatting p95 %.0f ms"), chatLag.percentile(0.95)) : "")
    }

    private var locked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
            || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
    }

    func turnOn() {
        guard state == .off || { if case .failed = state { return true }; return false }() else { return }
        guard !locked else { return say(L("잠금 해제 후 켜세요.", "Unlock the screen first.")) }
        askHandsOnce()
        guard #available(macOS 14.0, *) else { state = .failed(L("Eye of Providence는 macOS 14 이상에서 쓸 수 있어요.", "Eye of Providence needs macOS 14 or later.")); return }
        let pick = cloudPick()
        if pick == nil, brainMode == .auto, !localReady { state = .failed(cloudMissing); say(cloudMissing); return }
        cloud = pick
        state = .loading
        say(L("켜는 중", "Starting"))
        watchLag()
        watchDisplay()
        // The cloud brain needs nothing on this Mac: no engine, no model, no local model place.
        if pick != nil { return startScreen() }
        let token = DebateCancellation()
        startup = token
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
    /// The cloud brain cannot answer (offline, no account left): the local model takes over when installed. The words for
    /// the turn's result.
    private func fallBackToLocal(_ why: String) -> String {
        // No local model: Auto stays, and the next request tries the cloud again (back online, usage reset).
        guard localReady else { return why + " · " + cloudMissing }
        cloud = nil
        Task { @MainActor in EyeController.shared.startLocalEngine() }
        return why + " · " + L("로컬 모델로 바꾸는 중이야. 준비되면 다시 말해줘.", "Switching to the local model. Say it again once ready.")
    }
    private func startLocalEngine() {
        guard isOn, cloud == nil, !EyeEngine.isOn, startup == nil else { return }
        state = .loading
        let token = DebateCancellation()
        startup = token
        powerQueue.async {
            let why = EyeEngine.start(cancellation: token) { text in
                Task { @MainActor in if EyeController.shared.startup === token { EyeController.shared.say(text) } }
            }
            Task { @MainActor in
                let me = EyeController.shared
                guard me.startup === token else { return }
                me.startup = nil
                if let why { me.turnOff(why: why); return }
                me.keySeen = []; me.shown = []; me.cleanShown = []; me.hasCleanCheckpoint = false; me.branchDirty = false
                me.state = .idle
                me.startVision()
                me.say(L("로컬 모델로 준비됨", "Ready with the local model"))
            }
        }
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
        // W11: front app switch triggers a fast clean-memory screen update (without resetting the session).
        let appToken = ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                self.refreshHints()
                guard self.state == .idle, !self.branchDirty else { return }
                self.triggerVision(priority: .appChange)
            }
        }
        observers.append((ws, appToken))
    }

    private func resetDisplay() {
        stopGoal(L("화면 환경이 바뀌어 목표를 중단했어요.", "Display environment changed. Goal stopped."))
        stopVision()
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        recent = nil
        shown = []; keySeen = []; cleanShown = []
        hasCleanCheckpoint = false; branchDirty = false
        if cloud == nil { Task.detached { EyeEngine.reset() } }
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
                keySeen = []; shown = []; cleanShown = []; pendingSince = nil
                hasCleanCheckpoint = false; branchDirty = false
                watchInput()
                state = .idle
                panel.place()
                if let cloud {
                    say(L("준비됨 · ☁︎ ", "Ready · ☁︎ ") + CloudPick.title(cloud))
                } else {
                    startVision()
                    say(L("준비됨 · 할 일을 말하거나 쓰세요", "Ready · say or type a goal"))
                }
                refreshHints()
            } catch {
                guard self.eyes === eyes else { return }
                turnOff(why: (error as? LocalizedError)?.errorDescription ?? String(describing: error))
            }
        }
    }

    func turnOff(why: String? = nil) {
        stopGoal(L("꺼짐", "Turned off"))
        stopVision()
        stopWatchingInput()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        suspended.removeAll()
        if #available(macOS 14.0, *) { eyes?.stop() }
        screen = nil
        recent = nil
        shown = []; keySeen = []; cleanShown = []
        hasCleanCheckpoint = false; branchDirty = false
        startup?.cancel()
        startup = nil
        cloudCancel?.cancel(); cloudCancel = nil
        cloud = nil
        stopLag()
        powerQueue.async {
            if EyeEngine.isOn { EyeEngine.stop() }
            LocalWatch.shared.refresh()
        }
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

    // MARK: Always-on Vision Scheduler (W11)

    private func startVision() {
        stopVision()
        guard #available(macOS 14.0, *), cloud == nil else { return }   // the cloud brain keeps no screen memory
        visionTask = Task { [weak self] in
            // Wait briefly for the first SCStream frame, then warm clean screen memory C immediately.
            try? await Task.sleep(nanoseconds: 250_000_000)
            while !Task.isCancelled {
                guard let self, self.isOn, let eyes = self.eyes else { break }
                if self.state == .idle && !self.branchDirty && !self.locked && self.hearing.isEmpty {
                    let due = !self.hasCleanCheckpoint || (eyes.needsUpdate(since: self.shown) && Date().timeIntervalSince(self.lastBgFeed) >= 5)
                    if due {
                        await self.syncClean(eyes, priority: .background, allowKeyframe: true)
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func stopVision() {
        visionTask?.cancel(); visionTask = nil
        restoreTask?.cancel(); restoreTask = nil
    }

    /// Event-driven clean screen update (speech start or front app change) while idle.
    private func triggerVision(priority: EyeEngine.Priority) {
        guard #available(macOS 14.0, *), isOn, cloud == nil, state == .idle, !branchDirty, !locked, let eyes else { return }
        Task { [weak self] in
            guard let self, self.isOn, self.state == .idle, !self.branchDirty, self.eyes === eyes else { return }
            let allowKey = priority != .speechStart || !self.hasCleanCheckpoint
            await self.syncClean(eyes, priority: priority, allowKeyframe: allowKey)
        }
    }

    /// Updates clean screen memory C with changed crops (or keyframe when needed) and saves checkpoint "clean".
    @available(macOS 14.0, *)
    private func syncClean(_ eyes: EyeScreen, priority: EyeEngine.Priority, allowKeyframe: Bool) async {
        guard !branchDirty, eyes.needsUpdate(since: []) else { return }
        let versions = eyes.versions()
        let share = keySeen.isEmpty || rekeyOnChange ? 1.0 : eyes.share(since: keySeen)
        let profile = EyeEngine.profile(EyeEngine.model)   // the model's measured budget, crop and re-key share
        let rects = share >= profile.rekeyShare ? [] : eyes.rects(since: shown, unit: unit)
        let needsKey = !hasCleanCheckpoint || share >= profile.rekeyShare || rects.count > Self.maxCrops
        if needsKey {
            if !allowKeyframe {
                // During speech, avoid a slow full keyframe: send a single merged bounding box crop and save C atomically.
                let rawRects = eyes.rects(since: shown, unit: unit)
                guard let merged = rawRects.reduce(nil as CGRect?, { acc, r in acc.map { $0.union(r) } ?? r }),
                      let png = eyes.png(merged.integral) else { return }
                let r = await Task.detached { EyeEngine.delta([(png: png, rect: merged.integral)], priority: priority, budget: 384, allowMulti: true, saveCheckpoint: "clean") }.value
                guard !Task.isCancelled, self.eyes === eyes, !branchDirty else { return }
                if case .success(let fed) = r, !fed.skipped {
                    rekeyOnChange = fed.needKeyframe
                    shown = versions; hasCleanCheckpoint = true; cleanShown = versions
                }
                return
            }
            guard let png = eyes.png() else { return }
            let size = eyes.screen.size
            let budget = profile.budget
            let instr = EyeInstructions.promptSuffix(for: self.instructions)
            let r = await Task.detached { EyeEngine.keyframe(png: png, screen: size, budget: budget, priority: priority, instructions: instr, saveCheckpoint: "clean") }.value
            guard !Task.isCancelled, self.eyes === eyes, !branchDirty else { return }
            if case .success(let fed) = r, !fed.skipped {
                unit = fed.unitPoints ?? unit
                keySeen = versions; shown = versions; rekeyOnChange = false; lastBgFeed = Date()
                hasCleanCheckpoint = true; cleanShown = versions
            }
            return
        }
        guard !rects.isEmpty else { return }
        let budget = priority == .background ? 384 : 640
        let crops = rects.compactMap { raw -> (png: Data, rect: CGRect)? in
            let rect = profile.contextCrop ? EyeTiles.context(raw, in: eyes.screen.size) : raw.integral
            return eyes.png(rect).map { (png: $0, rect: rect) }
        }
        guard !crops.isEmpty else { return }
        let r = await Task.detached { EyeEngine.delta(crops, priority: priority, budget: budget, allowMulti: true, saveCheckpoint: "clean") }.value
        guard !Task.isCancelled, self.eyes === eyes, !branchDirty else { return }
        if case .success(let fed) = r, !fed.skipped {
            rekeyOnChange = fed.needKeyframe
            shown = versions; lastBgFeed = Date()
            hasCleanCheckpoint = true; cleanShown = versions
        }
    }

    /// After a goal ends and the user is quiet for 2 s, rewind the branch back to clean C and feed changes since C.
    private func scheduleCleanRestore() {
        restoreTask?.cancel()
        guard branchDirty else { return }
        restoreTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.isOn, self.state == .idle else { return }
            if self.hasCleanCheckpoint {
                if case .success = await Task.detached(operation: { EyeEngine.restore("clean") }).value {
                    self.shown = self.cleanShown
                } else {
                    self.hasCleanCheckpoint = false; self.keySeen = []; self.shown = []
                }
            }
            self.branchDirty = false
            if #available(macOS 14.0, *), let eyes = self.eyes, eyes.needsUpdate(since: self.shown) {
                await self.syncClean(eyes, priority: .background, allowKeyframe: true)
            }
        }
    }

    // MARK: Turns

    /// A said or typed request. It always gets a turn and the turn always gets one result, also when Eye cannot start
    /// (off, starting, locked, hands off): then the result says why. nil: nothing to answer (a cough, an empty Enter).
    @discardableResult
    func submit(_ text: String, voice: Bool, as given: EyeSpeech.Heard? = nil) -> UUID? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = given ?? EyeSpeech.heard(words)
        let voiceTurnID = voice ? activeVoiceTurnID : nil
        activeVoiceTurnID = nil
        if !voice { earlyTask?.cancel(); earlyTask = nil; earlyDone = nil; speculative = nil }
        if case .nothing = heard, voice || words.isEmpty { earlyDone = nil; speculative = nil; return nil }
        let id = turns.begin(words, voice: voice)
        room = record?(id, words, voice ? "🎙" : "⌨︎") ?? room
        panel.refresh()
        switch heard {
        case .nothing:
            earlyDone = nil; speculative = nil
            finish(id, .failed(L("무슨 뜻인지 모르겠어. 할 일을 써줘.", "I did not get that. Type a goal.")))
        case .unclear:
            earlyDone = nil; speculative = nil
            finish(id, .failed(L("잘 안 들렸어. 다시 말해줘.", "I could not hear that well. Say it again.")))
        case .stop:
            earlyTask?.cancel(); earlyTask = nil; earlyDone = nil; speculative = nil
            turns.understood(id, [EyeStep(L("멈추기", "Stop"), .done)])
            if scope == nil { finish(id, .answered(L("멈출 일이 없어.", "Nothing to stop."))); break }
            stopGoal(voice ? L("말로 멈춤", "Stopped by voice") : L("사용자가 멈춤", "Stopped by the user"))
            finish(id, .stopped(""))
        case .reply(let answer):
            earlyDone = nil; speculative = nil
            // W10: yes/no reply to an ambiguous hearing confirmation ("Safari 말이야?").
            if let ph = pendingHearing, Date().timeIntervalSince(ph.at) < 120 {
                pendingHearing = nil
                let lower = answer.lowercased()
                let isYes = ["응", "어응", "네", "예", "넵", "넹", "ㅇㅇ", "그래", "맞아", "ok", "okay", "yes", "yeah", "yep"].contains(lower)
                if isYes {
                    turns.corrected(id, ph.candidate)
                    start(ph.candidate, turn: id, context: "", voiceTurnID: nil)
                } else {
                    finish(id, .answered(L("알았어, 취소할게. 다시 말해줘.", "OK, cancelled. Say it again.")))
                }
                break
            }
            guard let q = asked, Date().timeIntervalSince(q.at) < 120 else {
                finish(id, .failed(L("물어본 게 없어. 할 일을 말해줘.", "I asked nothing. Say a goal.")))
                break
            }
            asked = nil
            start(q.goal, turn: id, context: "You asked: \(q.question)\nThe user answered: \(answer)\n", voiceTurnID: nil)
        case .goal(let rawGoal):
            var goal = rawGoal
            // W10: correct spoken mishearings using installed apps & visible UI labels, showing "→ 고침: ..." on line 1.
            if voice {
                switch EyeHearing.correct(rawGoal, apps: EyeApps.shared.all, visibleLabels: lastVisibleLabels) {
                case .unchanged: break
                case .corrected(let fixed, _):
                    goal = fixed
                    turns.corrected(id, fixed)
                    panel.refresh()
                case .ask(let question, let candidate):
                    earlyDone = nil; speculative = nil
                    pendingHearing = (candidate, Date())
                    finish(id, .asked(question))
                    return id
                }
            }
            pendingHearing = nil
            var context = ""
            if let q = asked, Date().timeIntervalSince(q.at) < 120 {
                context = "Earlier request: \(q.goal)\nYou asked: \(q.question)\nThis may be the user's answer.\n"
            }
            asked = nil
            start(goal, turn: id, context: context, voiceTurnID: voiceTurnID)
        }
        return id
    }

    private func start(_ goal: String, turn id: UUID, context: String, voiceTurnID: UUID? = nil) {
        if state == .idle, cloud == nil, !EyeEngine.isOn { turnOff(why: L("Eye 모델이 꺼졌어요.", "The Eye model stopped.")) }
        if let why = cannotStart() { earlyDone = nil; speculative = nil; return finish(id, .failed(why)) }
        // W7: classify mid-flight steering (correct / append / replace) when a goal is already running.
        if let activeScope = scope {
            earlyDone = nil; speculative = nil
            let steer = EyeSteer.classify(goal, running: true)
            switch steer {
            case .append(let extra):
                let more = EyeIntents.parse(extra, isApp: { EyeApps.shared.knows($0) })
                appendedClauses.append(contentsOf: more)
                for c in more { turns.add(activeScope, EyeStep(Self.describe(c.intent))) }
                turns.understood(id, more.map { EyeStep(Self.describe($0.intent), .done) })
                finish(id, .done(L("현재 작업 뒤에 추가했어.", "Added after the current steps.")))
                return
            case .correct(let fixed):
                let prefix = lastDoneSummaries.isEmpty ? "" : "Already completed (do not repeat): " + lastDoneSummaries.joined(separator: "; ") + "\n"
                stopGoal(L("방향 수정으로 바꿈", "Redirected by correction"))
                run(fixed, turn: id, context: prefix + context, voiceTurnID: nil)
                return
            case .replace:
                let prefix = lastDoneSummaries.isEmpty ? "" : "Earlier completed steps (reference only): " + lastDoneSummaries.joined(separator: "; ") + "\n"
                stopGoal(L("새 말로 바꿈", "Replaced by a new request"))
                run(goal, turn: id, context: prefix + context, voiceTurnID: nil)
                return
            }
        }
        run(goal, turn: id, context: context, voiceTurnID: voiceTurnID)
    }

    /// Why a goal cannot start now, in the panel's words; nil when it can.
    private func cannotStart() -> String? {
        switch state {
        case .off: return L("Eye가 꺼져 있어. 패널의 켜기를 눌러줘.", "Eye is off. Press Turn On in the panel.")
        case .failed(let why): return L("Eye가 멈춰 있어: ", "Eye stopped: ") + why
        case .loading: return L("아직 켜는 중이야. 준비되면 다시 말해줘.", "Still starting. Say it again once ready.")
        case .idle, .working: break
        }
        if locked { return L("화면이 잠겨 있어.", "The screen is locked.") }
        if !handsOn { return L("Eye의 손(마우스·키보드)이 꺼져 있어. 설정 › Eye에서 켜줘.", "Eye's hands (mouse and keyboard) are off. Turn them on in Settings › Eye.") }
        if room == nil { return L("Eye 기록을 열지 못했어.", "The Eye history is unavailable.") }
        return nil
    }

    /// The turn's one result: in the panel, the Eye chat and a short sound. A turn that already ended keeps its result.
    private func finish(_ id: UUID, _ outcome: EyeOutcome) {
        guard turns.finish(id, outcome) else { return }
        if case .asked(let question) = outcome { asked = (goalText, question, Date()) }
        _ = record?(id, nil, outcome.line)
        if sound, NSApp?.isRunning == true {
            let good: Bool
            switch outcome {
            case .failed, .stopped: good = false
            default: good = true
            }
            NSSound(named: good ? "Pop" : "Basso")?.play()
        }
        panel.refresh()
    }

    // MARK: A goal

    /// A clause's words for the panel's second line, before it runs.
    static func describe(_ intent: EyeIntent) -> String {
        switch intent {
        case .open(let name), .switchTo(let name):
            let label = EyeHands.app(named: name).map { EyeApps.shared.name(for: $0) } ?? name
            return L("\(label) 열기", "Open \(label)")
        case .url(let address): return L("열기 ", "Open ") + (URL(string: address)?.host ?? address)
        case .search(let words): return L("검색 ", "Search ") + "\"" + words + "\""
        case .type(let text): return L("입력", "Type") + " \"" + String(text.prefix(24)) + "\""
        case .key(let keys): return L("키 ", "Key ") + keys
        case .closeWindow: return L("창 닫기", "Close window")
        case .quit(let name): return L("끄기", "Quit") + (name.map { " " + $0 } ?? "")
        case .newTab: return L("새 탭", "New tab")
        case .back: return L("뒤로", "Back")
        case .forward: return L("앞으로", "Forward")
        case .reload: return L("새로고침", "Reload")
        case .scroll(let up, let edge): return edge ? (up ? L("맨 위로", "To the top") : L("맨 아래로", "To the bottom")) : up ? L("위로 스크롤", "Scroll up") : L("아래로 스크롤", "Scroll down")
        case .click(let label): return L("누르기 ", "Click ") + "\"" + label + "\""
        case .locate(let label): return L("가리키기 ", "Point at ") + "\"" + label + "\""
        case .ask: return L("답하기", "Answer")
        case .clear: return L("지우기", "Clear")
        case .styleOverlay: return L("표시 색 변경", "Change overlay color")
        case .stop: return L("멈추기", "Stop")
        case .declined: return L("안 함", "Not doing it")
        case .model(let text): return L("화면 보고: ", "From the screen: ") + String(text.prefix(40))
        }
    }

    private func run(_ goal: String, turn scope: UUID, context: String, voiceTurnID: UUID? = nil) {
        let initialClauses = EyeIntents.parse(goal, isApp: { EyeApps.shared.knows($0) })
        if let only = initialClauses.first, initialClauses.count == 1 {
            switch only.intent {
            case .declined:
                earlyDone = nil; speculative = nil
                turns.understood(scope, [EyeStep(Self.describe(only.intent))])
                return finish(scope, .answered(L("알았어, 안 할게.", "OK, not doing it.")))
            case .clear:
                earlyDone = nil; speculative = nil
                turns.understood(scope, [EyeStep(Self.describe(only.intent))])
                let n = EyeOverlay.shared.clearAll()
                return finish(scope, n > 0 ? .done(L("표시 \(n)개를 지웠어.", "Cleared \(n) overlay(s).")) : .answered(L("지울 표시가 없어.", "Nothing to clear.")))
            case .styleOverlay(let text):
                earlyDone = nil; speculative = nil
                turns.understood(scope, [EyeStep(Self.describe(only.intent))])
                if EyeOverlay.shared.applyStyle(from: text) {
                    return finish(scope, .done(L("오버레이 색을 바꿨어.", "Updated overlay color.")))
                }
                return finish(scope, .failed(L("알아볼 수 있는 색 이름이 없어.", "Could not find a recognized color name.")))
            default: break
            }
        }
        turns.understood(scope, initialClauses.map { EyeStep(Self.describe($0.intent)) })
        generation += 1
        let gen = generation
        appendedClauses = []
        lastDoneSummaries = []
        state = .working
        self.scope = scope
        goalText = goal
        pendingSince = nil
        say(L("화면 보는 중", "Looking at the screen"))
        // Wait for any in-flight early clause execution BEFORE starting the goal's MacControl session so two sessions never overlap.
        let pending = draining
        let inFlightEarly = earlyTask
        earlyTask = nil
        // Esc twice within 1.0 s stops the goal from the start (W8: single Esc never stops Eye).
        escGuard.reset()
        let esc: (NSEvent) -> Void = { event in
            if event.keyCode == UInt16(kVK_Escape), !EyeHands.isOwn(event), EyeController.shared.scope == scope {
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
        restoreTask?.cancel(); restoreTask = nil
        goalTask = Task {
            await pending?.value
            await inFlightEarly?.value
            guard self.scope == scope, !Task.isCancelled else { return }
            self.draining = nil
            // Reconcile early-started clauses strictly matching this voice turnID and within 15 s; always clear earlyDone.
            var clauses = initialClauses
            var earlySteps: [EyeStep] = []
            if let early = self.earlyDone {
                self.earlyDone = nil
                if let vid = voiceTurnID, early.turnID == vid, Date().timeIntervalSince(early.at) < 15 {
                    if case .correct(let fixed) = EyeSteer.classify(goal, running: true) {
                        self.say(early.labels.joined(separator: ", ") + L("는 이미 열었어 → ", " already opened → "))
                        clauses = EyeIntents.parse(fixed, isApp: { EyeApps.shared.knows($0) })
                    } else {
                        let remaining = EyeSteer.droppingEarly(clauses, early: early.intents)
                        let droppedCount = clauses.count - remaining.count
                        if droppedCount > 0 {
                            earlySteps = early.labels.prefix(droppedCount).map {
                                EyeStep($0 + L("(말하는 중 실행)", " (ran while speaking)"), .done)
                            }
                            clauses = remaining
                        }
                    }
                    self.turns.understood(scope, earlySteps + clauses.map { EyeStep(Self.describe($0.intent)) })
                    if clauses.isEmpty && !earlySteps.isEmpty {
                        self.end(scope, .done(earlySteps.map(\.text).joined(separator: ", ")))
                        return
                    }
                }
            }
            self.hands = EyeHands.begin(room: self.room, speed: self.speed, cursorMove: { pt in
                Task { @MainActor in EyeOverlay.shared.showCursor(at: pt) }
            }, stop: { Task { @MainActor in
                let c = EyeController.shared
                if c.scope == scope { c.stopGoal(L("사용자가 멈춤", "Stopped by the user")) }
            } }, note: { line in Task { @MainActor in
                let c = EyeController.shared
                if c.scope == scope { c.say(line) }
            } })
            // W11: keep warm screen memory C instead of resetting keySeen/shown on every goal.
            if self.branchDirty && self.hasCleanCheckpoint {
                if case .success = await Task.detached(operation: { EyeEngine.restore("clean") }).value {
                    self.shown = self.cleanShown
                    self.branchDirty = false
                } else {
                    self.hasCleanCheckpoint = false; self.keySeen = []; self.shown = []; self.branchDirty = false
                }
            }
            let outcome = await self.loop(clauses, scope: scope, generation: gen, stepOffset: earlySteps.count, context: context, voiceTurnID: voiceTurnID)
            self.end(scope, outcome)
        }
    }

    private var escWatch: [Any] = []
    func stopGoal(_ why: String) {
        guard let scope else { return }
        recent = nil
        end(scope, .stopped(why))
    }

    // The goal's end, whoever comes first (its loop, Esc, Off); a later goal's scope is never touched.
    private func end(_ scope: UUID, _ outcome: EyeOutcome) {
        guard self.scope == scope else { return }
        generation += 1
        draining = goalTask
        goalTask?.cancel()
        goalTask = nil
        cloudCancel?.cancel(); cloudCancel = nil   // "멈춰", a new request or Off stops a cloud step's CLI at once
        appendedClauses = []
        if let hands { EyeHands.finish(hands) }
        hands = nil
        EyeOverlay.shared.hideCursor()
        cardOpen = false
        self.scope = nil
        lastCrop = nil
        escWatch.forEach(NSEvent.removeMonitor)
        escWatch = []
        escGuard.reset()
        if state == .working { state = .idle }
        finish(scope, outcome)
        scheduleCleanRestore()
    }

    /// What the panel's second line calls an action.
    static func describe(_ action: EyeHands.Action) -> String {
        switch action {
        case .openApp(let bundle):
            let label = EyeApps.shared.name(for: bundle)
            return L("\(label) 열기", "Open \(label)")
        case .openURL(let address): return L("열기 ", "Open ") + (URL(string: address)?.host ?? address)
        case .click(_, let right, let twice), .unverifiedClick(_, let right, let twice):
            return right ? L("오른쪽 클릭", "Right-click") : twice ? L("두 번 클릭", "Double-click") : L("누르기", "Click")
        case .mark(let n, let label, let right, let twice):
            let kind = right ? L("오른쪽 클릭", "Right-click") : twice ? L("두 번 클릭", "Double-click") : L("누르기", "Click")
            return kind + " #\(n)" + (label.isEmpty ? "" : " \"\(label.prefix(24))\"")
        case .drag: return L("끌기", "Drag")
        case .scroll(_, let up): return up ? L("위로 스크롤", "Scroll up") : L("아래로 스크롤", "Scroll down")
        case .type(let text): return L("입력", "Type") + " \"" + String(text.prefix(24)) + "\""
        case .key(let keys): return L("키 ", "Key ") + keys
        case .quitApp(let bundle):
            return L("끄기", "Quit") + (bundle.map { " " + EyeApps.shared.name(for: $0) } ?? "")
        }
    }

    // Every way out returns the turn's result; `gone` only when the goal already ended elsewhere (Esc, a new request, Off).
    // The rule steps run first, in order, through the same checks as the model's; from the first step only the model
    // can do, the model gets the rest of the request as its goal (EyeIntents.parse).
    private func loop(_ initialSteps: [(text: String, intent: EyeIntent)], scope: UUID, generation gen: Int, stepOffset: Int = 0, context extra: String, voiceTurnID: UUID? = nil) async -> EyeOutcome {
        let gone = EyeOutcome.stopped("")
        var steps = initialSteps
        var step = 0                                  // the next rule step
        var ruled = steps.prefix { if case .model = $0.intent { return false }; return true }.count
        var goal: String = steps.last.flatMap { if case .model(let rest) = $0.intent { return rest }; return nil } ?? goalText
        var modelled = ruled < steps.count
        guard #available(macOS 14.0, *), let eyes else { return .failed(L("화면을 아직 못 받았어.", "No screen yet.")) }
        guard let hands else { return .failed(L("Mac 조작을 시작하지 못했어.", "Mac control did not start.")) }
        let started = Date()
        let context = extra + (recent.flatMap { item in
            started.timeIntervalSince(item.at) < 60
                ? "Past request for reference only, never repeat it: \(item.goal) (last input: \(item.action)).\n" : nil
        } ?? "")
        var note = "", waits = 0, actions = 0, done: [String] = []
        var staleRetries = 0                          // a cloud step thrown away because the screen changed (paid each time)
        func staleAgain() -> Bool { if cloud == nil { return false }; staleRetries += 1; return staleRetries > 2 }
        let restless = L("화면이 계속 바뀌어 멈췄어.", "The screen kept changing, so I stopped.")
        var goalBranched = false
        var askingMode = false
        var pointingMode = false
        let voiceTurn = turns.turn(scope)?.voice == true
        var live: Bool { self.scope == scope && self.generation == gen && !Task.isCancelled }
        var paused: TimeInterval = 0
        var previousTick = Date.distantPast
        var previousAction: EyeHands.Action?
        while live {
            if Date().timeIntervalSince(started) - paused > Self.goalTime { return .failed(L("시간이 다 됐어 (3분).", "Out of time (3 min).")) }
            paused += await waitForQuiet()
            guard live else { return gone }
            // W11: a brand-new goal (or rule step) decides immediately on warm screen memory even if nothing changed.
            let firstDecision = actions == 0 && waits == 0 && previousTick == .distantPast
            // A cloud step also looks again 3 s after the last look when nothing changed (a wait, an action with no visible effect).
            let again = cloud != nil && Date().timeIntervalSince(previousTick) >= 3
            guard firstDecision || step < ruled || (Date().timeIntervalSince(previousTick) >= 1 && (eyes.needsUpdate(since: shown) || keySeen.isEmpty || again)) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            let looked = Date()
            await settle()
            guard live else { return gone }
            if !hearing.isEmpty || lastUserInput > looked { continue }
            let before = eyes.versions()
            let observed = EyeHands.observe(display: eyes.screen)
            let since = actions == 0 && waits == 0 && previousTick == .distantPast ? started : max(started, pendingSince ?? looked)
            pendingSince = nil
            let action: EyeHands.Action
            var timing: EyeTiming
            let summary: String
            guard eyes.needsUpdate(since: []) else {
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            var direct: EyeHands.Action?
            var bundledSecond: EyeHands.Action?
            var currentMarks: EyeMarkSnapshot?
            // Pull in any mid-flight appended clauses ("그리고 새 탭도").
            if !appendedClauses.isEmpty {
                let extraClauses = appendedClauses
                appendedClauses = []
                steps.append(contentsOf: extraClauses)
                if !modelled {
                    ruled = steps.prefix { if case .model = $0.intent { return false }; return true }.count
                    modelled = ruled < steps.count
                    if modelled, let last = steps.last, case .model(let rest) = last.intent { goal = rest }
                }
            }
            if step < ruled {
                turns.mark(scope, step: stepOffset + step, .doing)
                // W5: guidance ("어디 있어 / 보여줘") points with an overlay and NEVER clicks.
                if case .locate(let label) = steps[step].intent {
                    if let snap = await EyeMarks.collect(display: eyes.screen, goal: steps[step].text, png: eyes.png()) {
                        currentMarks = snap
                        if let hit = EyeMarks.directMatch(label: label, in: snap.marks) {
                            EyeOverlay.shared.showPointer(rect: hit.box, text: hit.label, mark: hit)
                            turns.mark(scope, step: stepOffset + step, .done)
                            return .shown(hit.label)
                        }
                    }
                    pointingMode = true
                    goal = "Point (do not click) at: \(label). Answer with {\"action\": \"point\", ...}."
                    ruled = step; modelled = true
                }
                // W6: questions about the screen ("뭐야 / 요약해 / 읽어줘") gather AX/OCR context and ask 2B for `say`.
                else if case .ask(let question) = steps[step].intent {
                    askingMode = true
                    goal = "Answer this question strictly from what is visible on screen or the text below (if unsure, say you could not find it on screen). Use {\"action\": \"say\", \"text\": \"...\"}. Question: \(question)"
                    ruled = step; modelled = true
                }
                // W5: "그거 눌러" acts on the last pointed target through normal EyeHands checks.
                else if case .click(let label) = steps[step].intent, label == "__pointed__" {
                    if let pointed = EyeOverlay.shared.lastPointed {
                        if let m = pointed.mark, let snap = await EyeMarks.collect(display: eyes.screen, goal: m.label, png: eyes.png()) {
                            currentMarks = snap
                            EyeHands.registerMarks(snap, scope: hands)
                            if let liveMark = EyeMarks.directMatch(label: m.label, in: snap.marks) {
                                direct = .mark(liveMark.number, label: liveMark.label, right: false, double: false)
                            } else {
                                direct = .unverifiedClick(pointed.point, right: false, double: false)
                            }
                        } else {
                            direct = .unverifiedClick(pointed.point, right: false, double: false)
                        }
                    } else {
                        turns.mark(scope, step: stepOffset + step, .failed)
                        return .failed(L("아직 가리킨 대상이 없어.", "Nothing has been pointed at yet."))
                    }
                }
                // W4: for named clicks, try numbered AX marks (off-main 0.4s read, loose non-risky match) before the model.
                else if case .click(let label) = steps[step].intent {
                    if let snap = await EyeMarks.collect(display: eyes.screen, goal: steps[step].text, png: eyes.png()) {
                        currentMarks = snap
                        EyeHands.registerMarks(snap, scope: hands)
                        if let hit = EyeMarks.directMatch(label: label, in: snap.marks) {
                            direct = .mark(hit.number, label: hit.label, right: false, double: false)
                        }
                    }
                }
                if direct == nil && step < ruled {
                    switch EyeHands.plan(steps[step].intent, display: eyes.screen) {
                    case .act(let a): direct = a
                    case .ask(let question): turns.mark(scope, step: stepOffset + step, .cancelled); return .asked(question)
                    case .refuse(let why): turns.mark(scope, step: stepOffset + step, .failed); return .failed(why)
                    case .look:
                        // A rule step the rules could not place (no unique label): the model does it and what follows.
                        goal = steps[step...].map(\.text).joined(separator: " ")
                        let kept = turns.turn(scope)?.understood.prefix(stepOffset + step) ?? []
                        turns.understood(scope, Array(kept) + [EyeStep(Self.describe(.model(goal)), .doing)])
                        ruled = step
                        modelled = true
                    }
                }
            }
            if let direct {
                action = direct
                summary = Self.name(action)
                timing = EyeTiming(kind: "direct", visionMS: 0, prefillMS: 0, decodeMS: 0, tokens: 0,
                                   decisionMS: Int(Date().timeIntervalSince(since) * 1000))
            } else {
                // W7: reuse a matching speculative decide ONLY for the same voice turn, empty context, fresh (<10s), unchanged screen.
                let specHit: (answer: EyeEngine.Answer, marks: EyeMarkSnapshot?)?
                if !goalBranched, let spec = speculative {
                    speculative = nil
                    if voiceTurn, context.isEmpty, let vid = voiceTurnID, spec.turnID == vid,
                       Date().timeIntervalSince(spec.at) < 10, spec.text == goal, !eyes.needsUpdate(since: cleanShown) {
                        specHit = (spec.answer, spec.marks)
                    } else {
                        specHit = nil
                    }
                } else {
                    specHit = nil
                }
                let a: EyeEngine.Answer
                let fed: Fed
                let cost: EyeEngine.Fed?
                if let specHit {
                    fed = .nothing; cost = nil
                    currentMarks = specHit.marks
                    if let currentMarks { EyeHands.registerMarks(currentMarks, scope: hands) }
                    a = specHit.answer
                    goalBranched = true
                } else if cloud != nil {
                    // C2: the cloud brain sees the whole screen each step and keeps no memory: none of the local model's
                    // checkpoint, warm memory or speculation. keySeen and shown only mark what this look saw.
                    previousTick = looked
                    // Always its own 60 marks with the text read (a rule step's 25 were for a direct match).
                    currentMarks = await EyeMarks.collect(display: eyes.screen, goal: goal, png: eyes.png(), limit: EyeCloud.marks, unnamed: true)
                    guard live else { return gone }
                    if let currentMarks {
                        EyeHands.registerMarks(currentMarks, scope: hands)
                        lastVisibleLabels = currentMarks.marks.map(\.label)
                        if #available(macOS 26.0, *), let v = ears as? EyeVoice { v.setContextWords(lastVisibleLabels) }
                    }
                    let versions = eyes.versions()
                    guard let png = eyes.png() else { return .failed(L("화면을 아직 못 받았어.", "No screen yet.")) }
                    // Offline now, or the account ran out: the local model takes over (rule steps never needed either).
                    guard let pick = cloudPick() else { return .failed(fallBackToLocal(L("클라우드 모델을 쓸 수 없어", "No cloud model now"))) }
                    cloud = pick
                    let size = eyes.screen.size
                    lastCrop = (png, CGRect(origin: .zero, size: size))
                    keySeen = versions; shown = versions
                    fed = .keyframe; cost = nil
                    let markNote = currentMarks.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
                    let told = context + (done.isEmpty ? "" : "Done so far: " + done.joined(separator: "; ") + "\n") + markNote + note
                    say("☁︎ " + L("판단하는 중 · ", "Deciding · ") + CloudPick.title(pick))
                    guard live else { return gone }
                    if !hearing.isEmpty || userActed(since: looked) { continue }   // nothing paid yet: look again once quiet
                    let token = DebateCancellation()
                    cloudCancel = token
                    let run = Self.cloudRun(pick.account), instr = EyeInstructions.promptSuffix(for: instructions)
                    let answer = await Task.detached {
                        EyeCloud.decide(pick, png: png, screen: size, goal: goal, note: told, instructions: instr, run: run, cancellation: token)
                    }.value
                    if cloudCancel === token { cloudCancel = nil }
                    guard live, !token.isCancelled else { return gone }
                    // B2: only a click, a key or a scroll of the user throws away a paid answer, not a hand resting on the mouse.
                    if !hearing.isEmpty || userActed(since: looked) {
                        if staleAgain() { return .failed(restless) }   // each thrown-away answer was paid for
                        continue
                    }
                    switch answer {
                    case .success(let value): a = value
                    case .failure(let f):
                        if !CloudPick.online { return .failed(fallBackToLocal(L("오프라인이 됐어", "Went offline"))) }
                        return .failed(L("클라우드 오류 · ", "Cloud error · ") + f.message)
                    }
                } else {
                    guard let fedRes = await feed(eyes, saveClean: !goalBranched) else { return live ? .failed(status) : gone }
                    fed = fedRes.0; cost = fedRes.1
                    guard live else { return gone }
                    guard fed != .nothing || hasCleanCheckpoint else {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        continue
                    }
                    previousTick = looked
                    // W11: never throw away screen memory while speaking — only defer the decision.
                    if !hearing.isEmpty || lastUserInput > looked { continue }
                    if currentMarks == nil {
                        currentMarks = await EyeMarks.collect(display: eyes.screen, goal: goal, png: eyes.png())
                        guard live else { return gone }
                        if let currentMarks {
                            EyeHands.registerMarks(currentMarks, scope: hands)
                            lastVisibleLabels = currentMarks.marks.map(\.label)
                            if #available(macOS 26.0, *), let v = ears as? EyeVoice { v.setContextWords(lastVisibleLabels) }
                        }
                    }
                    let markNote = currentMarks.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
                    say(L("판단하는 중", "Deciding"))
                    let fresh = fed == .keyframe
                    let told = ((fresh || !goalBranched) ? context + (done.isEmpty ? "" : "Done so far: " + done.joined(separator: "; ") + "\n") : "") + markNote + note
                    let useClean = !goalBranched && hasCleanCheckpoint
                    branchDirty = true
                    goalBranched = true
                    let maxTok = askingMode ? 120 : 64
                    let answer = await Task.detached { EyeEngine.decide(goal: goal, note: told, maxTokens: maxTok, fromCheckpoint: useClean ? "clean" : nil) }.value
                    guard live else { return gone }
                    if !hearing.isEmpty || lastUserInput > looked { continue }
                    switch answer {
                    case .success(let value): a = value
                    case .failure(let f): return .failed(L("Eye 서버 오류 · ", "Eye server error · ") + f.message)
                    }
                }
                let fresh = fed == .keyframe
                var verified: CGPoint?
                let label = EyeHands.clickLabel(goal)
                if label != nil, a.action == "click", let crop = lastCrop {
                    verified = await EyeHands.namedPoint(goal, png: crop.png, rect: crop.rect)
                    guard live else { return gone }
                }
                lastCrop = nil
                let decision = Int(Date().timeIntervalSince(since) * 1000)
                timing = EyeTiming(kind: cloud != nil ? "cloud" : fresh ? "keyframe" : fed == .changes ? "delta" : "warm",
                                   visionMS: cost?.visionMS ?? 0,
                                   prefillMS: (cost?.prefillMS ?? 0) + a.prefillMS, decodeMS: a.decodeMS,
                                   tokens: cost?.tokens ?? 0, decisionMS: decision)
                rekeyOnChange = a.needKeyframe
                switch a.action {
                case "point":
                    timing.write()
                    let caption = a.text.flatMap { $0.isEmpty ? nil : $0 } ?? L("여기", "Here")
                    if let n = a.mark, let hit = currentMarks?.mark(n) {
                        EyeOverlay.shared.showPointer(rect: hit.box, text: caption, mark: hit)
                        return .shown(hit.label)
                    }
                    if let p = a.point {
                        let global = CGPoint(x: eyes.screen.minX + p.x, y: eyes.screen.minY + p.y)
                        EyeOverlay.shared.showPointer(rect: CGRect(x: global.x - 24, y: global.y - 24, width: 48, height: 48), text: caption)
                        return .shown(caption)
                    }
                    return .failed(L("화면에 표시할 위치를 찾지 못했어.", "Could not find where to point on screen."))
                case "say":
                    timing.write()
                    let text = a.text.flatMap { $0.isEmpty ? nil : $0 } ?? L("화면에서 확실히 못 찾았어.", "I could not find that clearly on screen.")
                    EyeOverlay.shared.showBubble(text: text, on: eyes.screen)
                    if voiceTurn && speakAnswers { speakAnswer(text) }
                    return .answered(text)
                case "done":
                    timing.write()
                    let text = a.text ?? ""
                    if askingMode && !text.isEmpty {
                        EyeOverlay.shared.showBubble(text: text, on: eyes.screen)
                        if voiceTurn && speakAnswers { speakAnswer(text) }
                        return .answered(text)
                    }
                    return .done(text)
                case "ask":
                    timing.write()
                    return .asked(a.text.flatMap { $0.isEmpty ? nil : $0 } ?? L("무엇을 할까?", "What should I do?"))
                case "wait":
                    timing.write()
                    waits += 1
                    say(L("기다림", "Waiting") + (a.valid ? "" : L(" (해석 실패)", " (invalid answer)")))
                    if waits > Self.goalLimits(cloud: cloud != nil, limit: limit).waits { return .failed(L("할 일을 찾지 못했어.", "Found nothing to do.")) }
                    if !fresh { keySeen = [] }
                    note = ""
                    continue
                default: break
                }
                if pointingMode {
                    timing.write()
                    return .failed(L("안내 요청에서는 누르지 않아. 위치를 찾지 못했어.", "Guidance never clicks; could not locate the target."))
                }
                if askingMode {
                    timing.write()
                    return .failed(L("질문 답하기에서는 화면을 조작하지 않아. 화면에서 확실히 못 찾았어.", "Questions never interact with the screen; could not find the answer clearly."))
                }
                guard a.valid, let proposed = self.action(a, eyes, marks: currentMarks) else {
                    timing.write()
                    return .failed(L("모델이 고른 행동을 할 수 없어: ", "The model's action cannot be done: ") + String(a.raw.prefix(80)))
                }
                if let bundle = self.bundle(a, eyes, marks: currentMarks), bundle.actions.count == 2 {
                    bundledSecond = bundle.actions[1]
                }
                let global = verified.map { CGPoint(x: eyes.screen.minX + $0.x, y: eyes.screen.minY + $0.y) }
                if case .mark = proposed {
                    action = proposed
                    summary = Self.name(action)
                } else if let global, let label, EyeHands.matchesLabel(label, at: global) {
                    action = .click(global, right: false, double: false)
                    summary = Self.name(action)
                } else if !fresh, a.point != nil {
                    // A small model can repeat coordinates from a different picture. Reacquire the full view.
                    timing.write()
                    keySeen = []
                    pendingSince = since
                    continue
                } else if label != nil {
                    timing.write()
                    return .failed(L("눌러야 할 대상을 확인하지 못했어.", "Could not verify the requested control."))
                } else {
                    action = proposed
                    summary = a.raw
                }
            }
            defer { timing.write() }
            let ms = " · \(timing.decisionMS) ms"
            let name = Self.name(action)
            let cap = Self.goalLimits(cloud: cloud != nil, limit: limit).actions
            guard actions < cap else { return .failed(L("행동 \(cap)번을 넘어서 멈췄어.", "Stopped after \(cap) actions.")) }
            if action == previousAction {
                switch action {
                case .scroll: break
                default: return .failed(L("같은 동작을 되풀이하려 해서 멈췄어.", "Stopped before repeating the same input."))
                }
            }
            previousAction = action
            actions += 1
            // A rule step is already on the second line; the model's actions add theirs.
            let index = direct != nil ? (stepOffset + step) : (turns.turn(scope)?.understood.count ?? 0)
            if direct == nil { turns.add(scope, EyeStep(Self.describe(action), .doing)) }
            say(Self.describe(action))
            let points: [CGPoint]
            switch action {
            case .drag(let p, let q): points = [p, q]
            case .click(let p, _, _), .unverifiedClick(let p, _, _), .scroll(let p, _): points = [p]
            case .mark(let n, _, _, _):
                if let box = currentMarks?.mark(n)?.box { points = [CGPoint(x: box.midX, y: box.midY)] } else { points = [] }
            default: points = []
            }
            let local = points.map { CGPoint(x: $0.x - eyes.screen.minX, y: $0.y - eyes.screen.minY) }
            let versions = direct == nil ? shown : before
            let stale = L("화면이 바뀌어 다시 확인해요.", "Screen changed. Checking again.")
            var cardStart: Date?
            var cardTime: TimeInterval = 0
            let check: () -> String? = { [weak self] in
                guard let self, self.scope == scope, self.eyes === eyes, !self.locked,
                      self.hearing.isEmpty, !self.userActed(since: looked), Date().timeIntervalSince(started) - paused < Self.goalTime else { return stale }
                // The first keystroke changes the field. Mouse-down highlights the source.
                // Continue checking AX identity at both points and the drop target's pixels.
                if EyeHands.isPosting(hands) {
                    if case .type = action { return nil }
                    if case .drag = action, let end = local.last {
                        return eyes.changed(at: end, since: versions) ? stale : nil
                    }
                }
                if !local.isEmpty { return local.contains { eyes.changed(at: $0, since: versions) } ? stale : nil }
                switch action { case .openApp, .openURL, .quitApp: return nil; default: break }
                return eyes.share(since: versions) > 0.02 ? stale : nil
            }
            if let reason = EyeHands.guardAction(action, scope: hands, seen: observed, check: check, card: { [weak self] open in
                guard let self, self.scope == scope else { return }
                self.cardOpen = open
                if open {
                    cardStart = Date()
                    self.log(L("승인 요청", "Approval requested") + " · " + name)
                    self.turns.progress(scope, .card(Self.describe(action)))
                    self.panel.refresh()
                } else if let cardStart { cardTime += Date().timeIntervalSince(cardStart) }
            }) {
                if reason == stale {
                    turns.mark(scope, step: index, .cancelled)
                    if direct != nil { return .failed(L("화면이 바뀌어 입력을 취소했어.", "Screen changed. Input cancelled.")) }
                    if staleAgain() { return .failed(restless) }
                    keySeen = []
                    continue
                }
                turns.mark(scope, step: index, .failed)
                return .failed(EyeStepCheck.failureLine(stepIndex: index, label: Self.describe(action), why: reason))
            }
            let beforeState = EyeStepCheck.capture(screenChanged: false)
            let result = await EyeHands.perform(action, scope: hands)
            guard self.scope == scope else { return gone }
            timing.approvalMS = Int(cardTime * 1000)
            timing.executed = result.done
            if result.done { timing.executionMS = Int(Date().timeIntervalSince(since) * 1000) - timing.approvalMS }
            turns.mark(scope, step: index, result.done ? .done : .failed)
            // W13: verify expected post-step signal (app/title/focus/value/screen) within 1.5 s.
            var stepVerificationNote = ""
            if result.done {
                let verified = await verifyStep(action, before: beforeState, sinceVersions: before, eyes: eyes)
                if case .unconfirmed = verified {
                    stepVerificationNote = L(" (확인 못 함)", " (unconfirmed)")
                    currentMarks = nil
                }
            }
            // Wait for the UI to settle before another decision.
            lastChange = Date()
            log(result.message + stepVerificationNote + ms)
            say(result.message + stepVerificationNote)
            if result.done {
                recent = (String(goal.prefix(160)), name, Date())
                lastDoneSummaries.append(summary)
                // W13: if this action was the first half of a validated same-target bundle (click/mark+type or cmd+l/cmd+f+type),
                // re-observe fresh AX focus and run full guardAction + perform on sub-step 2 without weakening any safety check.
                // The second half only after the first was confirmed and the user took nothing over meanwhile; it counts
                // as an action of its own.
                if let second = bundledSecond, stepVerificationNote.isEmpty, !userActed(since: looked), actions < cap {
                    actions += 1
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard live else { return gone }
                    let secondLooked = Date()
                    let secondIdx = turns.turn(scope)?.understood.count ?? (index + 1)
                    turns.add(scope, EyeStep(Self.describe(second), .doing))
                    let freshObs = EyeHands.observe(display: eyes.screen)
                    let beforeSecond = eyes.versions()
                    let beforeSecondState = EyeStepCheck.capture(screenChanged: false)
                    var card2Start: Date?
                    var card2Time: TimeInterval = 0
                    let secondCheck: () -> String? = { [weak self] in
                        guard let self, self.scope == scope, self.eyes === eyes, !self.locked,
                              self.hearing.isEmpty, !self.userActed(since: secondLooked),
                              Date().timeIntervalSince(started) - paused < Self.goalTime else { return stale }
                        if EyeHands.isPosting(hands) { return nil }
                        return eyes.share(since: beforeSecond) > 0.02 ? stale : nil
                    }
                    if let why2 = EyeHands.guardAction(second, scope: hands, seen: freshObs, check: secondCheck, card: { [weak self] open in
                        guard let self, self.scope == scope else { return }
                        self.cardOpen = open
                        if open {
                            card2Start = Date()
                            self.log(L("승인 요청", "Approval requested") + " · " + Self.name(second))
                            self.turns.progress(scope, .card(Self.describe(second)))
                            self.panel.refresh()
                        } else if let card2Start { card2Time += Date().timeIntervalSince(card2Start) }
                    }) {
                        turns.mark(scope, step: secondIdx, .failed)
                        return .failed(EyeStepCheck.failureLine(stepIndex: secondIdx, label: Self.describe(second), why: why2))
                    }
                    let res2 = await EyeHands.perform(second, scope: hands)
                    guard self.scope == scope else { return gone }
                    timing.approvalMS += Int(card2Time * 1000)
                    turns.mark(scope, step: secondIdx, res2.done ? .done : .failed)
                    if !res2.done {
                        return .failed(EyeStepCheck.failureLine(stepIndex: secondIdx, label: Self.describe(second), why: res2.message))
                    }
                    _ = await verifyStep(second, before: beforeSecondState, sinceVersions: beforeSecond, eyes: eyes)
                    lastDoneSummaries.append(Self.name(second))
                    done.append(Self.name(second))
                }
                if direct != nil {
                    step += 1
                    if step >= ruled && !modelled && appendedClauses.isEmpty { return .done(result.message) }
                    if case .openApp(let app) = action { await waitForFront(app) }
                    done.append(summary + stepVerificationNote)
                    note = "Done: " + result.message + stepVerificationNote
                    continue
                }
                if EyeHands.clickLabel(goal) != nil && appendedClauses.isEmpty { return .done(result.message) }
            }
            done = Array((done + [summary + (result.done ? stepVerificationNote : " (not done)")]).suffix(6))
            // The model hears what happened; a refusal by the user or Esc ends the goal.
            note = (result.done ? "Done: " : "Not done: ") + result.message + stepVerificationNote
            if !result.done {
                if result.message == stale, direct == nil, name != "type", name != "drag" {
                    if staleAgain() { return .failed(restless) }
                    keySeen = []; continue
                }
                return .failed(EyeStepCheck.failureLine(stepIndex: index, label: Self.describe(action), why: result.message))
            }
        }
        return gone
    }

    private func action(_ a: EyeEngine.Answer, _ eyes: AnyObject, marks: EyeMarkSnapshot? = nil) -> EyeHands.Action? {
        guard #available(macOS 14.0, *), let eyes = eyes as? EyeScreen else { return nil }
        if let n = a.mark, let hit = marks?.mark(n) {
            switch a.action {
            case "click": return .mark(n, label: hit.label, right: false, double: false)
            case "double_click": return .mark(n, label: hit.label, right: false, double: true)
            case "right_click": return .mark(n, label: hit.label, right: true, double: false)
            default: return nil
            }
        }
        if let p = a.point {
            guard CGRect(origin: .zero, size: eyes.screen.size).contains(p) else { return nil }
            let global = CGPoint(x: eyes.screen.minX + p.x, y: eyes.screen.minY + p.y)
            switch a.action {
            case "click": return .unverifiedClick(global, right: false, double: false)
            case "double_click": return .unverifiedClick(global, right: false, double: true)
            case "right_click": return .unverifiedClick(global, right: true, double: false)
            case "drag":
                guard let end = a.destination, CGRect(origin: .zero, size: eyes.screen.size).contains(end) else { return nil }
                return .drag(global, to: CGPoint(x: end.x + eyes.screen.minX, y: end.y + eyes.screen.minY))
            case "scroll": return .scroll(global, up: a.direction == "up")
            default: return nil
            }
        }
        switch a.action {
        case "click_type":
            guard let n = a.mark, let hit = marks?.mark(n) else { return nil }
            return .mark(n, label: hit.label, right: false, double: false)
        case "key_type":
            return a.keys.map { .key($0) }
        case "open_app":
            guard let said = a.text, case .one(let info) = EyeApps.shared.match(said) else { return nil }
            return .openApp(info.bundleID)
        case "type": return a.text.map { .type($0) }
        case "key": return a.text.map { .key($0) }
        default: return nil
        }
    }

    /// W13: validates a short same-target bundle (`click_type` or `key_type`) from a model answer.
    private func bundle(_ a: EyeEngine.Answer, _ eyes: AnyObject, marks: EyeMarkSnapshot? = nil) -> EyeBundle? {
        guard let text = a.text, !text.isEmpty else { return nil }
        switch a.action {
        case "click_type":
            guard let n = a.mark, let hit = marks?.mark(n) else { return nil }
            return EyeBundle.validate([.mark(n, label: hit.label, right: false, double: false), .type(text)])
        case "key_type":
            guard let keys = a.keys else { return nil }
            return EyeBundle.validate([.key(keys), .type(text)])
        default: return nil
        }
    }

    /// W13: polls up to 1.5 s after a step for the expected signal (front app, window title, AX focus/value, or screen).
    @available(macOS 14.0, *)
    private func verifyStep(_ action: EyeHands.Action, before: EyeStepState, sinceVersions: [Int], eyes: EyeScreen) async -> EyeStepOutcome {
        let deadline = Date().addingTimeInterval(EyeStepCheck.timeout)
        while Date() < deadline && !Task.isCancelled {
            let after = EyeStepCheck.capture(screenChanged: eyes.needsUpdate(since: sinceVersions))
            let outcome = EyeStepCheck.verify(action: action, before: before, after: after)
            if case .verified = outcome { return outcome }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let final = EyeStepCheck.capture(screenChanged: eyes.needsUpdate(since: sinceVersions))
        return EyeStepCheck.verify(action: action, before: before, after: final)
    }

    // MARK: The user's mouse

    // The user's own mouse pauses a goal; Eye's own events carry MacControl's marker and do not count.
    private var mouseWatch: [Any] = []
    private var lastUserInput = Date.distantPast
    private var lastUserPress = Date.distantPast      // the same without plain mouse moves
    /// Whether the user took over since `looked`: any input for the local model's quarter-second steps; for a cloud step
    /// (seconds of waiting, paid) a click, a key or a scroll only (B2).
    private func userActed(since looked: Date) -> Bool { (cloud != nil ? lastUserPress : lastUserInput) > looked }
    private func watchInput() {
        guard mouseWatch.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged, .otherMouseDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged, .scrollWheel]
        let seen: (NSEvent, Bool) -> Void = { event, local in
            guard !EyeHands.isOwn(event) else { return }
            let c = EyeController.shared
            // A click in the app's approval window belongs to the card. Other apps' input still invalidates the action.
            if c.cardOpen && (local || event.type == .mouseMoved) { return }
            if local, c.panel.isSubmitting(event) { c.lastUserInput = .distantPast; c.lastUserPress = .distantPast; return }
            c.lastUserInput = Date()
            if event.type != .mouseMoved { c.lastUserPress = c.lastUserInput }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { seen($0, false) }) { mouseWatch.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { seen($0, true); return $0 }) { mouseWatch.append(local) }
    }
    private func stopWatchingInput() { mouseWatch.forEach(NSEvent.removeMonitor); mouseWatch = [] }

    // Until the mouse has been still for 2 s; returns how long it waited (not counted in the goal's time).
    private func waitForQuiet() async -> TimeInterval {
        let start = Date()
        var told = false
        while !hearing.isEmpty || Date().timeIntervalSince(lastUserInput) < EyeHands.resumeAfter {
            if Task.isCancelled { break }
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
                if text != me.hearing { me.specTask?.cancel(); me.specTask = nil; me.speculative = nil }
                me.hearing = text
                me.panel.refresh()
                // W11: on the first volatile words, update clean screen memory so vision finishes while the user speaks.
                if startedSpeaking { me.triggerVision(priority: .speechStart) }
            }
            voice.clause = { [weak voice] turnID, clauseText in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.handleEarlyClause(turnID: turnID, text: clauseText)
            }
            voice.paused = { [weak voice] turnID, text in
                guard let voice, EyeController.shared.ears === voice else { return }
                EyeController.shared.startSpeculativeDecide(turnID: turnID, text: text)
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
            if !lastVisibleLabels.isEmpty { voice.setContextWords(lastVisibleLabels) }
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

    /// The front window's control names as the transcriber's hints and hearing correction's words, also between goals.
    private func refreshHints() {
        guard #available(macOS 14.0, *), isOn, let eyes else { return }
        Task { [weak self] in
            guard let snap = await EyeMarks.collect(display: eyes.screen), let self, self.isOn else { return }
            self.lastVisibleLabels = snap.marks.map(\.label)
            if #available(macOS 26.0, *), let voice = self.ears as? EyeVoice { voice.setContextWords(self.lastVisibleLabels) }
        }
    }

    private func heard(_ heard: EyeSpeech.Heard) {
        specTask?.cancel(); specTask = nil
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

    // W7: mid-speech early execution of positive, reversible connecting clauses ("사파리 열고 ...") ONLY when card-free
    // (never triggers an approval card mid-speech for sensitive apps) and the user did not type in the last 2 seconds.
    private func handleEarlyClause(turnID: UUID, text: String) {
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
            let earlyScope = EyeHands.begin(room: self.room, speed: self.speed, stop: {}, note: { _ in })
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
    private func startSpeculativeDecide(turnID: UUID, text: String) {
        activeVoiceTurnID = turnID
        guard #available(macOS 14.0, *), cloud == nil, state == .idle, hasCleanCheckpoint, !branchDirty, !locked, let eyes else { return }
        let clauses = EyeIntents.parse(text, isApp: { EyeApps.shared.knows($0) })
        guard clauses.contains(where: { if case .model = $0.intent { return true }; return false }) else { return }
        specTask?.cancel()
        specTask = Task { [weak self] in
            guard let self, self.state == .idle, self.hasCleanCheckpoint, !self.branchDirty else { return }
            let snap = await EyeMarks.collect(display: eyes.screen, goal: text, png: eyes.png())
            guard !Task.isCancelled, self.state == .idle else { return }
            let markNote = snap.map { EyeMarks.promptLines($0) }.flatMap { $0.isEmpty ? nil : $0 + "\n" } ?? ""
            let ans = await Task.detached {
                EyeEngine.decide(goal: text, note: markNote, fromCheckpoint: "clean", restoreAfter: true)
            }.value
            guard !Task.isCancelled, self.state == .idle, case .success(let value) = ans else { return }
            self.speculative = (turnID, text, value, snap, Date())
        }
    }

    // W6: speaks an answer via EyeVoice's AEC-enabled audio engine; warns if device lacks AEC.
    private func speakAnswer(_ text: String) {
        guard #available(macOS 26.0, *), let voice = ears as? EyeVoice else { return }
        if !voice.aecActive {
            say(L("에코 제거 미지원 장치 · 말하는 중 받아쓰기 일시 차단", "No AEC on this audio device · mic paused while speaking"))
        }
        voice.speak(text)
    }

    // After opening an app the next step waits for it in front (at most 3 s), then for its window to be drawn.
    private func waitForFront(_ app: String) async {
        let until = Date().addingTimeInterval(3)
        while Date() < until, !Task.isCancelled, !EyeHands.isFront(app) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let drawn = Date().addingTimeInterval(1.5)
        while Date() < drawn, !Task.isCancelled, Date().timeIntervalSince(lastChange) < 0.3 { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    // Briefly settle (at most one capture interval): an action's result is shown once, not half-drawn.
    private func settle() async {
        let until = Date().addingTimeInterval(0.25)
        while Date() < until, Date().timeIntervalSince(lastChange) < 0.12, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    enum Fed { case keyframe, changes, nothing }
    static let maxCrops = 3

    // A keyframe when there is none, the conversation is full, more changed than the model can follow in parts, or more
    // parts than one change message takes; else the changed parts only. nil: it failed (said in the panel).
    @available(macOS 14.0, *)
    private func feed(_ eyes: EyeScreen, saveClean: Bool = false) async -> (Fed, EyeEngine.Fed?)? {
        guard eyes.needsUpdate(since: []) else { return (.nothing, nil) }
        lastCrop = nil
        let versions = eyes.versions()
        let share = keySeen.isEmpty || rekeyOnChange ? 1 : eyes.share(since: keySeen)
        let profile = EyeEngine.profile(EyeEngine.model)
        let rects = share >= profile.rekeyShare ? [] : eyes.rects(since: shown, unit: unit)
        if share >= profile.rekeyShare || rects.count > Self.maxCrops {
            guard let png = eyes.png() else { say(L("화면을 아직 못 받았어요.", "No screen frame yet.")); return nil }
            say(L("화면 전체를 보는 중", "Looking at the whole screen"))
            let size = eyes.screen.size
            lastCrop = (png, CGRect(origin: .zero, size: size))
            // The 2B fixture retained 10/10 at 960 px, then fell to 5/10 at 768 (its profile in local_models.json).
            let budget = profile.budget
            let instr = EyeInstructions.promptSuffix(for: self.instructions)
            let saveCP = saveClean ? "clean" : nil
            let r = await Task.detached { EyeEngine.keyframe(png: png, screen: size, budget: budget, priority: .preAction, instructions: instr, saveCheckpoint: saveCP) }.value
            guard !Task.isCancelled, self.eyes === eyes else { return nil }
            switch r {
            case .success(let fed):
                unit = fed.unitPoints ?? unit; keySeen = versions; shown = versions; rekeyOnChange = false
                if saveClean { hasCleanCheckpoint = true; cleanShown = versions }
                return (.keyframe, fed)
            case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return nil
            }
        }
        guard !rects.isEmpty else { return (.nothing, nil) }
        let crops = rects.compactMap { raw in
            let rect = profile.contextCrop ? EyeTiles.context(raw, in: eyes.screen.size) : raw.integral
            return eyes.png(rect).map { (png: $0, rect: rect) }
        }
        guard crops.count == rects.count else { keySeen = []; return (.nothing, nil) }
        let saveCP = saveClean ? "clean" : nil
        let r = await Task.detached { EyeEngine.delta(crops, priority: .preAction, allowMulti: crops.count > 1, saveCheckpoint: saveCP) }.value
        guard !Task.isCancelled, self.eyes === eyes else { return nil }
        switch r {
        case .failure(let f): say(L("Eye 서버: ", "Eye server: ") + f.message); return nil
        case .success(let fed):
            lastCrop = crops.first
            shown = versions
            rekeyOnChange = fed.needKeyframe
            if saveClean { hasCleanCheckpoint = true; cleanShown = versions }
            return (.changes, fed)
        }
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
