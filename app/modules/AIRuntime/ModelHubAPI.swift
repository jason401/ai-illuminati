import Foundation
import CoreGraphics
import Darwin
import AIAccounts
import AIModels

// Generic local ModelHub API v1 (modelhub.sock, NDJSON over AF_UNIX SOCK_STREAM).
// Any external app (Eye of Providence, Skyfall, etc.) connects with zero AI Illuminati code changes.
// Framing, DTOs, and image path/size validation live here; transport and policy callbacks live in ModelHubServer.

public enum ModelHubErrorCode {
    public static let invalidRequest = "invalid_request"
    public static let frameTooLarge = "frame_too_large"
    public static let protocolMismatch = "protocol_mismatch"
    public static let unauthorized = "unauthorized"
    public static let approvalRequired = "approval_required"
    public static let denied = "denied"
    public static let forbidden = "forbidden"
    public static let notFound = "not_found"
    public static let unavailable = "unavailable"
    public static let cancelled = "cancelled"
    public static let timeout = "timeout"
    public static let unsupported = "unsupported"
    public static let failed = "failed"
}

public struct ModelHubWireError: Error, Equatable, Sendable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

/// Type-safe JSON value for NDJSON request params and response payloads.
public enum ModelHubJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([ModelHubJSON])
    case object([String: ModelHubJSON])

    public init(from decoder: Decoder) throws {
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

    public func encode(to encoder: Encoder) throws {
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

    public var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    public var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var intValue: Int? {
        switch self {
        case .int(let v): return v
        case .double(let v): return Int(exactly: v)
        default: return nil
        }
    }
    public var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }
    public var arrayValue: [ModelHubJSON]? { if case .array(let v) = self { return v }; return nil }
    public var objectValue: [String: ModelHubJSON]? { if case .object(let v) = self { return v }; return nil }

    public static func from<T: Encodable>(_ value: T) throws -> ModelHubJSON {
        let data = try ModelHubWire.encoder.encode(value)
        return try ModelHubWire.decoder.decode(ModelHubJSON.self, from: data)
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try ModelHubWire.encoder.encode(self)
        return try ModelHubWire.decoder.decode(type, from: data)
    }
}

public struct ModelHubRequest: Codable, Equatable, Sendable {
    public let id: String
    public let op: String
    public let params: [String: ModelHubJSON]?

    public init(id: String, op: String, params: [String: ModelHubJSON]? = nil) {
        self.id = id; self.op = op; self.params = params
    }
}

/// One server -> client NDJSON line: stream event, cumulative text chunk, progress, final ok, or final error.
public struct ModelHubServerMessage: Codable, Equatable, Sendable {
    public let id: String
    public let type: String
    public let name: String?
    public let text: String?
    public let fraction: Double?
    public let data: ModelHubJSON?
    public let code: String?
    public let message: String?

    public init(id: String, type: String, name: String? = nil, text: String? = nil, fraction: Double? = nil,
                data: ModelHubJSON? = nil, code: String? = nil, message: String? = nil) {
        self.id = id; self.type = type; self.name = name; self.text = text; self.fraction = fraction
        self.data = data; self.code = code; self.message = message
    }

    public static func event(id: String, name: String) -> ModelHubServerMessage {
        ModelHubServerMessage(id: id, type: "event", name: name)
    }
    /// Cumulative reply text so far (matches `ModelHub.stream` / `ScreenCloudCall.send`).
    public static func chunk(id: String, text: String) -> ModelHubServerMessage {
        ModelHubServerMessage(id: id, type: "chunk", text: text)
    }
    public static func progress(id: String, text: String? = nil, fraction: Double? = nil) -> ModelHubServerMessage {
        ModelHubServerMessage(id: id, type: "progress", text: text, fraction: fraction)
    }
    public static func ok(id: String, data: ModelHubJSON = .object([:])) -> ModelHubServerMessage {
        ModelHubServerMessage(id: id, type: "ok", data: data)
    }
    public static func error(id: String, code: String, message: String) -> ModelHubServerMessage {
        ModelHubServerMessage(id: id, type: "error", code: code, message: message)
    }
}

// MARK: - DTOs

public struct ModelRefDTO: Codable, Equatable, Sendable {
    public let kind: String            // "cloud" | "local"
    public let accountId: String?
    public let model: String?
    public let effort: String?
    public let recordId: String?

    public init(kind: String, accountId: String? = nil, model: String? = nil, effort: String? = nil, recordId: String? = nil) {
        self.kind = kind; self.accountId = accountId; self.model = model; self.effort = effort; self.recordId = recordId
    }

