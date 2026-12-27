import Foundation
import CoreGraphics
import Security

// Independent ModelHub API v1 wire types & model DTOs for Eye of Providence.
// Matches AI Illuminati's modelhub.sock NDJSON v1 contract with zero shared Swift modules.

enum ModelHubErrorCode {
    static let invalidRequest = "invalid_request"
    static let frameTooLarge = "frame_too_large"
    static let protocolMismatch = "protocol_mismatch"
    static let unauthorized = "unauthorized"
    static let approvalRequired = "approval_required"
    static let denied = "denied"
    static let forbidden = "forbidden"
    static let notFound = "not_found"
    static let unavailable = "unavailable"
    static let cancelled = "cancelled"
    static let timeout = "timeout"
    static let unsupported = "unsupported"
    static let failed = "failed"
    static let disconnected = "disconnected"
}

struct ModelHubClientError: Error, Equatable, Sendable {
    let code: String
    let message: String
    init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

enum ModelTier: String, Codable, Equatable, Sendable {
    case small, medium, large
}

enum ModelAbility: String, Codable, Equatable, Hashable, Sendable {
    case vision, tools, pictures, web, searchOnly, streams, sessions, effort, ephemeral, youtube
}

enum ModelRef: Equatable, Hashable, Sendable {
    case cloud(accountID: String, model: String?, effort: String?)
    case local(recordID: String)
}

enum ModelChoice: Equatable, Hashable, Sendable {
    case auto(ModelTier)
    case fixed(ModelRef)
    case localOnly

    var saved: String {
        switch self {
        case .auto(let tier): return "auto:\(tier.rawValue)"
        case .localOnly: return "local"
        case .fixed(.local(let id)): return "local:\(id)"
        case .fixed(.cloud(let id, let model, let effort)):
            var out = "cloud:\(id)"
            if let model, !model.isEmpty { out += "|\(model)" }
            if let effort, !effort.isEmpty { out += "@\(effort)" }
            return out
        }
    }

    init?(saved: String) {
        if saved == "local" { self = .localOnly; return }
        if saved.hasPrefix("auto:"), let t = ModelTier(rawValue: String(saved.dropFirst(5))) {
            self = .auto(t); return
        }
        if saved.hasPrefix("local:") {
            let id = String(saved.dropFirst(6))
            guard !id.isEmpty else { return nil }
            self = .fixed(.local(recordID: id)); return
        }
        if saved.hasPrefix("cloud:") {
            let rest = String(saved.dropFirst(6))
            guard let bar = rest.firstIndex(of: "|") else {
                guard !rest.isEmpty else { return nil }
                self = .fixed(.cloud(accountID: rest, model: nil, effort: nil)); return
            }
            let accountID = String(rest[..<bar])
            let rhs = String(rest[rest.index(after: bar)...])
            let parts = rhs.split(separator: "@", maxSplits: 1).map(String.init)
            let model = parts.first.flatMap { $0.isEmpty ? nil : $0 }
            let effort = parts.count > 1 ? parts[1] : nil
            self = .fixed(.cloud(accountID: accountID, model: model, effort: effort)); return
        }
        return nil
    }
}

enum ModelRecord {
    enum Engine: String { case eye }
    static func id(_ engine: Engine, _ name: String) -> String { "\(engine.rawValue):\(name)" }
    static func shortTitle(_ name: String) -> String {
        let base = name.split(separator: "/").last.map(String.init) ?? name
        let cleaned = base
            .replacingOccurrences(of: "-4bit", with: "")
            .replacingOccurrences(of: "-8bit", with: "")
            .replacingOccurrences(of: "-Instruct", with: "")
            .replacingOccurrences(of: "-", with: " ")
        return cleaned.isEmpty ? name : cleaned
    }
}

struct ModelInfo: Equatable, Sendable {
    enum Kind: String, Sendable { case cloud, local }
    let ref: ModelRef
    let title: String
    let shortTitle: String
    let kind: Kind
    let company: String
    let tier: ModelTier
    let abilities: Set<ModelAbility>
    let personal: Bool
    let pair: Bool
    let promptBudget: Int?
    let unusable: String?
}

enum ModelPick: Equatable, Sendable {
    case picked(ModelInfo, note: String?)
    case unavailable(String)
    case none(String)
}

public struct ScreenScore: Equatable, Sendable {
    public let candidate: String
    public let logProb: Double
    public init(candidate: String, logProb: Double) { self.candidate = candidate; self.logProb = logProb }
}

public struct ScreenScores: Equatable, Sendable {
    public let scores: [ScreenScore]
    public let prefillMS: Int
    public let totalMS: Int
    public init(scores: [ScreenScore], prefillMS: Int, totalMS: Int) {
        self.scores = scores; self.prefillMS = prefillMS; self.totalMS = totalMS
    }
    public var shares: [Double] {
        guard let maxLP = scores.map(\.logProb).max() else { return [] }
        let weights = scores.map { exp($0.logProb - maxLP) }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return Array(repeating: 1.0 / Double(scores.count), count: scores.count) }
        return weights.map { $0 / sum }
    }
    public var best: (candidate: String, share: Double)? {
        let sh = shares
        guard let idx = sh.indices.max(by: { sh[$0] < sh[$1] }) else { return nil }
        return (scores[idx].candidate, sh[idx])
    }
}

