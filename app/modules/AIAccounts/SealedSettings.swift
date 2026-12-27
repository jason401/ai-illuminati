import Foundation
import CryptoKit
import Security

// The permission switches (auto-approval, Eye's full access, Settings by AI) carry a seal (2026-12-27): an AI allowed to
// run commands could otherwise widen what it may do with `defaults write` or by editing the plist, around every card.
// Each sealed value has an HMAC (a secret in the login Keychain, made once) in `permissionSeal`, a value the app removed
// too, and that list has its own ("*"), so a value written, deleted or added outside the app reads `broken`: its owner
// takes its narrowest value until the user sets it again in the app. A list found changed starts again strict ("~"):
// every switch not set since reads broken, so deleting a switch together with the list never brings back its default.
// No Keychain: every switch reads broken. The first run of this version seals what is there (the user's settings).
// Tests and previews keep the secret in memory (never the real Keychain), as the settings themselves.
public enum SealedSettings {
    public static let sealKey = "permissionSeal"
    static let names: Set<String> = ["autoApprovalUntil", "autoApprovalWait", "autoApprovalScope", "eyeHandsFull", "modelHubClients"]
    static let prefixes = ["aiCapabilities."]
    public static func sealed(_ key: String) -> Bool { names.contains(key) || prefixes.contains { key.hasPrefix($0) } }

    public struct Read {
        public let value: Any?      // nil: not set (the owner's default)
        public let broken: Bool     // changed outside the app: the owner's narrowest value
    }

    // Told once per key when a seal no longer matches (the App posts a notification); again after the user set it.
    public static var onBroken: ((String) -> Void)?
    // Every change the app makes (key, the value that held before, the new one), on the main thread once the seal is
    // saved: the App logs it and tells the iPhone of a widening, wherever it was made.
    public static var onChange: ((String, Any?, Any?) -> Void)?
    private static let lock = NSRecursiveLock()
    private static var reported: Set<String> = [], writing: Set<String> = []
    private static var memorySecret: SymmetricKey?   // tests and previews
    private static var cachedSecret: SymmetricKey?
    private static var lastList: (seals: [String: String], ok: Bool)?   // the list's check, again only when it changed

    public static func read(_ key: String, defaults: UserDefaults = .app) -> Read {
        lock.lock(); defer { lock.unlock() }
        let value = defaults.object(forKey: key)
        if writing.contains(key) { return Read(value: value, broken: false) }
        guard let secret = secret(defaults) else { return Read(value: nil, broken: true) }
        let broken: Bool
        if let seals = verified(defaults, secret) {
            if let seal = seals[key] { broken = mac(secret, key, value) != seal } else { broken = value != nil || seals[strict] != nil }
        } else { broken = true }
        if broken, !reported.contains(key) {
            reported.insert(key)
            let tell = onBroken
            DispatchQueue.main.async { tell?(key) }
        }
        return Read(value: broken ? nil : value, broken: broken)
    }

    // The app's own change: the value and its seal together. A list that no longer matches starts again with this key,
    // so the other values stay broken until the user sets them.
    // Always on the main thread: a write posts didChangeNotification, which waits for every observer added with
    // queue .main; done from another thread while holding the lock, a main thread reading a switch waited for it and
    // the app hung (2026-12-27, ModelHub approval). Callers off main must not hold a lock the main thread takes.
    public static func set(_ value: Any?, forKey key: String, defaults: UserDefaults = .app) {
        guard Thread.isMainThread else { return DispatchQueue.main.sync { set(value, forKey: key, defaults: defaults) } }
        lock.lock()
        let before = sealed(key) ? read(key, defaults: defaults).value : defaults.object(forKey: key)
        // UserDefaults tells its observers at once, before the seal below: a read of this key meanwhile is this change.
        writing.insert(key)
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        if sealed(key), let secret = secret(defaults) {
            var seals = verified(defaults, secret) ?? [strict: "1"]
            // Read back: a Bool comes back as the same CFBoolean, a Double as its number, so the seal is of what is stored.
            seals[key] = mac(secret, key, defaults.object(forKey: key))
            save(seals, defaults, secret)
            reported.remove(key)
        }
        writing.remove(key)
        let after = defaults.object(forKey: key), tell = onChange
        lock.unlock()
        // At once (the caller's own change, so the App knows who made it).
        tell?(key, before, after)
    }

