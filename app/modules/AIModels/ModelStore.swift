import Foundation
import AIAccounts

/// What the user decided about models, saved in `<support>/models.json`. Only the user's part is saved: whether a
/// model is installed, its size and place are read from disk on every scan, so a model added or deleted outside the
/// app (`ollama rm`, `hf`) never leaves the list out of date.
public struct ModelChoices: Codable, Equatable {
    public var roles: [String: String] = [:]          // role id → model id
    public var pinned: Set<String> = []               // kept out of the clean-up list
    public var lastUsed: [String: Date] = [:]
    public var added: [ModelRecord] = []              // models the user added by name (experimental until checked)
    public var profiles: [String: [String: Double]] = [:]   // the user's changes to a model's run values
    public var verified: Set<String> = []             // added models the user's check passed
    public var migrated: Set<String> = []             // old setting keys already moved into roles
    public init() {}

    /// The choice decoded from `roles[role.id]`, or the role's default when unset, unknown, or disallowed for the role.
    public func choice(for role: ModelRole) -> ModelChoice {
        guard let raw = roles[role.id], let parsed = ModelChoice(saved: raw), role.allows(parsed) else {
            return role.defaultChoice
        }
        return parsed
    }

    public init(from decoder: Decoder) throws {
        // Every field optional: a file from an older or newer app still loads what it knows.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roles = (try? c.decode([String: String].self, forKey: .roles)) ?? [:]
        pinned = (try? c.decode(Set<String>.self, forKey: .pinned)) ?? []
        lastUsed = (try? c.decode([String: Date].self, forKey: .lastUsed)) ?? [:]
        added = (try? c.decode([ModelRecord].self, forKey: .added)) ?? []
        profiles = (try? c.decode([String: [String: Double]].self, forKey: .profiles)) ?? [:]
        verified = (try? c.decode(Set<String>.self, forKey: .verified)) ?? []
        migrated = (try? c.decode(Set<String>.self, forKey: .migrated)) ?? []
    }
    private enum CodingKeys: String, CodingKey { case roles, pinned, lastUsed, added, profiles, verified, migrated }
}

public enum ModelStore {
    public static var file: URL { URL(fileURLWithPath: AccountStore.supportDir + "/models.json") }
    /// A use is written at most this often per model (an answer touches its model on every reply).
    static let touchEvery: TimeInterval = 60
    public static let unusedDays = 30

    private static let lock = NSLock()
    private static var cache: (path: String, choices: ModelChoices)?
    private static var sources: [(name: String, read: () -> [ModelRecord])] = []

    // MARK: Saved choices

    /// The saved choices (an unreadable file is copied aside once and the app starts from empty ones).
    public static var choices: ModelChoices { lock.withLock { loaded() } }

    private static func loaded() -> ModelChoices {
        let path = file.path
        if let cache, cache.path == path { return cache.choices }
        var choices = ModelChoices()
        if let data = FileManager.default.contents(atPath: path) {
            if let read = try? decoder.decode(ModelChoices.self, from: data) { choices = read }
            else { try? FileManager.default.moveItem(atPath: path, toPath: path + ".unreadable-\(Int(Date().timeIntervalSince1970))") }
        }
        cache = (path, choices)
        return choices
    }

