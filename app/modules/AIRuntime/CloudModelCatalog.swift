import Foundation
import AIAccounts
import AILocalization

// The three pickers share the same snapshot. Only opening a picker, signing in, or an explicit
// refresh starts a CLI. Answer execution only reads the stored catalog.
final class CloudModelCatalog {
    struct Entry: Codable {
        let id: String
        let title: String
        var efforts: [String]? = nil
        var isDefault: Bool? = nil
    }

    enum Failure: String, Error, Codable {
        case unavailable, signedOut, restricted
    }

    struct State: Codable {
        var entries: [Entry]?
        var checked: Date?
        var attempted: Date?
        var failure: Failure?
        var loginStarted: Date?
        let scope: String

        var ticket: UUID?
        var signingIn = false
        var generation = UUID()
        enum CodingKeys: String, CodingKey { case entries, checked, attempted, failure, loginStarted, scope }
    }

    static let shared = CloudModelCatalog()
    private let lock = NSLock()
    private var states: [String: State] = [:]
    private let defaults: () -> UserDefaults
    private let now: () -> Date
    private let load: (Account, Date?) -> Result<[Entry], Failure>

    init(defaults: @escaping () -> UserDefaults = { .app }, now: @escaping () -> Date = Date.init,
         load: @escaping (Account, Date?) -> Result<[Entry], Failure> = CloudCatalogCLI.load) {
        self.defaults = defaults
        self.now = now
        self.load = load
    }

    private func key(_ account: Account) -> String { "cloudModelCatalog.\(account.provider.rawValue).\(account.id)" }

    private func current(_ account: Account) -> State {
        let key = key(account), scope = account.dir ?? ""
        if let state = states[key], state.scope == scope { return state }
        let saved = defaults().data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) }
        let state = saved.flatMap { $0.scope == scope ? $0 : nil } ?? State(scope: scope)
        states[key] = state
        return state
    }

    // The caller holds the lock so sign-in cannot be overwritten by a late reply.
    private func save(_ state: State, for account: Account) {
        states[key(account)] = state
        if let data = try? JSONEncoder().encode(state) { defaults().set(data, forKey: key(account)) }
    }

    func read(_ account: Account) -> State {
        lock.lock(); defer { lock.unlock() }
        return current(account)
    }

    func refresh(_ account: Account, force: Bool) {
        guard account.provider == .codex || account.provider == .gemini else { return }
        lock.lock()
        var state = current(account)
        let date = now()
        let fresh = state.checked.map { date.timeIntervalSince($0) < 86_400 } ?? false
        let coolingDown = state.attempted.map { date.timeIntervalSince($0) < 900 } ?? false
        guard !state.signingIn, state.ticket == nil, force || (!coolingDown && (!fresh || state.failure != nil)) else {
            lock.unlock()
            return
        }
        let ticket = UUID(), loginStarted = state.loginStarted
        state.ticket = ticket
        states[key(account)] = state
        lock.unlock()
        CloudModels.catalogDidChange()
        DispatchQueue.global(qos: .utility).async {
            let result = self.load(account, loginStarted)
            self.finish(account, ticket: ticket, result: result)
        }
    }

    private func finish(_ account: Account, ticket: UUID, result: Result<[Entry], Failure>) {
        lock.lock()
        guard var state = states[key(account)], state.ticket == ticket else { lock.unlock(); return }
        state.ticket = nil
        state.attempted = now()
        switch result {
        case .success(let entries):
            state.entries = entries
            state.checked = state.attempted
            state.failure = nil
        case .failure(let failure):
            if failure == .signedOut || failure == .restricted {
                state.entries = nil
                state.checked = nil
            }
            state.failure = failure
        }
        save(state, for: account)
        lock.unlock()
        CloudModels.catalogDidChange()
    }

    func loginChanged(_ account: Account, signingIn: Bool, refresh: Bool) {
        lock.lock()
        if signingIn {
            var state = State(scope: account.dir ?? "")
            state.signingIn = true
            state.loginStarted = now()
            save(state, for: account)
            var seen = defaults().dictionary(forKey: CloudModels.seenKey) as? [String: [String: String]] ?? [:]
            if seen.removeValue(forKey: account.id) != nil { defaults().set(seen, forKey: CloudModels.seenKey) }
        } else {
            var state = current(account)
            state.signingIn = false
            states[key(account)] = state
        }
        lock.unlock()
        CloudModels.catalogDidChange()
        if refresh { self.refresh(account, force: true) }
    }

    func recordSeen(_ id: String, account: Account, picked: String?, generation: UUID?, defaults: UserDefaults) {
        lock.lock(); defer { lock.unlock() }
        let state = current(account)
        guard !state.signingIn, generation == nil || state.generation == generation else { return }
        var all = defaults.dictionary(forKey: CloudModels.seenKey) as? [String: [String: String]] ?? [:]
        guard all[account.id]?[picked ?? ""] != id else { return }
        all[account.id, default: [:]][picked ?? ""] = id
        defaults.set(all, forKey: CloudModels.seenKey)
        CloudModels.catalogDidChange()
    }
}

