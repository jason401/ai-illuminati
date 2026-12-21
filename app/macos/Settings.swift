import Cocoa
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import AIAccounts
import AIChatRecords
import AILocalization
import AIRuntime
import AIWorkspace
import AIProjects
import AIChat
import AIIntegrations
import AIAssistant

// What the menu and the Settings window share: the account list (saved on every change) and
// the display options. The menu listens through the two callbacks.
final class AppModel: ObservableObject {
    @Published var accounts: [Account] {
        didSet {
            if persist { AccountStore.save(accounts) }
            onAccountsChange?()
        }
    }
    // A preview model (persist: false) starts with no accounts and default settings, and never
    // reads or writes the account list; its settings go to a throwaway file.
    let persist: Bool
    private let defaults: UserDefaults
    @Published var draggingAccount: String?   // Settings > Accounts row being dragged
    @Published var showPercent: Bool {
        didSet {
            defaults.set(showPercent, forKey: "showPercent")
            onDisplayChange?()
        }
    }
    // What the menu bar shows next to (or instead of) the mark. Saved as "menuBarStyle".
    enum MenuBarStyle: String, CaseIterable {
        case mark, markBars, bars, markPercent
        var title: String {
            switch self {
            case .mark: return L("마크만", "Mark")
            case .markBars: return L("마크 + 막대", "Mark + bars")
            case .bars: return L("막대만", "Bars")
            case .markPercent: return L("마크 + %", "Mark + %")
            }
        }
    }
    @Published var menuBarStyle: MenuBarStyle {
        didSet {
            defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle")
            onDisplayChange?()
        }
    }
    // Which limit the menu bar bars and numbers show. Saved as "menuBarWindow" (default 5-hour).
    enum MenuBarWindow: String, CaseIterable {
        case fiveHour, weekly
        var title: String { self == .fiveHour ? L("5시간", "5-hour") : L("주간", "Weekly") }
        // What is left of this limit. A plan without this limit (Gemini has no 5-hour one, a school Claude
        // plan no overall weekly one) is not held back by it, so it counts as full. No reading at all
        // (not signed in, not checked yet) stays empty.
        func left(_ usage: AIUsage) -> Double? {
            if let window = self == .fiveHour ? usage.fiveHour : usage.weekly { return window.left() }
            return hasNoLimit(usage) ? 100 : nil
        }
        func hasNoLimit(_ usage: AIUsage) -> Bool {
            (self == .fiveHour ? usage.fiveHour : usage.weekly) == nil && (usage.fiveHour != nil || usage.weekly != nil)
        }
    }
    @Published var menuBarWindow: MenuBarWindow {
        didSet {
            defaults.set(menuBarWindow.rawValue, forKey: "menuBarWindow")
            onDisplayChange?()
        }
    }
    // Accounts left out of the menu bar bars and numbers (Settings → Appearance). The usage menu still lists them;
    // a new account starts shown.
    @Published var menuBarHidden: Set<String> {
        didSet {
            defaults.set(menuBarHidden.sorted(), forKey: "menuBarHidden")
            onDisplayChange?()
        }
    }
    var menuBarAccounts: [Account] { accounts.filter { !menuBarHidden.contains($0.id) } }
    @Published var menuBarColored: Bool {
        didSet {
            defaults.set(menuBarColored, forKey: "menuBarColored")
            onDisplayChange?()
        }
    }
    @Published var menuBarAnimation: Bool {
        didSet {
            defaults.set(menuBarAnimation, forKey: "menuBarAnimation")
            onDisplayChange?()
        }
    }
    enum UsageMenuStyle: String, CaseIterable {
        case cards, comparison, comparisonRings, compact
        var title: String {
            switch self {
            case .cards: return L("기존 카드", "Original cards")
            case .comparison: return L("비교 · 막대", "Compare · bars")
            case .comparisonRings: return L("비교 · 막대와 충전 시계", "Compare · bars & reset rings")
            case .compact: return L("압축 · 충전 시계", "Compact · reset rings")
            }
        }
    }
    @Published var usageMenuStyle: UsageMenuStyle {
        didSet {
            defaults.set(usageMenuStyle.rawValue, forKey: "usageMenuStyle")
            onDisplayChange?()
        }
    }
    @Published private(set) var openAtLogin: Bool
    let updater = Updater()
    // Rules put at the top of every message the chat sends to an AI (edited in Settings).
    @Published var chatRules: String {
        didSet { defaults.set(chatRules, forKey: "chatRules") }
    }
    // Style only. How long each AI turn is comes from the length menu in the chat window.
    private static let koreanChatRules = """
    - 인사, 칭찬, 맞장구, 질문 되풀이, 같은 말 반복은 쓰지 않는다.
    - 다른 AI의 답을 검토할 때는 틀린 점과 빠진 점에 집중한다.
    - 사용자의 최근 메시지 언어로 답한다. 다른 언어를 요청하면 그 언어로.
    """
    static func rules(for language: AppLanguage) -> String {
        if language == .korean { return koreanChatRules }
        return """
        - Avoid greetings, praise, filler, restating the question, and repetition.
        - When reviewing other answers, focus on errors and omissions.
        - Reply in the language of the user's latest message unless they request another language.
        """
    }

    // Earlier defaults, which also set a length ("3–5 sentences"). Saved copies of them are replaced
    // by the current default; rules the user wrote stay as they are.
    static let oldDefaultRules = [
        """
        - 짧게 핵심만 쓴다. 보통 3~5문장, 목록이면 5개 이내.
        - 인사, 칭찬, 맞장구, 질문 되풀이, 같은 말 반복은 쓰지 않는다.
        - 다른 AI의 답을 검토할 때는 틀린 점과 빠진 점만 3줄 이내로 쓴다.
        - 사용자가 자세히 해달라고 할 때만 길게 쓴다.
        """,
        """
        - Keep answers concise: usually 3–5 sentences, or at most 5 list items.
        - Avoid greetings, praise, filler, restating the question, and repetition.
        - When reviewing other answers, mention only errors or omissions in at most 3 lines.
        - Give more detail only when requested. Reply in the language of the user's latest message unless they request another language.
        """,
    ]
    static var defaultChatRules: String { rules(for: AppLanguage.current) }
    @Published var latestUsage: [String: AIUsage] = [:]   // last readings by account id (set by the menu)
    // Folders every chat and every AI may read (left side of the chat window). Read only for now.
    @Published var sharedFolders: [String] {
        didSet {
            defaults.set(sharedFolders, forKey: "sharedFolders")
            if !pausedSharedFolders.isSubset(of: Set(sharedFolders)) { pausedSharedFolders.formIntersection(sharedFolders) }
            if !writableSharedFolders.isSubset(of: Set(sharedFolders)) { writableSharedFolders.formIntersection(sharedFolders) }
        }
    }
    // Shared folders kept in the list but not given to the AIs for now (the eye in the chat sidebar).
    @Published var pausedSharedFolders: Set<String> = [] {
        didSet { defaults.set(pausedSharedFolders.sorted(), forKey: "pausedSharedFolders") }
    }
    var activeSharedFolders: [String] { sharedFolders.filter { !pausedSharedFolders.contains($0) } }
    // Shared folders the AIs may also change (the pencil): backed up before each answer, like linked folders.
    // The others stay read only.
    @Published var writableSharedFolders: Set<String> = [] {
        didSet { defaults.set(writableSharedFolders.sorted(), forKey: "writableSharedFolders") }
    }
    // A school chat is continued only by school accounts, a personal chat only by personal ones.
    // Ollama models on this Mac: on/off (Settings by AI, menu bar) and how long it stays in memory after a reply (Settings → Accounts).
    @Published var localEnabled: Bool {
        didSet {
            defaults.set(localEnabled, forKey: "localEnabled")
            if !localEnabled { DispatchQueue.global(qos: .utility).async { LocalModel.unload() } }
            onAccountsChange?()
        }
    }
    @Published var localKeepAlive: Int {
        didSet { defaults.set(localKeepAlive, forKey: "localKeepAlive") }
    }
    // A two-Mac model's own keep time (LocalModel.pairKeepAlive), 30 minutes unless chosen.
    @Published var localPairKeepAlive: Int {
        didSet { defaults.set(localPairKeepAlive, forKey: "localPairKeepAlive") }
    }
    // Which model on this Mac sorts a project chat's messages into one, all or work (Route.swift).
    @Published var routeSorter: RouteSorter {
        didSet { defaults.set(routeSorter.rawValue, forKey: "routeSorter") }
    }
    // Picture makers (Settings by AI) draw every picture the other AIs need. ChatGPT and Gemini have an image tool and
    // start checked (`pictureMakersOff` holds the unchecked ones); Claude draws SVG and starts unchecked (`pictureMakersOn`
    // holds the checked ones). Illuminati is none of them: its picture model has its own place (ImageEngine.order).
    @Published var pictureMakersOff: Set<String> {
        didSet { defaults.set(pictureMakersOff.sorted(), forKey: "pictureMakersOff") }
    }
    @Published var pictureMakersOn: Set<String> {
        didSet { defaults.set(pictureMakersOn.sorted(), forKey: "pictureMakersOn") }
    }
    // Which AIs the app may pick when a chat's members are automatic (meetings, several views; Meeting.swift autoPicked):
    // only the switches changed in Settings → Chat; the others follow the default (on, Illuminati included).
    @Published var autoTeamPicks: [String: Bool] {
        didSet { defaults.set(autoTeamPicks, forKey: "autoTeamPicks") }
    }
    // AI-to-AI collaboration (CollabLog.swift): off, show cards and go (default), or on its own with folded cards.
    @Published var collaboration: CollabMode {
        didSet { defaults.set(collaboration.rawValue, forKey: "aiCollaboration") }
    }
    // Several views on one message: the AI with the most usage left sums them up and the answers fold under it.
    @Published var opinionDigest: Bool {
        didSet { defaults.set(opinionDigest, forKey: "opinionDigest") }
    }
    // Linked Git projects pull main by themselves when it is safe (GitBranchStore.autoPull); on by default.
    @Published var autoPullMain: Bool {
        didSet { defaults.set(autoPullMain, forKey: "autoPullMain") }
    }
    var pictureMakers: [Account] { accounts.filter { $0.provider != .ollama && isPictureMaker($0) } }
    func isPictureMaker(_ account: Account) -> Bool {
        [.codex, .gemini].contains(account.provider) ? !pictureMakersOff.contains(account.id) : pictureMakersOn.contains(account.id)
    }
    func setPictureMaker(_ account: Account, _ on: Bool) {
        if [.codex, .gemini].contains(account.provider) {
            if on { pictureMakersOff.remove(account.id) } else { pictureMakersOff.insert(account.id) }
        } else if on { pictureMakersOn.insert(account.id) } else { pictureMakersOn.remove(account.id) }
    }
    var onAccountsChange: (() -> Void)?
    var onDisplayChange: (() -> Void)?
    var onPreviewUsageMenu: (() -> Void)?

    init(persist: Bool = true) {
        self.persist = persist
        defaults = persist ? .app : UserDefaults(suiteName: NSTemporaryDirectory() + "ai-illuminati-preview-" + UUID().uuidString)!
        var loaded: [Account] = []
        if persist {
            defaults.removeObject(forKey: "appLanguage")   // the old in-app choice; macOS decides now
            loaded = Self.movedToIlluminati(AccountStore.load(), defaults: defaults)
        }
        accounts = loaded
        localEntries = persist ? Illuminati.models.map(Self.entry) : []
        showPercent = defaults.bool(forKey: "showPercent")
        // The legacy show-percent option maps to "mark + %"; otherwise default to "mark + bars".
        menuBarStyle = defaults.string(forKey: "menuBarStyle").flatMap(MenuBarStyle.init(rawValue:))
            ?? (defaults.bool(forKey: "showPercent") ? .markPercent : .markBars)
        menuBarAnimation = defaults.object(forKey: "menuBarAnimation") as? Bool ?? true
        menuBarWindow = defaults.string(forKey: "menuBarWindow").flatMap(MenuBarWindow.init(rawValue:)) ?? .fiveHour
        menuBarColored = defaults.bool(forKey: "menuBarColored")
        menuBarHidden = Set(defaults.stringArray(forKey: "menuBarHidden") ?? [])
        usageMenuStyle = defaults.string(forKey: "usageMenuStyle").flatMap(UsageMenuStyle.init(rawValue:)) ?? .cards
        openAtLogin = SMAppService.mainApp.status == .enabled
        sharedFolders = defaults.stringArray(forKey: "sharedFolders") ?? []
        pausedSharedFolders = Set(defaults.stringArray(forKey: "pausedSharedFolders") ?? [])
        writableSharedFolders = Set(defaults.stringArray(forKey: "writableSharedFolders") ?? [])
        pictureMakersOff = Set(defaults.stringArray(forKey: "pictureMakersOff") ?? [])
        pictureMakersOn = Set(defaults.stringArray(forKey: "pictureMakersOn") ?? [])
        autoTeamPicks = defaults.dictionary(forKey: "autoTeamPicks") as? [String: Bool] ?? [:]
        collaboration = defaults.string(forKey: "aiCollaboration").flatMap(CollabMode.init(rawValue:)) ?? .notify
        opinionDigest = defaults.object(forKey: "opinionDigest") as? Bool ?? true
        autoPullMain = defaults.object(forKey: "autoPullMain") as? Bool ?? true
        localEnabled = persist ? LocalModel.enabled : true
        localKeepAlive = persist ? LocalModel.keepAlive : 5
        localPairKeepAlive = persist ? LocalModel.pairKeepAlive : 30
        routeSorter = persist ? RouteSorter.current : .off
        // A saved default in either language becomes the default in today's language.
        let saved = defaults.string(forKey: "chatRules")
        chatRules = (saved == nil || saved == Self.koreanChatRules || saved == Self.rules(for: .english)
                     || Self.oldDefaultRules.contains(saved!))
            ? Self.defaultChatRules : saved!
    }

    var hasGemini: Bool { accounts.contains { $0.provider == .gemini } }

    // New entry with a default name (renamed in Settings), then that tool's login opens in Terminal.
    func add(_ provider: Account.Provider) {
        if provider == .ollama { return LocalModelsWindow.shared.show(model: self) }
        let name: String
        if provider == .gemini {
            name = "Gemini"
        } else {
            let count = accounts.filter { $0.provider == provider }.count
            name = "\(provider.title) \(count + 1)"
        }
        let account = AccountStore.newAccount(provider: provider, name: name)
        accounts.append(account)
        Login.login(account)
    }

    // Old lists had one account per model on this Mac; now one Illuminati entry, its models in Illuminati.models
    // (docs/ILLUMINATI_PLAN.md). Once: a copy of accounts.json first, then the models, the settings (Illuminati.migrateSettings)
    // and the list. A list that cannot be saved is tried again at the next start; chats and TODOs read old ids as
    // Illuminati's (Illuminati.alias).
    static func movedToIlluminati(_ list: [Account], defaults: UserDefaults) -> [Account] {
        let old = list.filter { $0.provider == .ollama && !Illuminati.isIt($0) }
        guard !old.isEmpty else { return list }
        let support = URL(fileURLWithPath: AccountStore.supportDir)
        let copy = support.appendingPathComponent("accounts.pre-illuminati.json")
        if !FileManager.default.fileExists(atPath: copy.path) {
            guard (try? FileManager.default.copyItem(at: support.appendingPathComponent("accounts.json"), to: copy)) != nil else { return list }
        }
        let moved = Illuminati.migrate(list)
        for spec in moved.added { guard Illuminati.add(spec) else { return list } }
        Illuminati.migrateSettings(old, defaults: defaults)
        // The chat each old model last answered keeps it (its pin), so an old chat answers with the same model.
        for (room, id) in ChatStore.lastLocalAnswerers(old.map(\.id)) where Illuminati.pin(room) == nil { Illuminati.setPin(room, id) }
        guard AccountStore.save(moved.accounts) else { return list }
        defaults.set(true, forKey: "illuminatiMigrated")
        return moved.accounts
    }

    // Illuminati's models as entries of the old kind (their own ids), for the models window and the server editor.
    @Published private(set) var localEntries: [Account] = []
    static func entry(_ spec: Illuminati.Spec) -> Account {
        Account(id: spec.id, provider: .ollama, name: spec.title, model: spec.model, server: spec.server, serverCommand: spec.serverCommand)
    }
    // A preview model (persist: false) keeps its models to itself, like its accounts.
    func refreshLocal() { if persist { localEntries = Illuminati.models.map(Self.entry) } }
    // A model joins Illuminati (and Illuminati the list, at the end, when it was not there).
    func addLocalEntry(_ entry: Account) {
        if persist { Illuminati.add(Illuminati.spec(entry)); refreshLocal() }
        else if let at = localEntries.firstIndex(where: { $0.id == entry.id }) { localEntries[at] = Self.entry(Illuminati.spec(entry)) }
        else { localEntries.append(Self.entry(Illuminati.spec(entry))) }
        if !accounts.contains(where: Illuminati.isIt) { accounts.append(Illuminati.account) }
    }
    // Models leave Illuminati; with none left Illuminati leaves the list.
    func removeLocalEntries(_ match: (Account) -> Bool) {
        if persist { localEntries.filter(match).forEach { Illuminati.remove($0.id) }; refreshLocal() } else { localEntries.removeAll(where: match) }
        if localEntries.isEmpty { accounts.removeAll(where: Illuminati.isIt) }
    }

    var hasLocal: Bool { accounts.contains(where: Illuminati.isIt) }
    func hasLocal(_ model: String) -> Bool {
        localEntries.contains { $0.server == nil && LocalModel.same(LocalModel.variant($0).model, model) }
    }
    func hasServer(_ model: String) -> Bool { localEntries.contains { LocalServer.isServer($0) && $0.model == model } }