    /// Changes the choices and saves them at once (atomic write, sorted keys so a diff shows what changed).
    @discardableResult
    public static func change(_ edit: (inout ModelChoices) -> Void) -> Bool {
        lock.withLock {
            var choices = loaded()
            let before = choices
            edit(&choices)
            guard choices != before else { return true }
            try? FileManager.default.createDirectory(atPath: AccountStore.supportDir, withIntermediateDirectories: true)
            guard let data = try? encoder.encode(choices), (try? data.write(to: file, options: .atomic)) != nil else { return false }
            cache = (file.path, choices)
            return true
        }
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: Roles

    /// The model id picked for a role, nil when none is.
    public static func model(for role: ModelRole) -> String? { choices.roles[role.id] }
    public static func set(_ role: ModelRole, to modelID: String?) { change { $0.roles[role.id] = modelID } }

    /// The choice picked for a role, or its default when unset or unknown.
    public static func choice(for role: ModelRole) -> ModelChoice { choices.choice(for: role) }
    /// Saves a role's choice in `models.json` (`nil` clears it back to the role's default).
    public static func set(_ role: ModelRole, choice: ModelChoice?) { change { $0.roles[role.id] = choice?.saved } }

    /// Moves an old setting (UserDefaults `eyeModel`, `pictureModel`) into a role once. The old key is left as it is,
    /// so an older app on this Mac still reads it; after this the role wins.
    public static func migrate(_ role: ModelRole, oldKey: String, oldValue: String?, engine: ModelRecord.Engine) {
        guard !choices.migrated.contains(oldKey) else { return }
        change { c in
            if let oldValue, !oldValue.isEmpty, c.roles[role.id] == nil { c.roles[role.id] = ModelRecord.id(engine, oldValue) }
            c.migrated.insert(oldKey)
        }
    }

    // MARK: Use

    /// Notes that a model was used now (written at most once a minute per model).
    public static func touch(_ modelID: String, now: Date = Date()) {
        if let last = choices.lastUsed[modelID], now.timeIntervalSince(last) < touchEvery { return }
        change { $0.lastUsed[modelID] = now }
    }
    public static func pin(_ modelID: String, _ on: Bool) { change { if on { $0.pinned.insert(modelID) } else { $0.pinned.remove(modelID) } } }

    /// Who uses a model: the roles that point at it and the local accounts that run it. Empty: nothing would break
    /// if it were deleted (a pin is not a use; the window shows it apart).
    public static func usedBy(_ record: ModelRecord, accounts: [Account]) -> [String] {
        let c = choices
        var users = ModelRole.all.filter { c.roles[$0.id] == record.id }.map(\.title)
        users += self.accounts(using: record, in: accounts).map(\.name)
        return users
    }
    /// The local accounts that run a model (their entries go when its files do).
    public static func accounts(using record: ModelRecord, in accounts: [Account]) -> [Account] { accounts.filter { uses($0, record) } }
    static func uses(_ account: Account, _ record: ModelRecord) -> Bool {
        guard account.provider == .ollama, let model = account.model else { return false }
        switch record.engine {
        case .ollama:
            // Ollama's own rule: "qwen3" is "qwen3:latest", any case.
            func tag(_ s: String) -> String { let l = s.lowercased(); return l.contains(":") ? l : l + ":latest" }
            return account.server == nil && tag(model) == tag(record.name)
        // An Eye model is a Hugging Face repo too: an MLX account may chat with the same files.
        case .mlx, .server, .eye: return account.server != nil && model == record.name
        default: return false
        }
    }

    /// Clean-up candidates: installed, deletable, not pinned, not used, and not used for `unusedDays` (a model never
    /// used since the list began counts from the first scan that saw it, so a new list suggests nothing at once).
    /// `keep`: models in effect without a saved role (an automatic default, the engine that runs), never suggested.
    public static func unused(_ records: [ModelRecord], accounts: [Account], keep: Set<String> = [], now: Date = Date()) -> [ModelRecord] {
        let c = choices
        let limit = now.addingTimeInterval(-Double(unusedDays) * 86_400)
        return records.filter { r in
            guard r.installed, r.removable, r.engine != .system, !c.pinned.contains(r.id), !keep.contains(r.id),
                  usedBy(r, accounts: accounts).isEmpty else { return false }
            return (c.lastUsed[r.id] ?? .distantFuture) < limit
        }
    }

    // MARK: The list

    /// An engine adds what it has on disk; the App registers AIRuntime's sources at start (ModelSources). A later
    /// source with the same name replaces the earlier one (tests).
    public static func register(_ name: String, _ read: @escaping () -> [ModelRecord]) {
        lock.withLock {
            sources.removeAll { $0.name == name }
            sources.append((name, read))
        }
    }
    public static var sourceNames: [String] { lock.withLock { sources.map(\.name) } }

    /// Every model: each source's records, then added models not found on disk, with the saved last use, status and
    /// profile changes joined in. A model never seen before gets "now" as its first sighting (see `unused`).
    public static func scan(now: Date = Date()) -> [ModelRecord] {
        let readers = lock.withLock { sources.map(\.read) }
        var list: [ModelRecord] = []
        var seen = Set<String>()
        for read in readers {
            for r in read() where seen.insert(r.id).inserted { list.append(r) }
        }
        let c = choices
        for var r in c.added {
            if let i = list.firstIndex(where: { $0.id == r.id }) {
                // On disk now: keep the disk's facts, add the user's tasks and title.
                list[i].tasks.formUnion(r.tasks)
                if list[i].status == .verified, !c.verified.contains(r.id) { list[i].status = r.status }
            } else if seen.insert(r.id).inserted {
                r.installed = false
                list.append(r)
            }
        }
        var firstSeen: [String] = []
        for i in list.indices {
            let id = list[i].id
            if c.verified.contains(id) { list[i].status = .verified }
            if let mine = c.profiles[id] { list[i].profile.merge(mine) { _, new in new } }
            list[i].lastUsed = c.lastUsed[id]
            if list[i].installed, c.lastUsed[id] == nil { firstSeen.append(id) }
        }
        if !firstSeen.isEmpty { change { c in for id in firstSeen where c.lastUsed[id] == nil { c.lastUsed[id] = now } } }
        return list
    }

    /// Adds a model by name (experimental) or changes one the user added before.
    public static func add(_ record: ModelRecord) {
        change { c in
            var r = record
            r.lastUsed = nil
            c.added.removeAll { $0.id == r.id }
            c.added.append(r)
        }
    }
    /// Forgets a model: its added entry, role choices pointing at it, pin, use and profile (the files are the engine's job).
    public static func forget(_ modelID: String) {
        change { c in
            c.added.removeAll { $0.id == modelID }
            for (role, id) in c.roles where id == modelID { c.roles[role] = nil }
            c.pinned.remove(modelID); c.lastUsed[modelID] = nil; c.profiles[modelID] = nil; c.verified.remove(modelID)
        }
    }
    public static func markVerified(_ modelID: String, _ ok: Bool) { change { if ok { $0.verified.insert(modelID) } else { $0.verified.remove(modelID) } } }
    public static func setProfile(_ modelID: String, _ profile: [String: Double]?) { change { $0.profiles[modelID] = profile } }

    /// The models that can fill a role, installed ones first.
    public static func candidates(for role: ModelRole, in records: [ModelRecord]) -> [ModelRecord] {
        records.filter { role.fits($0) && $0.status != .unsupported }.sorted { ($0.installed ? 0 : 1) < ($1.installed ? 0 : 1) }
    }
}
