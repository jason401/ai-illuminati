import Foundation
import CryptoKit
import Security

// Independent HMAC-SHA256 Keychain permission seal for Eye of Providence.
// Uses its own Keychain item ("Eye of Providence permission seal"), completely separated from AI Illuminati.
// Tests keep the secret in memory and never touch the real login Keychain.
enum EyeSealedSettings {
    static let sealKey = "eyePermissionSeal"
    static let names: Set<String> = ["eyeHandsFull", "eyeHandsMode", "eyeCloudConsent"]
    static let prefixes = ["eyeCapabilities."]
    static func sealed(_ key: String) -> Bool { names.contains(key) || prefixes.contains { key.hasPrefix($0) } }

    struct Read {
        let value: Any?
        let broken: Bool
    }

    static var onBroken: ((String) -> Void)?
    static var onChange: ((String, Any?, Any?) -> Void)?

    private static let lock = NSRecursiveLock()
    private static var reported: Set<String> = [], writing: Set<String> = []
    private static var memorySecret: SymmetricKey?
    private static var cachedSecret: SymmetricKey?
    private static var lastList: (seals: [String: String], ok: Bool)?

    static func read(_ key: String, defaults: UserDefaults = .app) -> Read {
        lock.lock(); defer { lock.unlock() }
        let value = defaults.object(forKey: key)
        if writing.contains(key) { return Read(value: value, broken: false) }
        guard let secret = secret(defaults) else { return Read(value: nil, broken: true) }
        let broken: Bool
        if let seals = verified(defaults, secret) {
            if let seal = seals[key] { broken = mac(secret, key, value) != seal } else { broken = value != nil || seals[strict] != nil }
        } else {
            broken = true
        }
        if broken, !reported.contains(key) {
            reported.insert(key)
            let tell = onBroken
            DispatchQueue.main.async { tell?(key) }
        }
        return Read(value: broken ? nil : value, broken: broken)
    }

    static func set(_ value: Any?, forKey key: String, defaults: UserDefaults = .app) {
        lock.lock()
        let before = sealed(key) ? read(key, defaults: defaults).value : defaults.object(forKey: key)
        writing.insert(key)
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        if sealed(key), let secret = secret(defaults) {
            var seals = verified(defaults, secret) ?? [strict: "1"]
            seals[key] = mac(secret, key, defaults.object(forKey: key))
            save(seals, defaults, secret)
            reported.remove(key)
        }
        writing.remove(key)
        let after = defaults.object(forKey: key), tell = onChange
        lock.unlock()
        if Thread.isMainThread { tell?(key, before, after) } else { DispatchQueue.main.async { tell?(key, before, after) } }
    }

    static func canonical(_ value: Any) -> String {
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? "b:" + (number.boolValue ? "1" : "0") : "d:" + String(number.doubleValue)
        }
        if let text = value as? String { return "s:" + text }
        if let dict = value as? [String: String] {
            return "m:" + dict.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
        }
        return "x:" + String(describing: value)
    }

    static let strict = "~"

    static func mac(_ secret: SymmetricKey, _ key: String, _ value: Any?) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data((key + "\u{0}" + (value.map(canonical) ?? "-")).utf8), using: secret)).base64EncodedString()
    }

    private static func listMAC(_ seals: [String: String], _ secret: SymmetricKey) -> String {
        let lines = seals.filter { $0.key != "*" }.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }.joined(separator: "\n")
        return Data(HMAC<SHA256>.authenticationCode(for: Data(lines.utf8), using: secret)).base64EncodedString()
    }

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
        lastList = (seals, true)
    }

    static let service = "Eye of Providence permission seal"
    static let account = "seal"
    static var usesRealKeychain: Bool { EyeStore.usesRealHome }

    private static var failedAt: Date?
    static var refuseForTests = false

    private static func secret(_ defaults: UserDefaults) -> SymmetricKey? {
        if let cachedSecret { return cachedSecret }
        if let failedAt, Date().timeIntervalSince(failedAt) < 60 { return nil }
        if !usesRealKeychain {
            if refuseForTests { return refused() }
            if memorySecret == nil { memorySecret = SymmetricKey(size: .bits256); startSafe(defaults, memorySecret!) }
            return memorySecret
        }
        var out: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        switch SecItemCopyMatching(query as CFDictionary, &out) {
        case errSecSuccess:
            guard let data = out as? Data, data.count == 32 else { return refused() }
            cachedSecret = SymmetricKey(data: data)
        case errSecItemNotFound:
            let made = SymmetricKey(size: .bits256)
            let data = made.withUnsafeBytes { Data($0) }
            let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                      kSecAttrService as String: service,
                                      kSecAttrAccount as String: account,
                                      kSecValueData as String: data,
                                      kSecAttrLabel as String: service]
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return refused() }
            cachedSecret = made
            startSafe(defaults, made)
        default: return refused()
        }
        return cachedSecret
    }

    private static func refused() -> SymmetricKey? {
        failedAt = Date()
        if !reported.contains(sealKey) {
            reported.insert(sealKey)
            let tell = onBroken
            DispatchQueue.main.async { tell?(sealKey) }
        }
        return nil
    }

    /// A new secret signed nothing yet: a switch already in the settings was written by someone else (or the Keychain item
    /// was deleted), so it is removed instead of sealed. A value written later without the app has no seal: it reads as off.
    private static func startSafe(_ defaults: UserDefaults, _ secret: SymmetricKey) {
        for key in defaults.dictionaryRepresentation().keys where sealed(key) { defaults.removeObject(forKey: key) }
        save([:], defaults, secret)
    }

    static func resetForTests() {
        lock.lock(); defer { lock.unlock() }
        precondition(!usesRealKeychain)
        memorySecret = nil; reported = []; lastList = nil; failedAt = nil; refuseForTests = false
    }
}

typealias SealedSettings = EyeSealedSettings
