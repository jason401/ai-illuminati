import Foundation
import AIAccounts
import AILocalization

// Which model a cloud account answers with (Settings by AI, the Model column). Nothing saved is "Auto": no model
// option, so the CLI picks its own default as before. Per account, since plans differ in what they offer
// (a school Claude may lack a model a personal one has). A model the account cannot use fails the answer with
// the CLI's own error; there is no silent fallback.
public enum CloudModels {
    static let key = "cloudModels"   // [account id: model name]

    public static func model(_ account: Account, defaults: UserDefaults = .app) -> String? {
        guard account.provider != .ollama, let name = (defaults.dictionary(forKey: key) as? [String: String])?[account.id],
              valid(name) else { return nil }
        return name
    }

    // A call's model: a chat's pick when it is a model name, else the account's own (Settings by AI).
    public static func model(_ account: Account, picked: String?, defaults: UserDefaults = .app) -> String? {
        if account.provider != .ollama, let picked, valid(picked) { return picked }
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

    // Adds the model to a finished command line (after the workspace and stdin rewriting, which rely on positions).
    // Codex takes it as a top-level -c in front, which `exec` and `exec resume` both honor.
    static func apply(_ arguments: [String], provider: Account.Provider, model: String?) -> [String] {
        guard let model, valid(model) else { return arguments }
        switch provider {
        case .claude, .gemini: return arguments + ["--model", model]
        case .codex: return ["-c", "model=\"\(model)\""] + arguments
        case .ollama: return arguments
        }
    }

    public struct Choice: Equatable {
        public let id: String
        public let title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }

    static let claudeChoices = [Choice(id: "fable", title: "Fable"), Choice(id: "opus", title: "Opus"),
                                Choice(id: "sonnet", title: "Sonnet"), Choice(id: "haiku", title: "Haiku")]
    static let seenKey = "cloudModelsSeen"   // [account id: [pick: model id]]

    static func noteSeen(_ output: String, account: Account, picked: String?, generation: UUID? = nil,
                         defaults: UserDefaults = .app) {
        guard account.provider == .claude, let id = resolved(output) else { return }
        CloudModelCatalog.shared.recordSeen(id, account: account, picked: picked, generation: generation, defaults: defaults)
    }

    // Catalog changes are delivered on the main queue for both Mac pickers.
    public static let catalogChanged = Notification.Name("CloudModelCatalogChanged")

    static func catalogDidChange() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: catalogChanged, object: nil) }
    }

    public static func choices(_ account: Account) -> [Choice] {
        switch account.provider {
        case .claude: return claudeChoices.map { Choice(id: $0.id, title: choiceTitle(account, id: $0.id, fallback: $0.title)) }
        case .codex, .gemini: return (CloudModelCatalog.shared.read(account).entries ?? []).map { Choice(id: $0.id, title: $0.title) }
        case .ollama: return []
        }
    }

    public static func choiceTitle(_ account: Account, id: String, fallback: String) -> String {
        guard account.provider == .claude, let version = seen(account, picked: id) else { return fallback }
        return seenTitle(version, picked: id)
    }

    public static func catalogStatus(_ account: Account) -> (message: String?, refreshing: Bool, hasList: Bool) {
        guard account.provider == .codex || account.provider == .gemini else { return (nil, false, account.provider == .claude) }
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

    public static func refreshCatalog(_ account: Account, force: Bool = false) {
        CloudModelCatalog.shared.refresh(account, force: force)
    }

    public static func loginChanged(_ account: Account, signingIn: Bool, refresh: Bool = false) {
        CloudModelCatalog.shared.loginChanged(account, signingIn: signingIn, refresh: refresh)
    }

    static func seen(_ account: Account, picked: String?, defaults: UserDefaults = .app) -> String? {
        (defaults.dictionary(forKey: seenKey) as? [String: [String: String]])?[account.id]?[picked ?? ""]
    }

    // The model of the first assistant message or the init line in Claude's stream-json output.
    static func resolved(_ output: String) -> String? {
        for line in output.split(separator: "\n") where line.contains("\"model\"") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let name = (json["type"] as? String == "system" ? json["model"] : (json["message"] as? [String: Any])?["model"]) as? String
            if let name, valid(name), name.hasPrefix("claude-") { return name }
        }
        return nil
    }

    // The model one answer ran on, only when the CLI's output names it (never the pick or an earlier answer's).
    // Only from JSON event output (`events`): plain output is the answer itself, which may hold any JSON.
    // Claude stream-json or Codex assistant events. Gemini uses its exact conversation log below.
    static func reported(_ output: String, provider: Account.Provider, events: Bool) -> String? {
        guard events else { return nil }
        if provider == .claude { return resolved(output) }
        guard provider == .codex else { return nil }
        var found: String?
        for line in output.split(separator: "\n") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let type = json["type"] as? String
            let item = json["item"] as? [String: Any]
            if type == "turn.started" || (type == "item.completed" && item?["type"] as? String == "agent_message") {
                // Reset on a later answer with no model: an earlier step's model may have changed.
                found = (json["model"] ?? item?["model"]) as? String
            }
        }
        return found.flatMap { valid($0) ? $0 : nil }
    }

    // The one Codex thread / agy conversation this process named, else nil.
    static func session(_ output: String, provider: Account.Provider) -> String? {
        guard provider == .codex || provider == .gemini else { return nil }
        return session(output.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }, provider: provider)
    }
    static func session(_ events: [[String: Any]], provider: Account.Provider) -> String? {
        let ids = Set(events.compactMap { event -> String? in
            if provider == .codex, event["type"] as? String == "thread.started" { return event["thread_id"] as? String }
            if provider == .gemini, ["system", "result"].contains(event["type"] as? String ?? "") { return event["session_id"] as? String }
            if provider == .gemini { return GeminiEvents.conversation(event) }
            return nil
        })
        guard ids.count == 1, let id = ids.first, UUID(uuidString: id) != nil else { return nil }
        return id
    }

    // Bind to the ID emitted by this process, never the newest log. Gemini starts a new conversation;
    // resumed Codex sessions identify the model only through this invocation's turn_context.
    static func logged(_ output: String, provider: Account.Provider, home: String, since: Date, directory: String) -> String? {
        let events = output.split(separator: "\n").compactMap { line in
            try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }
        guard let id = session(events, provider: provider) else { return nil }
        let root = URL(fileURLWithPath: home)
        if provider == .gemini {
            let file = root.appendingPathComponent(id + "/.system_generated/logs/transcript.jsonl")
            guard let rows = logRows(file) else { return nil }
            let replies = rows.filter { $0["type"] as? String == "PLANNER_RESPONSE" }
            guard let last = replies.last, let model = last["model"] as? String, valid(model) else { return nil }
            return model
        }
        guard provider == .codex else { return nil }
        var matches: [URL] = []
        for folder in ["sessions", "archived_sessions"] {
            guard let walk = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walk where file.lastPathComponent.lowercased().hasSuffix(id.lowercased() + ".jsonl") { matches.append(file) }
        }
        guard matches.count == 1, let rows = logRows(matches[0]),
              let meta = rows.first(where: { $0["type"] as? String == "session_meta" })?["payload"] as? [String: Any],
              (meta["id"] as? String)?.lowercased() == id.lowercased(), let cwd = meta["cwd"] as? String,
              URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == URL(fileURLWithPath: directory).resolvingSymlinksInPath().path else { return nil }
        let turns = rows.filter { row in
            guard row["type"] as? String == "turn_context", let stamp = row["timestamp"] as? String,
                  let date = logDate(stamp) else { return false }
            return date >= since
        }
        // More than one new turn could be concurrent resumes of the same thread: attribute neither.
        guard turns.count == 1, let payload = turns[0]["payload"] as? [String: Any],
              let model = payload["model"] as? String, valid(model) else { return nil }
        return model
    }

    private static func logDate(_ value: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: value) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: value)
    }

    private static func logRows(_ file: URL) -> [[String: Any]]? {
        // Model lookup must not load multi-GB histories. Keep the current tail plus session_meta's first line.
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let limit: UInt64 = 4 * 1024 * 1024
        try? handle.seek(toOffset: 0)
        let head = (try? handle.read(upToCount: 65536)) ?? Data()
        let offset = size > limit ? size - limit : 0
        guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: Int(limit)) else { return nil }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if offset > 0 {
            lines.removeFirst() // partial first line
            if let first = String(decoding: head, as: UTF8.self).components(separatedBy: "\n").first { lines.insert(first, at: 0) }
        }
        var rows: [[String: Any]] = []
        for line in lines where !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            rows.append(row)
        }
        return rows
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

    // Codex advertises effort IDs with each model. Keep familiar levels ranked and accept new IDs as offered.
    private static let codexRank = ["none", "minimal"] + all

    private static func accepts(_ level: String, provider: Account.Provider) -> Bool {
        if provider != .codex { return all.contains(level) }
        return level.range(of: #"\A[a-z][a-z0-9_-]{0,39}\z"#, options: .regularExpression) != nil
    }

    private static func orderedCodexEfforts(_ efforts: [String]) -> [String] {
        let offered = efforts.filter { accepts($0, provider: .codex) }
        var listed = Set(codexRank)
        return codexRank.filter(offered.contains) + offered.filter { listed.insert($0).inserted }
    }

    public static func picked(_ account: Account, defaults: UserDefaults = .app) -> String? {
        guard account.provider != .ollama, let level = (defaults.dictionary(forKey: key) as? [String: String])?[account.id],
              accepts(level, provider: account.provider) else { return nil }
        return level
    }

    public static func set(_ level: String?, for account: Account, defaults: UserDefaults = .app) {
        var saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        saved[account.id] = level.flatMap { accepts($0, provider: account.provider) ? $0 : nil }
        defaults.set(saved, forKey: key)
    }

    // What this account's model takes, checked 2026-11-22: Claude Code takes all five on every model (the server may
    // lower xhigh and max); agy's default model (Gemini 4 Neon) refuses max; Codex lists each model's levels in its
    // cache (some add ultra). A Gemini model picked by name holds its own level: none.
    // `model`: the model the call runs on when a chat picked one (else the account's own).
    public static func levels(for account: Account, model picked: String? = nil, defaults: UserDefaults = .app) -> [String] {
        let chosen = CloudModels.model(account, picked: picked, defaults: defaults)
        switch account.provider {
        case .claude: return Array(all.prefix(5))
        case .gemini: return chosen == nil ? Array(all.prefix(4)) : []
        case .codex:
            let state = CloudModelCatalog.shared.read(account)
            let entries = state.entries ?? (state.failure == .signedOut || state.failure == .restricted || state.signingIn
                || (account.dir == nil && AccountStore.home != ToolHome.path) ? []
                : CloudModels.codexCache(account, after: state.loginStarted, includeHidden: true))
            let model = chosen ?? codexConfigModel(account) ?? entries.first(where: { $0.isDefault == true })?.id
            if let model, let supported = entries.first(where: { $0.id == model })?.efforts {
                return orderedCodexEfforts(supported)
            }
            let known = entries.compactMap(\.efforts).flatMap { $0 }
            return known.isEmpty ? Array(all.prefix(5)) : orderedCodexEfforts(known)
        case .ollama: return []
        }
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
        let order = account.provider == .codex ? codexRank : all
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

    // The model Codex runs on Auto: its config file's top-level `model = "…"`, when there is one.
    static func codexConfigModel(_ account: Account) -> String? {
        guard account.dir != nil || AccountStore.home == ToolHome.path else { return nil }
        guard let text = try? String(contentsOfFile: account.codexHome + "/config.toml", encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { return nil }   // tables start: no top-level model
            guard let match = line.range(of: #"^model\s*=\s*"([^"]+)"$"#, options: .regularExpression) else { continue }
            let name = line[match].split(separator: "\"").dropFirst().first.map(String.init)
            return name.flatMap { CloudModels.valid($0) ? $0 : nil }
        }
        return nil
    }

    // Like CloudModels.apply, on the finished command line. agy refuses --effort next to a picked model, whose name
    // already holds its level ("gemini-3.8-flash-low") or which has none (Orchestrator): the model decides then.
    static func apply(_ arguments: [String], provider: Account.Provider, level: String?, model: String?) -> [String] {
        guard let level, accepts(level, provider: provider) else { return arguments }
        switch provider {
        case .claude: return arguments + ["--effort", level]
        case .codex: return ["-c", "model_reasoning_effort=\"\(level)\""] + arguments
        case .gemini: return model == nil ? arguments + ["--effort", level] : arguments
        case .ollama: return arguments
        }
    }
}
