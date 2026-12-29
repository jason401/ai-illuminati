import Foundation
import AIAccounts

// Value types for ModelHub (docs/THREE_PART_PLAN.md 2.3): how features describe what they need, read the list and
// capabilities of models, and save role choices in models.json. Pure values only: no processes and no network.

public enum ModelKind: Hashable { case cloud, local }

public enum ModelTier: Int, Codable, Hashable, Comparable {
    case small, medium, large

    public static func < (a: ModelTier, b: ModelTier) -> Bool { a.rawValue < b.rawValue }

    var savedName: String {
        switch self {
        case .small: return "small"
        case .medium: return "medium"
        case .large: return "large"
        }
    }
    init?(savedName: String) {
        switch savedName {
        case "small": self = .small
        case "medium": self = .medium
        case "large": self = .large
        default: return nil
        }
    }
}

public enum ModelAbility: Hashable {
    case vision, tools, pictures, web, searchOnly, streams, sessions, effort
    case ephemeral        // runs without saving a transcript (--no-session-persistence / --ephemeral): Eye requires it
    case youtube          // reads YouTube links
}

public enum ModelRef: Codable, Hashable {
    case local(recordID: String)                                   // "eye:mlx-community/…", Illuminati spec id
    case cloud(accountID: String, model: String?, effort: String?)
}

/// One row of the model list and capability summary returned by ModelHub.
public struct ModelInfo: Equatable {
    public let ref: ModelRef
    public let title: String
    public let shortTitle: String
    public let kind: ModelKind
    public let company: Account.Provider                           // for "same company?" checks
    public let tier: ModelTier
    public let abilities: Set<ModelAbility>
    public let personal: Bool                                      // not a school or Enterprise account
    public let pair: Bool                                          // two-Mac MLX
    public let promptBudget: Int?                                  // local tier budget, Gemini 180000
    public let unusable: String?                                   // why it cannot run now (login, quota 0, credits, offline)

    public init(ref: ModelRef, title: String, shortTitle: String, kind: ModelKind, company: Account.Provider,
                tier: ModelTier, abilities: Set<ModelAbility>, personal: Bool, pair: Bool = false,
                promptBudget: Int? = nil, unusable: String? = nil) {
        self.ref = ref; self.title = title; self.shortTitle = shortTitle; self.kind = kind; self.company = company
        self.tier = tier; self.abilities = abilities; self.personal = personal; self.pair = pair
        self.promptBudget = promptBudget; self.unusable = unusable
    }
}

public enum ModelChoice: Codable, Hashable {
    case auto(ModelTier)
    case fixed(ModelRef)
    case localOnly

    /// Wire value inside `models.json`'s `roles` map: keeps existing `"<engine>:<name>"` values readable by older apps
    /// without adding new JSON fields.
    public var saved: String {
        switch self {
        case .auto(let tier): return "auto:\(tier.savedName)"
        case .localOnly: return "local"
        case .fixed(.local(let id)): return id
        case .fixed(.cloud(let accountID, let model, let effort)):
            return "cloud:\(accountID)|\(model ?? "")|\(effort ?? "")"
        }
    }

