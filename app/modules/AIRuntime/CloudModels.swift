import Foundation
import AIAccounts
import AILocalization
import AIModels

// Which model a cloud account answers with (Settings by AI, the Model column). Nothing saved is "Auto": no model
// option, so the CLI picks its own default as before. Per account, since plans differ in what they offer
// (a school Claude may lack a model a personal one has). A model the account cannot use fails the answer with
// the CLI's own error; there is no silent fallback.
public enum CloudModels {
    static let key = "cloudModels"   // [account id: model name]

    public static func model(_ account: Account, defaults: UserDefaults = .app) -> String? {
        guard !account.isLocal, let name = (defaults.dictionary(forKey: key) as? [String: String])?[account.id],
              valid(name) else { return nil }
        return name
    }

    // A call's model: a chat's pick when it is a model name, else the account's own (Settings by AI).
    public static func model(_ account: Account, picked: String?, defaults: UserDefaults = .app) -> String? {
        if !account.isLocal, let picked, valid(picked) { return picked }
        return model(account, defaults: defaults)
    }

    public static func set(_ name: String?, for account: Account, defaults: UserDefaults = .app) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, valid(name) { all[account.id] = name } else { all[account.id] = nil }
        defaults.set(all, forKey: key)
    }

    // A model name, never an option: letters first, then only name characters ("opus[1m]", "gpt-6.1-sol").
    public static func valid(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/\[\]-]{0,79}$"#, options: .regularExpression) != nil
    }

    // Adds the model to a finished command line, where the provider's CLI takes it (CLIAdapter.withModel).
    static func apply(_ arguments: [String], provider: Account.Provider, model: String?) -> [String] {
        guard let model, valid(model), let cli = CLIAdapters.adapter(provider) else { return arguments }
        return cli.withModel(arguments, model: model)
    }

    public struct Choice: Equatable {
        public let id: String
        public let title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }

    static let seenKey = "cloudModelsSeen"   // [account id: [pick: model id]]

    static func noteSeen(_ output: String, account: Account, picked: String?, generation: UUID? = nil,
                         defaults: UserDefaults = .app) {
        guard account.provider.traits.catalog == .fixed,
              let id = CLIAdapters.adapter(account.provider)?.outputModel(output, events: true) else { return }
        CloudModelCatalog.shared.recordSeen(id, account: account, picked: picked, generation: generation, defaults: defaults)
    }

    // Catalog changes are delivered on the main queue for both Mac pickers.
    public static let catalogChanged = Notification.Name("CloudModelCatalogChanged")

    static func catalogDidChange() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: catalogChanged, object: nil) }
    }

    public static func choices(_ account: Account) -> [Choice] {
        switch account.provider.traits.catalog {
        case .fixed:
            return (CLIAdapters.adapter(account.provider)?.fixedModels ?? []).map { Choice(id: $0.id, title: choiceTitle(account, id: $0.id, fallback: $0.title)) }
        case .appServer, .list: return (CloudModelCatalog.shared.read(account).entries ?? []).map { Choice(id: $0.id, title: $0.title) }
        case .disk: return []
        }
    }

    public static func choiceTitle(_ account: Account, id: String, fallback: String) -> String {
        guard account.provider.traits.catalog == .fixed, let version = seen(account, picked: id) else { return fallback }
        return seenTitle(version, picked: id)
    }

    public static func catalogStatus(_ account: Account) -> (message: String?, refreshing: Bool, hasList: Bool) {
        let catalog = account.provider.traits.catalog
        guard catalog == .appServer || catalog == .list else { return (nil, false, catalog == .fixed) }
        let state = CloudModelCatalog.shared.read(account)
        let hasList = state.entries != nil
        if state.signingIn { return (L("로그인 중…", "Signing in…"), false, false) }
        if state.ticket != nil { return (L("모델 목록 확인 중…", "Checking models…"), true, hasList) }
        switch state.failure {
        case .signedOut: return (L("다시 로그인 필요", "Sign in again"), false, hasList)
        case .restricted: return (L("계정에서 모델 목록에 접근할 수 없어요", "Model list access is restricted"), false, hasList)
        case .unavailable:
            if let checked = state.checked {
                let time = checked.formatted(date: .abbreviated, time: .shortened)
                return (L("이전 목록 · 마지막 확인 \(time)", "Previous list · Last checked \(time)"), false, hasList)
            }
            return (L("모델 목록을 확인하지 못했어요", "Could not check models"), false, hasList)
        case nil:
            return (state.entries?.isEmpty == true ? L("선택할 수 있는 모델이 없어요", "No models available") : nil, false, hasList)
        }
    }

    /// catalogStatus's cases as a value: a fixed list is always `.ok`.
    static func catalogState(_ account: Account) -> ModelListState {
        let catalog = account.provider.traits.catalog
        guard catalog == .appServer || catalog == .list else { return .ok }
        let state = CloudModelCatalog.shared.read(account)
        if state.signingIn { return .signingIn }
        if state.ticket != nil { return .reading }
        switch state.failure {
        case .signedOut: return .signedOut
        case .restricted: return .restricted
        case .unavailable: return .stale(checked: state.checked)
        case nil: return state.entries?.isEmpty == true ? .empty : .ok
        }
    }

    public static func refreshCatalog(_ account: Account, force: Bool = false) {
        CloudModelCatalog.shared.refresh(account, force: force)
    }

    public static func loginChanged(_ account: Account, signingIn: Bool, refresh: Bool = false) {
        CloudModelCatalog.shared.loginChanged(account, signingIn: signingIn, refresh: refresh)
    }

    static func seen(_ account: Account, picked: String?, defaults: UserDefaults = .app) -> String? {
        (defaults.dictionary(forKey: seenKey) as? [String: [String: String]])?[account.id]?[picked ?? ""]
    }

    // "claude-fable-5-1" → "Fable 5.1", "claude-haiku-4-5-20251001" → "Haiku 4.5", "claude-opus-5-5[1m]" → "Opus 5.5 [1m]".
    static func versionTitle(_ id: String) -> String {
        var name = id.hasPrefix("claude-") ? String(id.dropFirst(7)) : id
        var tail = ""
        if let bracket = name.firstIndex(of: "[") { tail = " " + name[bracket...]; name = String(name[..<bracket]) }
        let parts = name.split(separator: "-").map(String.init)
        let words = parts.filter { Int($0) == nil }, numbers = parts.filter { Int($0) != nil && $0.count < 8 }
        guard !words.isEmpty, !numbers.isEmpty else { return id }
        return words.map(\.capitalized).joined(separator: " ") + " " + numbers.joined(separator: ".") + tail
    }

    // What the menu shows for a pick that ran on `id`: a typed option such as "[1m]" stays visible even when the
    // stream names only the base model.
    static func seenTitle(_ id: String, picked: String?) -> String {
        let title = versionTitle(id)
        guard let picked, let bracket = picked.firstIndex(of: "["), !title.hasSuffix(String(picked[bracket...])) else { return title }
        return title + " " + picked[bracket...]
    }

    // The CLI cache is the compatibility path for old app-server builds.
    static func codexCache(_ account: Account, after loginStarted: Date? = nil,
                           includeHidden: Bool = false) -> [CloudModelCatalog.Entry] {
        let path = account.codexHome + "/models_cache.json"
        if let loginStarted {
            guard let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  modified >= loginStarted else { return [] }
        }
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else { return [] }
        var ids = Set<String>()
        return models.compactMap { model in
            guard let slug = model["slug"] as? String, valid(slug),
                  includeHidden || (model["visibility"] as? String ?? "list") == "list", ids.insert(slug).inserted else { return nil }
            let efforts = (model["supported_reasoning_levels"] as? [Any])?.compactMap {
                ($0 as? [String: Any])?["effort"] as? String ?? $0 as? String
            }
            return CloudModelCatalog.Entry(id: slug, title: model["display_name"] as? String ?? slug, efforts: efforts)
        }
    }

    // agy prints "id<TAB>name" after a status line. Any malformed model row invalidates the catalog.
    static func parseGemini(_ output: String) -> [Choice] {
        var choices: [Choice] = [], ids = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) where line.contains("\t") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, valid(parts[0]), !parts[1].isEmpty else { return [] }
            if ids.insert(parts[0]).inserted { choices.append(Choice(id: parts[0], title: parts[1])) }
        }
        return choices
    }
}