public struct ScreenFailure: Error, Equatable, Sendable {
    public let message: String
    public let unsupported: Bool
    public init(_ message: String, unsupported: Bool = false) { self.message = message; self.unsupported = unsupported }
}

// MARK: - Wire JSON & DTOs (exact match to AIRuntime/ModelHubAPI.swift)

enum ModelHubJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([ModelHubJSON])
    case object([String: ModelHubJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([ModelHubJSON].self) { self = .array(v) }
        else if let v = try? c.decode([String: ModelHubJSON].self) { self = .object(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
    var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int(exactly: v)
        default: return nil
        }
    }
    var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }
    var arrayValue: [ModelHubJSON]? { if case .array(let v) = self { return v }; return nil }
    var objectValue: [String: ModelHubJSON]? { if case .object(let v) = self { return v }; return nil }

    static func from<T: Encodable>(_ value: T) throws -> ModelHubJSON {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(ModelHubJSON.self, from: data)
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(type, from: data)
    }
}

struct ModelHubRequest: Codable, Equatable, Sendable {
    let id: String
    let op: String
    let params: [String: ModelHubJSON]?
}

struct ModelHubServerMessage: Codable, Equatable, Sendable {
    let id: String
    let type: String
    let name: String?
    let text: String?
    let fraction: Double?
    let data: ModelHubJSON?
    let code: String?
    let message: String?
}

struct ModelRefDTO: Codable, Equatable, Sendable {
    let kind: String
    let accountId: String?
    let model: String?
    let effort: String?
    let recordId: String?

    init(_ ref: ModelRef) {
        switch ref {
        case .cloud(let accountID, let model, let effort):
            kind = "cloud"; accountId = accountID; self.model = model; self.effort = effort; recordId = nil
        case .local(let recordID):
            kind = "local"; accountId = nil; model = nil; effort = nil; recordId = recordID
        }
    }

    var modelRef: ModelRef? {
        switch kind {
        case "cloud":
            guard let accountId, !accountId.isEmpty else { return nil }
            return .cloud(accountID: accountId, model: model, effort: effort)
        case "local":
            guard let recordId, !recordId.isEmpty else { return nil }
            return .local(recordID: recordId)
        default: return nil
        }
    }
}

struct ModelInfoDTO: Codable, Equatable, Sendable {
    let ref: ModelRefDTO
    let title: String
    let shortTitle: String
    let kind: String
    let company: String
    let tier: String
    let abilities: [String]
    let personal: Bool
    let pair: Bool
    let promptBudget: Int?
    let unusable: String?

    var modelInfo: ModelInfo? {
        guard let parsedRef = ref.modelRef else { return nil }
        return ModelInfo(
            ref: parsedRef,
            title: title,
            shortTitle: shortTitle,
            kind: kind == "cloud" ? .cloud : .local,
            company: company,
            tier: ModelTier(rawValue: tier) ?? .small,
            abilities: Set(abilities.compactMap(ModelAbility.init(rawValue:))),
            personal: personal,
            pair: pair,
            promptBudget: promptBudget,
            unusable: unusable
        )
    }
}