    // A local server entry (the models window's editor): a new one joins the list, an edited one keeps its id (its
    // chats stay) and a running server restarts with the new settings. Returns why it cannot be saved, or nil.
    func saveServer(editing id: String?, name: String, address: String, model: String, command: String) -> String? {
        guard let address = LocalServer.address(address) else {
            return L("주소는 이 Mac만 돼요 (예: http://127.0.0.1:8000).", "Only addresses on this Mac work (for example http://127.0.0.1:8000).")
        }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return L("모델 이름을 넣어 주세요.", "Enter the model name.") }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id, var entry = localEntries.first(where: { $0.id == id }) {
            entry.name = name.isEmpty ? entry.name : name
            entry.server = address
            entry.model = model
            entry.serverCommand = command.isEmpty ? nil : command
            addLocalEntry(entry)
            DispatchQueue.global(qos: .utility).async { LocalServer.stopAll() }
            return nil
        }
        var account = LocalServer.account(title: name.isEmpty ? LocalServer.title(for: model) : name, address: address, model: model, command: command)
        account.name = LocalModel.shortName(account)
        let base = account.id
        var n = 2
        while localEntries.contains(where: { $0.id == account.id }) { account.id = "\(base)-\(n)"; n += 1 }
        addLocalEntry(account)
        return nil
    }

    // An Ollama model on this Mac: check the Mac, ask, add the entry, then download it in the app (or, without
    // Ollama, open the installer in Terminal). `downloadGB` is nil when the size is not known yet.
    func addLocal(_ name: String, downloadGB: Double?) {
        let model = LocalModel.normalized(name)
        if LocalModel.sortOnly(model) { return addSortModel(.decider) }
        NSApp.activate(ignoringOtherApps: true)
        let title = LocalModel.title(for: model)
        if let why = LocalModel.unsuitable(downloadGB: downloadGB ?? 0) {
            let alert = NSAlert()
            alert.messageText = L("이 Mac에서는 \(title)를 설치할 수 없어요", "\(title) cannot be installed on this Mac")
            alert.informativeText = why
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = L("\(title)를 이 Mac에 설치할까요?", "Install \(title) on this Mac?")
        let size = downloadGB.map { String(format: "%.1f", $0) }
        let need = downloadGB.map { String(format: "%.0f", LocalModel.memoryNeed(downloadGB: $0).rounded(.up)) }
        var fit = ""
        if let downloadGB, LocalModel.fit(downloadGB: downloadGB) != .good { fit = "\n\n" + LocalModel.fit(downloadGB: downloadGB).title + "." }
        let ollama = LocalModel.binary == nil ? L(" Ollama(무료)가 없어서 터미널에서 먼저 설치해요.", " Ollama (free) is not installed yet, so Terminal installs it first.") : ""
        alert.informativeText = L("모델 \(model)\(size.map { " 약 \($0)GB" } ?? "")를 받아요.\(need.map { " 답할 때 메모리를 약 \($0)GB 써요." } ?? "")\(ollama) 인터넷 없이 이 Mac 안에서만 돌아가고, 사용량 한도가 없어요. @로 부르거나, 모든 클라우드 계정이 한도에 걸렸을 때 답해요. 여러 모델을 받아도 메모리에는 한 번에 하나만 올라가요.\(fit)",
                                  "Downloads \(model)\(size.map { ", about \($0) GB" } ?? "").\(need.map { " Uses about \($0) GB of memory while answering." } ?? "")\(ollama) Runs only on this Mac, without the internet or usage limits. It answers when called with @, or when every cloud account is out of usage. With several models installed, only one is in memory at a time.\(fit)")
        alert.addButton(withTitle: L("설치", "Install"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if !hasLocal(model) { addLocalEntry(LocalModel.account(for: model)) }
        let account = localEntries.first { $0.server == nil && LocalModel.same(LocalModel.variant($0).model, model) } ?? LocalModel.account(for: model)
        if LocalModel.binary == nil { LocalModel.install(LocalModel.variant(account)) } else { LocalModelStore.shared.pull(model) }
    }

    // A model already on this Mac (downloaded in Terminal, say) joins the list without downloading.
    func addInstalled(_ name: String) {
        if !hasLocal(name) && !LocalModel.sortOnly(name) { addLocalEntry(LocalModel.account(for: name)) }
    }

    // The message-sorting model (Settings → Chat): ask, then download it in the app, or open the Ollama installer in
    // Terminal. It does not join the account list.
    func addSortModel(_ sorter: RouteSorter) {
        guard let variant = sorter.variant else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let why = LocalModel.unsuitable(downloadGB: sorter.downloadGB) {
            let alert = NSAlert()
            alert.messageText = L("이 Mac에서는 \(variant.title)를 설치할 수 없어요", "\(variant.title) cannot be installed on this Mac")
            alert.informativeText = why
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = L("\(variant.title)를 이 Mac에 받을까요?", "Download \(variant.title) to this Mac?")
        let size = String(format: "%.1f", sorter.downloadGB)
        let ollama = LocalModel.binary == nil ? L(" Ollama(무료)가 없어서 터미널에서 먼저 설치해요.", " Ollama (free) is not installed yet, so Terminal installs it first.") : ""
        let only = LocalModel.sortOnly(variant.model) ? L(" 채팅 목록이나 @에는 나오지 않아요.", " It does not appear in the chat list or with @.") : ""
        alert.informativeText = L("모델 \(variant.model) 약 \(size)GB를 받아요.\(ollama) 프로젝트 채팅에서 메시지 판정에 써요.\(only)",
                                  "Downloads \(variant.model), about \(size) GB.\(ollama) It sorts messages in project chats.\(only)")
        alert.addButton(withTitle: L("받기", "Download"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if LocalModel.binary == nil { LocalModel.install(variant) } else { LocalModelStore.shared.pull(variant.model) }
    }

    /// What login(_:) does for this account, as its button says (Settings' ··· menu, the menu bar's detail card).
    static func loginTitle(_ account: Account) -> String {
        Illuminati.isIt(account) ? L("모델 고르기·받기·지우기…", "Pick, download, delete models…")
            : LocalServer.isServer(account) ? L("서버 설정…", "Server settings…")
            : account.provider == .ollama ? L("다시 받기·업데이트", "Download again or update") : L("로그인…", "Sign in…")
    }

    func login(_ account: Account) {
        // A local server: its settings. An Ollama model: download it again (gets updates); without Ollama, Terminal
        // installs it first.
        if Illuminati.isIt(account) { return LocalModelsWindow.shared.show(model: self) }
        if LocalServer.isServer(account) {
            LocalModelsWindow.shared.show(model: self)
            return LocalModelStore.shared.editServer(account)
        }
        if account.provider == .ollama {
            if LocalModel.binary == nil { LocalModel.install(LocalModel.variant(account)) } else { LocalModelStore.shared.pull(LocalModel.variant(account).model) }
            return
        }
        ClaudeUsage.forget(account)
        CodexUsage.forget(account)
        Login.login(account)
    }

    func move(_ account: Account, by offset: Int) {
        guard let from = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        let to = from + offset
        guard accounts.indices.contains(to) else { return }
        accounts.swapAt(from, to)
    }

    // Drag to reorder: the dragged account takes the place of the one it is over.
    func move(_ id: String, to target: String) {
        guard id != target,
              let from = accounts.firstIndex(where: { $0.id == id }),
              let to = accounts.firstIndex(where: { $0.id == target }) else { return }
        accounts.insert(accounts.remove(at: from), at: to)
    }

    func rename(_ id: String, to name: String) {
        guard let index = accounts.firstIndex(where: { $0.id == id }), accounts[index].name != name else { return }
        // An older entry (no mark yet) keeps what its name made it: only the Enterprise checkbox changes that.
        if accounts[index].school == nil { accounts[index].school = accounts[index].isSchool }
        accounts[index].name = name
    }

    func setSchool(_ id: String, _ on: Bool) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].school = on
    }

    func addSharedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("공동 폴더로 추가", "Add as shared folder")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !sharedFolders.contains(url.path) { sharedFolders.append(url.path) }
    }

    // Removing only takes it off the list; the login stays where the tool keeps it.
    func remove(_ account: Account) {
        NSApp.activate(ignoringOtherApps: true)
        if !Illuminati.isIt(account) && account.provider == .ollama && account.server == nil { return removeLocal(account) }
        let alert = NSAlert()
        alert.messageText = L("'\(account.name)'을 목록에서 뺄까요?", "Remove “\(account.name)” from the list?")
        alert.informativeText = Illuminati.isIt(account)
            ? L("목록에서만 빠져요. 모델 파일과 모델 목록은 그대로고, 모델을 다시 추가하면 돌아와요.", "This removes it from the list. The models and their files stay; adding a model brings it back.")
            : L("목록에서만 빠져요. 그 계정의 로그인 정보는 지우지 않아요.", "This removes the account from the list. Its sign-in credentials are kept.")
        alert.addButton(withTitle: L("빼기", "Remove"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        accounts.removeAll { $0.id == account.id }
    }

    // An Ollama model: off the list only, or its files deleted too (unless another entry uses the same model).
    func removeLocal(_ account: Account) {
        let model = LocalModel.variant(account).model
        let shared = localEntries.contains { $0.id != account.id && $0.server == nil && LocalModel.same(LocalModel.variant($0).model, model) }
        let onDisk = shared ? nil : LocalModel.installed(timeout: 1)?.first { LocalModel.matches($0.name, model) }
        let alert = NSAlert()
        alert.messageText = L("'\(account.name)'을 목록에서 뺄까요?", "Remove “\(account.name)” from the list?")
        if let onDisk {
            let size = String(format: "%.1f", Double(onDisk.bytes) / 1e9)
            alert.informativeText = L("모델 파일(\(size)GB)도 지우면 디스크가 비워져요. 나중에 다시 받을 수 있어요.", "Deleting the model files too frees \(size) GB of disk. You can download it again later.")
            alert.addButton(withTitle: L("모델 파일도 지우기", "Delete Model Files Too"))
            alert.addButton(withTitle: L("목록에서만 빼기", "Remove from List Only"))
        } else {
            alert.informativeText = L("목록에서만 빠져요.", "This removes the entry from the list.")
            alert.addButton(withTitle: L("빼기", "Remove"))
        }
        alert.addButton(withTitle: L("취소", "Cancel"))
        let answer = alert.runModal()
        if answer == .alertThirdButtonReturn || (onDisk == nil && answer == .alertSecondButtonReturn) { return }
        removeLocalEntries { $0.id == account.id }
        if let onDisk, answer == .alertFirstButtonReturn { LocalModelStore.shared.delete(onDisk.name) }
    }

    // One step from the ⋯ menu: delete the model files, and every entry that uses them (they could no longer answer).
    func deleteLocal(_ account: Account) {
        NSApp.activate(ignoringOtherApps: true)
        let model = LocalModel.variant(account).model
        let users = localEntries.filter { $0.server == nil && LocalModel.same(LocalModel.variant($0).model, model) }
        let alert = NSAlert()
        guard let onDisk = LocalModel.installed(timeout: 1)?.first(where: { LocalModel.matches($0.name, model) }) else {
            alert.messageText = L("이 Mac에서 모델 파일을 찾지 못했어요.", "The model files were not found on this Mac.")
            alert.informativeText = L("Ollama가 꺼져 있거나 이미 지워졌어요. 목록에서만 빼려면 '목록에서 빼기…'를 쓰세요.", "Ollama is off or the files are already gone. To take it off the list, use “Remove from list…”.")
            alert.runModal()
            return
        }
        let size = String(format: "%.1f", Double(onDisk.bytes) / 1e9)
        alert.messageText = L("'\(account.name)'을 이 Mac에서 지울까요?", "Delete “\(account.name)” from this Mac?")
        alert.informativeText = users.count > 1
            ? L("모델 파일(\(size)GB)을 지우고, 이 모델을 쓰는 항목 \(users.count)개를 모두 목록에서 빼요. 나중에 다시 받을 수 있어요.", "Deletes the model files (\(size) GB) and removes all \(users.count) entries that use this model. You can download it again later.")
            : L("모델 파일(\(size)GB)을 지우고 목록에서도 빼요. 나중에 다시 받을 수 있어요.", "Deletes the model files (\(size) GB) and removes the entry from the list. You can download it again later.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("지우기", "Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let ids = Set(users.map(\.id))
        removeLocalEntries { ids.contains($0.id) }
        LocalModelStore.shared.delete(onDisk.name)
    }

    func setOpenAtLogin(_ on: Bool) {
        guard persist else { return }
        let service = SMAppService.mainApp
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            NSLog("login item: \(error)")
        }
        refreshLoginItemStatus()
    }

    func refreshLoginItemStatus() {
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// Compact pages share the same insets and row rhythm instead of Form's large footers.
// `help` is the card's explanation, behind an info badge beside its title (the same badge as AI Face's and
// Cats in Menubar's); rows keep their own hover help, or an `info` badge where they explain themselves at length.
private struct SettingsCard<Content: View>: View {
    let title: String
    var help: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if let help { InfoBadge(text: help) }
            }
            .padding(.horizontal, 2)
            VStack(spacing: 0) { content }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.07)))
        }
    }
}

private struct SettingsRow<Content: View>: View {
    let title: String
    /// The setting's explanation, shown when the pointer rests on the badge beside the title.
    var info: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                if let info { InfoBadge(text: info) }
            }
            .frame(width: 118, alignment: .leading)   // fits "Check automatically" on one line
            HStack(spacing: 6) { content }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(minHeight: 32)
    }
}

/// Hover state for an info badge: the popover waits a moment, so passing over it shows nothing.
private final class InfoHover: ObservableObject {
    @Published var shown = false
    private var pending: DispatchWorkItem?

    func hover(_ inside: Bool) {
        pending?.cancel()
        guard inside else { shown = false; return }
        let show = DispatchWorkItem { [weak self] in self?.shown = true }
        pending = show
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: show)
    }
}

/// A small circled exclamation mark beside a title; resting the pointer on it shows the explanation.
private struct InfoBadge: View {
    let text: String
    @StateObject private var hover = InfoHover()

    var body: some View {
        Image(systemName: "exclamationmark.circle")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(hover.shown ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
            .onHover { hover.hover($0) }
            .popover(isPresented: Binding(get: { hover.shown }, set: { hover.shown = $0 }), arrowEdge: .bottom) {
                Text(text).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 240, alignment: .leading).padding(10)
            }
            .accessibilityLabel(text)
    }
}

private struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .font(.system(size: 12))
        .controlSize(.small)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// Explicit labels fill the control column; native picker intrinsic widths otherwise
// leave the visible buttons centered at different positions inside their frames.
private struct SettingsMenu<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value

    var body: some View {
        SettingsPopup(titles: options.map { $0.0 }, selection: Binding(
            get: { options.firstIndex { $0.1 == selection } ?? 0 },
            set: { if options.indices.contains($0) { selection = options[$0].1 } }))
            .frame(maxWidth: .infinity).frame(height: 24)
    }
}

private struct SettingsPopup: NSViewRepresentable {
    let titles: [String]
    @Binding var selection: Int

    final class Coordinator: NSObject {
        var parent: SettingsPopup
        init(_ parent: SettingsPopup) { self.parent = parent }
        @objc func select(_ sender: NSPopUpButton) { parent.selection = sender.indexOfSelectedItem }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        button.target = context.coordinator
        button.action = #selector(Coordinator.select(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        if button.itemTitles != titles {
            button.removeAllItems()
            button.addItems(withTitles: titles)
        }
        button.selectItem(at: selection)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 184, height: 24)
    }
}

private struct SettingsSegments<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                Button { selection = options[index].1 } label: {
                    Text(options[index].0).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(selection == options[index].1 ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 4).fill(selection == options[index].1 ? Color.accentColor : Color.clear))
                }.buttonStyle(.plainHit)
                    .accessibilityAddTraits(selection == options[index].1 ? [.isSelected] : [])
            }
        }
        .padding(2).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
    }
}

private struct SettingsAction: View {
    let title: String
    var prominent = false   // blue, for the one thing to do next (Update Now)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).lineLimit(1).frame(maxWidth: .infinity, minHeight: 24)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 5).fill(prominent ? Color.accentColor : Color.primary.opacity(0.07)))
        }.buttonStyle(.plainHit)
    }
}

@MainActor private struct EyeSettingsTab: View {
    @ObservedObject var eye = EyeController.shared

    private let colorChoices: [(id: String, title: String)] = [
        ("yellow", L("노랑", "Yellow")), ("blue", L("파랑", "Blue")), ("green", L("초록", "Green")),
        ("orange", L("주황", "Orange")), ("purple", L("보라", "Purple")), ("red", L("빨강", "Red")),
        ("white", L("흰색", "White")), ("black", L("검정", "Black")),
    ]