// How hard a cloud account thinks (Settings by AI, the Thinking column). Nothing saved is "Auto": medium for chats,
// high for important work (`RunConditions.thinkHard`: project work and TODOs, review, meetings, several views, votes,
// ask_ai) and xhigh for big work (`thinkHarder`: a TODO retried, helped, or the finish of an hour-long split). Auto
// never picks low (user decisions 2026-11-22). A pick may be any level the account's model takes (`levels(for:)`).
// Medium is passed even where the CLI's default is it: Codex reads low from a config file or a model's default.
public enum CloudEffort {
    static let key = "cloudEfforts"   // [account id: level]
    public static let all = ["low", "medium", "high", "xhigh", "max", "ultra"]   // lowest first

    // A level name the provider's CLI takes (Codex accepts new IDs as its models offer them: CodexCLI.takes).
    private static func accepts(_ level: String, provider: Account.Provider) -> Bool {
        CLIAdapters.adapter(provider)?.takes(effort: level) ?? all.contains(level)
    }

    public static func picked(_ account: Account, defaults: UserDefaults = .app) -> String? {
        guard !account.isLocal, let level = (defaults.dictionary(forKey: key) as? [String: String])?[account.id],
              accepts(level, provider: account.provider) else { return nil }
        return level
    }

    public static func set(_ level: String?, for account: Account, defaults: UserDefaults = .app) {
        var saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        saved[account.id] = level.flatMap { accepts($0, provider: account.provider) ? $0 : nil }
        defaults.set(saved, forKey: key)
    }