enum CloudCatalogCLI {
    typealias Entry = CloudModelCatalog.Entry
    typealias Failure = CloudModelCatalog.Failure

    static func load(_ account: Account, after loginStarted: Date?) -> Result<[Entry], Failure> {
        // Tests and previews supply their own catalog reader and never run real signed-in CLIs.
        guard AccountStore.home == ToolHome.path else { return .failure(.unavailable) }
        if account.provider == .codex {
            guard let binary = CodexUsage.binary else { return .failure(.unavailable) }
            return codex(binary, account: account, after: loginStarted)
        }
        guard ToolHome.agyInstalled, GeminiUsage.googleReachable() else { return .failure(.unavailable) }
        return gemini(ToolHome.path + "/.local/bin/agy", account: account)
    }

    static func codex(_ binary: String, account: Account, after loginStarted: Date? = nil) -> Result<[Entry], Failure> {
        guard let cli = CatalogProcess(binary, ["app-server"], account), cli.call("initialize", [
            "clientInfo": ["name": "ai-illuminati", "version": "1"]
        ])?["result"] != nil, cli.send(["method": "initialized", "jsonrpc": "2.0"]) else { return .failure(.unavailable) }
        let auth = cli.call("account/read", ["refreshToken": false])
        if let result = auth?["result"] as? [String: Any] {
            if result["account"] is NSNull { return .failure(.signedOut) }
            if (result["account"] as? [String: Any])?["type"] as? String == "apiKey" { return .failure(.restricted) }
        } else if (auth?["error"] as? [String: Any])?["code"] as? Int != -32601 {
            return .failure(failure(auth?["error"]))
        }

        var ids = Set<String>(), cursors = Set<String>(), entries: [Entry] = []
        var params: [String: Any] = ["limit": 100, "includeHidden": false]
        while let reply = cli.call("model/list", params) {
            if let error = reply["error"] as? [String: Any] {
                if error["code"] as? Int == -32601 {
                    let cached = CloudModels.codexCache(account, after: loginStarted)
                    return cached.isEmpty ? .failure(.unavailable) : .success(cached)
                }
                return .failure(failure(error))
            }
            guard let page = reply["result"] as? [String: Any], let rows = page["data"] as? [[String: Any]] else { break }
            for row in rows where row["hidden"] as? Bool != true {
                guard let id = row["model"] as? String, CloudModels.valid(id) else { return .failure(.unavailable) }
                guard ids.insert(id).inserted else { continue }
                let efforts = (row["supportedReasoningEfforts"] as? [[String: Any]])?.compactMap { $0["reasoningEffort"] as? String }
                entries.append(Entry(id: id, title: row["displayName"] as? String ?? id,
                                     efforts: efforts, isDefault: row["isDefault"] as? Bool))
            }
            if page["nextCursor"] == nil || page["nextCursor"] is NSNull { return .success(entries) }
            guard let cursor = page["nextCursor"] as? String, !cursor.isEmpty, cursors.insert(cursor).inserted else { break }
            params["cursor"] = cursor
        }
        return .failure(.unavailable)
    }