    /// Parses one value from `models.json`'s `roles` map (including `eyeBrain`'s `"cloud:<id>|<model>"`). nil when unknown.
    public init?(saved: String) {
        if saved == "local" { self = .localOnly; return }
        if saved.hasPrefix("auto:") {
            guard let tier = ModelTier(savedName: String(saved.dropFirst("auto:".count))) else { return nil }
            self = .auto(tier); return
        }
        if saved.hasPrefix("cloud:") {
            let parts = saved.dropFirst("cloud:".count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard (parts.count == 2 || parts.count == 3), !parts[0].isEmpty else { return nil }
            let model = parts[1].isEmpty ? nil : parts[1]
            let effort = parts.count == 3 && !parts[2].isEmpty ? parts[2] : nil
            self = .fixed(.cloud(accountID: parts[0], model: model, effort: effort)); return
        }
        guard let colon = saved.firstIndex(of: ":"),
              ModelRecord.Engine(rawValue: String(saved[..<colon])) != nil,
              !saved[saved.index(after: colon)...].isEmpty else { return nil }
        self = .fixed(.local(recordID: saved))
    }
}

/// Criteria a feature passes on each pick/candidates call.
public struct ModelAsk {
    public var answerer: Account?                                // resolved local participant for chat.judge, if any
    public var need: Set<ModelAbility>
    public var allowed: (Account) -> Bool                          // Enterprise lock, consent, screen permission: feature's own rule
    public var score: ((ModelInfo) -> Double?)?                    // task-specific score (Eye bench); nil uses ModelHub's order
    public var skip: Set<String>                                   // models that failed in this run (e.g. credits)
    public var previous: String?                                 // last cloud account id, if any
    public var moment: PickMoment

    public init(need: Set<ModelAbility> = [], allowed: @escaping (Account) -> Bool = { _ in true },
                score: ((ModelInfo) -> Double?)? = nil, skip: Set<String> = [],
                previous: String? = nil, moment: PickMoment = .continuing) {
        self.previous = previous; self.moment = moment
        self.need = need; self.allowed = allowed; self.score = score; self.skip = skip
    }
}

/// When Auto picks an account (AccountRule.pick): a new user message may move to a much better account; the same work going
/// on (a Goal's next item, a retry within the turn) stays with the previous one while it has enough left.
public enum PickMoment { case newMessage, continuing }

/// Outcome of picking a model for a role: separates an Auto fallback from an unavailable fixed pick and no candidate.
public enum ModelPick: Equatable {
    case picked(ModelInfo, note: String?)                          // note: when Auto switched ("Haiku unavailable (quota) → Terra")
    case unavailable(String)                                       // fixed choice cannot run now: never substituted
    case none(String)                                              // no model could be picked (reason)
}

/// A cloud account's model list as the models window tells it apart (ModelHub.modelListState): read (or fixed in the
/// app), being read, signing in, signed out and restricted (both clear the list), a previous list kept because the last
/// read failed (offline, timed out; `checked`: when it last worked), or read and empty.
public enum ModelListState: Equatable {
    case ok, reading, signingIn, signedOut, restricted, stale(checked: Date?), empty
}

/// One chat turn for local prompt encoding without depending on AIChat types.
public struct ModelTurn: Codable, Hashable {
    public let role: String
    public let text: String
    public init(role: String, text: String) { self.role = role; self.text = text }
}

/// The local model in memory and what it takes of this Mac now (the chat's local chip), from the one memory reader.
/// `model` nil: nothing in memory, or local models are off.
public struct LocalLoad: Equatable {
    public enum Pressure: Int { case normal, warn, critical }
    /// Bytes. `used` is Activity Monitor's Memory Used; `model` the model's part of it; `free` what is left.
    public struct Memory: Equatable {
        public let total: Int64, used: Int64, model: Int64, free: Int64, swap: Int64
        public let pressure: Pressure
        public init(total: Int64, used: Int64, model: Int64, free: Int64, swap: Int64, pressure: Pressure) {
            self.total = total; self.used = used; self.model = model; self.free = free; self.swap = swap; self.pressure = pressure
        }
    }
    public let model: String?, title: String?, engine: String?
    public let accountID: String?                                  // a server entry's id, when the app started it
    public let pair: Bool                                          // two-Mac MLX
    public let answering: Bool
    public let until: Date?                                        // when it leaves memory; nil while it stays
    public let memory: Memory?

    public init(model: String? = nil, title: String? = nil, engine: String? = nil, accountID: String? = nil, pair: Bool = false,
                answering: Bool = false, until: Date? = nil, memory: Memory? = nil) {
        self.model = model; self.title = title; self.engine = engine; self.accountID = accountID; self.pair = pair
        self.answering = answering; self.until = until; self.memory = memory
    }
}