    // What this account's model takes, as its CLI says (CLIAdapter.effortLevels; checked 2026-11-22). A Gemini model
    // picked by name holds its own level: none. `model`: the model the call runs on when a chat picked one (else the
    // account's own).
    public static func levels(for account: Account, model picked: String? = nil, defaults: UserDefaults = .app) -> [String] {
        let chosen = CloudModels.model(account, picked: picked, defaults: defaults)
        return CLIAdapters.adapter(account.provider)?.effortLevels(account, model: chosen) ?? []
    }

    // The level a call is given: the pick or Auto's, lowered to the highest the model takes (a level it lacks fails
    // the answer). None for local models and for Gemini with a picked model (see apply).
    // `picked`: a chat's own level, before the account's; `model`: the model the call runs on (CloudModels.model(_:picked:)).
    public static func level(_ account: Account, hard: Bool, harder: Bool = false, picked chat: String? = nil, model: String? = nil,
                             defaults: UserDefaults = .app) -> String? {
        let offered = levels(for: account, model: model, defaults: defaults)
        guard !offered.isEmpty else { return nil }
        let auto = harder ? "xhigh" : hard ? "high" : "medium"
        let wanted = chat.flatMap { accepts($0, provider: account.provider) ? $0 : nil } ?? picked(account, defaults: defaults) ?? auto
        if offered.contains(wanted) { return wanted }
        let order = CLIAdapters.adapter(account.provider)?.effortOrder ?? all
        let rank = order.firstIndex(of: wanted) ?? order.firstIndex(of: auto)!
        return offered.last { level in order.firstIndex(of: level).map { $0 <= rank } ?? false } ?? offered.first
    }

    // A level as the menus show it (Settings by AI and the chat's message box); nil is Auto.
    public static func title(_ level: String?) -> String {
        switch level {
        case "none": return L("없음", "None")
        case "minimal": return L("최소", "Minimal")
        case "low": return L("낮음", "Low")
        case "medium": return L("중간", "Medium")
        case "high": return L("높음", "High")
        case "xhigh": return L("아주 높음", "Extra high")
        case "max": return L("최대", "Max")
        case "ultra": return L("울트라", "Ultra")
        default: return level ?? L("자동", "Auto")
        }
    }

    // Like CloudModels.apply, on the finished command line, where the provider's CLI takes it (CLIAdapter.withEffort:
    // agy takes none next to a picked model).
    static func apply(_ arguments: [String], provider: Account.Provider, level: String?, model: String?) -> [String] {
        guard let level, accepts(level, provider: provider), let cli = CLIAdapters.adapter(provider) else { return arguments }
        return cli.withEffort(arguments, level: level, model: model)
    }
}