    static func gemini(_ binary: String, account: Account) -> Result<[Entry], Failure> {
        guard let cli = CatalogProcess(binary, ["models"], account, interactive: false),
              let lines = cli.lines() else { return .failure(.unavailable) }
        guard cli.status == 0 else { return .failure(failure(lines)) }
        let choices = CloudModels.parseGemini(lines)
        return choices.isEmpty ? .failure(failure(lines)) : .success(choices.map { Entry(id: $0.id, title: $0.title) })
    }

    private static func failure(_ error: Any?) -> Failure {
        let json = error as? [String: Any]
        if let code = json?["code"] as? Int {
            if code == 401 { return .signedOut }
            if code == 403 { return .restricted }
        }
        let message = (json?["message"] as? String ?? error as? String ?? "").lowercased()
        if ["not logged in", "not signed in", "login required", "sign-in required", "authentication required",
            "please sign in", "unauthenticated", "token expired"].contains(where: message.contains) { return .signedOut }
        if ["managed requirements", "organization policy", "permission_denied", "forbidden",
            "disabled by your administrator"].contains(where: message.contains) { return .restricted }
        return .unavailable
    }
}

// Stdout is drained continuously for both the paged JSON-RPC and agy's TSV.
private final class CatalogProcess {
    private let process = Process(), output = Pipe(), input = Pipe()
    private let condition = NSCondition()
    private let deadline = Date().addingTimeInterval(20)
    private var pending = Data()
    private var replies: [Int: [String: Any]] = [:]
    private var eof = false, exited = false, oversized = false
    private var nextID = 0
    private let interactive: Bool

    init?(_ binary: String, _ args: [String], _ account: Account, interactive: Bool = true) {
        self.interactive = interactive
        if interactive { _ = Answerer.ignoreBrokenPipe }
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = args
        process.environment = account.environment
        process.currentDirectoryURL = URL(fileURLWithPath: AccountStore.home, isDirectory: true)
        if interactive { process.standardInput = input } else { process.standardInput = FileHandle.nullDevice }
        process.standardOutput = output
        process.standardError = interactive ? FileHandle.nullDevice : output
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.condition.lock()
            self.exited = true
            self.condition.broadcast()
            self.condition.unlock()
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            self?.receive(bytes)
        }
        do { try process.run() } catch { return nil }
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { DebateCancellation.end(process) }
    }

    var status: Int32 { process.terminationStatus }

    private func receive(_ data: Data) {
        condition.lock(); defer { condition.broadcast(); condition.unlock() }
        if data.isEmpty { eof = true; return }
        guard !oversized, pending.count + data.count <= 4 * 1024 * 1024 else { oversized = true; return }
        pending.append(data)
        if interactive {
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.prefix(upTo: newline)
                pending.removeSubrange(...newline)
                if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   let id = json["id"] as? Int { replies[id] = json }
            }
        }
    }

    func send(_ object: [String: Any]) -> Bool {
        guard let json = try? JSONSerialization.data(withJSONObject: object) else { return false }
        do {
            try input.fileHandleForWriting.write(contentsOf: json + Data([0x0A]))
            return true
        } catch { return false }
    }

    func call(_ method: String, _ params: [String: Any]) -> [String: Any]? {
        guard Date() < deadline else { return nil }
        nextID += 1
        let id = nextID
        guard send(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else { return nil }
        condition.lock(); defer { condition.unlock() }
        while replies[id] == nil && !eof && !oversized {
            if !condition.wait(until: deadline) { break }
        }
        return replies.removeValue(forKey: id)
    }

    func lines() -> String? {
        condition.lock(); defer { condition.unlock() }
        while (!eof || !exited) && !oversized {
            if !condition.wait(until: deadline) { break }
        }
        guard eof && exited && !oversized else { return nil }
        return String(data: pending, encoding: .utf8)
    }
}