    public init(_ ref: ModelRef) {
        switch ref {
        case .cloud(let accountID, let model, let effort):
            self.init(kind: "cloud", accountId: accountID, model: model, effort: effort)
        case .local(let recordID):
            self.init(kind: "local", recordId: recordID)
        }
    }

    public var modelRef: ModelRef? {
        switch kind {
        case "cloud":
            guard let accountId, !accountId.isEmpty else { return nil }
            return .cloud(accountID: accountId, model: model, effort: effort)
        case "local":
            guard let recordId, !recordId.isEmpty else { return nil }
            return .local(recordID: recordId)
        default:
            return nil
        }
    }
}

public struct ModelInfoDTO: Codable, Equatable, Sendable {
    public let ref: ModelRefDTO
    public let title: String
    public let shortTitle: String
    public let kind: String
    public let company: String
    public let tier: String
    public let abilities: [String]
    public let personal: Bool
    public let pair: Bool
    public let promptBudget: Int?
    public let unusable: String?

    public init(_ info: ModelInfo) {
        self.ref = ModelRefDTO(info.ref)
        self.title = info.title
        self.shortTitle = info.shortTitle
        self.kind = info.kind == .cloud ? "cloud" : "local"
        self.company = info.company.rawValue
        self.tier = Self.tierString(info.tier)
        self.abilities = info.abilities.map(Self.abilityString).sorted()
        self.personal = info.personal
        self.pair = info.pair
        self.promptBudget = info.promptBudget
        self.unusable = info.unusable
    }

    public static func tierString(_ tier: ModelTier) -> String {
        switch tier { case .small: return "small"; case .medium: return "medium"; case .large: return "large" }
    }
    public static func parseTier(_ raw: String) -> ModelTier? {
        switch raw { case "small": return .small; case "medium": return .medium; case "large": return .large; default: return nil }
    }
    public static func abilityString(_ ability: ModelAbility) -> String {
        switch ability {
        case .vision: return "vision"
        case .tools: return "tools"
        case .pictures: return "pictures"
        case .web: return "web"
        case .searchOnly: return "searchOnly"
        case .streams: return "streams"
        case .sessions: return "sessions"
        case .effort: return "effort"
        case .ephemeral: return "ephemeral"
        case .youtube: return "youtube"
        }
    }
    public static func parseAbility(_ raw: String) -> ModelAbility? {
        switch raw {
        case "vision": return .vision
        case "tools": return .tools
        case "pictures": return .pictures
        case "web": return .web
        case "searchOnly": return .searchOnly
        case "streams": return .streams
        case "sessions": return .sessions
        case "effort": return .effort
        case "ephemeral": return .ephemeral
        case "youtube": return .youtube
        default: return nil
        }
    }
}

public struct ModelAccountDTO: Codable, Equatable, Sendable {
    public let id: String
    public let provider: String
    public let name: String
    public let isSchool: Bool
    public let isLocal: Bool

    public init(_ account: Account) {
        self.id = account.id
        self.provider = account.provider.rawValue
        self.name = account.name
        self.isSchool = account.isSchool
        self.isLocal = account.isLocal
    }
}

public struct ModelHubChoiceDTO: Codable, Equatable, Sendable {
    public let kind: String            // "auto" | "fixed" | "localOnly"
    public let tier: String?           // "small" | "medium" | "large"
    public let ref: ModelRefDTO?

    public init(kind: String, tier: String? = nil, ref: ModelRefDTO? = nil) {
        self.kind = kind; self.tier = tier; self.ref = ref
    }

    public init(_ choice: ModelChoice) {
        switch choice {
        case .auto(let tier): self.init(kind: "auto", tier: ModelInfoDTO.tierString(tier))
        case .fixed(let ref): self.init(kind: "fixed", ref: ModelRefDTO(ref))
        case .localOnly: self.init(kind: "localOnly")
        }
    }

    public var modelChoice: ModelChoice? {
        switch kind {
        case "auto":
            guard let t = tier.flatMap(ModelInfoDTO.parseTier) else { return nil }
            return .auto(t)
        case "fixed":
            guard let r = ref?.modelRef else { return nil }
            return .fixed(r)
        case "localOnly":
            return .localOnly
        default:
            return nil
        }
    }
}

public struct LocalLoadDTO: Codable, Equatable, Sendable {
    public struct MemoryDTO: Codable, Equatable, Sendable {
        public let total: Int64
        public let used: Int64
        public let model: Int64
        public let free: Int64
        public let swap: Int64
        public let pressure: Int
        public init(_ m: LocalLoad.Memory) {
            total = m.total; used = m.used; model = m.model; free = m.free; swap = m.swap; pressure = m.pressure.rawValue
        }
    }
    public let model: String?
    public let title: String?
    public let engine: String?
    public let accountId: String?
    public let pair: Bool
    public let answering: Bool
    public let until: Double?
    public let memory: MemoryDTO?