    var body: some View {
        SettingsPage {
            SettingsCard(title: "Eye of Providence") {
                SettingsRow(title: L("손", "Hands")) {
                    Toggle(L("마우스·키보드 조작 켜기", "Enable mouse and keyboard control"),
                           isOn: Binding(get: { eye.handsOn }, set: { eye.setHands($0, askAlways: eye.handsAskAlways) })).disabled(eye.state == .working)
                }
                if eye.handsOn {
                    SettingsRow(title: L("카드 정책", "Card policy")) {
                        Picker("", selection: Binding(get: { eye.handsAskAlways }, set: { eye.setHands(true, askAlways: $0) })) {
                            Text(L("일반 자동 · 위험만 카드", "General auto · risky only")).tag(false)
                            Text(L("모든 조작 매번 카드", "Ask on every action")).tag(true)
                        }.labelsHidden().disabled(eye.state == .working)
                    }
                }
                SettingsRow(title: L("동작 속도", "Action speed")) {
                    Picker("", selection: $eye.speed) {
                        ForEach(EyeSpeed.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                SettingsRow(title: L("효과음", "Sound")) {
                    Toggle(L("결과가 나오면 짧은 소리", "A short sound for each result"), isOn: $eye.sound)
                }
                SettingsRow(title: L("음성 답변", "Voice answers")) {
                    Toggle(L("말로 물으면 음성으로 답하기", "Speak answers to spoken questions"), isOn: $eye.speakAnswers)
                }
                SettingsRow(title: L("최소화 중 듣기", "Listen minimized")) {
                    Toggle(L("알약으로 접혀 있어도 명령 듣기", "Listen for commands while minimized"), isOn: $eye.listenWhenMinimized)
                }
                SettingsRow(title: L("오버레이 색", "Overlay colors")) {
                    Picker(L("배경", "Background"), selection: Binding(
                        get: { EyeOverlay.shared.style.bgName },
                        set: { v in
                            var st = EyeOverlay.shared.style; st.bgName = v
                            EyeOverlay.shared.setStyle(st); eye.objectWillChange.send()
                        }
                    )) {
                        ForEach(colorChoices, id: \.id) { Text($0.title).tag($0.id) }
                    }
                    Picker(L("글자", "Text"), selection: Binding(
                        get: { EyeOverlay.shared.style.fgName },
                        set: { v in
                            var st = EyeOverlay.shared.style; st.fgName = v
                            EyeOverlay.shared.setStyle(st); eye.objectWillChange.send()
                        }
                    )) {
                        ForEach(colorChoices, id: \.id) { Text($0.title).tag($0.id) }
                    }
                    Button(L("모두 지우기", "Clear All")) { _ = EyeOverlay.shared.clearAll() }
                }
                SettingsRow(title: L("모델", "Model")) {
                    Picker("", selection: Binding(get: { EyeEngine.model }, set: {
                        eye.objectWillChange.send()
                        EyeEngine.model = $0
                        eye.panel.refresh()
                    })) {
                        ForEach(EyeEngine.models, id: \.self) { Text(LocalServer.title(for: $0)).tag($0) }
                    }.labelsHidden().disabled(eye.isOn || eye.busy)
                    if !EyeEngine.engineReady {
                        Button(L("엔진 설치", "Install Engine")) { eye.panel.show(focus: false); eye.install() }.disabled(eye.busy)
                    } else if !EyeEngine.modelReady(EyeEngine.model) {
                        Button(L("모델 받기", "Get Model")) { eye.panel.show(focus: false); eye.pullModel() }.disabled(eye.busy)
                    }
                }
                SettingsRow(title: L("패널 단축키", "Panel shortcut")) {
                    Picker("", selection: $eye.shortcut) {
                        Text("⌃Space").tag(0)
                        Text("⌥⌘E").tag(1)
                        Text("⌃⌥Space").tag(2)
                    }.labelsHidden()
                    Text(L("⌥⌘E도 사용 가능", "⌥⌘E always available")).foregroundStyle(.secondary)
                }
                SettingsRow(title: L("대상 화면", "Display")) {
                    Picker("", selection: $eye.display) {
                        Text(L("주 화면", "Primary display")).tag(0)
                        ForEach(NSScreen.screens, id: \.self) { screen in
                            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                                Text(screen.localizedName + " · \(id)").tag(id.intValue)
                            }
                        }
                    }.labelsHidden().disabled(eye.isOn)
                }
                SettingsRow(title: L("목표당 행동 수", "Actions per goal")) {
                    Stepper("\(eye.limit)", value: $eye.limit, in: 1...15).disabled(eye.state == .working)
                    Spacer()
                    Button(L("패널 열기", "Open Panel")) { eye.panel.show(focus: true) }
                }
            }
            SettingsCard(title: L("Eye에게 하는 지시", "Instructions for Eye")) {
                TextEditor(text: $eye.instructions)
                    .font(.system(size: 12))
                    .frame(minHeight: 68, maxHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12)))
                Text(L("예: 브라우저는 Chrome을 써, 답은 짧게. 다음 화면 갱신부터 적용돼요. 위험 카드와 차단 규칙은 지시로 끄지 못해요.",
                       "Example: Use Chrome as default browser, keep answers short. Applies from the next screen refresh. Instructions never weaken safety cards or blocks."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(L("모델과 화면은 Eye를 끈 상태에서 바꿔요. 설치된 Mac 앱에서 작동하며, 민감한 앱·보내기·삭제·결제·미확인 클릭은 항상 카드로 확인해요. 말하거나 쓴 일마다 패널에 들은 말 · 이해한 것 · 결과가 남고 이 Mac의 Eye 채팅에도 남아요. 화면과 오디오는 저장하지 않아요.",
                   "Turn Eye off to change model or display. Eye works across installed Mac apps and always asks with a card for sensitive apps, sending, deleting, paying, or unverified clicks. Every request shows what was heard, understood and the result in the panel and in the Eye chat on this Mac. Screen images and audio are never recorded."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in eye.objectWillChange.send() }
    }
}

// The same General tab as AI Face and Cats in Menubar (docs/SETTINGS_GENERAL.md):
// App, Updates, Permissions, Folders, About, in that order. The language follows macOS.
struct GeneralSettingsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsPage {
            SettingsCard(title: L("앱", "App")) {
                SettingsRow(title: L("로그인 시 실행", "Open at login")) {
                    Spacer()
                    Toggle(L("로그인 시 실행", "Open at login"), isOn: Binding(
                        get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
            }
            MaintenanceSettings(updater: model.updater)
        }
    }
}

struct AppearanceSettingsTab: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var folds = SidebarFold.shared

    private var menuOptions: [(String, AppModel.UsageMenuStyle)] {
        [(L("카드", "Cards"), .cards), (L("막대", "Bars"), .comparison),
         (L("막대 + 충전 시계", "Bars + reset rings"), .comparisonRings),
         (L("충전 시계", "Reset rings"), .compact)]
    }

    var body: some View {
        SettingsPage {
            SettingsCard(title: L("메뉴바", "Menu bar")) {
                SettingsRow(title: L("표시", "Show")) {
                    SettingsMenu(options: AppModel.MenuBarStyle.allCases.map { ($0.title, $0) }, selection: $model.menuBarStyle)
                }
                Divider()
                SettingsRow(title: L("잔여량 기준", "Usage limit")) {
                    SettingsSegments(options: AppModel.MenuBarWindow.allCases.map { ($0.title, $0) }, selection: $model.menuBarWindow)
                        .help(L("선택한 한도의 남은 양이에요. 한도가 없으면 가득 찬 막대, 읽지 못했으면 빈 막대예요.", "Remaining usage for this limit. No limit: full bar. Unread: empty bar."))
                }
                Divider()
                SettingsRow(title: L("흑백", "Monochrome")) {
                    Spacer()
                    Toggle(L("흑백", "Monochrome"), isOn: Binding(get: { !model.menuBarColored }, set: { model.menuBarColored = !$0 }))
                        .labelsHidden().toggleStyle(.switch)
                        .help(L("끄면 계정 종류별 컬러로 표시해요.", "Turn off to use provider colors."))
                }
                Divider()
                SettingsRow(title: L("애니메이션", "Animate")) {
                    Spacer()
                    Toggle(L("애니메이션", "Animate"), isOn: $model.menuBarAnimation)
                        .labelsHidden().toggleStyle(.switch)
                        .help(L("눈 깜빡임과 후광. macOS '동작 줄이기'를 켜면 멈춰요.", "Eye blinks and halo. Stops with macOS Reduce Motion."))
                }
            }
            SettingsCard(title: L("사이드바", "Sidebar")) {
                let title = L("프로젝트 채팅 수", "Project chat count")
                SettingsRow(title: title) {
                    Text("\(folds.projectPage)").monospacedDigit()
                    Spacer()
                    Stepper(title, value: $folds.projectPage, in: SidebarFold.projectPageRange).labelsHidden()
                        .help(L("프로젝트마다 처음 표시할 일반 채팅 수예요. iPhone 원격 화면에도 적용돼요.",
                                "Number of regular chats initially shown in each project. Also applies to iPhone remote access."))
                }
            }
            AIColorsSettingsCard()
            SettingsCard(title: L("사용량 메뉴", "Usage menu")) {
                SettingsRow(title: L("모양", "Style")) {
                    SettingsMenu(options: menuOptions, selection: $model.usageMenuStyle)
                    Button { model.onPreviewUsageMenu?() } label: {
                        Image(systemName: "eye").frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07)))
                    }.buttonStyle(.plainHit)
                        .help(L("사용량 창 미리 보기", "Preview usage panel"))
                        .accessibilityLabel(L("사용량 창 미리 보기", "Preview usage panel"))
                }
            }
        }
    }
}

// Each AI's color (names in the chat and the menu, the sidebar's answering ring): one line per AI with its color
// and "Change…", which opens the color window (AIColorWindow, also on a right-click of the AI's name).
private struct AIColorsSettingsCard: View {
    @AppStorage(AIColors.revisionKey, store: .app) private var revision = 0   // redraw when a color changes in the color window

    var body: some View {
        SettingsCard(title: L("AI 색", "AI colors"),
                     help: L("채팅 이름, 사용량 메뉴, 사이드바의 '답하는 중' 표시에 쓰여요. AI 이름을 우클릭해도 바꿀 수 있어요.\n사용량 메뉴의 막대·충전 시계 보기에서는 AI 제목에 마우스를 올려 색을 바꿀 수 있어요.",
                             "Used for names in the chat, the usage menu and the sidebar's answering mark. You can also right-click an AI's name.\nIn the usage menu’s bar and reset ring views, hover over an AI heading to change its color.")) {
            ForEach(Account.Provider.allCases, id: \.self) { provider in
                if provider != Account.Provider.allCases.first { Divider() }
                HStack(spacing: 8) {
                    Circle().fill(Color(nsColor: AIColors.color(provider))).frame(width: 10, height: 10)
                    Text(provider.title)
                    Spacer()
                    Button(L("변경…", "Change…")) { AIColorWindow.show(provider) }
                        .help(AIColorWindow.menuTitle(provider))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(minHeight: 32)
            }
        }
        .id(revision)
    }
}

private struct MaintenanceSettings: View {
    @ObservedObject var updater: Updater

    // "0.3.0 Beta (3a3588d)": the app version and the source revision it was built from.
    // The build number and the full revision show on hover.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "–"
        let revision = (info["AISourceRevision"] as? String).map { " (" + $0.prefix(7) + ")" } ?? ""
        let beta = UpdateChannel.built == "main" ? " Beta" : ""   // built from main, not stable
        return "\(short)\(beta)\(revision)"
    }
    static var versionDetail: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let build = info["CFBundleVersion"] as? String ?? "–"
        return L("빌드 ", "Build ") + build + ((info["AISourceRevision"] as? String).map { " · " + $0 } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
        SettingsCard(title: L("업데이트", "Updates")) {
            SettingsRow(title: L("자동 확인", "Check automatically")) {
                Spacer()
                Toggle(L("새 버전 자동 확인", "Check for updates automatically"), isOn: $updater.enabled)
                    .labelsHidden().toggleStyle(.switch)
                    .help(L("켜면 시작 후, 그리고 3시간마다 확인만 해요. 설치는 버튼을 눌러야 해요.",
                            "Checks at launch and every 3 hours. Installing always needs the button."))
            }
            Divider()
            SettingsRow(title: L("채널", "Channel")) {
                SettingsMenu(options: [(L("안정", "Stable"), "stable"), (L("베타(main, 테스트용)", "Beta (main, for testing)"), "main")],
                             selection: Binding(get: { updater.channel }, set: { updater.setChannel($0) }))
                    .disabled(updater.checking || updater.installing)
                    .help(L("안정 채널은 테스트를 거쳐 배포된 버전만 받아요. 베타는 새 변경이 먼저 올라오는 main을 따라가서 깨져 있을 수도 있어요. 안정으로 돌아가면 stable이 지금 쓰는 버전을 따라잡을 때 업데이트돼요.",
                            "Stable gets versions that were published after testing. Beta follows main, where new changes arrive first; it may be broken. Going back to Stable updates once stable catches up with the version you run."))
            }
            Divider()
            // Check Now until a new version is found, then the blue Update Now in the same place.
            // While it installs, the step bar takes the card's full width (five named steps do not fit
            // the value column), with Update Now again under a bar that stopped.
            if let progress = updater.progress {
                VStack(alignment: .leading, spacing: 6) {
                    UpdateProgressBar(progress: progress)
                    if progress.failed, updater.available != nil {
                        SettingsAction(title: L("지금 업데이트", "Update Now"), prominent: true) { updater.install() }
                            .disabled(updater.checking || updater.installing)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            } else {
                SettingsRow(title: L("새 버전", "New version")) {
                    if updater.available != nil {
                        SettingsAction(title: L("지금 업데이트", "Update Now"), prominent: true) { updater.install() }
                            .disabled(updater.checking || updater.installing)
                    } else {
                        SettingsAction(title: L("지금 확인", "Check Now")) { updater.check() }
                            .disabled(updater.checking || updater.installing)
                    }
                }
            }
            Text((updater.channel == "main" ? L("베타: 아직 테스트되지 않은 변경이 올 수 있어요.", "Beta: changes may not be tested yet.") + "\n" : "")
                 + (updater.status.isEmpty ? L("새 버전은 확인만 하고, 설치는 버튼을 눌러야 해요.", "Checks only; installing needs the button.") : updater.status))
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.bottom, 7)
                .help(updater.status + "\n" + L("시험과 빌드가 통과해야 교체해요. 채팅·게임 중에는 기다려요.", "Installs after tests and build pass. Waits for chats and games."))
        }
        PermissionsCard(permissions: Permissions.shared)
        SettingsCard(title: L("폴더", "Folders")) {
            SettingsRow(title: L("열기", "Open")) {
                SettingsAction(title: L("앱 데이터", "App data")) { DataFolders.open(DataFolders.appData) }
                    .help(L("계정 목록, 대화와 첨부 사본", "Account list, chats and attachment copies"))
                SettingsAction(title: L("계정", "Accounts")) { DataFolders.open(DataFolders.accounts) }
                    .help(L("로그인 정보가 있어요. 공유하지 마세요.", "Contains sign-in data. Do not share."))
                SettingsAction(title: L("앱", "App")) { DataFolders.reveal(Bundle.main.bundleURL) }
                    .help(Bundle.main.bundlePath)
            }
        }
        SettingsCard(title: L("정보", "About")) {
            SettingsRow(title: L("버전", "Version")) {
                Text(Self.version).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    .help(Self.versionDetail)
                Spacer()
            }
            Divider()
            SettingsRow(title: L("라이선스", "Licenses")) {
                SettingsAction(title: L("보기", "Show")) {
                    if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") { NSWorkspace.shared.open(url) }
                }
                .disabled(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") == nil)
            }
        }
        }
    }
}

// Five segments for fetch, test, build, prepare and restart: done ones full, the current one filling
// by last time's duration (pulsing when there is none), yellow while waiting, red where it stopped.
// Below: the step, time elapsed and left, and the last line of output, so a stalled step shows.
// Also drawn in the usage panel's update card (UsagePanel.swift).
struct UpdateProgressBar: View {
    let progress: UpdateProgress

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 3) {
                    ForEach(0 ..< UpdateProgress.count, id: \.self) { step in
                        VStack(alignment: .leading, spacing: 3) {
                            segment(step, now)
                            Text(UpdateProgress.names[step] + (step < progress.stage ? " ✓" : ""))
                                .font(.system(size: 10, weight: step == progress.stage ? .semibold : .regular))
                                .foregroundStyle(step == progress.stage ? Color.primary : Color.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Text(progress.summary(at: now))
                    .font(.system(size: 11)).foregroundStyle(tint == .accentColor ? Color.primary : tint)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let output = output(now) {
                    Text(output).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)   // a long line must not squeeze the steps
                        .help(progress.line)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var tint: Color { progress.failed ? .red : progress.waiting ? .yellow : .accentColor }

    private func segment(_ step: Int, _ now: Date) -> some View {
        let current = step == progress.stage
        let fill: Double = step < progress.stage ? 1
            : current ? (progress.failed || progress.waiting ? 1 : progress.fraction(at: now) ?? 0.5) : 0
        // Without last time's duration the current segment pulses instead of pretending to know.
        let pulse = current && !progress.failed && !progress.waiting && progress.fraction(at: now) == nil
            && Int(now.timeIntervalSince1970) % 2 == 1
        return GeometryReader { box in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(current ? tint : Color.accentColor)
                    .frame(width: box.size.width * fill)
                    .opacity(pulse ? 0.45 : 1)
                    .animation(.easeInOut(duration: 0.9), value: pulse)
            }
        }
        .frame(height: 4)
    }

    private func output(_ now: Date) -> String? {
        let quiet = progress.quiet(at: now).map { L("\(UpdateProgress.duration($0))째 새 출력 없음", "no output for \(UpdateProgress.duration($0))") }
        guard !progress.line.isEmpty || quiet != nil else { return nil }
        return "› " + [progress.line, quiet].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Every macOS permission the app uses, in one place (the same card as AI Face's). The rows in Settings by AI stay;
/// the app never turns a permission off itself, so Settings… opens the System Settings page where it is switched.
private struct PermissionsCard: View {
    @ObservedObject var permissions: Permissions

    var body: some View {
        SettingsCard(title: L("권한", "Permissions"),
                     help: L("각 권한은 ‘설정…’으로 시스템 설정에서 켜고 꺼요. 앱이 스스로 끄지는 않아요. 화면 기록은 바꾼 뒤 AI Illuminati를 다시 열어야 해요.",
                             "Use Settings… to turn each permission on or off in System Settings. The app never turns one off itself. Reopen AI Illuminati after changing Screen recording.")) {
            ForEach(Array(Permission.allCases.enumerated()), id: \.offset) { index, permission in
                if index > 0 { Divider() }
                row(permission)
            }
            Divider()
            SettingsRow(title: L("모든 권한", "All permissions")) {
                SettingsAction(title: L("개인정보 보호 및 보안 열기", "Open Privacy & Security")) { permissions.open(Permissions.everything) }
            }
        }
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.refresh() }
    }

    private func row(_ permission: Permission) -> some View {
        let state = permissions.state(permission)
        let title = permission.asks(state) ? L("허용…", "Allow…") : L("설정…", "Settings…")
        return SettingsRow(title: permission.title, info: permission.info) {
            Text(state.title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(state == .allowed ? Color.green : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(state.title)
            SettingsAction(title: title) { permissions.act(permission) }
                .frame(width: 84)
                .help(permission.place())
                .accessibilityLabel(permission.title + " · " + title)
        }
    }
}

// Where the app keeps things, opened in Finder from Settings.
enum DataFolders {
    static var appData: String { AccountStore.supportDir }
    static var accounts: String { AccountStore.home + "/.ai-illuminati" }

    static func open(_ path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
    }

    // Selects the item in Finder (the app itself, so it is not launched again).
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}

struct AccountsSettingsTab: View {
    @ObservedObject var model: AppModel
    // The one name being edited; names are plain text otherwise, so no stray caret shows.
    @StateObject private var naming = NameEditing()

    var body: some View {
        SettingsPage { manage }
    }

    @ViewBuilder private var manage: some View {
            HStack {
                Text(L("계정", "Accounts")).font(.system(size: 12, weight: .semibold))
                Text("\(model.accounts.count)").foregroundStyle(.secondary)
                Spacer()
                // Token statistics live in their own window: this page manages accounts.
                // Icons, not words: two labelled buttons pushed the title onto two lines in a narrow window.
                Button { AISettingsWindow.shared.show(model: model) } label: {
                    Image(systemName: "tablecells").frame(width: 22, height: 18)
                }.fixedSize()
                    .help(L("AI별 설정: 모든 AI의 채팅 설정을 표 하나에서", "Settings by AI: every AI's chat settings in one table"))
                    .accessibilityLabel(L("AI별 설정", "Settings by AI"))
                Button { TokenStatsWindow.shared.show(model: model) } label: {
                    Image(systemName: "chart.bar").frame(width: 22, height: 18)
                }.fixedSize()
                    .help(L("사용량 보기: 모든 계정·기기의 토큰 사용량 (CLI 로그 기준)", "Show Usage: token usage of every account and Mac (from the CLI logs)"))
                    .accessibilityLabel(L("사용량 보기", "Show Usage"))
                Menu {
                    Button(L("Claude 계정 추가", "Add Claude")) { model.add(.claude) }
                    Button(L("ChatGPT 계정 추가", "Add ChatGPT")) { model.add(.codex) }
                    Button(L("Gemini 추가", "Add Gemini")) { model.add(.gemini) }.disabled(model.hasGemini)
                    Divider()
                    Button(L("로컬 모델 (내 Mac)…", "Local Models (this Mac)…")) { LocalModelsWindow.shared.show(model: model) }
                } label: {
                    Image(systemName: "plus").frame(width: 22, height: 18)
                }.menuIndicator(.hidden).fixedSize()
                    .help(L("계정 추가", "Add account"))
                    .accessibilityLabel(L("계정 추가", "Add account"))
            }
            VStack(spacing: 0) {
                if model.accounts.isEmpty {
                    Text(L("계정을 추가하면 사용량이 여기에 표시돼요.", "Add an account to see its usage here."))
                        .foregroundStyle(.secondary).padding(16)
                }
                ForEach(model.accounts, id: \.id) { account in
                    if account.id != model.accounts.first?.id { Divider() }
                    AccountRow(model: model, account: account, naming: naming)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onDrag {
                            model.draggingAccount = account.id
                            return NSItemProvider(object: account.id as NSString)
                        }
                        .onDrop(of: [UTType.text], delegate: AccountDropDelegate(model: model, target: account.id))
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.07)))
            .onDisappear { model.draggingAccount = nil }
            Text(L("이름을 눌러 수정 · 끌어서 순서 변경 · ⋯에서 로그인, 폴더 · 모델·엔터프라이즈·자동으로 부르기는 표 아이콘(AI별 설정)에서", "Edit names directly · Drag to reorder · ⋯ for sign-in and folders · Model, Enterprise and auto picks in the table icon (Settings by AI)"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Text(L("계정을 추가하면 브라우저 로그인을 위해 터미널이 열려요. 같은 ChatGPT 계정을 중복 추가하지 마세요.",
                   "Adding opens Terminal for browser sign-in. Add each ChatGPT account only once."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            AssistantSummaryCard(model: model)
            LocalModelsSettings(model: model, store: .shared, mlx: .shared)
    }
}

// Models on this Mac: every installed model in one list (any engine), the MLX card (MLX itself and the link to the
// other Mac) and where the files live. The models window picks, downloads and deletes them. Shown once a local model
// is in the list or MLX is installed.
private struct LocalModelsSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: LocalModelStore
    @ObservedObject var mlx: MLXStore
    @ObservedObject private var watch = LocalWatch.shared

    private var mlxInstalled: Bool { mlx.status?.here.venvs.isEmpty == false }
    private var rows: [LocalInstalledRow] {
        LocalInstalledRow.rows(ollama: store.installed ?? store.onDisk, mlx: mlx.installed, peer: mlx.status?.link.remote?.models, entries: model.localEntries,
                               loaded: watch.loaded, running: mlx.status?.here.running?.model, images: mlx.images)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.hasLocal || mlxInstalled {
                SettingsCard(title: L("로컬 모델 (내 Mac)", "Local Models (this Mac)")) { installed }
                SettingsCard(title: L("MLX · 두 대", "MLX · two Macs"),
                             help: L("MLX로 한 대, 또는 Thunderbolt 케이블로 두 대에 나눠 모델을 돌려요. 두 Mac에서 [연결]을 한 번 누르면 짝을 맺어요.",
                                     "MLX runs a model on one Mac, or shared by two over a Thunderbolt cable. Press Connect once on both Macs to pair them.")) {
                    MLXLinkPanel(store: mlx)
                }
                SettingsCard(title: L("저장 위치", "Storage"), help: L("Ollama와 MLX 모델 파일이 있는 곳. 외장 SSD로 옮길 수 있어요.", "Where the Ollama and MLX model files are. They can move to an external SSD.")) {
                    LocalStorageCard(store: store)
                }
            }
        }
        // The installed list and the link card stay fresh while this tab is open (MLXStore stops when it is not).
        .onAppear {
            store.refresh()
            if model.hasLocal || mlxInstalled { mlx.start() } else if mlx.status == nil { mlx.refresh(deep: false) }
        }
        .onChange(of: mlxInstalled) { if $0 { mlx.start() } }
    }

    @ViewBuilder private var installed: some View {
        let list = rows
        let total = list.compactMap(\.gb).reduce(0, +)
        HStack(spacing: 6) {
            Text(L("설치된 모델", "Installed models")).font(.system(size: 12, weight: .medium))
            Text(list.isEmpty ? "" : L("\(list.count)개", "\(list.count)") + (total > 0 ? String(format: " · %.1fGB", total) : "")).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
        if LocalModel.binary != nil && store.checked && store.installed == nil {
            HStack(spacing: 6) {
                Text(store.onDisk?.isEmpty == false ? L("Ollama 꺼짐 · 모델과 크기는 디스크에서 읽었어요", "Ollama off · its models and sizes read from disk")
                     : L("Ollama 꺼짐 · 설치된 Ollama 모델을 읽지 못해요", "Ollama off · its models cannot be read")).font(.system(size: 11)).foregroundStyle(.orange)
                Spacer()
                if store.starting { ProgressView().controlSize(.small) }
                Button(L("켜기", "Start")) { store.start() }.disabled(store.starting)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
        }
        if list.isEmpty && store.checked {
            Text(L("아직 받은 모델이 없어요.", "No models downloaded yet.")).font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
        }
        ForEach(list) { row in
            Button { LocalModelsWindow.shared.show(model: model, tab: row.tab) } label: {
                HStack(spacing: 6) {
                    Circle().fill(row.loaded ? Color.green : Color.clear).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title).font(.system(size: 12)).lineLimit(1)
                        if let note = row.note { Text(note).font(.system(size: 10)).foregroundStyle(row.warn ? Color.orange : Color.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    LocalTag(text: row.engine)
                    Text(row.gb.map { String(format: "%.1fGB", $0) } ?? "").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .help(L("눌러서 모델 창의 이 엔진 탭 열기", "Opens this engine's tab of the models window"))
        }
        Divider().padding(.top, 4)
        HStack(spacing: 6) {
            if list.contains(where: \.loaded) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text(L("메모리에 올라감", "In memory")).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("모델 관리…", "Manage Models…")) { LocalModelsWindow.shared.show(model: model) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

// Which model a cloud account answers with, picked in its row: Auto (the CLI's default, as before) or a model.
struct CloudModelMenu: View {
    let account: Account
    private final class PickerState: ObservableObject {
        @Published var picked: String?
    }
    @StateObject private var state = PickerState()

    var body: some View {
        CloudModelPicker(account: account, picked: state.picked, autoTitle: L("자동", "Auto"), choose: choose,
                         other: { if let typed = ask(account) { choose(typed) } }) { title in
            HStack(spacing: 4) {
                Text(title.count > 18 ? String(title.prefix(17)) + "…" : title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 22)
        }
        .fixedSize().controlSize(.small)
        .help(L("이 계정이 답할 모델. 자동은 CLI의 기본 모델을 사용해요.", "The model this account answers with. Auto uses the CLI default."))
        .onAppear { state.picked = CloudModels.model(account) }
    }

    private func choose(_ name: String?) {
        CloudModels.set(name, for: account)
        state.picked = CloudModels.model(account)
    }

    private func ask(_ account: Account) -> String? {
        let alert = NSAlert()
        alert.messageText = L("\(account.name) 모델 이름", "Model name for \(account.name)")
        alert.informativeText = L("CLI에 그대로 넘길 모델 이름이에요(예: opus, gpt-6.1-sol). 비우면 자동이에요.",
                                  "Passed to the CLI as is (e.g. opus, gpt-6.1-sol). Empty: Auto.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = state.picked ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: L("저장", "Save"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty && !CloudModels.valid(typed) {
            let bad = NSAlert()
            bad.messageText = L("쓸 수 없는 이름이에요", "Not a model name")
            bad.informativeText = L("영문·숫자로 시작하고 영문·숫자·. _ - : / [ ]만 써 주세요.", "Start with a letter or digit; use only letters, digits and . _ - : / [ ].")
            bad.runModal()
            return nil
        }
        return typed
    }
}

private struct AccountDropDelegate: DropDelegate {
    let model: AppModel
    let target: String

    func validateDrop(info: DropInfo) -> Bool { model.draggingAccount != nil }

    func dropEntered(info: DropInfo) {
        guard let id = model.draggingAccount else { return }
        withAnimation(.easeInOut(duration: 0.15)) { model.move(id, to: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        model.draggingAccount = nil
        return true
    }
}

struct ChatSettingsTab: View {
    @ObservedObject var model: AppModel
    let discussion: Discussion

    private var isDefault: Bool { model.chatRules == AppModel.defaultChatRules }
    // The first two non-empty lines, so the tab shows what is set without a cramped editor.
    private var preview: String {
        let lines = model.chatRules.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.isEmpty ? L("규칙 없음", "No rules") : lines.prefix(2).joined(separator: "\n")
    }

    var body: some View {
        SettingsPage {
            ManageChatsCard(discussion: discussion, access: .shared)
            SettingsCard(title: L("AI별 설정", "Settings by AI"),
                         help: L("AI와 관련된 설정은 모두 이 창에 있어요: AI마다 정하는 표(모델, 생각 깊이, 자동으로 부르기, 엔터프라이즈, 그림 담당, 메뉴바)와 모든 AI 공통 설정(메시지 판정, AI끼리 협업, 의견 자동 정리).",
                                 "Every AI setting lives in this window: the per-AI table (model, thinking, picked automatically, Enterprise, picture maker, menu bar) and the settings for all AIs (message sorting, AIs working together, sum up views).")) {
                SettingsRow(title: L("\(model.accounts.count)개 AI", "\(model.accounts.count) AIs")) {
                    SettingsAction(title: L("열기…", "Open…")) { AISettingsWindow.shared.show(model: model) }
                }
            }
            SettingsCard(title: L("채팅 규칙", "Chat rules"),
                         help: L("모든 AI 요청에 적용할 말투와 응답 규칙이에요. 답변 길이는 채팅창에서 선택해요.",
                                 "Style and instructions for every AI request. Choose response length in the chat window.")) {
                SettingsRow(title: isDefault ? L("기본값", "Default") : L("직접 고침", "Custom")) {
                    SettingsAction(title: L("편집…", "Edit…")) { ChatRulesWindow.shared.show(model: model) }
                }
                Divider()
                Text(preview)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
            }
            MemorySettingsCard(discussion: discussion)
            SettingsCard(title: L("main 자동으로 받기", "Pull main by itself"),
                         help: L("연결된 Git 프로젝트마다 앱을 켤 때, Mac이 잠에서 깰 때, 그리고 10분마다 origin/main의 새 커밋을 받아요. main이 체크아웃되어 있고, 커밋하지 않은 변경과 올리지 않은 커밋이 없을 때만 받아요(fast-forward). AI가 그 프로젝트에서 작업 중이면 다음에 받아요.",
                                 "For each linked Git project, pulls new commits of origin/main when the app starts, when the Mac wakes and every 10 minutes. Only when main is checked out with no uncommitted changes and nothing unpushed (fast-forward). If an AI is working in the project, it waits for the next round.")) {
                SettingsRow(title: L("자동으로 받기", "Pull by itself")) {
                    Spacer()
                    Toggle(L("main 자동으로 받기", "Pull main by itself"), isOn: $model.autoPullMain).labelsHidden().toggleStyle(.switch)
                }
            }
            StorageSettingsCard()
            ApprovalAlertSettingsView()
            DeviceSyncSettingsView()
        }
    }
}

// What the sidebar's Manage chats menu held: the iPhone page (PhoneAccess.swift) and deleting every chat (it asks
// first, Discussion.deleteAll). The sidebar's bottom button opens Settings instead.
private struct ManageChatsCard: View {
    @ObservedObject var discussion: Discussion
    @ObservedObject var access: PhoneAccess

    var body: some View {
        let online = access.status.phones.contains(where: \.online)
        SettingsCard(title: L("대화 관리", "Manage chats"),
                     help: L("iPhone에서 이 Mac의 채팅을 쓰는 페이지를 켜고, 모든 대화를 한 번에 지워요. 지우기 전에 한 번 더 물어요.",
                             "Turn on the page that uses this Mac's chats from an iPhone, and delete every chat at once (it asks first).")) {
            SettingsRow(title: online ? L("iPhone 연결됨", "iPhone connected") : L("iPhone 연결", "Connect iPhone")) {
                SettingsAction(title: L("열기…", "Open…")) { PhoneAccessWindow.shared.show() }
            }
            Divider()
            SettingsRow(title: L("대화 전부 지우기", "Delete all chats")) {
                if discussion.stoppingJobsForDeletion {
                    ProgressView(L("작업을 멈추는 중…", "Stopping jobs…")).controlSize(.small)
                } else {
                    SettingsAction(title: L("지우기…", "Delete…")) { discussion.deleteAll() }
                        .disabled(!discussion.canDeleteAll)
                }
            }
        }
        .onAppear { access.refresh() }
    }
}

// Under the message-sorting menu: whether the chosen model can sort now, with the one step that fixes it.
// Picking a model that is not downloaded asks to download it right away.
struct SortModelStatus: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: LocalModelStore

    private var state: RouteSorter.State { Self.state(model.routeSorter, store) }
    static func state(_ sorter: RouteSorter, _ store: LocalModelStore) -> RouteSorter.State {
        let name = sorter.variant.map { LocalModel.normalized($0.model) } ?? ""
        return sorter.state(checked: store.checked, hasBinary: LocalModel.binary != nil, enabled: LocalModel.enabled,
                            installed: store.installed?.map(\.name), version: store.version,
                            pull: store.pulls[name].map { ($0.status, $0.fraction) }, failure: store.failures[name])
    }

    // Just picked from the menu: look again, then offer the download when that is the step missing.
    static func offer(_ sorter: RouteSorter, model: AppModel) {
        guard sorter != .off else { return }
        LocalModelStore.shared.refresh {
            guard model.routeSorter == sorter else { return }
            switch state(sorter, .shared) {
            case .missing, .failed, .noOllama: model.addSortModel(sorter)
            default: break
            }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            switch state {
            case .off, .checking:
                line(L("확인하는 중…", "Checking…"))
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                line(L("준비됨", "Ready"))
            case .missing:
                line(L("아직 받지 않았어요 · 약 \(String(format: "%.1f", model.routeSorter.downloadGB))GB · 지금은 참여한 AI가 판정해요",
                       "Not downloaded · about \(String(format: "%.1f", model.routeSorter.downloadGB)) GB · a member AI judges for now"))
                action(L("받기", "Download")) { model.addSortModel(model.routeSorter) }
            case .downloading(let status, let fraction):
                if let fraction { ProgressView(value: fraction).frame(width: 80) } else { ProgressView().controlSize(.small) }
                line(status)
                action(L("취소", "Cancel")) { if let v = model.routeSorter.variant { store.cancel(v.model) } }
            case .failed(let why):
                line(L("받지 못했어요 · \(why)", "Download failed · \(why)"), warn: true)
                action(L("다시 시도", "Try Again")) { if let v = model.routeSorter.variant { store.pull(v.model) } }
            case .noOllama:
                line(L("Ollama(무료)가 필요해요", "Needs Ollama (free)"), warn: true)
                action(L("설치…", "Install…")) { model.addSortModel(model.routeSorter) }
            case .ollamaOff:
                line(store.startFailure ?? L("Ollama가 꺼져 있어요", "Ollama is off"), warn: true)
                if store.starting { ProgressView().controlSize(.small) }
                action(L("켜기", "Turn On")) { store.start() }.disabled(store.starting)
            case .outdated(let version):
                line(L("Ollama \(version)이라 쓸 수 없어요 · \(model.routeSorter.minimumOllama ?? "") 이상으로 업데이트해 주세요",
                       "Ollama \(version) cannot run it · update to \(model.routeSorter.minimumOllama ?? "") or later"), warn: true)
            case .localOff:
                line(L("받아 뒀지만 Illuminati가 꺼져 있어요 · 설정 → 채팅 → AI별 설정의 모델 칸에서 켜요",
                       "Downloaded, but Illuminati is off · turn it on in the Model column of Settings → Chat → Settings by AI"), warn: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .onAppear { store.refresh() }
        // Back from Terminal (Ollama installed, model pulled) or from turning Ollama on elsewhere.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.refresh() }
    }

    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        SettingsAction(title: title, action: run).frame(width: 84)
    }

    private func line(_ text: String, warn: Bool = false) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(warn ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// In the Chat tab: long-term memory (Memory.swift). Only the switch until it is on; then whether the AI saves
// on its own, and the saved profile and facts in their own window.
// AI-to-AI collaboration: off / show and go / on its own, and what the log counted in the last 30 days.
// The settings that apply to every AI alike, shown under the table in Settings by AI (AISettingsGrid.swift).
struct AICommonSettings: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard(title: L("메시지 판정", "Message sorting"),
                         help: L("프로젝트 채팅에서 메시지마다 한 명이 답할지, 모두 답할지, 작업할지 정해요. 고른 모델을 받아 두지 않았거나 로컬 모델을 껐으면 참여한 AI가 판정해요.",
                                 "Decides for each project-chat message: one answer, everyone, or work. Model not downloaded or local models off: a member AI judges.")) {
                SettingsRow(title: L("내 Mac 모델", "Model on this Mac")) {
                    SettingsMenu(options: RouteSorter.allCases.map { ($0.title, $0) }, selection: $model.routeSorter)
                }
                .help(model.routeSorter.summary)
                .onChange(of: model.routeSorter) { SortModelStatus.offer($0, model: model) }
                if model.routeSorter != .off {
                    Divider()
                    SortModelStatus(model: model, store: .shared)
                }
            }
            CollabSettingsCard(model: model)
            AutoApprovalCard()
            SandboxDomainsCard()
            SettingsCard(title: L("의견 자동 정리", "Sum up views"),
                         help: L("여러 AI가 의견을 내면, 답한 AI 중 사용량이 가장 많이 남은 AI가 결론·합의·갈린 점·결정할 것으로 정리해요. 개별 답변은 그 아래에 접혀요. 정리하지 못하면 개별 답변만 보여요.",
                                 "When several AIs give views, the one with the most usage left sums them up: conclusion, agreements, disagreements, what to decide. The answers fold under it. If it cannot, the answers show as before.")) {
                SettingsRow(title: L("자동 정리", "Sum up")) {
                    Spacer()
                    Toggle(L("의견 자동 정리", "Sum up views"), isOn: $model.opinionDigest).labelsHidden().toggleStyle(.switch)
                }
            }
        }
        .font(.system(size: 12))
        .controlSize(.small)
    }
}

// The approval timer (AutoApproval, AIProjects): for the chosen time a card the app may settle (a command outside the
// sandbox, a registered project command, a question the AI marked undoable) waits 5 minutes for the user, then the app allows it.
private struct AutoApprovalCard: View {
    @AppStorage(AutoApproval.untilKey, store: .app) private var until: Double = 0
    @AppStorage(AutoApproval.choiceKey, store: .app) private var choice: Double = 0
    @ObservedObject private var center = ProjectCenter.shared

    // The command of a run_outside_sandbox card, else the card's first line (an AI's question).
    private static func line(_ detail: String) -> String {
        let lines = detail.split(separator: "\n").map(String.init)
        return lines.first { $0.hasPrefix("$ ") } ?? lines.first ?? ""
    }

    var body: some View {
        SettingsCard(title: L("자동 승인", "Auto-approve"),
                     help: L("켜 둔 시간 동안 AI가 승인 카드를 띄우면 5분 동안 내 답을 기다리고, 답이 없으면 앱이 대신 허용해요. 샌드박스 밖 명령, 오래 걸리는 작업, 등록된 프로젝트 명령, AI가 되돌릴 수 있다고 한 질문, Claude 샌드박스 명령과 네트워크 접속 카드만 해당해요. stable 배포, 메일·외부 MCP, 맥 조작, Mendeley, sudo·Keychain·git push 같은 명령, AI 폴더 밖 파일(읽기 포함), Codex가 샌드박스 밖에서 돌리려는 명령은 항상 내가 직접 정해요.",
                             "While on, an approval card waits 5 minutes for you, then the app allows it. Only commands outside the sandbox, long jobs, registered project commands, questions the AI marked undoable, and Claude's sandbox command and network access cards. Stable, mail and outside MCP tools, Mac control, Mendeley, commands like sudo, Keychain or git push, files outside the AI's folders (reads too) and commands Codex wants to run outside its sandbox always wait for you.")) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let remaining = until - context.date.timeIntervalSince1970
                SettingsRow(title: remaining > 0 ? L("켜짐 · \(AutoApproval.left(remaining)) 남음", "On · \(AutoApproval.left(remaining)) left") : L("자동 승인", "Auto-approve")) {
                    SettingsMenu(options: [(L("끔", "Off"), 0.0)] + AutoApproval.choices.map { (AutoApproval.hours($0), $0) }, selection: Binding(
                        get: { remaining > 0 ? choice : 0 },
                        set: { seconds in
                            if seconds > 0 { AutoApproval.start(seconds) } else { AutoApproval.stop() }
                        }))
                }
            }
            if !center.autoApproved.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("최근 자동 승인", "Recently auto-approved")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    ForEach(center.autoApproved.prefix(5)) { request in
                        Text(request.created.formatted(date: .omitted, time: .shortened) + " · " + request.title + " · " + Self.line(request.detail))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
            }
        }
    }
}

// Hosts Claude's sandbox reaches without a "Network access" card (SandboxDomains, AIWorkspace): the fixed defaults
// shown, the user's own added or removed here. Codex keeps its network off (5/6).
// (An ObservableObject, not @State: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
private final class DomainsDraft: ObservableObject {
    @Published var domains = SandboxDomains.user
    @Published var text = ""
    @Published var invalid = false

    func add() {
        guard let domain = SandboxDomains.domain(text) else { invalid = !text.trimmingCharacters(in: .whitespaces).isEmpty; return }
        if !domains.contains(domain) && !SandboxDomains.defaults.contains(domain) { domains.append(domain); SandboxDomains.user = domains }
        text = ""; invalid = false
    }
    func remove(_ domain: String) { domains.removeAll { $0 == domain }; SandboxDomains.user = domains }
}

private struct SandboxDomainsCard: View {
    @StateObject private var draft = DomainsDraft()

    var body: some View {
        SettingsCard(title: L("허용 도메인", "Allowed domains"),
                     help: L("Claude 샌드박스 안 명령(pip, brew, npm, git clone 등)이 카드 없이 접속하는 주소예요. 목록 밖 주소는 '네트워크 접속' 카드로 물어요. *.example.com은 그 아래 주소 전부예요. ChatGPT(Codex)는 관리 네트워크 proxy가 있는 계정(학교)에서, 지켜보는 답에만 같은 목록을 써요. Web을 끈 AI는 기억한 주소를 쓰지 않고 매번 물어요.",
                             "Hosts that commands in Claude's sandbox (pip, brew, npm, git clone…) reach without a card. Others still ask with a Network access card. *.example.com covers every host under it. ChatGPT (Codex) uses the same list only with a managed network proxy (school accounts), in answers you watch. An AI with Web off uses no remembered host and asks each time.")) {
            SettingsRow(title: L("기본", "Built in")) {
                Text(SandboxDomains.defaults.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(draft.domains, id: \.self) { domain in
                Divider()
                SettingsRow(title: "") {
                    Text(domain).textSelection(.enabled)
                    Spacer()
                    Button { draft.remove(domain) } label: {
                        Image(systemName: "xmark").frame(width: 22, height: 22)
                    }.buttonStyle(.plainHit)
                        .help(L("빼기", "Remove")).accessibilityLabel(L("\(domain) 빼기", "Remove \(domain)"))
                }
            }
            Divider()
            SettingsRow(title: L("추가", "Add")) {
                TextField("example.com", text: $draft.text).textFieldStyle(.roundedBorder).onSubmit(draft.add)
                    .onChange(of: draft.text) { _ in draft.invalid = false }
                SettingsAction(title: L("추가", "Add"), action: draft.add).frame(width: 64)
            }
            if draft.invalid {
                Text(L("주소 모양이 아니에요. 예: pypi.org, *.example.com", "Not a host name. For example pypi.org, *.example.com"))
                    .font(.system(size: 11)).foregroundStyle(Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 6)
            }
        }
    }
}

private struct CollabSettingsCard: View {
    @ObservedObject var model: AppModel
    @AppStorage(DelegateLink.enabledKey, store: .app) private var subRooms = false
    @AppStorage(TaskLink.splitEnabledKey, store: .app) private var todoSplit = false   // off by default (docs/TODO_SPLIT_PLAN.md 9)

    var body: some View {
        SettingsCard(title: L("AI끼리 협업", "AIs working together"),
                     help: L("답하는 AI가 필요할 때 다른 AI에게 묻고(ask_ai), 검토를 받고, 회의를 열어요. 불려 온 AI는 읽기만 하고 다시 부르지 않아요. 기록에는 누가 누구에게 왜 불렀는지만 남고 내용은 남지 않아요.",
                             "An answering AI asks other AIs (ask_ai), gets reviews and holds meetings when needed. AIs it calls only read and call nobody. The log keeps who called whom and why, never the text.")) {
            SettingsRow(title: L("AI끼리 협업", "AIs working together")) {
                SettingsMenu(options: CollabMode.allCases.map { ($0.title, $0) }, selection: $model.collaboration)
            }
            .help(model.collaboration.summary)
            Divider()
            SettingsRow(title: L("하위방으로 나누기 (실험)", "Split into sub-rooms (experimental)")) {
                Toggle(L("하위방으로 나누기", "Split into sub-rooms"), isOn: $subRooms).labelsHidden().toggleStyle(.switch)
            }
            .help(L("프로젝트 작업에서 큰 일을 AI가 둘까지 나눠 다른 AI들에게 맡기고, 각자 따로 고친 것을 합쳐서 테스트한 뒤 push해요. 사용량이 그만큼 더 들어요.",
                    "In project work, the AI may split large work into up to two parts for other AIs, each in its own work tree, then merge, test and push. Uses more of your limits."))
            Divider()
            SettingsRow(title: L("큰 TODO를 AI가 나눠서 하기 (실험)", "Let the AI split large TODOs (experimental)")) {
                Toggle(L("큰 TODO를 AI가 나눠서 하기", "Let the AI split large TODOs"), isOn: $todoSplit).labelsHidden().toggleStyle(.switch)
            }
            .help(L("TODO가 크면(1시간 넘게, 또는 \"나눠서\"라고 적으면) AI가 시작하기 전에 30분 안팎 조각으로 나눠 차례로 해요. 조각은 관련 테스트와 커밋만, 마무리에서 전체 테스트와 push를 한 번 해요. 완전 자동이 아니면 나누기 전에 확인 카드가 떠요. 꺼도 이미 나눈 묶음은 끝까지 가요.",
                    "For a large TODO (over an hour, or one that says to split it) the AI first splits it into pieces of about 30 minutes done in order. Pieces run related tests and commit; the finish runs the full tests and pushes once. Outside full auto a card asks first. Switching it off lets splits already made finish."))
            Divider()
            Text(model.collaboration.summary)
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 4)
            Text(L("최근 30일: ", "Last 30 days: ") + CollabLog.line(CollabLog.summary(CollabLog.events(since: Date().addingTimeInterval(-30 * 86400)))))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.bottom, 6)
        }
    }
}

private struct MemorySettingsCard: View {
    let discussion: Discussion   // not observed: the card needs its projects only when skills change or a window comes back
    @ObservedObject var memory = MemoryStore.shared
    @ObservedObject private var skills = SkillStore.shared
    @ObservedObject private var projectSkills = ProjectSkillStore.shared
    @StateObject private var counts = SkillCounts()
    @ObservedObject private var sync = DeviceSync.shared

    private var saved: String {
        let profile = memory.data.profile.isEmpty ? L("프로필 없음", "No profile") : L("프로필 \(memory.data.profile.count)자", "Profile \(memory.data.profile.count) chars")
        return profile + " · " + L("기억 \(memory.data.items.count)개", "\(memory.data.items.count) facts")
    }

    // Where memory lives depends on the sync switch below, so the card's help follows it.
    private var cardHelp: String {
        let kept = sync.settings.syncsKnowledge
            ? L("이 Mac에 저장되고 iCloud Drive로 다른 Mac과 연동돼요. 답할 때 그 AI에게 보내져요.",
                "It is kept on this Mac and synced with your other Macs through iCloud Drive. It is sent to the AI that answers.")
            : L("이 Mac에 저장되고 다른 Mac과 연동하지 않지만 답할 때 그 AI에게 보내져요. 전에 연동을 켰다면 동기화 폴더에 올라간 사본은 지울 때까지 남아요.",
                "It is kept on this Mac, not synced, but sent to the AI that answers. If sync was on before, the copies already in the sync folder stay until you delete them.")
        return L("모든 AI가 같은 기억을 읽어요. ", "Every AI reads the same memory. ") + kept
            + L(" Enterprise 방에서 저장한 기억은 같은 조직의 Enterprise 방에서만 쓰고, 개인 AI·검토 회의·다른 Mac에는 가지 않아요. 비밀번호나 키는 저장하지 않아요. 스킬은 AI가 필요할 때 읽는 작업 순서이고, 꺼진 스킬은 답할 때 보내지 않아요(검토 회의에는 비슷한 스킬로 보일 수 있어요).",
                " Facts saved in an Enterprise chat are used only in that organization's Enterprise chats, never by personal AIs, review meetings or other Macs. Passwords and keys are never saved. Skills are procedures the AIs read when needed; skills turned off are not sent with answers (a review meeting may see them as similar skills).")
    }

    var body: some View {
        SettingsCard(title: L("스킬 & 기억", "Skills & Memory"),
                     help: cardHelp) {
            SettingsRow(title: L("기억 사용", "Use memory")) {
                Spacer()
                Toggle(L("기억 사용", "Use memory"), isOn: Binding(
                    get: { memory.data.enabled }, set: { on in memory.update { $0.enabled = on } }))
                    .labelsHidden().toggleStyle(.switch)
            }
            if memory.data.enabled {
                Divider()
                SettingsRow(title: L("AI 기억 후보 제안", "AI memory proposals")) {
                    Spacer()
                    Toggle(L("AI 기억 후보 제안", "AI memory proposals"), isOn: Binding(
                        get: { memory.data.autoPropose }, set: { on in memory.update { $0.autoPropose = on } }))
                        .labelsHidden().toggleStyle(.switch)
                }
                .help(L("AI가 기억할 만한 내용을 검토 후보로 올려요. 답 아래에서 취소할 수 있어요. \"기억해\"라고 요청하면 바로 저장해요.",
                        "AIs can propose lasting facts for review. You can withdraw a proposal under the answer. An explicit request to remember still saves immediately."))
                Divider()
                SettingsRow(title: L("저장된 내용", "Saved")) {
                    Text(L("\(memory.data.items.count)개", "\(memory.data.items.count)")).monospacedDigit()
                    Spacer()
                    SettingsAction(title: L("열기…", "Open…")) { MemoryWindow.shared.show() }.frame(width: 70)
                }
                .help(saved)
            }
            Divider()
            // No 118 pt title column: the window is 334 pt wide, and the summary would wrap next to the button.
            HStack(spacing: 8) {
                Text(L("스킬 \(counts.total)개 (켜짐 \(counts.on))", "\(counts.total) skills (\(counts.on) on)"))
                    .monospacedDigit().lineLimit(1)
                Spacer()
                SettingsAction(title: L("스킬 관리…", "Manage skills…")) { SkillsWindow.shared.show(discussion: discussion) }.frame(width: 110)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 32)
            .help(L("전역 스킬과 프로젝트별 스킬을 보고 하나씩 또는 모두 켜고 꺼요.", "See global and project skills and turn them on or off, one by one or all at once."))
            Divider()
            SettingsRow(title: L("스킬 & 기억 연동", "Sync skills & memory")) {
                if sync.settings.syncsKnowledge && !sync.folderAvailable {
                    Text(L("iCloud Drive 꺼짐", "iCloud Drive off")).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(1)
                }
                Spacer()
                Toggle(L("스킬 & 기억 연동", "Sync skills & memory"), isOn: Binding(
                    get: { sync.settings.syncsKnowledge }, set: { sync.settings.syncsKnowledge = $0 }))
                    .labelsHidden().toggleStyle(.switch)
            }
            .help(L("켜면 전역 스킬(켜짐·꺼짐 포함)과 기억(프로필·저장된 내용), AI가 제안한 전역 후보와 그 근거가 iCloud Drive의 동기화 폴더에 올라가 다른 Mac과 같이 써요. Enterprise에서 만든 스킬도 올라가요. 스킬을 언제·몇 번 읽었는지 요약도 올라가서, 검토하는 Mac이 다른 Mac에서만 쓰는 스킬을 끄지 않아요. 프로젝트 스킬과 프로젝트 기억은 Mac마다 달라서 올리지 않아요. Advanced Data Protection이 꺼져 있으면 end-to-end 암호화가 아니에요. 끄면 더 올리지 않지만 올라간 파일은 남아요. ‘다른 기기의 대화’가 꺼져 있어도 따로 켤 수 있어요.",
                    "When on, global skills (with their on/off state) and memory (profile and saved facts), and the global candidates AIs proposed with their evidence go to the sync folder in iCloud Drive, shared with your other Macs. Skills made in Enterprise chats go too, and a summary of when and how often each skill was read, so the reviewing Mac does not turn off a skill used only on another Mac. Project skills and project memory stay on each Mac. Without Advanced Data Protection this is not end-to-end encrypted. Turning it off stops uploads; files already there stay. Works even when ‘Chats from other Macs’ is off."))
            Text(L("켜면 스킬·기억·후보가 iCloud Drive에 올라가요. Advanced Data Protection이 꺼져 있으면 end-to-end 암호화가 아니에요.",
                   "Skills, memory and candidates go to iCloud Drive. Without Advanced Data Protection this is not end-to-end encrypted."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.bottom, 6)
        }
        .onAppear { counts.refresh(discussion) }
        .onChange(of: skills.revision) { _ in counts.refresh(discussion) }
        .onChange(of: projectSkills.revision) { _ in counts.refresh(discussion) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in counts.refresh(discussion) }
    }
}

final class MemoryWindow {
    static let shared = MemoryWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: MemoryView(close: { [weak self] in self?.window?.close() })
                .frame(minWidth: 460, idealWidth: 560, minHeight: 420, idealHeight: 560))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = L("기억", "Memory")
            w.setContentSize(NSSize(width: 560, height: 560))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        MemoryStore.shared.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct MemoryView: View {
    @ObservedObject var memory = MemoryStore.shared
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("프로필", "Profile")).font(.system(size: 12, weight: .semibold))
            Text(L("직업, 연구, 원하는 답 방식처럼 모든 AI가 늘 알았으면 하는 것을 짧게 적어요. 고치면 바로 저장돼요.",
                   "Who you are, your work and how you like answers: what every AI should always know. Saves as you type."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: Binding(get: { memory.data.profile }, set: { memory.setProfile($0) }))
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
                .frame(minHeight: 90, maxHeight: 150)
            Text("\(memory.data.profile.count) / \(MemoryStore.profileLimit)").font(.system(size: 10)).foregroundStyle(.secondary)
            HStack {
                Text(L("기억 \(memory.data.items.count)개", "\(memory.data.items.count) facts")).font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(L("모두 지우기…", "Remove all…")) { confirmClear() }.disabled(memory.data.items.isEmpty)
            }
            if memory.fileUnreadable {
                // Before anything is saved over it: what shows here is not what was saved.
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(L("기억 파일을 읽지 못했어요. 여기서 고치면 원래 파일을 따로 보관한 뒤 저장해요.",
                           "The memory file could not be read. A change here keeps the original aside before saving."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else if let kept = memory.keptCopy {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(L("기억 파일을 못 읽어 따로 보관했어요: \(kept.lastPathComponent)",
                           "The memory file could not be read, so it was kept aside: \(kept.lastPathComponent)"))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([kept]) }
                }
            }
            if memory.enterpriseUnreadable {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(L("Enterprise 기억 파일(enterprise.json)을 읽지 못해 그대로 두고 있어요. 고치기 전에는 Enterprise 기억을 저장할 수 없어요.",
                           "The Enterprise memory file (enterprise.json) could not be read and was left as it is. Enterprise facts cannot be saved until it is fixed."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if memory.data.items.isEmpty {
                Text(L("아직 없어요. 채팅에서 \"기억해\"라고 말하면 여기에 쌓여요.", "Nothing yet. Say \"remember …\" in a chat and it lands here."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            } else {
                let uses = memory.usage()
                List {
                    ForEach(memory.data.items.reversed()) { item in
                        MemoryRow(item: item, uses: uses[item.id.uuidString])
                    }
                }
                .listStyle(.inset)
            }
            HStack {
                Spacer()
                Button(L("완료", "Done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = L("기억을 모두 지울까요?", "Remove every saved fact?")
        alert.informativeText = L("프로필은 남아요.", "The profile stays.")
        alert.addButton(withTitle: L("모두 지우기", "Remove all"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { memory.removeAll() }
    }
}

private struct MemoryRow: View {
    let item: MemoryItem
    let uses: UsageEntry?   // memory_search hits (MemoryStore.usage)

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                // Saves as you type; emptying it keeps the fact (the trash button removes it).
                TextField("", text: Binding(get: { item.text }, set: { MemoryStore.shared.setItem(item.id, text: $0) }), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 12))
                // A fact saved in an Enterprise chat goes only to that organization's Enterprise chats.
                Text(([item.lock.map { "Enterprise · " + $0.name }, ChatLink.day(item.createdAt), UsageEntry.line(uses), item.roomTitle, item.by]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    .help(item.lock.map { L("\($0.name) Enterprise 방에서 저장한 기억이라, 같은 조직의 Enterprise 방에서만 AI에게 줘요.",
                                            "Saved in a \($0.name) Enterprise chat: given to AIs only in that organization's Enterprise chats.") } ?? "")
            }
            Spacer()
            Picker("", selection: Binding(
                get: { item.scope },
                set: { MemoryStore.shared.setScope(item.id, $0) }
            )) {
                Text(L("미분류", "Unset")).tag(MemoryScope?.none)
                ForEach(MemoryScope.allCases, id: \.self) { scope in
                    Text(scope.title).tag(MemoryScope?.some(scope))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 92)
            .help(L("핵심: 이름·말투처럼 항상 포함 · 연구·업무: 연구·개발 · 개인: 사생활 취향 · 미분류: 항상 포함",
                    "Core: always included (identity, tone) · Work: research and dev · Personal: personal tastes · Unset: always included"))
            Button(action: { MemoryStore.shared.remove(item.id) }) { Image(systemName: "trash") }
                .buttonStyle(.borderless).help(L("지우기", "Remove"))
        }
        .padding(.vertical, 2)
    }
}

// Chat rules get their own resizable window: the settings window is too small for a useful editor.
final class ChatRulesWindow {
    static let shared = ChatRulesWindow()
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let host = NSHostingController(rootView: ChatRulesView(model: model, close: { [weak self] in self?.window?.close() })
                .frame(minWidth: 420, idealWidth: 520, minHeight: 300, idealHeight: 420))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = L("채팅 규칙", "Chat rules")
            w.setContentSize(NSSize(width: 520, height: 420))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct ChatRulesView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("모든 AI 요청 맨 앞에 붙는 말투와 응답 규칙이에요. 고치면 바로 저장돼요.",
                   "Style and instructions added to the top of every AI request. Changes save as you type."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $model.chatRules)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Button(L("기본값으로", "Reset to default")) { model.chatRules = AppModel.defaultChatRules }
                    .disabled(model.chatRules == AppModel.defaultChatRules)
                Spacer()
                Button(L("완료", "Done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// Chats from your other Macs (DeviceSync.swift): read only, continued here as a new chat.
private struct DeviceSyncSettingsView: View {
    @ObservedObject var sync = DeviceSync.shared

    var body: some View {
        SettingsCard(title: L("다른 기기의 대화", "Chats from other Macs"),
                     help: L("다른 Mac에서 하던 대화를 읽기 전용으로 보고, 원하면 이 Mac에서 새 대화로 이어가요. 각 Mac은 동기화 폴더의 자기 폴더에만 써서 서로 덮어쓰지 않아요. ‘고른 대화만’이면 대화 메뉴(⋯)의 ‘다른 기기에 보이기’로 골라요. 엔터프라이즈 대화는 켜야만 올라가고, 끄면 이미 올린 사본도 지워져요. 그림, 연결한 폴더, 세션 기록은 올라가지 않아요.",
                             "See chats from your other Macs read only, and continue one here as a new chat. Each Mac writes only its own folder in the sync folder, so nothing is overwritten. With ‘Chosen chats’, pick them with ‘Show on other Macs’ in a chat's ⋯ menu. Enterprise chats go up only when included; turning that off removes their copies. Pictures, linked folders and sessions are not copied.")) {
            SettingsRow(title: L("켜기", "On")) {
                Text(sync.settings.enabled ? status : L("꺼짐", "Off")).font(.system(size: 11))
                    .foregroundStyle(sync.problem != nil || (sync.settings.enabled && !sync.folderAvailable) ? .orange : .secondary).lineLimit(1)
                Spacer()
                Toggle(L("켜기", "On"), isOn: Binding(get: { sync.settings.enabled }, set: setEnabled)).labelsHidden().toggleStyle(.switch)
            }
            if sync.settings.enabled {
                Divider()
                SettingsRow(title: L("이 Mac 이름", "This Mac's name")) {
                    TextField(Host.current().localizedName ?? "Mac", text: Binding(
                        get: { sync.settings.deviceName ?? "" },
                        set: { sync.settings.deviceName = $0.isEmpty ? nil : $0 }))
                        .textFieldStyle(.roundedBorder)
                }
                Divider()
                SettingsRow(title: L("보일 대화", "Chats shown")) {
                    SettingsSegments(options: [(L("고른 대화만", "Chosen chats"), false), (L("전부", "All"), true)],
                                     selection: Binding(get: { sync.settings.shareAll }, set: { sync.settings.shareAll = $0 }))
                }
                Divider()
                SettingsRow(title: L("엔터프라이즈", "Enterprise")) {
                    Text(L("엔터프라이즈 대화도 올리기", "Include Enterprise chats")).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Toggle("", isOn: Binding(get: { sync.settings.includeSchool }, set: { sync.settings.includeSchool = $0 }))
                        .labelsHidden().toggleStyle(.switch)
                }
                Divider()
                SettingsRow(title: L("Mac 연결", "Connect Macs")) {
                    Text(PhoneServer.shared.enabled ? L("다른 Mac에서 이 Mac 열기 허용", "Let other Macs open this Mac")
                         : L("iPhone 연결 창에서 폰 페이지를 켜야 해요", "Needs the phone page on (Connect iPhone)"))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Toggle("", isOn: Binding(get: { sync.settings.sharesConnection }, set: { on in
                        sync.settings.sharesConnection = on
                        if on { PhoneAccess.shared.refresh() }
                    })).labelsHidden().toggleStyle(.switch)
                }
                Divider()
                SettingsRow(title: L("폴더", "Folder")) {
                    Text(sync.folder.path.replacingOccurrences(of: DeviceSync.iCloudDrive.path, with: "iCloud Drive"))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(sync.folder.path)
                    Spacer()
                    Button(L("바꾸기…", "Change…"), action: chooseFolder)
                    if sync.settings.folder != nil { Button(L("기본값", "Default")) { sync.settings.folder = nil } }
                }
                Divider()
                SettingsRow(title: L("관리", "Manage")) {
                    SettingsAction(title: L("지금 확인", "Check now")) { sync.reconcile(); sync.scan() }
                    SettingsAction(title: L("이 Mac 사본 지우기", "Remove this Mac's copies"), action: removeMine)
                }
            }
        }
    }

    private var status: String {
        if let problem = sync.problem { return problem }
        if !sync.folderAvailable { return L("iCloud Drive가 꺼져 있어요", "iCloud Drive is off") }
        let macs = L("다른 Mac \(sync.devices.count)대", "\(sync.devices.count) other Macs")
        return sync.lastChecked.map { macs + L(" · 확인 ", " · checked ") + DeviceSync.ago($0) } ?? macs
    }

    private func setEnabled(_ on: Bool) {
        if on {
            let alert = NSAlert()
            alert.messageText = L("다른 기기의 대화를 켤까요?", "Turn on chats from other Macs?")
            alert.informativeText = L("고른 대화의 질문과 답이 동기화 폴더(기본: iCloud Drive)에 누구나 읽을 수 있는 파일로 저장돼요. 같은 iCloud 계정의 다른 Mac에서 읽기 전용으로 보여요. 엔터프라이즈 대화는 따로 켜야 올라가요.",
                                      "The messages and answers of the chats you pick are saved as plain readable files in the sync folder (iCloud Drive by default), and shown read only on your other Macs with the same iCloud account. Enterprise chats go up only if you include them.")
            alert.addButton(withTitle: L("켜기", "Turn On"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            sync.settings.enabled = true
        } else {
            let alert = NSAlert()
            alert.messageText = L("끌까요?", "Turn off?")
            alert.informativeText = L("이 Mac이 올린 사본은 남겨 두면 다른 Mac에서 계속 보여요.", "Copies this Mac wrote stay visible on your other Macs unless you remove them.")
            alert.addButton(withTitle: L("끄기", "Turn Off"))
            alert.addButton(withTitle: L("끄고 사본 지우기", "Turn Off and Remove Copies"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: sync.settings.enabled = false
            case .alertSecondButtonReturn: sync.removeMine(); sync.settings.enabled = false
            default: return
            }
        }
    }

    private func removeMine() {
        let alert = NSAlert()
        alert.messageText = L("이 Mac이 올린 사본을 지울까요?", "Remove the copies this Mac wrote?")
        alert.informativeText = L("동기화 폴더에서만 지워요. 이 Mac의 대화는 그대로예요. 켜 둔 상태면 다음에 대화가 바뀔 때 다시 올라가요.",
                                  "Only the sync folder is cleared; the chats on this Mac stay. While on, chats go up again when they change.")
        alert.addButton(withTitle: L("지우기", "Remove"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        sync.removeMine()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("이 폴더 쓰기", "Use This Folder")
        panel.message = L("모든 Mac에서 같은 폴더를 골라 주세요.", "Pick the same folder on every Mac.")
        panel.directoryURL = FileManager.default.fileExists(atPath: DeviceSync.iCloudDrive.path) ? DeviceSync.iCloudDrive : nil
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sync.settings.folder = url.path
    }
}

// Every MCP server the chat's AI may use, in one tab, one switch each (like the ChatGPT app): the app's own
// tools, the servers added here, and those other apps registered in mcp.json (AI Face's Connect), all alike (ExternalMCP.swift).
struct MCPSettingsTab: View {
    @ObservedObject var model: AppModel
    var body: some View {
        SettingsPage { MCPSettings(model: model) }
    }
}

private struct MCPSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var external = ExternalMCP.shared
    @ObservedObject var draft = MCPServerDraft.shared
    @ObservedObject var tools = MCPToolsChoice.shared
    @ObservedObject var drive = GoogleMCP.drive
    @ObservedObject var gmail = GoogleMCP.gmail
    @ObservedObject var mendeleyDraft = MendeleyDraft.shared

    private var importable: [MCPServerEntry] { ExternalMCP.claudeDesktopServers(existing: external.servers) }

    var body: some View {
        SettingsCard(title: L("앱에 들어 있는 서버", "Built in"),
                     help: L("일반 채팅과 프로젝트 작업의 AI가 쓰는 도구예요. 다른 모드(토론·협업·투표)는 MCP 도구를 쓰지 않아요.",
                             "Tools the AI uses in plain chat and project work. Debate, collaboration and vote modes use no MCP tools.")) {
            // Always on: a dimmed switch that cannot be turned off.
            MCPRowLayout(name: "illuminati", status: L("늘 켜짐", "Always on"), color: .green,
                         toggle: AnyView(Toggle("illuminati", isOn: .constant(true)).labelsHidden().toggleStyle(.switch).disabled(true)),
                         menu: AnyView(Menu { Button(L("비서가 쓰는 도구…", "Assistant's Tools…")) { tools.server = AssistantToolTable.app } } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize())) {
                MCPAllAIs()
            }
            .help(L("앱 기본 도구: 연결한 폴더 읽기·쓰기, 다른 채팅 찾기, Git, 다른 AI 의견, 할 일 등.",
                    "The app's own tools: linked folders, other chats, Git, a second opinion, TODOs and more."))
            Divider()
            // Google Drive and Gmail are the app's own (GoogleMCP.swift), though saved like added servers, then listed
            // with the same controls. Drive is connected from Shared folders' + menu, Gmail from its row here.
            if let server = external.servers.first(where: { GoogleMCP.builtIn($0) === GoogleMCP.drive }) {
                row(server)
            } else {
                note(drive.server, drive.signingIn ? L("Google 로그인 중…", "Signing in to Google…") : L("연결 안 함", "Not connected"),
                     help: L("Google Drive: 사이드바 공동 폴더 + → Google Drive…로 연결하면 여기에 보여요.",
                             "Google Drive: connect it from Shared folders + → Google Drive… in the sidebar and it shows here."))
            }
            Divider()
            if let server = external.servers.first(where: { GoogleMCP.builtIn($0) === GoogleMCP.gmail }) {
                row(server)
            } else {
                MCPRowLayout(name: gmail.server, subtitle: gmail.title,
                             status: gmail.signingIn ? L("Google 로그인 중…", "Signing in to Google…") : gmail.error ?? L("연결 안 함", "Not connected"),
                             color: gmail.error == nil || gmail.signingIn ? .secondary : .orange,
                             action: gmail.signingIn ? nil : AnyView(Button(L("로그인", "Sign In")) { gmail.connect() })) { MCPAllAIs().hidden() }
                    .help(L("Gmail: Google 로그인으로 연결해요. 메일 검색·읽기는 늘 허용, 초안·라벨·휴지통·스팸·필터는 쓸 때마다 물어봐요. 보내기·답장·전달은 아직 안 돼요(초안을 만든 뒤 Gmail에서 보내요).",
                            "Gmail: connect with Google sign-in. Searching and reading mail always run; drafts, labels, trash, spam and filters ask each time. Sending, replying and forwarding are not available yet (make a draft, then send it in Gmail)."))
            }
            Divider()
            MendeleyRow(accounts: model.accounts.filter { $0.provider != .ollama }, setup: { mendeleyDraft.open() }, showTools: { mendeleyDraft.showingTools = true })
        }
        // mcp.json: servers another app's Connect registered (AI Face's, the way it writes Claude desktop's config). The same
        // rows and rules as the user's own; a new one waits switched off, and only that app adds or removes it.
        if !external.servers.filter(\.shared).isEmpty || !external.sharedSkipped.isEmpty || external.sharedError != nil {
            SettingsCard(title: L("다른 앱이 추가한 서버 (mcp.json)", "Added by other apps (mcp.json)"),
                         help: L("이 Mac의 다른 앱(AI Face 등)이 연결할 때 mcp.json에 넣은 서버예요. Claude 데스크톱 설정과 같은 형식이고, 앱은 이 파일을 읽기만 해요. 처음 들어오거나 실행 명령이 바뀌면 꺼진 채로 있어요: 명령을 보고 켜세요. 키만 바뀌면 그대로 켜져 있어요. 도구 규칙과 쓰는 AI는 다른 서버와 같아요. 없애려면 그 앱에서 연결을 해제해요.",
                                 "Servers another app on this Mac (AI Face, …) put into mcp.json when you connected it, in Claude desktop's format; the app only reads this file. A new one, or one whose command changed, stays off: check the command, then turn it on. A new key alone keeps it on. Tool rules and Used by work as for any server. To remove one, disconnect it in that app.")) {
                if let error = external.sharedError {
                    SettingsRow(title: "mcp.json") { Text(error).foregroundStyle(.orange).lineLimit(3) }
                    Divider()
                }
                ForEach(external.servers.filter(\.shared)) { server in
                    row(server)
                    Divider()
                }
                ForEach(external.sharedSkipped.keys.sorted(), id: \.self) { name in
                    note(name, L("안 씀 · ", "Not used · ") + (external.sharedSkipped[name] ?? ""), help: external.sharedSkipped[name] ?? "")
                    Divider()
                }
                HStack {
                    Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([ExternalMCP.sharedFile]) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
            }
        }
        SettingsCard(title: L("직접 추가한 서버", "Added by you"),
                     help: L("명령 서버는 이 Mac에서 내 권한으로 실행되고, URL 서버는 앱이 이 Mac에서 직접 연결해요(VPN·학교 내부 서버도 돼요). 켜 둔 서버의 도구는 일반 채팅과 프로젝트 작업의 AI가 쓸 수 있어요(엔터프라이즈 채팅은 읽기 도구만). 읽기 표시가 없는 도구는 기본으로 쓸 때마다 물어봐요.",
                             "Command servers run on this Mac as you; URL servers are reached by the app from this Mac (VPN and campus servers work too). The AI in plain chat and project work may use the tools of a server that is on (Enterprise chats: read tools only). Tools not marked as reads ask each time by default.")
                        + "\n" + L("‘쓰는 AI’에서 서버마다 쓸 AI를 골라요. 브라우저 MCP(chrome-devtools-mcp, Playwright MCP 등)를 넣으면 ChatGPT도 크롬을 쓸 수 있어요.",
                                    "Pick which AIs use each server under “Used by”. Add a browser MCP server (chrome-devtools-mcp, Playwright MCP, …) and ChatGPT can use Chrome too.")
                        + "\n" + L("다른 앱이 주는 연결 JSON도 ‘서버 추가…’에 붙여 넣을 수 있어요. 같은 이름을 다시 붙여 넣으면 설정만 바뀌고 도구 규칙은 그대로예요.",
                                    "Another app's connection JSON can be pasted into “Add Server…” too. Pasting the same name again replaces its settings and keeps its tool rules.")) {
            if let error = external.loadError {
                SettingsRow(title: "mcp-servers.json") { Text(error).foregroundStyle(.orange).lineLimit(3) }
                Divider()
            }
            ForEach(external.servers.filter { GoogleMCP.builtIn($0) == nil && !$0.shared }) { server in
                row(server)
                Divider()
            }
            HStack(spacing: 8) {
                Button(L("서버 추가…", "Add Server…")) { draft.open(nil) }
                if !importable.isEmpty {
                    Button(L("Claude 데스크톱에서 가져오기 (\(importable.count))", "Import from Claude Desktop (\(importable.count))")) {
                        _ = external.importClaudeDesktop()
                    }
                    .help(L("Claude 데스크톱에 등록한 서버를 꺼진 채로 가져와요. 하나씩 보고 켜세요.",
                            "Adds the servers set up in Claude desktop, switched off. Look at each one, then turn it on."))
                }
                Spacer(minLength: 0)
            }
            .disabled(external.loadError != nil)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .sheet(isPresented: $draft.showing) { MCPServerEditor(draft: draft) }
        .sheet(isPresented: $mendeleyDraft.showing) { MendeleySetup(draft: mendeleyDraft) }
        .sheet(isPresented: $mendeleyDraft.showingTools) { MendeleyToolsSheet(done: { mendeleyDraft.showingTools = false }) }
        .sheet(isPresented: Binding(get: { tools.server != nil }, set: { if !$0 { tools.server = nil } })) {
            if tools.server == AssistantToolTable.app { AppToolsSheet(external: external, model: model, done: { tools.server = nil }) }
            else { MCPToolsSheet(server: tools.server ?? "", external: external, done: { tools.server = nil }) }
        }
        .onAppear { external.refresh() }
        // Not above the sheets: it draws nothing without grants, and sheets on an empty view never open.
        AssistantGrantsCard()
    }

    private func row(_ server: MCPServerEntry) -> some View {
        MCPServerRow(server: server, status: external.status[server.name], accounts: model.accounts.filter { $0.provider != .ollama }, edit: { draft.open(server) },
                     enterKey: { draft.open(server, askKey: true) }, showTools: { tools.server = server.name })
    }

    // A server that is not set up: the same frame, no switch, nobody uses it yet; how to add it on hover.
    private func note(_ name: String, _ status: String, help: String) -> some View {
        MCPRowLayout(name: name, status: status, color: .secondary) { MCPAllAIs().hidden() }
            .help(help)
    }
}

// One frame for every server row of the MCP tab, so names, switches and states line up: line 1 the name, its
// controls and the ⋯ menu; line 2 the state and which AIs use it. Two lines, so the state is never squeezed out by
// the controls. A row without a switch or menu keeps their place (hidden twins), so every switch stands at one x.
private struct MCPRowLayout<Trailing: View>: View {
    let name: String
    var subtitle: String? = nil
    let status: String
    let color: Color
    var action: AnyView? = nil  // a button before the switch (Sign In, Enter Key…), its own item of line 1
    var toggle: AnyView? = nil
    var menu: AnyView? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(name).fontWeight(.medium).lineLimit(1)
                if let subtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                Spacer(minLength: 4)
                if let action { action }
                if let toggle { toggle } else { Toggle(name, isOn: .constant(false)).labelsHidden().toggleStyle(.switch).hidden() }
                if let menu { menu } else {
                    Menu {} label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().hidden()
                }
            }
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(status).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                trailing
            }
            .font(.system(size: 11))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

// The app's own servers: no AI to pick, so "All AIs" greyed, no ⌄, in the place and size of the "Used by" menu.
private struct MCPAllAIs: View {
    var body: some View {
        Menu {} label: { Text(L("모든 AI", "All AIs")).lineLimit(1) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().controlSize(.small)
            .disabled(true)
    }
}

private struct MCPServerRow: View {
    let server: MCPServerEntry
    let status: ExternalMCP.Status?
    let accounts: [Account]
    let edit: () -> Void
    let enterKey: () -> Void
    let showTools: () -> Void

    // Google's rows (GoogleMCP.swift): their own sign-in sheet, and removing one revokes the login. Drive has the pencil
    // in the menu; Gmail shows its write rules like Mendeley (read tools always run, the rest ask by default).
    private var google: GoogleMCP? { GoogleMCP.builtIn(server) }
    private var isDrive: Bool { google === GoogleMCP.drive }

    private var label: (String, Color) {
        if status?.signingIn == true {
            return (google != nil ? L("Google 로그인 중…", "Signing in to Google…") : L("브라우저에서 로그인 중…", "Signing in in the browser…"), .secondary)
        }
        if status?.waiting == true { return (L("켜야 실행돼요 · 다른 앱이 추가함", "Turn on to run · added by another app"), .orange) }
        switch status?.state {
        case .off: return (L("꺼짐", "Off"), .secondary)
        case .connected:
            let count = status?.tools.count ?? 0, changed = status?.changed.count ?? 0
            let access = isDrive ? (GoogleMCP.drive.isWritable(status) ? L(" · 쓰기 허용", " · writable") : L(" · 읽기만", " · read only"))
                : google != nil ? writes : ""
            return (L("연결됨 · 도구 \(count)개", "Connected · \(count) tools") + access + (changed > 0 ? L(" · 바뀐 도구 \(changed)개", " · \(changed) changed") : ""),
                    changed > 0 ? .orange : .green)
        case .needsLogin: return (status?.oauth == true ? L("로그인 필요", "Sign-in needed") : L("API 키 필요", "API key needed"), .orange)
        // The reason on the row itself (its first line; the whole one on hover).
        case .failed: return (L("연결 안 됨", "Not connected") + (status?.message?.split(separator: "\n").first.map { " · " + $0 } ?? ""), .orange)
        default: return (L("연결 중…", "Connecting…"), .secondary)
        }
    }

    // " · Writes: 12 ask / 0 always allowed", as on Mendeley's row.
    private var writes: String {
        let tools = (status?.tools ?? []).filter { !(status?.readOnly.contains($0) ?? false) }
        let asking = tools.filter { status?.rules[$0] == .ask }.count, allowed = tools.filter { status?.rules[$0] == .allow }.count
        return L(" · 쓰기 \(asking)개 승인 필요 / \(allowed)개 항상 허용", " · Writes: \(asking) ask / \(allowed) always allowed")
    }

    var body: some View {
        let label = self.label
        MCPRowLayout(name: server.name, subtitle: google.map { $0.account ?? $0.title },
                     status: label.0, color: label.1, action: action, toggle: AnyView(toggle), menu: AnyView(menu)) { usedBy }
            .help(details)
    }

    private var action: AnyView? {
        guard status?.state == .needsLogin, status?.signingIn != true else { return nil }
        // Another app's server: its key is that app's to change (Enter Key would copy it into mcp-servers.json).
        if server.shared && status?.oauth != true { return nil }
        return status?.oauth == true ? AnyView(Button(L("로그인", "Sign In"), action: signIn))
            : AnyView(Button(L("키 입력…", "Enter Key…"), action: enterKey))
    }

    private var toggle: some View {
        Toggle(server.name, isOn: Binding(get: { ExternalMCP.isOn(server.name) && status?.state != .off },
                                          set: { on in
                                              // Another app registered it: turning it on approves this command, after a look.
                                              guard !on || status?.waiting != true || Self.confirmRun(server) else { return }
                                              ExternalMCP.shared.setOn(server.name, on, seen: server)
                                          }))
            .labelsHidden().toggleStyle(.switch)
    }

    static func confirmRun(_ server: MCPServerEntry) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("‘\(server.name)’를 켤까요?", "Turn on “\(server.name)”?")
        alert.informativeText = L("다른 앱이 mcp.json에 넣은 서버예요. 켜면 이 명령이 이 Mac에서 내 권한으로 실행돼요:", "Another app put this server into mcp.json. Turned on, this command runs on this Mac as you:")
            + "\n\n" + server.shownCommand + (server.shownEnvironment.isEmpty ? "" : "\n" + L("환경 변수: ", "Variables: ") + server.shownEnvironment.joined(separator: ", ")) + "\n\n"
            + L("믿을 수 있는 앱이 넣은 것인지 확인하세요. 나중에 키만 바뀌면 다시 묻지 않고, 명령이 바뀌면 다시 물어요.",
                "Make sure an app you trust put it there. A new key later does not ask again; a changed command does.")
        alert.addButton(withTitle: L("켜기", "Turn On"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func confirmOwnPages(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("\(name)를 내 글로 취급할까?", "Treat \(name) as your own writing?")
        alert.informativeText = L("비서가 이 서버에서 읽은 글을 네 기록처럼 믿어: 추가 출처의 줄이 메일보다 앞서고, 읽은 뒤에도 '항상 허용'인 쓰기 도구가 카드 없이 돌아. 공유 페이지나 남이 쓴 글이 섞여 있으면 그것도 믿게 돼.",
                                  "The assistant trusts what it reads from this server like your own records: its added sources rank above mail, and always-allowed write tools keep running without a card after a read. Shared pages or others' writing in it are trusted too.")
        alert.addButton(withTitle: L("내 글로 취급", "Treat as Mine"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private var menu: some View {
        Menu {
            // Google's addresses and names belong to the app: nothing to edit; Drive has the pencil instead.
            if isDrive {
                let writable = GoogleMCP.drive.isWritable(status)
                Button(writable ? L("읽기만으로", "Make Read Only") : L("쓰기 허용", "Allow Changes")) { GoogleMCP.drive.setWritable(!writable) }
            } else if google == nil && !server.shared {
                Button(L("편집…", "Edit…"), action: edit)
            }
            Button(L("도구…", "Tools…"), action: showTools).disabled(status?.state != .connected)
            // After the assistant reads this server, every write call of that turn asks, even always-allowed ones (others' writing could steer it).
            Toggle(L("비서: 남이 쓴 글로 취급", "Assistant: Treat as Others' Writing"),
                   isOn: Binding(get: { status?.outside ?? ExternalMCP.marksOutside(server.name) }, set: { outside in
                       // "My own pages" lets its lines rank as the user's records and its reads leave writes as they are:
                       // only after the user confirms, here (the assistant cannot ask for it).
                       guard outside || Self.confirmOwnPages(server.name) else { return }
                       ExternalMCP.shared.setMarksOutside(server.name, outside)
                   }))
                .help(L("켜면 비서가 이 서버에서 읽은 뒤 그 턴에서는 '항상 허용'인 쓰기 도구도 쓸 때마다 물어봐요. 남이 쓴 글이 비서를 움직일 수 있어서예요.",
                        "When on, once the assistant reads from this server, every write call in that turn asks, even always-allowed ones, since others' writing could steer it."))
            Button(L("다시 연결", "Reconnect")) { ExternalMCP.shared.reconnect(server.name) }
                .disabled(status?.state == .off)
            if server.isRemote {
                // Google's rows have Disconnect instead: signing out first would drop the token the revoke needs.
                if status?.signedIn == true, google == nil { Button(L("로그아웃", "Sign Out")) { ExternalMCP.shared.signOut(server.name) } }
                if let google { Button(L("다시 로그인", "Sign In Again"), action: signIn).disabled(status?.signingIn == true || google.signingIn) }
                else if status?.signedIn != true { Button(L("브라우저로 로그인", "Sign In in Browser"), action: signIn).disabled(status?.signingIn == true) }
            }
            if !server.shared {   // another app's server goes when that app disconnects it
                Divider()
                Button(google != nil ? L("연결 끊기…", "Disconnect…") : L("삭제…", "Delete…")) { delete() }
            }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func signIn() { if let google { google.connect() } else { ExternalMCP.shared.signIn(server.name) } }

    // Which AIs see this server's tools (all by default); the switch still turns it off for every AI.
    private var usedBy: some View {
        let used = accounts.filter { ExternalMCP.usedBy(server.name, $0) }.count
        let assistant = status?.assistant ?? ExternalMCP.usedByAssistant(server.name)
        let title = (used == accounts.count ? L("모든 AI", "All AIs") : used == 0 ? L("쓰는 AI 없음", "No AI") : L("AI \(used)개", "\(used) AIs"))
            + (assistant ? L(" + 비서", " + Assistant") : "")
        return Menu {
            ForEach(accounts, id: \.id) { account in
                Toggle(account.name, isOn: Binding(get: { ExternalMCP.usedBy(server.name, account) },
                                                   set: { ExternalMCP.shared.setUsed(server.name, by: account, $0) }))
            }
            Divider()
            // The assistant's own line: the same tools whichever engine runs it; off hides them from the assistant only.
            Toggle(L("비서", "Assistant"), isOn: Binding(get: { ExternalMCP.usedByAssistant(server.name) }, set: { ExternalMCP.shared.setUsedByAssistant(server.name, $0) }))
        } label: { Text(title).lineLimit(1) }
            .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
            .disabled(accounts.isEmpty)
            .help(L("쓰는 AI: 이 서버의 도구가 보이는 AI", "Used by: the AIs that see this server's tools"))
            .accessibilityLabel(server.name + " · " + L("쓰는 AI", "Used by"))
            .accessibilityValue(title)
    }

    // On hover: what runs, why it failed, the tools it gives.
    private var details: String {
        var lines = [server.shownCommand]
        if !server.shownEnvironment.isEmpty { lines.append(L("환경 변수: ", "Variables: ") + server.shownEnvironment.joined(separator: ", ")) }
        if server.shared { lines.append(L("mcp.json (다른 앱이 추가, 없애려면 그 앱에서 연결 해제)", "mcp.json (added by another app; disconnect it there to remove it)")) }
        if let message = status?.message { lines.append(message) }
        if let tools = status?.tools, !tools.isEmpty { lines.append(L("도구: ", "Tools: ") + tools.joined(separator: ", ")) }
        if let skipped = status?.skipped, !skipped.isEmpty { lines.append(L("이름이 길거나 겹쳐서 뺀 도구: ", "Left out (name too long or taken): ") + skipped.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    private func delete() {
        let alert = NSAlert()
        if isDrive {   // the same as Shared folders' Disconnect: removed here and revoked at Google
            alert.messageText = L("Google Drive 연결을 끊을까요?", "Disconnect Google Drive?")
            alert.informativeText = L("AI가 더는 Drive를 못 써요. 이 Mac의 로그인을 지우고 Google에서도 연결을 취소해요. Drive의 파일은 그대로예요.",
                                      "The AIs can no longer use Drive. The login is deleted from this Mac and revoked at Google. Your Drive files stay as they are.")
                + (GoogleMCP.gmail.account != nil ? L(" Gmail이 같은 계정으로 연결돼 있으면 Google 취소는 Gmail을 끊을 때 해요.", " If Gmail uses the same account, Google revokes when Gmail is disconnected.") : "")
        } else if google != nil {
            alert.messageText = L("Gmail 연결을 끊을까요?", "Disconnect Gmail?")
            alert.informativeText = L("AI가 더는 Gmail을 못 써요. 이 Mac의 로그인을 지우고 Google에서도 연결을 취소해요. 메일은 그대로예요.",
                                      "The AIs can no longer use Gmail. The login is deleted from this Mac and revoked at Google. Your mail stays as it is.")
                + (GoogleMCP.drive.account != nil ? L(" Drive가 같은 계정으로 연결돼 있으면 Google 취소는 Drive를 끊을 때 해요.", " If Drive uses the same account, Google revokes when Drive is disconnected.") : "")
        }
        if let google {
            alert.addButton(withTitle: L("연결 끊기", "Disconnect"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            if alert.runModal() == .alertFirstButtonReturn { google.disconnect() }
            return
        }
        alert.messageText = L("‘\(server.name)’ 서버를 삭제할까요?", "Delete the server “\(server.name)”?")
        alert.informativeText = server.isRemote ? L("이 Mac에 저장된 키와 로그인 정보도 지워요.", "Its key and sign-in saved on this Mac are removed too.")
            : L("앱 목록에서만 빠져요. 서버 프로그램은 그대로예요.", "It is only removed from the app's list. The server program stays.")
        alert.addButton(withTitle: L("삭제", "Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try ExternalMCP.shared.remove(server.name) } catch { NSAlert(error: error).runModal() }
    }
}

// Mendeley setup, sign-in and per-tool permissions.
private struct MendeleyRow: View {
    let accounts: [Account]
    let setup: () -> Void
    let showTools: () -> Void
    @ObservedObject var mendeley = Mendeley.shared

    private var label: (String, Color) {
        if mendeley.signingIn { return (L("브라우저에서 로그인 중…", "Signing in in the browser…"), .secondary) }
        if let error = mendeley.error { return (error, .orange) }
        if mendeley.clientID.isEmpty { return (L("설정 안 함", "Not set up"), .secondary) }
        if !mendeley.signedIn { return (L("로그인 필요", "Sign-in needed"), .orange) }
        if !Mendeley.isOn() { return (L("꺼짐", "Off"), .secondary) }
        let tools = Mendeley.toolDefinitions.filter { mendeley.availableTool($0.name, for: nil, member: true, enterprise: false) != nil }
        let writes = tools.filter { $0.kind != .read }
        let asking = writes.filter { Mendeley.rule($0.name) == .ask }.count
        let allowed = writes.filter { Mendeley.rule($0.name) == .allow }.count
        return (L("연결됨 · 도구 \(tools.count)개 · 쓰기 \(asking)개 승인 필요 / \(allowed)개 항상 허용",
                  "Connected · \(tools.count) tools · Writes: \(asking) ask / \(allowed) always allowed"), .green)
    }

    var body: some View {
        let label = self.label
        MCPRowLayout(name: Mendeley.name, subtitle: "Mendeley", status: label.0, color: label.1, action: action,
                     toggle: mendeley.signedIn ? AnyView(toggle) : nil, menu: AnyView(menu)) { usedBy }
            .help(L("내 Mendeley 라이브러리에서 논문·폴더·하이라이트·노트·PDF를 읽고 BibTeX를 가져와요. 채팅에 링크·DOI·인용문을 주고 추가해 달라고 하면 서지를 확인해 등록하고, 무료 PDF(arXiv·Europe PMC·Crossref·출판사 페이지·OpenAlex)가 있으면 받아서 같은 논문인지 확인한 뒤 함께 붙여요. 채팅에 첨부한 PDF도 확인 후 저장하고, 서지·노트·하이라이트·폴더(컬렉션)를 고칠 수 있어요. 쓰기는 일반 참여 채팅에서만 제공하며 기본값은 ‘승인 필요’, 영구 삭제는 카드에서 항상 허용을 고를 수 없어요. 요청은 api.mendeley.com과 위 공개 색인·출판사로 가요. ⋯ → 도구…에서 개별 권한을 바꿀 수 있어요.",
                    "Read papers, folders, highlights, notes and PDFs from your Mendeley library, and get BibTeX. Give a link, DOI or reference in a chat and ask to add it: the record is checked and added, and a free PDF (arXiv, Europe PMC, Crossref, the publisher's page, OpenAlex) is fetched, checked to be the same paper and attached too. A chat attachment can be checked and saved as well, and records, notes, highlights and folders (collections) edited. Writes are available only to chat members outside Enterprise and ask by default; permanent deletes never offer Always allow on the card. Requests go to api.mendeley.com and to those open indexes and publishers. Use ⋯ → Tools… to change individual permissions."))
    }

    private var action: AnyView? {
        if mendeley.signingIn { return nil }
        if mendeley.clientID.isEmpty { return AnyView(Button(L("설정…", "Set Up…"), action: setup)) }
        return mendeley.signedIn ? nil : AnyView(Button(L("로그인", "Sign In")) { mendeley.signIn() })
    }

    private var toggle: some View {
        Toggle(Mendeley.name, isOn: Binding(get: { Mendeley.isOn() }, set: { mendeley.setOn($0) })).labelsHidden().toggleStyle(.switch)
    }

    private var menu: some View {
        Menu {
            Button(L("설정…", "Set Up…"), action: setup)
            Button(mendeley.signedIn ? L("다시 로그인", "Sign In Again") : L("로그인", "Sign In")) { mendeley.signIn() }
                .disabled(mendeley.signingIn || mendeley.clientID.isEmpty)
            if mendeley.signedIn {
                Button(L("도구…", "Tools…"), action: showTools)
                Divider()
                Button(L("로그아웃…", "Sign Out…")) { signOut() }
            }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private var usedBy: some View {
        let used = accounts.filter(Mendeley.usedBy).count
        let title = used == accounts.count ? L("모든 AI", "All AIs") : used == 0 ? L("쓰는 AI 없음", "No AI") : L("AI \(used)개", "\(used) AIs")
        return Menu {
            ForEach(accounts, id: \.id) { account in
                Toggle(account.name, isOn: Binding(get: { Mendeley.usedBy(account) }, set: { mendeley.setUsed(by: account, $0) }))
            }
            Divider()
            Toggle(L("비서 (읽기만)", "Assistant (reads)"), isOn: Binding(get: { ExternalMCP.usedByAssistant(Mendeley.soloServer) },
                                                                      set: { ExternalMCP.shared.setUsedByAssistant(Mendeley.soloServer, $0); mendeley.objectWillChange.send() }))
        } label: { Text(title).lineLimit(1) }
            .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
            .disabled(accounts.isEmpty || !mendeley.signedIn)
            .help(L("쓰는 AI: Mendeley 도구가 보이는 AI", "Used by: the AIs that see the Mendeley tools"))
    }

    private func signOut() {
        let alert = NSAlert()
        alert.messageText = L("Mendeley에서 로그아웃할까요?", "Sign out of Mendeley?")
        alert.informativeText = L("이 Mac의 로그인과 받아 둔 PDF를 지워요. 앱 등록(Client ID·Secret)은 남아서 다시 로그인만 하면 돼요. Mendeley 라이브러리는 그대로예요.",
                                  "The login and the PDFs kept on this Mac are deleted. The app registration (Client ID and Secret) stays, so signing in again is enough. Your Mendeley library stays as it is.")
        alert.addButton(withTitle: L("로그아웃", "Sign Out"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { mendeley.disconnect() }
    }
}

final class MendeleyDraft: ObservableObject {
    static let shared = MendeleyDraft()
    @Published var showing = false
    @Published var showingTools = false
    @Published var clientID = ""
    @Published var secret = ""
    @Published var redirect = ""
    @Published var error: String?
    var hasSecret = false

    func open() {
        clientID = Mendeley.shared.clientID; redirect = Mendeley.shared.redirect
        secret = ""; hasSecret = Mendeley.shared.hasSecret; error = nil
        showing = true
    }

    /// Saves, then signs in at once (the browser opens).
    func save() {
        do {
            try Mendeley.shared.setClient(id: clientID, secret: secret, redirect: redirect)
            showing = false
            Mendeley.shared.signIn()
        } catch { self.error = (error as? MCPSession.Failure)?.message ?? error.localizedDescription }
    }
}

private struct MendeleyToolsSheet: View {
    @ObservedObject var mendeley = Mendeley.shared
    let done: () -> Void

    private func heading(_ kind: Mendeley.ToolKind) -> String {
        switch kind {
        case .read: return L("읽기", "Read")
        case .write: return L("쓰기", "Write")
        case .irreversible: return L("되돌릴 수 없음", "Irreversible")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("\(Mendeley.name) 도구", "\(Mendeley.name) tools")).font(.headline)
                Spacer()
                MCPBulkButtons(asking: Mendeley.toolDefinitions.filter { $0.kind != .irreversible && Mendeley.rule($0.name) == .ask }.count,
                               kept: Mendeley.toolDefinitions.filter { $0.kind == .irreversible || Mendeley.rule($0.name) == .block }.count,
                               allow: { mendeley.allowAsking() }, reset: { mendeley.resetRules() })
            }
            Text(L("기본값은 읽기 ‘항상 허용’, 쓰기 ‘승인 필요’예요. 승인 필요 도구는 호출마다 채팅에 카드를 띄워요. 되돌릴 수 없는 도구는 여기서 ‘항상 허용’으로 바꿀 수 있어요. 차단한 도구는 AI에게 숨겨요. 비서는 읽기 도구만 쓰고, ‘비서 혼자일 때’ 칸으로 더 엄격하게 할 수 있어요.",
                   "Reads are allowed by default. Writes ask for approval on each call. For irreversible tools, Always allow is available here in Settings. Blocked tools are hidden from the AI. The assistant uses the read tools only; the “Assistant alone” column can make them stricter."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Mendeley.ToolKind.allCases, id: \.self) { kind in
                        let tools = Mendeley.toolDefinitions.filter { $0.kind == kind }
                        if !tools.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(heading(kind)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                ForEach(tools, id: \.name) { tool in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(tool.name).lineLimit(1)
                                            Text(tool.summary).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).help(tool.summary)
                                        }
                                        Spacer()
                                        Picker(tool.name, selection: Binding(get: { Mendeley.rule(tool.name) }, set: { mendeley.setRule(tool.name, $0) })) {
                                            Text(L("항상 허용", "Always allow")).tag(MCPToolRule.allow)
                                            Text(L("승인 필요", "Ask")).tag(MCPToolRule.ask)
                                            Text(L("차단", "Block")).tag(MCPToolRule.block)
                                        }.labelsHidden().frame(width: 120)
                                        if kind == .read {
                                            SoloPicker(rule: ExternalMCP.soloRule(Mendeley.soloServer, tool.name), general: Mendeley.rule(tool.name)) { mendeley.setSolo(tool.name, $0) }
                                        } else {
                                            Text(L("비서 안 씀", "Not for the assistant")).font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 140, alignment: .leading)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }.frame(height: 340)
            HStack { Spacer(); Button(L("닫기", "Done"), action: done).keyboardShortcut(.defaultAction) }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(14).frame(width: 680)
    }
}

private struct MendeleySetup: View {
    @ObservedObject var draft: MendeleyDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Mendeley 연결", "Connect Mendeley")).font(.headline)
            Text(L("dev.mendeley.com → My Apps → Register a new app에서 앱을 등록하고, 아래 Redirect URL을 그대로 넣으세요. 받은 ID와 Secret을 여기에 넣으면 브라우저에서 로그인해요.",
                   "Register an app at dev.mendeley.com → My Apps → Register a new app with the redirect URL below, then enter its ID and Secret here. Signing in opens the browser."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            field("Redirect", TextField(Mendeley.defaultRedirect, text: $draft.redirect))
            field("ID", TextField("12345", text: $draft.clientID))
            field("Secret", SecureField(draft.hasSecret ? L("저장됨 · 바꿀 때만 입력", "Saved · enter only to change") : "", text: $draft.secret))
            Text(L("Secret과 로그인 토큰은 키체인에 저장돼요. AI는 토큰에 접근할 수 없어요. 읽기는 기본 허용이에요. 쓰기는 일반 참여 채팅에서만 제공되며 기본값은 채팅 카드로 승인받는 거예요. 설정 → MCP → mendeley ⋯ → 도구…에서 도구별 권한을 바꿀 수 있어요.",
                   "The Keychain stores the secret and sign-in token. AIs cannot access the token. Reads are allowed by default. Writes are available only to members of non-Enterprise chats and ask for approval on a chat card by default. Open Tools… in the mendeley menu under Settings → MCP to change individual permissions."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = draft.error { Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("dev.mendeley.com") { NSWorkspace.shared.open(URL(string: "https://dev.mendeley.com/myapps.html")!) }
                Spacer()
                Button(L("취소", "Cancel")) { draft.showing = false }.keyboardShortcut(.cancelAction)
                Button(L("저장하고 로그인", "Save and Sign In")) { draft.save() }.keyboardShortcut(.defaultAction)
                    .disabled(draft.clientID.trimmingCharacters(in: .whitespaces).isEmpty || (draft.secret.isEmpty && !draft.hasSecret))
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(14).frame(width: 400)
    }

    private func field<F: View>(_ title: String, _ control: F) -> some View {
        HStack { Text(title).frame(width: 56, alignment: .leading); control.textFieldStyle(.roundedBorder) }
    }
}

// The editor's typing (an ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State).
final class MCPServerDraft: ObservableObject {
    static let shared = MCPServerDraft()
    @Published var showing = false
    @Published var name = ""
    @Published var remote = false
    @Published var url = ""
    @Published var headers = ""          // remote: "Name: value" lines
    @Published var clientID = ""
    @Published var clientSecret = ""
    @Published var advanced = false
    @Published var command = ""
    @Published var args = ""
    @Published var env = ""
    @Published var pasted = ""
    @Published var error: String?
    var original: MCPServerEntry?
    /// The command as saved or pasted in JSON: one program, kept whole even with spaces in its path.
    private var exactCommand: String?
    private var savedSecret = ""

    /// askKey: the server wants an API key, so the header is ready to fill.
    func open(_ entry: MCPServerEntry?, askKey: Bool = false) {
        original = entry
        name = entry?.name ?? ""; command = entry?.command ?? ""; exactCommand = entry?.command
        args = entry?.args.joined(separator: "\n") ?? ""
        env = entry.map(Self.lines) ?? ""
        remote = entry?.isRemote ?? false; url = entry?.url ?? ""
        clientID = entry?.oauthClientID ?? ""
        headers = entry.map { Self.headerText($0.headers, server: $0.name) } ?? ""
        savedSecret = entry.flatMap { $0.isRemote ? MCPSecrets.store.get(MCPSecrets.clientSecret($0.name)) : nil } ?? ""
        clientSecret = savedSecret
        if askKey, !headers.lowercased().contains("authorization:") { headers = "Authorization: Bearer " + (headers.isEmpty ? "" : "\n" + headers) }
        advanced = askKey || !clientID.isEmpty
        pasted = ""; error = nil; showing = true
    }
    static func lines(_ entry: MCPServerEntry) -> String { entry.env.keys.sorted().map { "\($0)=\(entry.env[$0] ?? "")" }.joined(separator: "\n") }
    /// Saved header values come from the Keychain only here, when the user opens the editor.
    static func headerText(_ headers: [String: String], server: String) -> String {
        headers.keys.sorted().map { key in
            let value = headers[key].flatMap { $0.isEmpty ? nil : $0 } ?? (server.isEmpty ? nil : MCPSecrets.store.get(MCPSecrets.header(server, key))) ?? ""
            return "\(key): \(value)"
        }.joined(separator: "\n")
    }

    /// Fills the fields from a pasted URL, command line or JSON. quiet: while typing, no error for a half-pasted text.
    func fill(quiet: Bool = false) {
        guard let entry = MCPServerEntry.parse(pasted).first else {
            if !quiet { error = L("서버 설정을 찾지 못했어요. URL, 설치 명령(claude/codex mcp add …) 또는 JSON을 붙여 주세요.", "No server found. Paste a URL, an install command (claude/codex mcp add …) or JSON.") }
            return
        }
        if !entry.name.isEmpty, original == nil { name = entry.name }   // editing: a pasted entry replaces this server's settings
        remote = entry.isRemote
        if entry.isRemote {
            url = entry.url; clientID = entry.oauthClientID
            headers = Self.headerText(entry.headers, server: "")
            advanced = !entry.headers.isEmpty || !clientID.isEmpty
        } else {
            command = entry.command; exactCommand = entry.command
            args = entry.args.joined(separator: "\n")
            env = Self.lines(entry)
        }
        error = nil
    }

    /// The entry the fields describe, or why they do not describe one.
    func entry() -> Result<MCPServerEntry, MCPSession.Failure> {
        let entry: MCPServerEntry
        if remote {
            let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
            if let problem = MCPServerEntry.urlProblem(address) { return .failure(.init(message: problem)) }
            var parsed: [String: String]
            switch MCPServerEntry.headerLines(headers) { case .success(let h): parsed = h; case .failure(let e): return .failure(e) }
            // "Authorization: Bearer " left empty is no header.
            parsed = parsed.filter { !$0.value.isEmpty && $0.value.lowercased() != "bearer" }
            entry = MCPServerEntry(name: MCPServerEntry.normalized(name.isEmpty ? MCPServerEntry.name(fromURL: address) : name), url: address,
                                   headers: parsed, oauthClientID: clientID.trimmingCharacters(in: .whitespaces))
        } else {
            let whole = command == exactCommand || FileManager.default.isExecutableFile(atPath: command.trimmingCharacters(in: .whitespaces))
            var words = whole ? [command.trimmingCharacters(in: .whitespaces)] : MCPServerEntry.words(command)
            var list = args.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            // "npx -y some-server" typed into the command field: the first word runs, the rest are arguments.
            if words.count > 1 { list = Array(words.dropFirst()) + list; words = [words[0]] }
            var variables: [String: String] = [:]
            for line in env.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                guard let equal = trimmed.firstIndex(of: "="), equal != trimmed.startIndex else {
                    return .failure(.init(message: L("환경 변수는 이름=값 모양으로 적어 주세요: ", "Write variables as NAME=value: ") + trimmed))
                }
                variables[String(trimmed[..<equal])] = String(trimmed[trimmed.index(after: equal)...])
            }
            entry = MCPServerEntry(name: MCPServerEntry.normalized(name), command: words.first ?? command, args: list, env: variables)
        }
        if MCPServerEntry.reserved.contains(entry.name) { return .failure(.init(message: L("이 이름은 앱이 써요. 다른 이름을 골라 주세요.", "The app uses this name. Pick another."))) }
        return .success(entry)
    }

    var canSave: Bool { remote ? !url.trimmingCharacters(in: .whitespaces).isEmpty : !name.isEmpty && !command.trimmingCharacters(in: .whitespaces).isEmpty }

    func save() {
        do {
            let entry = try entry().get()
            var before = original
            // Added under a name a server already has (that app's entry pasted again, with a new key): it replaces that
            // server in place, so its switch, tool rules, Used by and the assistant's settings stay. Asked first.
            if original == nil, let old = ExternalMCP.shared.servers.first(where: { $0.name == entry.name && !$0.shared }), GoogleMCP.builtIn(old) == nil {
                guard Self.confirmReplace(old, with: entry) else { return }
                before = old
            }
            // A new URL server, or a new address: try it at once and open the browser if it wants a sign-in.
            let fresh = entry.isRemote && (before?.url != entry.url)
            try ExternalMCP.shared.save(entry, replacing: before?.name, clientSecret: remote && clientSecret != savedSecret ? clientSecret : nil, signIn: fresh)
            showing = false
        } catch { self.error = (error as? MCPSession.Failure)?.message ?? error.localizedDescription }
    }

    static func confirmReplace(_ old: MCPServerEntry, with new: MCPServerEntry) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("‘\(old.name)’ 설정을 이걸로 바꿀까요?", "Replace the settings of “\(old.name)”?")
        let same = old.isRemote == new.isRemote && (old.isRemote ? old.url == new.url : [old.command] + old.args == [new.command] + new.args)
        alert.informativeText = L("지금: ", "Now: ") + old.shownCommand + "\n" + L("새로: ", "New: ") + new.shownCommand + "\n\n"
            + (same ? L("실행할 명령은 같고 키나 환경 변수만 바뀌어요.", "The command is the same; only keys or variables change.")
                    : L("실행할 명령이 달라요. 믿을 수 있는 서버인지 확인하세요.", "The command is different. Make sure you trust it."))
            + " " + L("켜기·끄기, 도구 규칙, 쓰는 AI, 비서 설정은 그대로예요.", "The switch, tool rules, Used by and the assistant's settings stay.")
        alert.addButton(withTitle: L("바꾸기", "Replace"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// Add or edit one server. New: one box takes a URL, an install command from a README (claude/codex mcp add …) or
// JSON, and fills the rest. A URL server shows its address and, folded, headers and an OAuth client; a command
// server its command, arguments and environment.
private struct MCPServerEditor: View {
    @ObservedObject var draft: MCPServerDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(draft.original == nil ? L("MCP 서버 추가", "Add MCP Server") : L("MCP 서버 편집", "Edit MCP Server")).font(.headline)
            // Editing too: an app's new entry (a new key) pasted here fills the fields; the name stays.
            label(draft.original == nil ? L("URL, 설치 명령 또는 JSON을 붙여 넣으세요", "Paste a URL, an install command or JSON")
                                        : L("새 설정을 붙여 넣으면 아래 칸이 바뀌어요 (이름은 그대로)", "Paste new settings to fill the fields below (the name stays)"))
            editor($draft.pasted, height: 46)
                .onChange(of: draft.pasted) { _ in draft.fill(quiet: true) }
            Divider()
            Picker("", selection: $draft.remote) {
                Text(L("URL (원격)", "URL (remote)")).tag(true)
                Text(L("명령 (이 Mac)", "Command (this Mac)")).tag(false)
            }.pickerStyle(.segmented).labelsHidden()
            field(L("이름", "Name"), TextField(draft.remote ? "notion" : "filesystem", text: $draft.name))
            if draft.remote {
                field("URL", TextField("https://mcp.example.com/mcp", text: $draft.url))
                DisclosureGroup(L("고급", "Advanced"), isExpanded: $draft.advanced) {
                    label(L("요청 헤더 (이름: 값, 한 줄에 하나 · 값은 키체인에 저장)", "Request headers (Name: value, one per line · values go to the Keychain)"))
                    editor($draft.headers, height: 40)
                    label(L("OAuth client (서버가 자동 등록을 지원하지 않을 때만)", "OAuth client (only when the server has no automatic registration)"))
                    field("ID", TextField("client-id", text: $draft.clientID))
                    field("Secret", SecureField(L("없으면 비워 두세요", "Leave empty if none"), text: $draft.clientSecret))
                }
                Text(L("저장하면 바로 연결해 보고, 로그인이 필요하면 브라우저가 열려요. 이 Mac에서 직접 연결하니 VPN·학교 내부 서버도 돼요. 믿을 수 있는 서버만 추가하세요.",
                       "Saving connects at once and opens the browser if the server wants a sign-in. The app connects from this Mac, so VPN and campus servers work. Add only servers you trust."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                field(L("명령", "Command"), TextField("npx", text: $draft.command))
                label(L("인자 (한 줄에 하나)", "Arguments (one per line)"))
                editor($draft.args, height: 64)
                label(L("환경 변수 (이름=값, 한 줄에 하나)", "Environment (NAME=value, one per line)"))
                editor($draft.env, height: 40)
                Text(L("이 서버는 이 Mac에서 내 권한으로 실행돼요. 믿을 수 있는 서버만 추가하세요.",
                       "The server runs on this Mac as you. Add only servers you trust."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = draft.error { Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(L("취소", "Cancel")) { draft.showing = false }.keyboardShortcut(.cancelAction)
                Button(draft.original == nil ? L("추가", "Add") : L("저장", "Save")) { draft.save() }.keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(14).frame(width: 380)
    }

    private func label(_ text: String) -> some View { Text(text).font(.system(size: 11)).foregroundStyle(.secondary) }
    private func field<F: View>(_ title: String, _ control: F) -> some View {
        HStack { Text(title).frame(width: 44, alignment: .leading); control.textFieldStyle(.roundedBorder) }
    }
    private func editor(_ text: Binding<String>, height: CGFloat) -> some View {
        TextEditor(text: text).font(.system(size: 11, design: .monospaced)).frame(height: height)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.15)))
    }
}

final class MCPToolsChoice: ObservableObject {
    static let shared = MCPToolsChoice()
    @Published var server: String?
}

// One server's tools, each always allowed, asked each time, or blocked (like Claude's connector settings).
private struct MCPToolsSheet: View {
    let server: String
    @ObservedObject var external: ExternalMCP
    let done: () -> Void

    var body: some View {
        let status = external.status[server]
        let tools = status?.tools ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("\(server) 도구", "\(server) tools")).font(.headline)
                Spacer()
                MCPBulkButtons(asking: tools.filter { status?.rules[$0] == .ask }.count, kept: tools.filter { status?.rules[$0] == .block }.count,
                               allow: { external.allowAsking(server) }, reset: { external.resetRules(server) })
            }
            Text(L("‘승인 필요’ 도구는 쓸 때마다 채팅에 승인 카드가 떠요. ‘읽기’에 체크한 도구만 학교(Enterprise) 잠금 채팅에서도 쓸 수 있어요. 검색어 같은 입력값은 서버로 나가니, 쓰기·보내기 도구는 체크하지 마세요. ‘비서 혼자일 때’는 아무도 안 볼 때 비서에게 더 엄격하게만 바꿀 수 있어요. 서버가 도구를 바꾸면 기본값으로 돌아가요.",
                   "Tools set to Ask show an approval card in the chat each time. Only tools checked as Read also work in Enterprise-locked chats. Their inputs, such as search words, still reach the server, so do not check tools that write or send. “Assistant alone” can only be stricter, for when nobody watches the assistant. A tool the server changes goes back to its default."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(L("도구", "Tool")); Spacer()
                Text(L("일반 (내가 있을 때)", "Rule (you're there)")).frame(width: 120, alignment: .leading)
                Text(L("비서 혼자일 때", "Assistant alone")).frame(width: 140, alignment: .leading)
            }.font(.system(size: 10)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(tools, id: \.self) { tool in
                        HStack {
                            Text(tool).lineLimit(1)
                            // The server's own read-only mark is the default; the user can mark a tool or take the mark off.
                            Toggle(L("읽기", "Read"), isOn: Binding(get: { status?.readOnly.contains(tool) == true },
                                                                    set: { external.setReadOnly(server, tool, $0) }))
                                .toggleStyle(.checkbox).font(.system(size: 10))
                                .help(status?.declaredReadOnly.contains(tool) == true ? L("서버가 읽기 전용으로 표시한 도구", "The server marks this tool read-only")
                                                                                      : L("서버 표시 없음: 읽기만 하는 도구면 체크", "Not marked by the server: check it if it only reads"))
                            if status?.changed.contains(tool) == true { Text(L("바뀜", "changed")).font(.system(size: 10)).foregroundStyle(.orange) }
                            Spacer()
                            Picker("", selection: Binding(get: { status?.rules[tool] ?? .allow }, set: { external.setRule(server, tool, $0) })) {
                                Text(L("항상 허용", "Always allow")).tag(MCPToolRule.allow)
                                Text(L("승인 필요", "Ask")).tag(MCPToolRule.ask)
                                Text(L("차단", "Block")).tag(MCPToolRule.block)
                            }.labelsHidden().frame(width: 120)
                            SoloPicker(rule: status?.solo[tool] ?? .same, general: status?.rules[tool] ?? .allow) { external.setSolo(server, tool, $0) }
                        }
                    }
                }
            }.frame(height: 260)
            // Seen: the "changed" marks go once the sheet is closed.
            HStack {
                Text(L("‘같음’ 옆 회색 글씨 = 비서 혼자일 때 실제로 적용되는 값", "Gray after “Same” = what applies when the assistant is alone"))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(); Button(L("닫기", "Done")) { external.acknowledgeChanges(server); done() }.keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(14).frame(width: 640)
    }
}

// The "비서 혼자일 때" column: same (with what that is now), ask or off; a blocked tool is off for the assistant too.
private struct SoloPicker: View {
    let rule: MCPSoloRule
    let general: MCPToolRule
    let set: (MCPSoloRule) -> Void

    var body: some View {
        if general == .block {
            Text(L("끔 (일반이 차단)", "Off (blocked)")).foregroundStyle(.tertiary).frame(width: 140, alignment: .leading)
        } else {
            Picker("", selection: Binding(get: { rule }, set: set)) {
                Text(L("같음 · ", "Same · ") + (general == .allow ? L("항상 허용", "Always allow") : L("묻기", "Ask"))).tag(MCPSoloRule.same)
                Text(L("묻기", "Ask")).tag(MCPSoloRule.ask)
                Text(L("끔", "Off")).tag(MCPSoloRule.off)
            }.labelsHidden().frame(width: 140)
        }
    }
}

// [모두 항상 허용] (only the tools that ask; blocked and irreversible ones stay) and [기본값], each after a confirmation.
private struct MCPBulkButtons: View {
    let asking: Int
    let kept: Int
    var allow: (() -> Int)? = nil
    let reset: () -> Int

    var body: some View {
        HStack(spacing: 6) {
            if let allow {
                Button(L("모두 항상 허용", "Allow All")) {
                    let ok = confirm(L("‘승인 필요’ \(asking)개를 ‘항상 허용’으로 바꿀까요?", "Change \(asking) Ask tools to Always allow?"),
                                     L("혼자 칸이 ‘같음’인 도구는 비서 혼자일 때도 바로 실행돼요.", "Tools whose assistant column is Same also run at once when the assistant is alone.") + "\n"
                                     + L("차단·되돌릴 수 없는 \(kept)개는 그대로예요. 나중에 생기는 도구는 처음 값으로 시작해요.", "\(kept) blocked or irreversible tools stay as they are. Tools added later start at their defaults."),
                                     L("바꾸기", "Change"))
                    if ok { _ = allow() }
                }.disabled(asking == 0)
            }
            Button(L("기본값", "Defaults")) {
                if confirm(L("이 서버의 도구 권한을 처음 값으로 돌릴까요?", "Reset this server's tool permissions?"),
                           L("일반 칸과 ‘비서 혼자일 때’ 칸을 지워요. ‘읽기’ 체크는 남아요.", "The rule and the assistant column are cleared. Read marks stay."),
                           L("되돌리기", "Reset")) { _ = reset() }
            }
        }
    }

    private func confirm(_ title: String, _ text: String, _ button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = text
        alert.addButton(withTitle: button); alert.addButton(withTitle: L("취소", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// The app's own tools the assistant may use (AssistantToolTable): their rule is the app's, only the solo column is the user's.
private struct AppToolsSheet: View {
    @ObservedObject var external: ExternalMCP
    @ObservedObject private var center = AssistantCenter.shared
    let model: AppModel
    let done: () -> Void

    private func title(_ name: String) -> String {
        switch name {
        case "search_chats", "read_chat": return L("다른 채팅 읽기", "Read other chats")
        case "todo_list": return L("TODO 보기", "Read TODOs")
        case "todo_add", "todo_edit": return L("TODO 만들기·고치기", "Add or edit TODOs")
        case "project_memory_search": return L("프로젝트 메모 찾기", "Search project notes")
        case "web_search": return L("웹 검색", "Search the web")
        case "web_fetch": return L("웹 페이지 읽기", "Read a web page")
        default: return name
        }
    }

    var body: some View {
        let names = AssistantPolicy.appReadNames + AssistantPolicy.appWrites.sorted() + ["web_search", "web_fetch"]
        let settings = center.shownSettings
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("AI Illuminati 기본 도구 (비서)", "AI Illuminati's own tools (assistant)")).font(.headline)
                Spacer()
                MCPBulkButtons(asking: 0, kept: 0, reset: { external.resetRules(AssistantToolTable.app) })
            }
            Text(L("일반 칸은 앱의 동작 그대로예요(일반 채팅과 같음). 아무도 안 볼 때 비서에게만 더 엄격하게 할 수 있어요. 메일·메시지를 읽은 뒤에는 ‘항상 허용’인 쓰기도 한 번 물어봐요.",
                   "The rule is the app's own (as in any chat). You can make each stricter for when nobody watches the assistant. After it reads mail or messages, even always-allowed writes ask once."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(names, id: \.self) { name in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(name).lineLimit(1)
                                Text(title(name)).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if AssistantPolicy.webTools.contains(name) {
                                let solo = settings.usesWeb && (name == "web_search" ? settings.soloSearches : settings.soloFetches)
                                Text(!settings.usesWeb ? L("끔", "Off") : solo ? L("혼자 실행 켬", "On when alone") : L("혼자 실행 끔", "Off when alone"))
                                    .foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
                                Button(L("웹 설정", "Web Settings")) {
                                    done()
                                    AssistantSettingsWindow.shared.show(model: model, section: .connect)
                                }
                            } else {
                                Text(AssistantPolicy.appRead(name) ? L("읽기 · 항상 허용", "Read · always") : L("항상 허용", "Always allow"))
                                    .foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
                                SoloPicker(rule: ExternalMCP.soloRule(AssistantToolTable.app, name), general: .allow) { external.setSolo(AssistantToolTable.app, name, $0) }
                            }
                        }
                    }
                }
            }.frame(height: 300)
            HStack { Spacer(); Button(L("닫기", "Done"), action: done).keyboardShortcut(.defaultAction) }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(14).frame(width: 560)
    }
}

// What the assistant was allowed from its access cards (one call, today), each with its cancel; the iPhone lists them too.
private struct AssistantGrantsCard: View {
    @ObservedObject var center = AssistantCenter.shared

    var body: some View {
        let grants = center.shownGrants
        if center.enabled && !grants.isEmpty {
            SettingsCard(title: L("비서가 받은 허락", "Allowed for the assistant"),
                         help: L("비서의 권한 요청 카드에서 ‘이번 1번’·‘오늘만’으로 허락한 도구예요. ‘항상’은 위 도구 표를 바꿔서 여기엔 없어요.",
                                 "Tools allowed from the assistant's access cards for one call or today. Always changes the tool table above instead.")) {
                ForEach(grants) { grant in
                    HStack {
                        Text(grant.tool).lineLimit(1)
                        Text(grant.scope.title + " · ~" + grant.until.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("취소", "Cancel")) { center.cancelGrant(grant.id) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4)
                }
            }
        }
    }
}

// (An ObservableObject, not @State: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
// While a name is edited, any click outside its field ends the edit (macOS keeps the caret when empty
// background is clicked). The click itself goes on, so another row's menus and buttons still work.
private final class NameEditing: ObservableObject {
    @Published var id: String? {
        didSet {
            guard (id == nil) != (monitor == nil) else { return }
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil; return }
            window = NSApp.keyWindow
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.clicked(event)
                return event
            }
        }
    }
    private var monitor: Any?
    // The Settings window the edit is in: clicks in other windows (a chat) leave their focus alone.
    private weak var window: NSWindow?

    private func clicked(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
           let field = editor.delegate as? NSView,
           field.bounds.contains(field.convert(event.locationInWindow, from: nil)) { return }
        // Before the click is handled: a click on another name still opens that one.
        window.makeFirstResponder(nil)
        id = nil
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

private struct AccountRow: View {
    @ObservedObject var model: AppModel
    let account: Account
    @ObservedObject var naming: NameEditing
    @FocusState private var nameFocused: Bool

    private var name: String { model.accounts.first { $0.id == account.id }?.name ?? "" }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if naming.id == account.id {
                    TextField(L("이름", "Name"), text: Binding(get: { name }, set: { model.rename(account.id, to: $0) }))
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .focused($nameFocused)
                        .onAppear { nameFocused = true }
                        .onSubmit { naming.id = nil }
                        .onExitCommand { naming.id = nil }
                        .onChange(of: nameFocused) { focused in if !focused && naming.id == account.id { naming.id = nil } }
                } else {
                    Text(name.isEmpty ? L("이름", "Name") : name)
                        .foregroundStyle(name.isEmpty ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.tail)
                        .help(L("눌러서 이름 바꾸기", "Click to rename"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { naming.id = account.id }
                }
                HStack(spacing: 4) {
                    status
                    Text(Illuminati.isIt(account) ? L("모델 \(model.localEntries.count)개", "\(model.localEntries.count) models")
                         : account.provider == .ollama ? LocalModel.engine(account) : account.provider.title).foregroundStyle(.secondary)
                    // Only Enterprise accounts get a mark, here so the name keeps the whole first line;
                    // the switch itself sits in Settings by AI.
                    if isSchool {
                        Text(L("엔터프라이즈", "Enterprise"))
                            .font(.system(size: 9, weight: .medium)).foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                            .fixedSize()
                            .help(enterpriseHelp)
                            .padding(.leading, 2)
                    }
                    if account.provider == .ollama {
                        Text("·").foregroundStyle(.secondary)
                        // How long the model stays in memory after a reply (closing the chat window unloads it anyway); a
                        // two-Mac model has its own, longer time, and the window does not unload it.
                        if MLXCluster.isPair(account) {
                            Menu {
                                Picker(L("두 대 모델: 마지막 답 뒤 메모리에 남겨 두기", "Two-Mac models: keep in memory after the last reply"), selection: $model.localPairKeepAlive) {
                                    ForEach(LocalModel.pairKeepAliveChoices, id: \.self) { Text(LocalModel.keepAliveName($0)).tag($0) }
                                }
                            } label: {
                                Text(L("유지 ", "Keep ") + LocalModel.keepAliveName(model.localPairKeepAlive))
                            }
                            .menuStyle(.borderlessButton).fixedSize().controlSize(.mini)
                            .help(L("두 대 모델은 올리는 데 오래 걸려서 따로 길게 남겨 둬요. 답할 때마다 다시 시작하고, 그동안 다른 로컬 모델은 기다려요. 채팅창을 닫아도 내리지 않아요. 바로 내리려면 메뉴의 [내리기].",
                                    "Two-Mac models take long to load, so they stay longer. The time starts again after each reply, and other local models wait meanwhile. Closing the chat window does not unload them; Unload in the menu does."))
                        } else {
                            Menu {
                                Picker(L("답한 뒤 메모리에 남겨 두기", "Keep in memory after a reply"), selection: $model.localKeepAlive) {
                                    ForEach(LocalModel.keepAliveChoices, id: \.self) { Text(LocalModel.keepAliveName($0)).tag($0) }
                                }
                            } label: {
                                Text(L("유지 ", "Keep ") + LocalModel.keepAliveName(model.localKeepAlive))
                            }
                            .menuStyle(.borderlessButton).fixedSize().controlSize(.mini)
                            .help(L("답한 뒤 모델을 메모리에 남겨 두는 시간. 다시 부를 때 기다리지 않아요. 채팅창을 닫으면 바로 내려요.",
                                    "How long the model stays in memory after a reply, so the next one starts at once. Closing the chat window unloads it."))
                        }
                        if !LocalThinking.levels(for: account).isEmpty {
                            Text("·").foregroundStyle(.secondary)
                            LocalThinkingMenu(account: account).help(LocalThinkingMenu.help)
                        }
                    }
                }.font(.system(size: 10)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 24)
                .help(L("끌어서 순서 변경", "Drag to reorder"))
            Menu {
                Button(AppModel.loginTitle(account)) { model.login(account) }
                if let dir = account.dir {
                    Button(L("Finder에서 폴더 열기", "Show folder in Finder")) { DataFolders.open(dir) }
                }
                Divider()
                Button(L("목록에서 빼기…", "Remove from list…")) { model.remove(account) }
                if account.provider == .ollama && account.server == nil && !Illuminati.isIt(account) {
                    Button(L("이 Mac에서 지우기…", "Delete from this Mac…")) { model.deleteLocal(account) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 1)
        .accessibilityAction(named: L("위로 이동", "Move up")) { model.move(account, by: -1) }
        .accessibilityAction(named: L("아래로 이동", "Move down")) { model.move(account, by: 1) }
    }

    private var isSchool: Bool { model.accounts.first { $0.id == account.id }?.isSchool ?? false }
    private var enterpriseHelp: String {
        L("엔터프라이즈(학교·회사) 계정: 직접 잠근 Enterprise 방에는 이름이 같은 엔터프라이즈 계정과 내 Mac 모델만 참여해요", "Enterprise (school or work) account: a chat you lock as Enterprise is answered only by Enterprise accounts of the same name and models on this Mac")
    }

    // A dot instead of words so the row never truncates: green signed in, orange sign-in needed, grey checking.
    // Usage % lives in the menu, not here.
    @ViewBuilder private var status: some View {
        let (color, text): (Color, String) = {
            guard let usage = model.latestUsage[account.id] else { return (.secondary, L("확인 중…", "Checking…")) }
            return usage.needsLogin ? (.orange, L("로그인 필요", "Sign-in needed")) : (.green, L("연결됨", "Connected"))
        }()
        Circle().fill(color).frame(width: 7, height: 7)
            .frame(width: 10, height: 12)
            .contentShape(Rectangle())
            .help(text)
            .accessibilityLabel(text)
    }
}

// Storage: how much each chat takes, largest first, and the automatic cleanup of old backups.
// Measuring reads metadata only and runs in the background; nothing here deletes chats.
final class StorageModel: ObservableObject {
    static let shared = StorageModel()
    @Published var report: ChatStorage.Report?
    @Published var measuring = false
    @Published var cleaning = false
    @Published var note = ""
    @Published var policy = WorkspaceBackup.Policy.current {
        didSet { if policy != oldValue { WorkspaceBackup.Policy.current = policy } }
    }

    // Every chat's backups and those of deleted chats (an upper bound: clones share blocks).
    static func backups(_ report: ChatStorage.Report) -> Int64 {
        let base = WorkspaceBackup.base.path + "/"
        return report.rooms.compactMap { $0.parts[.backups]?.allocated }.reduce(0, +)
            + report.orphans.filter { $0.url.path.hasPrefix(base) }.map(\.size.allocated).reduce(0, +)
    }

    func measure() {
        guard !measuring else { return }
        measuring = true
        let chats = ChatLink.shared.conversations().map { (id: $0.id, title: $0.title, meetingOf: $0.meetingOf?.room) }
        DispatchQueue.global(qos: .utility).async {
            let report = ChatStorage.report(chats)
            DispatchQueue.main.async { self.report = report; self.measuring = false }
        }
    }

    func cleanNow() {
        guard !cleaning else { return }
        cleaning = true
        let policy = policy
        DispatchQueue.global(qos: .utility).async {
            let result = WorkspaceBackup.cleanUp(policy)
            DispatchQueue.main.async {
                self.cleaning = false
                self.note = result.removed + result.trimmed == 0 ? L("정리할 백업이 없어요.", "No backups to clean up.")
                    : L("백업 \(result.removed)개 삭제, \(result.trimmed)개 축소, 최대 \(ChatStorage.format(result.bytes)) 확보",
                        "Deleted \(result.removed) backups, trimmed \(result.trimmed), up to \(ChatStorage.format(result.bytes)) freed")
                self.measure()
            }
        }
    }
}

// In the Chat tab: the total, with the list by chat and the backup cleanup in their own resizable windows
// (the settings window is too narrow for full titles and sizes).
private struct StorageSettingsCard: View {
    @ObservedObject var storage = StorageModel.shared

    var body: some View {
        SettingsCard(title: L("저장 공간", "Storage"),
                     help: L("앱이 채팅마다 쓰는 디스크 크기예요. 백업은 원본과 블록을 나눠 쓰는 복제라 표시된 크기는 최대치예요.",
                             "Disk the app uses for chats. Backups are clones that share blocks with the originals: their size is an upper bound.")) {
            SettingsRow(title: L("전체", "Total")) {
                Text(storage.report.map { ChatStorage.format($0.total.allocated) } ?? "–").monospacedDigit()
                Spacer()
                SettingsAction(title: storage.measuring ? L("계산 중…", "Measuring…") : L("다시 계산", "Measure")) { storage.measure() }
                    .disabled(storage.measuring).frame(width: 90)
            }
            Divider()
            SettingsRow(title: L("백업", "Backups")) {
                Text(storage.report.map { ChatStorage.format(StorageModel.backups($0)) } ?? "–").monospacedDigit()
                Spacer()
            }
            Divider()
            SettingsRow(title: L("채팅방별 용량", "By chat")) {
                SettingsAction(title: L("목록 보기…", "Show List…")) { StorageWindows.shared.showList() }
            }
            Divider()
            SettingsRow(title: L("백업 자동 정리", "Backup cleanup")) {
                SettingsAction(title: L("설정…", "Settings…")) { StorageWindows.shared.showCleanup() }
            }
        }
        .onAppear { if storage.report == nil { storage.measure() } }
    }
}

// The two storage windows, made once and reused (like ChatRulesWindow).
final class StorageWindows {
    static let shared = StorageWindows()
    private var list: NSWindow?, cleanup: NSWindow?

    func showList() {
        list = list ?? make(StorageListView().frame(minWidth: 440, idealWidth: 560, minHeight: 320, idealHeight: 560),
                            title: L("채팅방별 용량", "Storage by Chat"), size: NSSize(width: 560, height: 560), resizable: true)
        bring(list)
    }
    func showCleanup() {
        cleanup = cleanup ?? make(BackupCleanupView().frame(width: 420), title: L("백업 자동 정리", "Backup Cleanup"),
                                  size: NSSize(width: 420, height: 330), resizable: false)
        bring(cleanup)
    }
    private func make<V: View>(_ view: V, title: String, size: NSSize, resizable: Bool) -> NSWindow {
        let host = NSHostingController(rootView: view)
        if !resizable { host.sizingOptions = [.preferredContentSize] }
        let w = NSWindow(contentViewController: host)
        w.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable, .miniaturizable]
        w.title = title
        w.setContentSize(size)
        w.isReleasedWhenClosed = false
        w.center()
        return w
    }
    private func bring(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct BackupCleanupView: View {
    @ObservedObject var storage = StorageModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsCard(title: L("백업 자동 정리", "Backup cleanup")) {
                SettingsRow(title: L("보관 기간", "Keep for")) {
                    Text(L("\(storage.policy.days)일", "\(storage.policy.days) days")).monospacedDigit()
                    Spacer()
                    Stepper("", value: $storage.policy.days, in: 1...90).labelsHidden()
                }
                Divider()
                SettingsRow(title: L("채팅방당 개수", "Per chat")) {
                    Text("\(storage.policy.perChat)").monospacedDigit()
                    Spacer()
                    Stepper("", value: $storage.policy.perChat, in: 1...20).labelsHidden()
                }
                Divider()
                SettingsRow(title: L("지금 백업 크기", "Backups now")) {
                    Text(storage.report.map { ChatStorage.format(StorageModel.backups($0)) } ?? "–").monospacedDigit()
                    Spacer()
                    SettingsAction(title: storage.cleaning ? L("정리 중…", "Cleaning…") : L("지금 정리", "Clean Up Now")) { storage.cleanNow() }
                        .disabled(storage.cleaning).frame(width: 110)
                }
            }
            Text((storage.note.isEmpty ? "" : storage.note + "\n")
                 + L("AI가 연결 폴더에 쓰기 전에 만드는 Undo용 백업이에요. 기간이 지나거나 개수를 넘으면 지워져요(답변이 끝날 때, 앱 시작 때, 하루 한 번). 연결 폴더마다 가장 최근 백업 하나는 남겨요. 끝난 답변의 백업은 바뀐 파일만 남겨요.",
                     "Undo backups made before AIs write to linked folders. They go once older or more than the limit (after each answer, at launch and daily). The newest backup of each linked folder stays. Finished answers keep only the files they changed."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
        }
        .padding(14)
        .font(.system(size: 12))
        .controlSize(.small)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { if storage.report == nil { storage.measure() } }
    }
}

// Every chat, largest first, with its full title and every kind of data it holds.
struct StorageListView: View {
    // "Backups 1.2 GB · Measured: 3:12 PM · 2 unreadable" (one string: the compiler took too long on it inline).
    static func measured(_ report: ChatStorage.Report) -> String {
        let backups: String = L("백업 ", "Backups ") + ChatStorage.format(StorageModel.backups(report)) + " · "
        let time: String = L("계산: ", "Measured: ") + DateFormatter.localizedString(from: report.date, dateStyle: .none, timeStyle: .short)
        let unreadable: String = report.total.unreadable > 0 ? L(" · 읽지 못한 항목 \(report.total.unreadable)개", " · \(report.total.unreadable) unreadable") : ""
        return backups + time + unreadable
    }
    @ObservedObject var storage = StorageModel.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(storage.report.map { L("전체 ", "Total ") + ChatStorage.format($0.total.allocated) } ?? "–")
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    if let report = storage.report {
                        Text(Self.measured(report))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(storage.measuring ? L("계산 중…", "Measuring…") : L("다시 계산", "Measure")) { storage.measure() }
                    .disabled(storage.measuring)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let report = storage.report {
                        ForEach(report.rooms) { room in
                            row(room.title.isEmpty ? L("(제목 없음)", "(Untitled)") : room.title, room.total.allocated, detail(room)) {
                                if let first = ChatStorage.items(room.id).first(where: { FileManager.default.fileExists(atPath: $0.1.path) }) { DataFolders.reveal(first.1) }
                            }
                            Divider()
                        }
                        if !report.orphans.isEmpty {
                            row(L("지워진 채팅의 데이터", "Data of deleted chats"), report.orphans.map(\.size.allocated).reduce(0, +),
                                L("\(report.orphans.count)개 항목", "\(report.orphans.count) items")) { DataFolders.reveal(report.orphans[0].url) }
                        }
                    }
                }
            }
            Divider()
            Text(L("디스크에 실제로 쓰는 크기예요. 백업은 원본과 블록을 나눠 쓰는 복제라 지워도 이만큼 다 비지 않을 수 있어요. 연결한 프로젝트 폴더와 CLI 계정 폴더의 대화 원본은 빠져 있어요.",
                   "Space on disk. Backups are clones that share blocks with the originals, so deleting them may free less. Linked project folders and the CLIs' own transcripts are not counted."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .font(.system(size: 12))
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { if storage.report == nil { storage.measure() } }
    }

    // Every kind with data, largest first; the backups' count and the meetings counted in.
    private func detail(_ room: ChatStorage.Room) -> String {
        var parts = ChatStorage.Kind.allCases.compactMap { kind -> (Int64, String)? in
            guard let size = room.parts[kind], size.allocated > 0 else { return nil }
            let name = kind == .backups && room.backups > 0 ? kind.title + " \(room.backups)" + L("개", "") : kind.title
            return (size.allocated, name + " " + ChatStorage.format(size.allocated))
        }.sorted { $0.0 > $1.0 }.map(\.1)
        if room.meetings > 0 { parts.append(L("회의 \(room.meetings)개 포함", "incl. \(room.meetings) meetings")) }
        return parts.joined(separator: " · ")
    }

    private func row(_ title: String, _ bytes: Int64, _ detail: String, reveal: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2).truncationMode(.tail)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ChatStorage.format(bytes)).monospacedDigit().foregroundStyle(.secondary)
                .fixedSize()
            Button(action: reveal) { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                .help(L("Finder에서 보기", "Show in Finder"))
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }
}

// One Settings window with toolbar tabs, reused.
final class SettingsWindow {
    static var wantedTab: Int?   // the next show opens this tab (2: Accounts, 4: MCP)
    private static weak var shown: SettingsWindow?
    // Settings is open on Accounts (MLXStore keeps the link card fresh only then, or while the models window is open).
    static var accountsShown: Bool { shown.map { $0.window?.isVisible == true && $0.tabs?.selectedTabViewItemIndex == 2 } ?? false }
    private var window: NSWindow?
    private var tabs: NSTabViewController?
    static let size = NSSize(width: 334, height: 420)

    private func tab<V: View>(_ content: V, symbol: String) -> NSTabViewItem {
        let size = Self.size
        let host = NSHostingController(rootView: content.frame(width: size.width, height: size.height))
        host.sizingOptions = []
        host.view.frame = NSRect(origin: .zero, size: size)
        host.preferredContentSize = size
        let item = NSTabViewItem(viewController: host)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    func updateLanguage() {
        guard let items = tabs?.tabViewItems, items.count == 6 else { return }
        for (item, title) in zip(items, [L("일반", "General"), L("모양", "Appearance"), L("계정", "Accounts"), L("채팅", "Chat"), "MCP", "Eye"]) {
            item.label = title
            item.viewController?.title = title
        }
        if let selected = tabs?.tabView.selectedTabViewItem { window?.title = selected.label }
    }

    func show(model: AppModel, discussion: Discussion) {
        if window == nil {
            let t = NSTabViewController()
            t.tabStyle = .toolbar
            t.addTabViewItem(tab(GeneralSettingsTab(model: model), symbol: "gearshape"))
            t.addTabViewItem(tab(AppearanceSettingsTab(model: model), symbol: "paintbrush"))
            t.addTabViewItem(tab(AccountsSettingsTab(model: model), symbol: "person.2"))
            t.addTabViewItem(tab(ChatSettingsTab(model: model, discussion: discussion), symbol: "bubble.left.and.bubble.right"))
            t.addTabViewItem(tab(MCPSettingsTab(model: model), symbol: "puzzlepiece.extension"))
            MainActor.assumeIsolated { t.addTabViewItem(tab(EyeSettingsTab(), symbol: "eye")) }
            tabs = t
            let w = NSWindow(contentViewController: t)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.setContentSize(Self.size)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            updateLanguage()
        }
        if let wanted = Self.wantedTab, wanted < tabs?.tabViewItems.count ?? 0 { tabs?.selectedTabViewItemIndex = wanted }
        Self.wantedTab = nil
        Self.shown = self
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// How a waiting approval reaches you outside its chat (ApprovalAlerts). The menu bar count, the banner and
// the dot in the chat list always show; these only change the macOS notification.
private struct ApprovalAlertSettingsView: View {
    @AppStorage(ApprovalAlertSettings.notifyKey, store: .app) private var notify = true
    @AppStorage(ApprovalAlertSettings.soundKey, store: .app) private var sound = false
    @AppStorage(ApprovalAlertSettings.repeatKey, store: .app) private var repeats = false

    var body: some View {
        SettingsCard(title: L("허가 요청", "Approval requests"),
                     help: L("다른 채팅이나 다른 앱을 보고 있을 때 허가 요청을 macOS 알림으로 알려요. 메뉴바 숫자와 채팅 목록의 점은 늘 보여요. 15분 안에 답하지 않으면 거절로 처리해요.",
                             "Notifies you in macOS when an approval waits while you look at another chat or app. The menu bar count and the dot in the chat list always show. Unanswered for 15 minutes counts as denied.")) {
            SettingsRow(title: L("알림", "Notify")) {
                Spacer()
                Toggle(L("알림", "Notify"), isOn: $notify).labelsHidden().toggleStyle(.switch)
            }
            Divider()
            SettingsRow(title: L("소리", "Sound")) {
                Spacer()
                Toggle(L("소리", "Sound"), isOn: $sound).labelsHidden().toggleStyle(.switch).disabled(!notify)
            }
            Divider()
            SettingsRow(title: L("5분마다 다시", "Every 5 min")) {
                Spacer()
                Toggle(L("5분마다 다시", "Every 5 min"), isOn: $repeats).labelsHidden().toggleStyle(.switch).disabled(!notify)
            }
        }
    }
}

// What the chat reads of these settings (AIChat): the same properties, nothing new.
extension AppModel: ChatSettings {}
