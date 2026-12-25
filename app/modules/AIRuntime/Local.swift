import Foundation
import AIAccounts
import AILocalization
import AIModels

// Models on this Mac, through Ollama (https://ollama.com); models Ollama cannot run go through LocalServer.swift. Any Ollama model can be an entry in Accounts: picked in
// the Ollama models window (a recommended list kept in app/resources/local_models.json and refreshed from GitHub,
// every model on ollama.com, or a name typed in), downloaded and deleted there. The first two entries (Gemma 4 E4B
// and 12B) keep their old ids so their chats and order stay. Only one model is ever in memory: answers take turns
// (one at a time across all chats) and the others are unloaded before one loads. No account, key or usage limit:
// the app talks to Ollama on 127.0.0.1:11434 and nothing leaves the Mac. In plain chat it answers when called with
// @, and when every cloud account is out of usage; it also votes. It reads linked files through the app (the
// workspace_reads requests) and cannot change files or search the web.
public enum LocalModel {
    public struct Variant: Equatable {
        public let id: String       // the account's id
        public let model: String    // Ollama's name
        public let title: String
        public init(id: String, model: String, title: String) { self.id = id; self.model = model; self.title = title }
    }
    // Entries made before any Ollama model could be picked: their ids say which model they are.
    public static let legacy = [
        Variant(id: "ollama-local", model: "gemma4:e4b", title: "Gemma 4 E4B"),
        Variant(id: "ollama-12b", model: "gemma4:12b", title: "Gemma 4 12B"),
    ]
    public static func variant(_ account: Account) -> Variant {
        if account.server != nil { return Variant(id: account.id, model: account.model ?? "", title: LocalServer.title(for: account.model ?? account.name)) }
        if let model = account.model { return Variant(id: account.id, model: model, title: title(for: model)) }
        return legacy.first { $0.id == account.id } ?? legacy[0]
    }
    static func id(for model: String) -> String {
        legacy.first { same($0.model, model) }?.id ?? "ollama:" + normalized(model)
    }
    public static func account(for model: String) -> Account {
        let title = title(for: model)
        return Account(id: id(for: model), provider: .ollama, name: L("\(title) (내 Mac)", "\(title) (this Mac)"), dir: nil, model: normalized(model))
    }

    // "qwen3" means "qwen3:latest"; Ollama may list a model with a longer tag ("gemma4:e4b-it-q4").
    public static func normalized(_ name: String) -> String {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains(":") ? lower : lower + ":latest"
    }
    public static func same(_ a: String, _ b: String) -> Bool { normalized(a) == normalized(b) }
    public static func matches(_ listed: String, _ model: String) -> Bool {
        same(listed, model) || listed.lowercased().hasPrefix(normalized(model) + "-")
    }

    // The recommended list's name, else "qwen3:8b" → "Qwen3 8B".
    public static func title(for model: String) -> String {
        if let entry = catalog.first(where: { same($0.name, model) }) { return entry.title }
        let parts = model.split(separator: ":", maxSplits: 1).map(String.init)
        var base = parts[0].split(separator: "/").last.map(String.init) ?? parts[0]
        base = base.prefix(1).uppercased() + base.dropFirst()
        guard parts.count == 2, parts[1] != "latest" else { return base }
        return base + " " + parts[1].uppercased()
    }

    public static var server = URL(string: "http://127.0.0.1:11434")!   // tests point this at a fake server
    static var registry = URL(string: "https://registry.ollama.ai")!
    static var library = URL(string: "https://ollama.com/library")!
    static var catalogURL = URL(string: "https://raw.githubusercontent.com/jason401/ai-illuminati/stable/app/resources/local_models.json")!

    // Set from the menu bar or Settings by AI (on/off) and Settings → Accounts (how long it stays in memory after a reply).
    public static var enabled: Bool { UserDefaults.app.object(forKey: "localEnabled") as? Bool ?? true }
    public static let keepAliveChoices = [0, 2, 5, 10]   // minutes; 0 = unload right after the reply
    public static var keepAlive: Int {
        guard let value = UserDefaults.app.object(forKey: "localKeepAlive") as? Int, keepAliveChoices.contains(value) else { return 5 }
        return value
    }
    // What a model on this Mac gets. A small model copies the full instruction's JSON and tags into its reply (measured on
    // Raon-1 nano and Gemma 4 E4B), so by size (LocalTuning.swift) small and medium get a short chat prompt with the saved
    // facts (AIChat's Discussion.briefPrompt) and then no file-reading protocol either; large gets the full one.
    // Since Illuminati (2026-12-03) there is no choice per model; the old `localPrompt` key is no longer read.
    public enum Prompt: String, CaseIterable { case auto, full, facts, brief }
    public static func prompt(_ account: Account) -> Prompt { account.isLocal ? .auto : .full }
    public static func keepAliveName(_ minutes: Int) -> String {
        minutes == 0 ? L("답 끝나면 바로", "Right after each reply") : L("\(minutes)분", "\(minutes) min")
    }
    // A two-Mac model takes long to load (its other part may come over the cable), so it stays longer: the time starts
    // again after each reply, and meanwhile other local models wait (LocalServer.pairBlock).
    public static let pairKeepAliveChoices = [10, 30, 60]
    public static var pairKeepAlive: Int {
        guard let value = UserDefaults.app.object(forKey: "localPairKeepAlive") as? Int, pairKeepAliveChoices.contains(value) else { return 30 }
        return value
    }