    public init(_ load: LocalLoad) {
        self.model = load.model; self.title = load.title; self.engine = load.engine; self.accountId = load.accountID
        self.pair = load.pair; self.answering = load.answering; self.until = load.until?.timeIntervalSince1970
        self.memory = load.memory.map(MemoryDTO.init)
    }
}

public struct ScreenPointDTO: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init(_ p: CGPoint) { self.x = Double(p.x); self.y = Double(p.y) }
    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

public struct ScreenSizeDTO: Codable, Equatable, Sendable {
    public let w: Double
    public let h: Double
    public init(w: Double, h: Double) { self.w = w; self.h = h }
    public var cgSize: CGSize { CGSize(width: w, height: h) }
}

public struct ScreenRectDTO: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

public struct ScreenProfileDTO: Codable, Equatable, Sendable {
    public let budget: Int
    public let contextCrop: Bool
    public let rekeyShare: Double
    public let measured: Bool
    public init(_ p: ScreenProfile) {
        budget = p.budget; contextCrop = p.contextCrop; rekeyShare = p.rekeyShare; measured = p.measured
    }
}

public struct ScreenFeedDTO: Codable, Equatable, Sendable {
    public let tokens: Int
    public let visionMS: Int
    public let prefillMS: Int
    public let unitPoints: Double?
    public let needKeyframe: Bool
    public let skipped: Bool
    public init(_ f: ScreenFeed) {
        tokens = f.tokens; visionMS = f.visionMS; prefillMS = f.prefillMS
        unitPoints = f.unitPoints; needKeyframe = f.needKeyframe; skipped = f.skipped
    }
}

public struct ScreenAnswerDTO: Codable, Equatable, Sendable {
    public let action: String
    public let mark: Int?
    public let x: Double?
    public let y: Double?
    public let point: ScreenPointDTO?
    public let destination: ScreenPointDTO?
    public let direction: String?
    public let keys: String?
    public let text: String?
    public let url: String?
    public let valid: Bool
    public let raw: String
    public let prefillMS: Int
    public let decodeMS: Int
    public let totalMS: Int
    public let needKeyframe: Bool
    public init(_ a: ScreenAnswer) {
        action = a.action; mark = a.mark; x = a.x; y = a.y
        point = a.point.map(ScreenPointDTO.init); destination = a.destination.map(ScreenPointDTO.init)
        direction = a.direction; keys = a.keys; text = a.text; url = a.url
        valid = a.valid; raw = a.raw; prefillMS = a.prefillMS; decodeMS = a.decodeMS
        totalMS = a.totalMS; needKeyframe = a.needKeyframe
    }
}

public struct ScreenScoreDTO: Codable, Equatable, Sendable {
    public let candidate: String
    public let logProb: Double
    public init(_ s: ScreenScore) { candidate = s.candidate; logProb = s.logProb }
}

public struct ScreenScoresDTO: Codable, Equatable, Sendable {
    public let scores: [ScreenScoreDTO]
    public let shares: [Double]
    public let prefillMS: Int
    public let totalMS: Int
    public init(_ s: ScreenScores) {
        scores = s.scores.map(ScreenScoreDTO.init)
        shares = s.shares
        prefillMS = s.prefillMS
        totalMS = s.totalMS
    }
}

public struct ModelHubImageInput: Codable, Equatable, Sendable {
    public let path: String?
    public let base64: String?
    public let mime: String?
    public init(path: String? = nil, base64: String? = nil, mime: String? = nil) {
        self.path = path; self.base64 = base64; self.mime = mime
    }
}

public struct ModelHubCropInput: Codable, Equatable, Sendable {
    public let image: ModelHubImageInput
    public let rect: ScreenRectDTO
    public init(image: ModelHubImageInput, rect: ScreenRectDTO) { self.image = image; self.rect = rect }
}

// MARK: - Wire framing & validation