struct ModelAccountDTO: Codable, Equatable, Sendable {
    let id: String
    let provider: String
    let name: String
    let isSchool: Bool
    let isLocal: Bool

    var account: Account {
        Account(id: id, provider: Account.Provider(rawValue: provider) ?? .ollama, name: name, isSchool: isSchool)
    }
}

struct ModelHubChoiceDTO: Codable, Equatable, Sendable {
    let kind: String
    let tier: String?
    let ref: ModelRefDTO?

    init(_ choice: ModelChoice) {
        switch choice {
        case .auto(let t): kind = "auto"; tier = t.rawValue; ref = nil
        case .fixed(let r): kind = "fixed"; tier = nil; ref = ModelRefDTO(r)
        case .localOnly: kind = "localOnly"; tier = nil; ref = nil
        }
    }
}

struct ModelHubStatus: Equatable, Sendable {
    let online: Bool
    let screenEngineReady: Bool
    let screenIsOn: Bool
    let defaultScreenModel: ModelRef?
}

struct ScreenPointDTO: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

struct ScreenSizeDTO: Codable, Equatable, Sendable {
    let w: Double
    let h: Double
    init(_ s: CGSize) { w = Double(s.width); h = Double(s.height) }
}

struct ScreenRectDTO: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    init(_ r: CGRect) { x = Double(r.minX); y = Double(r.minY); w = Double(r.width); h = Double(r.height) }
}

struct ScreenProfileDTO: Codable, Equatable, Sendable {
    let budget: Int
    let contextCrop: Bool
    let rekeyShare: Double
    let measured: Bool
}

struct ScreenFeedDTO: Codable, Equatable, Sendable {
    let tokens: Int
    let visionMS: Int
    let prefillMS: Int
    let unitPoints: Double?
    let needKeyframe: Bool
    let skipped: Bool
}

struct ScreenAnswerDTO: Codable, Equatable, Sendable {
    let action: String
    let mark: Int?
    let x: Double?
    let y: Double?
    let point: ScreenPointDTO?
    let destination: ScreenPointDTO?
    let direction: String?
    let keys: String?
    let text: String?
    let url: String?
    let valid: Bool
    let raw: String
    let prefillMS: Int
    let decodeMS: Int
    let totalMS: Int
    let needKeyframe: Bool
}

struct ScreenScoreDTO: Codable, Equatable, Sendable {
    let candidate: String
    let logProb: Double
}

struct ScreenScoresDTO: Codable, Equatable, Sendable {
    let scores: [ScreenScoreDTO]
    let shares: [Double]
    let prefillMS: Int
    let totalMS: Int
}

struct ModelHubImageInput: Codable, Equatable, Sendable {
    let path: String?
    let base64: String?
    let mime: String?
    init(path: String? = nil, base64: String? = nil, mime: String? = "image/png") {
        self.path = path; self.base64 = base64; self.mime = mime
    }
}

struct ModelHubCropInput: Codable, Equatable, Sendable {
    let image: ModelHubImageInput
    let rect: ScreenRectDTO
}

// MARK: - Client Token Storage (Keychain in production, in-memory in tests)

final class ModelHubTokenStore: @unchecked Sendable {
    static let service = "Eye of Providence modelhub token"
    static let account = "token"

    private let lock = NSLock()
    private let useRealKeychain: Bool
    private var memoryToken: String?

    init(useRealKeychain: Bool = EyeStore.usesRealHome) {
        self.useRealKeychain = useRealKeychain
    }

    func load() -> String? {
        if !useRealKeychain { return lock.withLock { memoryToken } }
        var out: CFTypeRef?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else { return nil }
        return token
    }

    func save(_ token: String?) {
        if !useRealKeychain {
            lock.withLock { memoryToken = token }
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        SecItemDelete(query as CFDictionary)
        guard let token, !token.isEmpty, let data = token.data(using: .utf8) else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = Self.service
        SecItemAdd(add as CFDictionary, nil)
    }
}