    // MARK: Which models, and which fit this Mac

    // One model of the recommended list.
    public struct Entry: Codable, Equatable {
        public let name: String
        public let title: String
        public let sizeGB: Double   // download
        public var vision: Bool?
        var tier: String?   // LocalModel.Tier's raw value, when the size in the name misleads
        var note: String?
        var noteKo: String?
        public var summary: String { (L(noteKo ?? note ?? "", note ?? "")) }
    }
    private struct CatalogFile: Codable { let version: Int; let models: [Entry] }

    static func decodeCatalog(_ data: Data) -> [Entry]? {
        guard let file = try? JSONDecoder().decode(CatalogFile.self, from: data), !file.models.isEmpty else { return nil }
        return file.models
    }
    static var cachedCatalog: URL { URL(fileURLWithPath: AccountStore.supportDir + "/local_models.json") }
    static var bundledCatalog: URL? {
        let base = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL
        return base?.appendingPathComponent("local_models.json")
    }
    // The last list fetched from GitHub, else the one the app was built with. Behind a lock: refreshCatalog writes it
    // on a background queue while screens read it on the main thread, and an unguarded swap freed the old array
    // under a reader (crash 2026-12-02, swift_deallocClassInstance in refreshCatalog).
    private static let catalogLock = NSLock()
    private static var storedCatalog: [Entry] = {
        for url in [cachedCatalog, bundledCatalog].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let list = decodeCatalog(data) { return list }
        }
        return []
    }()
    public static var catalog: [Entry] {
        get { catalogLock.lock(); defer { catalogLock.unlock() }; return storedCatalog }
        set { catalogLock.lock(); storedCatalog = newValue; catalogLock.unlock() }
    }

    // Fetches the latest recommended list (new models need no new app). Keeps the current one when offline.
    public static func refreshCatalog(timeout: TimeInterval = 8) -> Bool {
        guard let data = fetch(URLRequest(url: catalogURL), timeout: timeout), let list = decodeCatalog(data) else { return false }
        try? FileManager.default.createDirectory(atPath: AccountStore.supportDir, withIntermediateDirectories: true)
        try? data.write(to: cachedCatalog, options: .atomic)
        catalog = list
        return true
    }

    public enum Fit: Int, Comparable {
        case good, tight, tooBig
        public static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .good: return L("잘 돌아가요", "Runs well")
            case .tight: return L("빠듯해요 (다른 앱을 닫아야 할 수 있음)", "Tight (may need other apps closed)")
            case .tooBig: return L("이 Mac에는 너무 커요", "Too big for this Mac")
            }
        }
    }
    public static var memoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }
    // Memory while answering: the weights plus room for a 32K conversation (rough, but right in size).
    public static func memoryNeed(downloadGB: Double) -> Double { downloadGB * 1.1 + 1.5 }
    // macOS lets the GPU use roughly two thirds to three quarters of memory, and the Mac needs the rest.
    public static func fit(downloadGB: Double, memoryGB: Double = memoryGB) -> Fit {
        let need = memoryNeed(downloadGB: downloadGB)
        if need <= memoryGB * 0.55 { return .good }
        return need <= memoryGB * 0.75 ? .tight : .tooBig
    }

    // A size as ollama.com shows it ("8b", "0.6b", "270m", "e4b", "16x17b") → about how many GB to download.
    public static func estimatedGB(_ tag: String) -> Double? {
        var text = tag.lowercased()
        if text.hasPrefix("e") { text.removeFirst() }
        var factor = 1.0
        if let x = text.firstIndex(of: "x"), let n = Double(text[..<x]) { factor = n; text = String(text[text.index(after: x)...]) }
        let unit = text.last
        guard unit == "b" || unit == "m", let number = Double(text.dropLast()) else { return nil }
        let billions = factor * (unit == "m" ? number / 1000 : number)
        return ((billions * 0.65 + 0.3) * 10).rounded() / 10
    }

    // One model family on ollama.com/library, with its sizes.
    public struct LibraryModel: Equatable {
        public let name: String
        public let summary: String
        public let capabilities: [String]
        public let sizes: [String]
    }
    // Reads the model cards of ollama.com/library. Ollama has no API for the list, so a page that changes shape
    // just yields nothing (the recommended list and typed names still work). Cloud-only and embedding models are
    // left out: they cannot chat on this Mac.
    static func parseLibrary(_ html: String) -> [LibraryModel] {
        let cards = html.components(separatedBy: "href=\"/library/").dropFirst()
        var seen = Set<String>()
        return cards.compactMap { card in
            guard let end = card.firstIndex(of: "\"") else { return nil }
            let name = String(card[..<end])
            guard !name.isEmpty, !name.contains("/"), !name.contains(":"), seen.insert(name).inserted else { return nil }
            let badges = matches(#"<span\s+class="inline-flex[^"]*"\s*>([^<]*)</span>"#, in: card)
            let sizes = badges.filter { estimatedGB($0) != nil }
            let capabilities = badges.filter { !sizes.contains($0) }
            guard !sizes.isEmpty, !capabilities.contains("embedding") else { return nil }
            let summary = matches(#"<p class="max-w-lg[^"]*">([^<]*)</p>"#, in: card).first ?? ""
            return LibraryModel(name: name, summary: decodeEntities(summary), capabilities: capabilities, sizes: sizes)
        }
    }
    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } }
    }
    private static func decodeEntities(_ text: String) -> String {
        [("&amp;", "&"), ("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    public static func fetchLibrary(timeout: TimeInterval = 10) -> [LibraryModel] {
        guard let data = fetch(URLRequest(url: library), timeout: timeout), let html = String(data: data, encoding: .utf8) else { return [] }
        return parseLibrary(html)
    }

    // The exact download size, from the registry `ollama pull` itself uses. nil when the model does not exist.
    public static func downloadGB(_ model: String, timeout: TimeInterval = 8) -> Double? {
        let parts = normalized(model).split(separator: ":", maxSplits: 1).map(String.init)
        let path = parts[0].contains("/") ? parts[0] : "library/" + parts[0]
        var request = URLRequest(url: registry.appendingPathComponent("v2/\(path)/manifests/\(parts[1])"))
        request.setValue("application/vnd.docker.distribution.manifest.v2+json", forHTTPHeaderField: "Accept")
        guard let data = fetch(request, timeout: timeout),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = json["layers"] as? [[String: Any]], !layers.isEmpty else { return nil }
        let bytes = layers.compactMap { ($0["size"] as? NSNumber)?.doubleValue }.reduce(0, +)
        return bytes / 1e9
    }

    // The body of a 200 reply, or nil.
    static func fetch(_ request: URLRequest, timeout: TimeInterval) -> Data? {
        var request = request
        request.timeoutInterval = timeout
        let done = DispatchSemaphore(value: 0)
        var body: Data?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { body = data }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 1)
        return body
    }

    // MARK: Memory

    // `server`: a local server the app started (`account` is its entry); `mlx`/`pair`: an MLX run, on one Mac or two.
    public struct Loaded: Equatable {
        public var name: String; public var title: String; public var bytes: Int64; public var until: Date?
        public var server = false, mlx = false, pair = false
        public var account: String?
        // The engine tag the menu and the chat show beside the name.
        public var engine: String { !server ? "Ollama" : pair ? "MLX ×2" : mlx ? "MLX" : L("서버", "Server") }
        // This entry's model is the one in memory.
        // Illuminati with no model picked: any model on this Mac is its.
        public func isFor(_ entry: Account) -> Bool {
            guard entry.isLocal else { return false }
            if Illuminati.unresolved(entry) { return true }
            if entry.server != nil { return server && (account.map { $0 == LocalServer.entryID(entry) } ?? (name == entry.model)) }
            return !server && LocalModel.matches(name, LocalModel.variant(entry).model)
        }
    }
    // An entry's name for the menu and the chat: "(this Mac)" and "· two Macs" go, the engine tag says them.
    public static func shortName(_ account: Account) -> String {
        var rest = account.name
        for tail in ["(내 Mac)", "(this Mac)", "· 두 대", "· two Macs"] where rest.hasSuffix(tail) {
            rest = String(rest.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
        }
        return rest.isEmpty ? account.name : rest
    }
    // The engine an entry runs on: Ollama, the MLX helper on one Mac or two, or another local server.
    // Illuminati with nothing in memory has no engine yet: it picks one (Ollama or MLX) per answer.
    public static func engine(_ account: Account) -> String {
        if Illuminati.unresolved(account) { return LocalWatch.shared.loaded?.engine ?? L("자동", "Auto") }
        return account.server == nil ? "Ollama" : MLXCluster.isPair(account) ? "MLX ×2" : MLXCluster.isMLX(account) ? "MLX" : L("서버", "Server")
    }

    // A local model is answering (from taking the turn until its reply ends): the menu and the chat say "answering".
    private static var answeringCount = 0
    private static let answeringLock = NSLock()
    public static var answering: Bool { answeringLock.lock(); defer { answeringLock.unlock() }; return answeringCount > 0 }
    static func answering(_ on: Bool) {
        answeringLock.lock(); answeringCount = max(0, answeringCount + (on ? 1 : -1)); answeringLock.unlock()
        LocalWatch.shared.refreshSoon()
    }

    // The model in memory now (one at most: Ollama's, or a local server the app started), how big, and until when.
    // nil when none.
    public static func loaded(timeout: TimeInterval = 0.7) -> Loaded? {
        if EyeEngine.isOn { return LocalServer.loaded() }
        return loadedModels(timeout: timeout).first ?? LocalServer.loaded()
    }

    // Every model Ollama has in memory (GET /api/ps).
    public static func loadedModels(timeout: TimeInterval = 0.7) -> [Loaded] {
        var request = URLRequest(url: server.appendingPathComponent("api/ps"))
        request.timeoutInterval = timeout
        let done = DispatchSemaphore(value: 0)
        var found: [Loaded] = []
        URLSession.shared.dataTask(with: request) { data, _, _ in
            defer { done.signal() }
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else { return }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            for entry in models {
                guard let name = entry["name"] as? String else { continue }
                let until = (entry["expires_at"] as? String).flatMap { formatter.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
                found.append(Loaded(name: name, title: title(for: name), bytes: (entry["size"] as? NSNumber)?.int64Value ?? 0, until: until))
            }
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 0.5)
        return found
    }

    // Takes models out of memory now: local servers the app started stop, and Ollama (it keeps running, about
    // 50 MB) lets go of every model but `keep`, waiting up to 10 s. Nothing happens when none is loaded.
    public static func unload(except keep: String? = nil, keepPair: Bool = false) {
        LocalServer.stopAll(keepPair: keepPair)
        unloadOllama(except: keep)
    }
    static func unloadOllama(except keep: String? = nil) {
        func other(_ name: String) -> Bool { keep.map { !matches(name, $0) } ?? true }
        let others = loadedModels().filter { other($0.name) }
        guard !others.isEmpty else { return }
        for entry in others {
            var request = URLRequest(url: server.appendingPathComponent("api/generate"))
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": entry.name, "keep_alive": 0])
            let done = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: request) { _, _, _ in done.signal() }.resume()
            _ = done.wait(timeout: .now() + 11)
        }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline && loadedModels().contains(where: { other($0.name) }) {
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    // The chat window closed: unload once no chat is answering any more (an answer under way finishes first),
    // unless the window was opened again in the meantime. A two-Mac model stays for its own keep time.
    public static func unloadWhenIdle(busy: @escaping () -> Bool, reopened: @escaping () -> Bool) {
        if reopened() { return }
        if busy() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { unloadWhenIdle(busy: busy, reopened: reopened) }
            return
        }
        DispatchQueue.global(qos: .utility).async { unload(keepPair: true) }
    }

    public static var binary: String? {
        ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama", "/Applications/Ollama.app/Contents/Resources/ollama"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // Ollama's version (GET /api/version), or nil when it is not running.
    public static func version(timeout: TimeInterval = 2) -> String? {
        guard let data = fetch(URLRequest(url: server.appendingPathComponent("api/version")), timeout: timeout) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["version"] as? String
    }

    // "0.40.14" against "0.40.0", number by number; a suffix such as "-rc1" is ignored.
    public static func atLeast(_ version: String, _ minimum: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            text.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let a = parts(version), b = parts(minimum)
        for i in 0..<max(a.count, b.count) where (i < a.count ? a[i] : 0) != (i < b.count ? b[i] : 0) {
            return (i < a.count ? a[i] : 0) > (i < b.count ? b[i] : 0)
        }
        return true
    }

    // A model that only sorts messages (Settings → Chat): it never becomes a chat account.
    public static func sortOnly(_ model: String) -> Bool {
        normalized(model).split(separator: ":").first == "strands-decider"
    }

    // Why this Mac should not get a model of this size, or nil when it can (how well it fits is shown apart).
    public static func unsuitable(downloadGB: Double = 0) -> String? {
        #if !arch(arm64)
        return L("Apple 칩 Mac에서만 쓸 수 있어요.", "Needs a Mac with Apple silicon.")
        #else
        if let missing = LocalStorage.ollamaMissingReason() { return missing }
        if let space = LocalStorage.pullSpaceFailure(downloadGB: downloadGB) { return space }
        return nil
        #endif
    }

    // A model Ollama has: its name, size on disk and what it can do (newer Ollama lists capabilities here).
    public struct Installed: Equatable {
        public let name: String
        public let bytes: Int64
        public let capabilities: [String]?
    }

    // The models Ollama has (GET /api/tags), or nil when Ollama is not running.
    public static func installed(timeout: TimeInterval = 3) -> [Installed]? {
        var request = URLRequest(url: server.appendingPathComponent("api/tags"))
        request.timeoutInterval = timeout
        let done = DispatchSemaphore(value: 0)
        var list: [Installed]?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { done.signal() }
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else { return }
            list = models.compactMap { entry in
                guard let name = entry["name"] as? String else { return nil }
                return Installed(name: name, bytes: (entry["size"] as? NSNumber)?.int64Value ?? 0, capabilities: entry["capabilities"] as? [String])
            }
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 1)
        return list
    }
    public static func installedModels(timeout: TimeInterval = 3) -> [String]? { installed(timeout: timeout)?.map(\.name) }

    public static func hasModel(_ names: [String], _ variant: Variant) -> Bool { names.contains { matches($0, variant.model) } }

    // What a model can do, read once from Ollama (POST /api/show): whether it reads pictures and how long a
    // conversation it takes. Unknown (older Ollama, model missing) counts as pictures yes, 32K.
    // `parameters`: general.parameter_count; `sampled`: the Modelfile sets its own temperature.
    // `tools`: capabilities lists "tools" (nil: Ollama did not say).
    struct Details { var vision: Bool; var contextLength: Int?; var thinking = false; var parameters: Int? = nil; var sampled = false; var tools: Bool? = nil }
    private static var detailsCache: [String: Details] = [:]
    private static let detailsLock = NSLock()
    static func cachedDetails(_ model: String) -> Details? {
        detailsLock.lock(); defer { detailsLock.unlock() }
        return detailsCache[normalized(model)]
    }
    static func details(_ model: String) -> Details {
        let key = normalized(model)
        if let known = cachedDetails(model) { return known }
        var request = URLRequest(url: server.appendingPathComponent("api/show"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model])
        guard let data = fetch(request, timeout: 5), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil else { return Details(vision: true, contextLength: nil) }
        let capabilities = json["capabilities"] as? [String]
        let info = json["model_info"] as? [String: Any] ?? [:]
        let length = info.first { $0.key.hasSuffix(".context_length") }.flatMap { ($0.value as? NSNumber)?.intValue }
        let found = Details(vision: capabilities.map { $0.contains("vision") } ?? true, contextLength: length,
                            thinking: capabilities?.contains("thinking") == true,
                            parameters: (info["general.parameter_count"] as? NSNumber)?.intValue,
                            sampled: (json["parameters"] as? String)?.contains("temperature") == true,
                            tools: capabilities.map { $0.contains("tools") })
        detailsLock.lock(); detailsCache[key] = found; detailsLock.unlock()
        return found
    }
    private static let serverLock = NSLock()
    private static var managedServer: Process?
    private static var pullingCount = 0
    static var isPulling: Bool { serverLock.lock(); defer { serverLock.unlock() }; return pullingCount > 0 }
    static func stopManagedServer() {
        serverLock.lock(); let process = managedServer; managedServer = nil; serverLock.unlock()
        if let process, process.isRunning {
            DebateCancellation.end(process)
            process.waitUntilExit()
        }
        stopRecordedServer()
    }

    // `ollama serve` outlives the app (quit, update, crash); the record lets the next launch stop it as its own
    // instead of calling it "started elsewhere".
    static var serverRecordPath: String { AccountStore.home + "/.ai-illuminati/ollama-serve.json" }

    private static func recordServer(_ process: Process) {
        let pid = process.processIdentifier
        guard let path = processPath(pid), let start = processStart(pid) else { return }
        let record: [String: Any] = ["pid": Int(pid), "path": path, "start": start]
        try? FileManager.default.createDirectory(atPath: (serverRecordPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: record) { try? data.write(to: URL(fileURLWithPath: serverRecordPath), options: .atomic) }
    }

    private static func stopRecordedServer() {
        guard let data = FileManager.default.contents(atPath: serverRecordPath) else { return }
        defer { try? FileManager.default.removeItem(atPath: serverRecordPath) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (json["pid"] as? Int).map(Int32.init), pid > 1, let path = json["path"] as? String,
              let start = json["start"] as? Int, processStart(pid) == start,
              processPath(pid) == path else { return }   // a reused pid belongs to someone else
        kill(pid, SIGTERM)
        for _ in 0..<50 where kill(pid, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL); Thread.sleep(forTimeInterval: 0.2) }
    }

    private static func processPath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    // Start time in µs: fixed for the process's life (unlike kern.boottime, which sleep and clock fixes move),
    // so with the pid it names exactly one process.
    static func processStart(_ pid: Int32) -> Int? {
        var info = proc_bsdinfo(), size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int(info.pbi_start_tvsec) * 1_000_000 + Int(info.pbi_start_tvusec)
    }

    // Downloads a model inside the app (POST /api/pull, streamed), reporting the step and how far it is
    // (0…1, nil while there is no total). Returns nil when done, else why it failed.
    public static func pull(_ model: String, cancellation: DebateCancellation?, progress: @escaping (String, Double?) -> Void) -> String? {
        if let missing = LocalStorage.ollamaMissingReason() { return missing }
        if let space = LocalStorage.pullSpaceFailure(model: model) { return space }
        guard ensureServer() else {
            return LocalStorage.ollamaMissingReason() ?? (binary == nil ? L("Ollama가 설치돼 있지 않아요.", "Ollama is not installed.") : L("Ollama를 켜지 못했어요.", "Could not start Ollama."))
        }
        serverLock.lock(); pullingCount += 1; serverLock.unlock()
        defer { serverLock.lock(); pullingCount = max(0, pullingCount - 1); serverLock.unlock() }
        var request = URLRequest(url: server.appendingPathComponent("api/pull"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600   // between pieces; a big model takes far longer in all
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
        let stream = PullStream(progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: stream, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()
        while stream.done.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation?.isCancelled == true {
                task.cancel(); session.invalidateAndCancel()
                return L("취소했어요.", "Cancelled.")
            }
        }
        session.finishTasksAndInvalidate()
        detailsLock.lock(); detailsCache[normalized(model)] = nil; detailsLock.unlock()
        if let error = stream.error { return error }
        return stream.succeeded ? nil : L("받기를 마치지 못했어요.", "The download did not finish.")
    }

    // Deletes a model's files from this Mac (DELETE /api/delete). True when Ollama removed it.
    public static func delete(_ model: String) -> Bool {
        var request = URLRequest(url: server.appendingPathComponent("api/delete"))
        request.httpMethod = "DELETE"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "name": model])
        let done = DispatchSemaphore(value: 0)
        var ok = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 200
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 21)
        return ok
    }

    // Starts Ollama when it is installed but not running, and waits up to 15 s for it.
    public static func ensureServer() -> Bool {
        if LocalStorage.ollamaMissingReason() != nil { return false }
        if installedModels() != nil { return true }
        guard let binary else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["serve"]
        // Ollama itself also keeps only one model in memory.
        process.environment = ProcessInfo.processInfo.environment.merging(["OLLAMA_MAX_LOADED_MODELS": "1"]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        serverLock.lock(); managedServer = process; serverLock.unlock()
        recordServer(process)
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.5)
            if installedModels(timeout: 1) != nil { return true }
        }
        return false
    }

    // One answer at a time across every chat, so two models never sit in memory together.
    public static let gate = DispatchSemaphore(value: 1)

    // One reply from POST /api/chat, streamed: each line carries the next piece of text.
    // `thinking`: LocalThinking.level for this call (nil: nothing sent, Ollama's own default).
    static func ask(_ variant: Variant = legacy[0], prompt: String, images: [URL], timeout: TimeInterval, cancellation: DebateCancellation?,
                    thinking: String? = nil, progress: ((AnswerProgress) -> Void)?) -> Result<String, ModelFailure> {
        let begun = Date()   // LocalStats: the wait for the first word counts the queue and loading too
        guard enabled else {
            return .failure(.failed(L("Illuminati가 꺼져 있어요. 설정 → 채팅 → AI별 설정의 모델 칸에서 켤 수 있어요.", "Illuminati is turned off. Turn it on in the Model column of Settings → Chat → Settings by AI.")))
        }
        if let missing = LocalStorage.ollamaMissingReason() {
            return .failure(.failed(missing))
        }
        ModelStore.touch(ModelRecord.id(.ollama, variant.model))
        guard ensureServer() else {
            return .failure(.failed(LocalStorage.ollamaMissingReason() ?? (binary == nil ? L("Ollama가 설치돼 있지 않아요. 설정 → 계정 → 계정 추가 → 로컬 모델 (내 Mac)에서 설치하세요.", "Ollama is not installed. Install a model in Settings → Accounts → Add account → Local Models (this Mac).")
                                    : L("Ollama를 켜지 못했어요.", "Could not start Ollama."))))
        }
        var waiting = false
        while gate.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            if !waiting {
                waiting = true
                progress?(.activity(L("다른 대화의 로컬 모델 답이 끝나길 기다리는 중", "Waiting for the local model to finish another chat's reply")))
            }
        }
        defer { gate.signal() }
        if let why = LocalServer.pairBlock(for: nil) { return .failure(.failed(why)) }
        answering(true)
        defer { answering(false) }
        unload(except: variant.model)   // the other model leaves memory before this one loads
        // A model that cannot read pictures fails on them: it gets the text only (on the latest message). The
        // conversation length is its size's (the full prompt: 32K), or the model's own limit when that is shorter.
        let info = details(variant.model)
        let chat = LocalChat.messages(prompt)
        let budget = budget(tier(model: variant.model, parameters: info.parameters))
        var messages: [[String: Any]] = chat.messages
        let pictures = info.vision ? images.compactMap { try? Data(contentsOf: $0).base64EncodedString() } : []
        if !pictures.isEmpty { messages[messages.count - 1]["images"] = pictures }
        let context = chat.structured ? budget.context : fullContext
        let thinks = info.thinking && LocalThinking.thinks(thinking)
        var options: [String: Any] = ["num_ctx": min(context, info.contextLength ?? context), "num_predict": thinks ? 2 * budget.answer : budget.answer]
        // A known family gets its makers' sampling; another keeps its Modelfile's, else the common one (LocalTuning.swift).
        if let sampling = familySampling(variant.model, thinking: thinks) ?? (info.sampled ? nil : commonSampling) {
            options.merge(sampling.fields) { $1 }
        }
        var body: [String: Any] = ["model": variant.model, "messages": messages, "stream": true,
                                   "options": options, "keep_alive": keepAlive == 0 ? 0 as Any : "\(keepAlive)m" as Any]
        // Ollama refuses `think` for a model without thinking; gpt-oss takes its level as a word.
        if info.thinking, let thinking { body["think"] = thinking == "on" ? true : thinking == "off" ? false : thinking as Any }
        var request = URLRequest(url: server.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let stream = LocalStream(progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: stream, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()
        let deadline = Date().addingTimeInterval(timeout)
        while stream.done.wait(timeout: .now() + 0.1) == .timedOut {
            if cancellation?.isCancelled == true || Date() >= deadline {
                task.cancel(); session.invalidateAndCancel()
                return .failure(cancellation?.isCancelled == true ? .failed("Cancelled") : .timedOut)
            }
        }
        session.finishTasksAndInvalidate()
        if let error = stream.error { return .failure(.failed(error)) }
        let text = stream.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .failure(.failed(L("빈 답이 왔어요.", "Empty reply."))) }
        progress?(.stats(stream.stats(since: begun)))
        return .success(text)
    }
}

// How much a model on this Mac thinks before answering, per account: Settings → Accounts (the row's menu beside
// "Keep") and Settings by AI's Thinking column. Thinking models mostly take only on or off (Qwen3.5: the template's
// `enable_thinking`, Ollama's `think`); gpt-oss takes low, medium or high instead and cannot be switched off.
// Nothing saved is Auto: off for chats (Qwen3.5 9B thought 600+ tokens for "hi" on an 18 GB Mac, minutes before a
// word), on (gpt-oss: medium; chats low) for the work cloud accounts think hard on (RunConditions.thinkHard).
// A server that is not MLX gets nothing: its fields are unknown. Thinking on waits longer (Answerer).
public enum LocalThinking {
    static let key = "localThinking"   // [account id: level]
    public static let switches = ["off", "on"], steps = ["low", "medium", "high"]
    static let longWait: TimeInterval = 900   // a reply that thinks: at least this long before giving up

    // What this account's model takes; empty: no menu, nothing sent.
    public static func levels(for account: Account) -> [String] {
        guard account.isLocal, account.server == nil || MLXCluster.isMLX(account) else { return [] }
        return stepped(account) ? steps : switches
    }
    static func stepped(_ account: Account) -> Bool { LocalModel.variant(account).model.lowercased().contains("gpt-oss") }

    public static func picked(_ account: Account, defaults: UserDefaults = .app) -> String? {
        guard let level = (defaults.dictionary(forKey: key) as? [String: String])?[account.id], levels(for: account).contains(level) else { return nil }
        return level
    }

    public static func set(_ level: String?, for account: Account, defaults: UserDefaults = .app) {
        var saved = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        saved[account.id] = level.flatMap { levels(for: account).contains($0) ? $0 : nil }
        defaults.set(saved, forKey: key)
    }

    // The level one call runs at (nil: nothing sent). `quick`: the app's own one-word calls (the Route sorter),
    // which never think, whatever the pick.
    public static func level(_ account: Account, hard: Bool, quick: Bool = false, defaults: UserDefaults = .app) -> String? {
        guard !levels(for: account).isEmpty else { return nil }
        let stepped = stepped(account)
        if quick { return stepped ? "low" : "off" }
        return picked(account, defaults: defaults) ?? (stepped ? (hard ? "medium" : "low") : (hard ? "on" : "off"))
    }
    static func thinks(_ level: String?) -> Bool { level == "on" || steps.contains(level ?? "") }

    public static func title(_ level: String?) -> String {
        switch level {
        case "off": return L("끔", "Off")
        case "on": return L("켬", "On")
        case nil: return L("자동", "Auto")
        // Its own names for `steps` (the same words as CloudEffort's), so local code does not reach into the cloud's.
        case "low": return L("낮음", "Low")
        case "medium": return L("중간", "Medium")
        case "high": return L("높음", "High")
        default: return level ?? L("자동", "Auto")
        }
    }
    // The menu's line for a level, with what it does.
    public static func choice(_ level: String?, stepped: Bool) -> String {
        switch level {
        case nil: return stepped ? L("자동 (채팅 낮음, 중요한 일 중간)", "Auto (chats low, important work medium)")
                                 : L("자동 (채팅 끔, 중요한 일만 켬)", "Auto (off in chats, on for important work)")
        case "off": return L("끔 — 항상 빨리", "Off — always fast")
        case "on": return L("켬 — 항상 생각 (느려요)", "On — always think (slow)")
        default: return title(level)
        }
    }

    // "Thinking… 12 s" while a model thinks, at most once a second.
    struct Clock {
        private var since: Date?, shown = -1
        mutating func tick(_ now: Date = Date()) -> String? {
            let start = since ?? now
            since = start
            let seconds = Int(now.timeIntervalSince(start))
            guard seconds != shown else { return nil }
            shown = seconds
            return L("생각 중… \(seconds)초", "Thinking… \(seconds) s")
        }
    }
}

// Collects Ollama's JSON lines as they arrive.
final class LocalStream: NSObject, URLSessionDataDelegate {
    let done = DispatchSemaphore(value: 0)
    private(set) var text = ""
    private(set) var error: String?
    private var pending = Data()
    private var lastSent = Date.distantPast
    private let progress: ((AnswerProgress) -> Void)?
    private var thought = LocalThinking.Clock()
    private var shown: Date?               // the first word of the answer
    private var final: [String: Any] = [:] // the last line's counts and times (eval_count, eval_duration in ns, …)

    init(progress: ((AnswerProgress) -> Void)?) { self.progress = progress }

    // This reply's LocalStats from Ollama's own counts and times.
    func stats(since begun: Date, now: Date = Date()) -> LocalStats {
        func number(_ key: String) -> Double? { (final[key] as? NSNumber)?.doubleValue }
        func rate(_ count: String, _ duration: String) -> Double? {
            guard let n = number(count), let ns = number(duration), ns > 0 else { return nil }
            return n * 1e9 / ns
        }
        return LocalStats(tokens: number("eval_count").map { Int($0) }, perSecond: rate("eval_count", "eval_duration"),
                          firstText: shown.map { $0.timeIntervalSince(begun) }, total: now.timeIntervalSince(begun),
                          promptPerSecond: rate("prompt_eval_count", "prompt_eval_duration"), load: number("load_duration").map { $0 / 1e9 })
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            handle(line)
        }
    }

    private func handle(_ line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if let message = json["error"] as? String { error = message; return }
        // Thinking comes apart from the answer (`message.thinking`) and is never shown, only how long it has run.
        if let piece = (json["message"] as? [String: Any])?["thinking"] as? String, !piece.isEmpty, text.isEmpty,
           let note = thought.tick() { progress?(.activity(note)) }
        if let piece = (json["message"] as? [String: Any])?["content"] as? String {
            text += piece
            if shown == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { shown = Date() }
        }
        let finished = json["done"] as? Bool == true
        if finished { final = json }
        if finished || Date().timeIntervalSince(lastSent) > 0.08 {
            lastSent = Date()
            if !text.isEmpty { progress?(.text(text)) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if !pending.isEmpty { handle(pending); pending.removeAll() }
        if let error, (error as NSError).code != NSURLErrorCancelled, self.error == nil { self.error = error.localizedDescription }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 200, self.error == nil { self.error = "HTTP \(status)" }
        done.signal()
    }
}

// Collects Ollama's pull progress lines: {"status":"pulling …","total":…,"completed":…}, then {"status":"success"}.
final class PullStream: NSObject, URLSessionDataDelegate {
    let done = DispatchSemaphore(value: 0)
    private(set) var error: String?
    private(set) var succeeded = false
    private var pending = Data()
    private var lastSent = Date.distantPast
    private let progress: (String, Double?) -> Void

    init(progress: @escaping (String, Double?) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            handle(line)
        }
    }

    private func handle(_ line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if let message = json["error"] as? String { error = message; return }
        let status = json["status"] as? String ?? ""
        if status == "success" { succeeded = true }
        let total = (json["total"] as? NSNumber)?.doubleValue ?? 0
        let completed = (json["completed"] as? NSNumber)?.doubleValue ?? 0
        if succeeded || Date().timeIntervalSince(lastSent) > 0.2 {
            lastSent = Date()
            progress(status, succeeded ? 1 : total > 0 ? min(1, completed / total) : nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if !pending.isEmpty { handle(pending); pending.removeAll() }
        if let error, (error as NSError).code != NSURLErrorCancelled, self.error == nil { self.error = error.localizedDescription }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 200, self.error == nil { self.error = "HTTP \(status)" }
        done.signal()
    }
}

// Usage for the menu: no limit. Not installed, not downloaded or not running is said in the note.
public enum LocalUsage {
    public static func read(_ account: Account) -> AIUsage {
        if Illuminati.unresolved(account) { return illuminati(account) }
        var result = AIUsage(name: account.name, account: account)
        let variant = LocalModel.variant(account)
        result.detail = L("내 Mac · ", "This Mac · ") + variant.model
        guard LocalModel.enabled else {
            result.needsLogin = true
            result.note = L("꺼 둠 (메뉴바에서 켜기)", "Turned off (turn on from the menu bar)")
            return result
        }
        if account.server != nil {
            LocalServer.usage(account, into: &result)
            return result
        }
        guard LocalModel.binary != nil else {
            result.needsLogin = true
            result.note = L("설치가 필요해요 (설정 → 계정)", "Needs installing (Settings → Accounts)")
            return result
        }
        if let missing = LocalStorage.ollamaMissingReason() {
            result.needsLogin = true
            result.note = missing
            return result
        }
        if let names = LocalModel.installedModels() {
            guard LocalModel.hasModel(names, variant) else {
                result.needsLogin = true
                result.note = L("모델을 받는 중이거나 없어요", "Model not downloaded yet")
                return result
            }
        } else {
            result.note = L("Ollama가 꺼져 있어요. 부르면 켜요", "Ollama is off; it starts when called")
        }
        // No limit: full bars.
        result.fiveHour = UsageWindow(usedPercent: 0, resetsAt: nil)
        result.weekly = UsageWindow(usedPercent: 0, resetsAt: nil)
        result.checkedAt = Date()
        return result
    }

    // Illuminati: ready while one of its models is (the one in memory, else the first that is); none: it asks for one.
    static func illuminati(_ account: Account) -> AIUsage {
        var result = AIUsage(name: account.name, account: account)
        let specs = Illuminati.models
        guard !specs.isEmpty else {
            result.needsLogin = true
            result.detail = L("내 Mac", "This Mac")
            result.note = L("모델이 없어요 (설정 → 계정 → 로컬 모델)", "No model yet (Settings → Accounts → Local Models)")
            return result
        }
        let loaded = LocalModel.loaded()
        let ordered = specs.filter { spec in loaded?.isFor(Illuminati.resolved(spec)) == true } + specs
        var first: AIUsage?
        for spec in ordered {
            let model = read(Illuminati.resolved(spec))
            var one = AIUsage(name: account.name, account: account)
            one.fiveHour = model.fiveHour; one.weekly = model.weekly; one.checkedAt = model.checkedAt
            one.note = model.note; one.extras = model.extras; one.needsLogin = model.needsLogin
            one.detail = L("내 Mac · ", "This Mac · ") + (specs.count == 1 ? spec.title : L("모델 \(specs.count)개", "\(specs.count) models"))
            if !one.needsLogin { return one }
            if first == nil { first = one }
        }
        return first ?? result
    }
}