public enum ModelHubWire {
    public static let protocolVersion = 1
    public static let serverVersion = "1"
    public static let maxRequestBytes = 4 * 1024 * 1024
    public static let maxResponseBytes = 8 * 1024 * 1024
    public static let maxImageBytes = 20 * 1024 * 1024
    public static let maxInlineImageBytes = 2 * 1024 * 1024
    public static let maxImagesPerRequest = 3
    public static let defaultScopes = ["text", "vision", "screen", "local_screen"]
    public static var defaultSocketPath: String { AccountStore.supportDir + "/modelhub.sock" }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }
    static var decoder: JSONDecoder { JSONDecoder() }

    public static func decodeRequest(_ line: Data) -> Result<ModelHubRequest, ModelHubWireError> {
        if line.isEmpty { return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Empty request frame")) }
        if line.count > maxRequestBytes {
            return .failure(ModelHubWireError(ModelHubErrorCode.frameTooLarge, "Request frame exceeds \(maxRequestBytes) bytes"))
        }
        let req: ModelHubRequest
        do { req = try decoder.decode(ModelHubRequest.self, from: line) }
        catch { return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Malformed JSON request")) }
        guard !req.id.isEmpty, req.id.count <= 128, !req.op.isEmpty, req.op.count <= 64 else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Request requires valid id and op"))
        }
        return .success(req)
    }

    public static func encodeMessage(_ message: ModelHubServerMessage) throws -> Data {
        var data = try encoder.encode(message)
        if data.count + 1 > maxResponseBytes {
            throw ModelHubWireError(ModelHubErrorCode.frameTooLarge, "Response frame exceeds \(maxResponseBytes) bytes")
        }
        data.append(0x0A)
        return data
    }

    /// Reads an image from either a peer-owned regular file (symlinks rejected atomically via O_NOFOLLOW) or inline base64.
    public static func loadImage(_ input: ModelHubImageInput, peerUID: uid_t) -> Result<Data, ModelHubWireError> {
        if let path = input.path {
            guard input.base64 == nil else {
                return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Image must specify either path or base64, not both"))
            }
            return readOwnedFile(path, peerUID: peerUID, maxBytes: maxImageBytes)
        }
        if let b64 = input.base64 {
            // Quick upper bound before decoding to prevent huge base64 allocations.
            if b64.utf8.count > (maxInlineImageBytes * 4) / 3 + 16 {
                return .failure(ModelHubWireError(ModelHubErrorCode.frameTooLarge, "Inline base64 image exceeds \(maxInlineImageBytes) bytes"))
            }
            guard let data = Data(base64Encoded: b64), !data.isEmpty, data.count <= maxInlineImageBytes else {
                return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Invalid or oversized base64 image"))
            }
            return .success(data)
        }
        return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Image requires path or base64"))
    }

    static func readOwnedFile(_ path: String, peerUID: uid_t, maxBytes: Int) -> Result<Data, ModelHubWireError> {
        guard path.hasPrefix("/"), !path.contains("\0") else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Image path must be absolute"))
        }
        let parts = path.split(separator: "/")
        guard !parts.contains("..") else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Image path cannot contain '..'"))
        }
        // Check that no symlink sits along the target leaf (O_NOFOLLOW fails with ELOOP if leaf is a symlink).
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let err = errno
            let msg = err == ELOOP ? "Symlink image paths are not allowed" : "Could not open image file"
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, msg))
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Could not stat image file"))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Image path must be a regular file"))
        }
        guard st.st_uid == peerUID else {
            return .failure(ModelHubWireError(ModelHubErrorCode.forbidden, "Image file must be owned by connecting user"))
        }
        guard st.st_size > 0, st.st_size <= Int64(maxBytes) else {
            return .failure(ModelHubWireError(ModelHubErrorCode.frameTooLarge, "Image file must be between 1 and \(maxBytes) bytes"))
        }
        // Verify resolved realpath matches the opened path (prevents symlinked parent directories pointing elsewhere).
        let expected = URL(fileURLWithPath: path).standardizedFileURL.path
        var realBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(fd, F_GETPATH, &realBuf) == 0 else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Could not verify real image path"))
        }
        let realPath = String(cString: realBuf)
        // Allow /var -> /private/var and /tmp -> /private/tmp macOS canonical aliases while rejecting arbitrary symlinks.
        let normalizedExpected = expected.hasPrefix("/tmp/") ? "/private" + expected
            : expected.hasPrefix("/var/") ? "/private" + expected : expected
        guard realPath == expected || realPath == normalizedExpected else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Symlinked image directory is not allowed"))
        }
        var out = Data()
        out.reserveCapacity(Int(st.st_size))
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                return .failure(ModelHubWireError(ModelHubErrorCode.failed, "Failed reading image file"))
            }
            if n == 0 { break }
            if out.count + n > maxBytes {
                return .failure(ModelHubWireError(ModelHubErrorCode.frameTooLarge, "Image file exceeds \(maxBytes) bytes"))
            }
            out.append(contentsOf: chunk.prefix(n))
        }
        guard !out.isEmpty else {
            return .failure(ModelHubWireError(ModelHubErrorCode.invalidRequest, "Image file is empty"))
        }
        return .success(out)
    }
}
