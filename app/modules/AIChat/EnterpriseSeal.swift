import Foundation
import CryptoKit
import Security
import AIAccounts

// Seals memory/enterprise.json with AES-GCM: Enterprise.closedReads keeps Claude and local models out of it, but Codex, agy
// and a full-access Bash read the disk freely, so the file itself must say nothing. The key is a login-Keychain item the app
// made: another program asking for it makes macOS ask the user. Tests and previews (any home but the real one) keep it in a
// 0600 file in their own home and never touch the Keychain.
enum EnterpriseSeal {
    static let service = "AI Illuminati Enterprise Memory"
    static let account = "enterprise.json"
    static let magic = Data("AIIE1\n".utf8)   // a sealed file: these bytes, then nonce + ciphertext + tag
    private enum Stored { case key(SymmetricKey), missing, unavailable }

    // AccountStore gives every program but the app itself a throwaway or test home, never the real one.
    static var usesKeychain: Bool {
        URL(fileURLWithPath: AccountStore.home).standardizedFileURL.path
            == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }
    static var keyFile: URL { URL(fileURLWithPath: AccountStore.supportDir + "/memory/enterprise.key") }

    static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }
    static func seal(_ plain: Data, key: SymmetricKey) -> Data? {
        guard let combined = (try? AES.GCM.seal(plain, using: key))?.combined else { return nil }
        return magic + combined
    }
    static func open(_ sealed: Data, key: SymmetricKey) -> Data? {
        guard isSealed(sealed), let box = try? AES.GCM.SealedBox(combined: sealed.dropFirst(magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    // The key, made only when there is none at all: a locked or refused Keychain (or an unreadable key file) never gets a
    // second one, so a sealed file always keeps the key it was sealed with.
    static func key(create: Bool) -> SymmetricKey? {
        switch stored() {
        case .key(let key): return key
        case .unavailable: return nil
        case .missing:
            guard create else { return nil }
            let key = SymmetricKey(size: .bits256)
            if store(key) { return key }
            if case .key(let made) = stored() { return made }   // made at the same moment elsewhere
            return nil
        }
    }

    private static func stored() -> Stored {
        guard usesKeychain else {
            guard FileManager.default.fileExists(atPath: keyFile.path) else { return .missing }
            guard let data = try? Data(contentsOf: keyFile), data.count == 32 else { return .unavailable }
            return .key(SymmetricKey(data: data))
        }
        var out: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                          kSecAttrAccount as String: account, kSecReturnData as String: true,
                                          kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &out)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = out as? Data, data.count == 32 else { return .unavailable }
        return .key(SymmetricKey(data: data))
    }

    private static func store(_ key: SymmetricKey) -> Bool {
        let data = key.withUnsafeBytes { Data($0) }
        guard usesKeychain else {
            let fm = FileManager.default
            try? fm.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard !fm.fileExists(atPath: keyFile.path) else { return false }
            return fm.createFile(atPath: keyFile.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
        return SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                           kSecAttrAccount as String: account, kSecAttrLabel as String: service,
                           kSecValueData as String: data] as CFDictionary, nil) == errSecSuccess
    }
}
