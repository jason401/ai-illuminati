import Foundation

// Lightweight independent types replacing AIAccounts / AIRuntime cancellation inside Eye of Providence.

public enum CapabilityRule: String, Codable, CaseIterable, Equatable, Sendable {
    case off, ask, on
}

public enum AICapability: String, CaseIterable, Equatable, Sendable {
    case screen, input, apps
}

public struct Account: Codable, Equatable, Sendable {
    public enum Provider: String, Codable, CaseIterable, Sendable {
        case claude, codex, gemini, ollama
        public var title: String {
            switch self {
            case .claude: return "Claude"
            case .codex: return "ChatGPT"
            case .gemini: return "Gemini"
            case .ollama: return "Local"
            }
        }
        public var isLocal: Bool { self == .ollama }
        public var supportsEphemeralVision: Bool { self == .claude || self == .codex }
    }
    public var id: String
    public var provider: Provider
    public var name: String
    public var isSchool: Bool
    public var model: String?

    public init(id: String, provider: Provider, name: String, isSchool: Bool = false, model: String? = nil) {
        self.id = id; self.provider = provider; self.name = name; self.isSchool = isSchool; self.model = model
    }
    public var isLocal: Bool { provider.isLocal }
    public var isCloud: Bool { !isLocal }
}

/// Eye's own sealed capability storage (defaults: screen=.on, input=.on [risky mode], apps=.on; tamper fails closed to .off).
enum AICapabilities {
    private static func storageKey(_ account: Account, _ cap: AICapability) -> String {
        "eyeCapabilities.\(account.id).\(cap.rawValue)"
    }

    static func rule(_ account: Account, _ cap: AICapability, defaults: UserDefaults = .app) -> CapabilityRule {
        let key = storageKey(account, cap)
        let read = EyeSealedSettings.read(key, defaults: defaults)
        if read.broken { return .off }
        if let raw = read.value as? String, let parsed = CapabilityRule(rawValue: raw) { return parsed }
        // Safe default for independent Eye of Providence: risky mode (.on with fullAccess == false -> cards on risky actions).
        return .on
    }

    static func set(_ rule: CapabilityRule, for account: Account, _ cap: AICapability, defaults: UserDefaults = .app) {
        EyeSealedSettings.set(rule.rawValue, forKey: storageKey(account, cap), defaults: defaults)
    }
}

/// Thread-safe cooperative cancellation token for ModelHubClient calls and Eye startup.
final class RunCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [() -> Void] = []

    var isCancelled: Bool { lock.withLock { cancelled } }

    func onCancel(_ handler: @escaping () -> Void) {
        let fireNow: Bool = lock.withLock {
            if cancelled { return true }
            handlers.append(handler)
            return false
        }
        if fireNow { handler() }
    }

    func cancel() {
        let callbacks: [() -> Void] = lock.withLock {
            if cancelled { return [] }
            cancelled = true
            let list = handlers
            handlers = []
            return list
        }
        callbacks.forEach { $0() }
    }
}