    // Whether a change can be sealed now (the Keychain's secret can be read): a list the user approves again is kept.
    public static func canSeal(defaults: UserDefaults = .app) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return secret(defaults) != nil
    }

    // Whether any sealed value reads broken now (the phone's 권한 screen shows a line).
    public static func anyBroken(defaults: UserDefaults = .app) -> Bool {
        let keys = Set(defaults.dictionaryRepresentation().keys.filter(sealed)).union(names)
        return keys.contains { read($0, defaults: defaults).broken }
    }

    // MARK: Seals

    static func canonical(_ value: Any) -> String {
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? "b:" + (number.boolValue ? "1" : "0") : "d:" + String(number.doubleValue)
        }
        if let text = value as? String { return "s:" + text }
        return "x:" + String(describing: value)
    }
    static let strict = "~"
    // nil: removed by the app (so a value put back around it reads broken too).
    static func mac(_ secret: SymmetricKey, _ key: String, _ value: Any?) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data((key + "\u{0}" + (value.map(canonical) ?? "-")).utf8), using: secret)).base64EncodedString()
    }
    private static func listMAC(_ seals: [String: String], _ secret: SymmetricKey) -> String {
        let lines = seals.filter { $0.key != "*" }.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator: "\n")
        return Data(HMAC<SHA256>.authenticationCode(for: Data(lines.utf8), using: secret)).base64EncodedString()
    }
    // The list when its own seal matches; nil when it was changed or removed.
    private static func verified(_ defaults: UserDefaults, _ secret: SymmetricKey) -> [String: String]? {
        guard let seals = defaults.dictionary(forKey: sealKey) as? [String: String] else { return nil }
        if let lastList, lastList.seals == seals { return lastList.ok ? seals : nil }
        let ok = seals["*"] == listMAC(seals, secret)
        lastList = (seals, ok)
        return ok ? seals : nil
    }
    private static func save(_ seals: [String: String], _ defaults: UserDefaults, _ secret: SymmetricKey) {
        var seals = seals.filter { $0.key != "*" }
        seals["*"] = listMAC(seals, secret)
        defaults.set(seals, forKey: sealKey)
    }

    // MARK: The secret

    static let service = "AI Illuminati permission seal", account = "seal"
    static var usesRealKeychain: Bool { AccountStore.usesRealHome }

    // The Keychain's secret; the first time (none there) it is made and what is stored now is sealed. nil: the Keychain
    // could not be read (locked): every sealed value reads broken until it can, never a new secret over the old one.
    private static var failedAt: Date?
    static var refuseForTests = false   // tests: a Keychain that cannot be read
    private static func secret(_ defaults: UserDefaults) -> SymmetricKey? {
        if let cachedSecret { return cachedSecret }
        // A Keychain that refused is asked again after a minute, not on every read (it may show a prompt each time).
        if let failedAt, Date().timeIntervalSince(failedAt) < 60 { return nil }
        if !usesRealKeychain {
            if refuseForTests { return refused() }
            if memorySecret == nil { memorySecret = SymmetricKey(size: .bits256); migrate(defaults, memorySecret!) }
            return memorySecret
        }
        var out: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        switch SecItemCopyMatching(query as CFDictionary, &out) {
        case errSecSuccess:
            guard let data = out as? Data, data.count == 32 else { return refused() }
            cachedSecret = SymmetricKey(data: data)
        case errSecItemNotFound:
            // Made (and what is stored sealed) only on the main thread: that writes UserDefaults under the lock, which
            // waits for the main thread's observers. Off it, every switch reads broken until the main thread's next read.
            guard Thread.isMainThread else { return nil }
            let made = SymmetricKey(size: .bits256)
            let data = made.withUnsafeBytes { Data($0) }
            let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                                      kSecValueData as String: data, kSecAttrLabel as String: service]
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return refused() }
            cachedSecret = made
            migrate(defaults, made)
        default: return refused()
        }
        return cachedSecret
    }
    // Every switch reads off meanwhile; the user hears it once (as a broken seal of the list itself).
    private static func refused() -> SymmetricKey? {
        failedAt = Date()
        if !reported.contains(sealKey) {
            reported.insert(sealKey)
            let tell = onBroken
            DispatchQueue.main.async { tell?(sealKey) }
        }
        return nil
    }

    // The first run: what is stored now is the user's (an older version kept it unsealed).
    private static func migrate(_ defaults: UserDefaults, _ secret: SymmetricKey) {
        var seals: [String: String] = [:]
        for (key, value) in defaults.dictionaryRepresentation() where sealed(key) && defaults.object(forKey: key) != nil {
            seals[key] = mac(secret, key, value)
        }
        save(seals, defaults, secret)
    }

    // Tests: a new in-memory secret, as on a Mac where this version runs for the first time.
    static func resetForTests() {
        lock.lock(); defer { lock.unlock() }
        precondition(!usesRealKeychain)
        memorySecret = nil; reported = []; lastList = nil; failedAt = nil; refuseForTests = false
    }
}
