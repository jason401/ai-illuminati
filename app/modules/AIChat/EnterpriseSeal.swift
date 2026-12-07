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

    // The app keeps the key in memory once it has it: the Keychain is asked at most once per run (a prompt the first time, or
    // after the Keychain lost the app's "Always Allow"), and never again after it refused, until the user tries again
    // (Settings ▸ Memory). Asking may wait for the user, so MemoryStore never asks while it holds its lock: it uses knownKey().
    private static let cacheLock = NSLock(), askLock = NSLock()
    private static var cached: SymmetricKey?
    private static var refusedNow = false

    // The key without asking anyone: the one in memory. Tests keep the same rule with their key file, so they see what the
    // app does (forget() stands for the next run).
    static func knownKey() -> SymmetricKey? { cacheLock.lock(); defer { cacheLock.unlock() }; return cached }
    static func forget() { cacheLock.lock(); cached = nil; refusedNow = false; cacheLock.unlock() }
    // The Keychain said no or was locked this run: not asked again until retry().
    static var refused: Bool { cacheLock.lock(); defer { cacheLock.unlock() }; return refusedNow }
    static func retry() { cacheLock.lock(); refusedNow = false; cacheLock.unlock() }

    // The key, asking the Keychain if it is not known yet (one question at a time). Made only when there is none at all:
    // a locked or refused Keychain (or an unreadable key file) never gets a second one, so a sealed file always keeps the key
    // it was sealed with.
    static func key(create: Bool) -> SymmetricKey? {
        if let key = knownKey() { return key }
        askLock.lock(); defer { askLock.unlock() }
        if let key = knownKey() { return key }   // asked by another thread meanwhile
        guard !refused else { return nil }
        let key = found(stored(), create: create)
        var said = false
        if key == nil, case .unavailable = stored(peek: true) { said = true }
        cacheLock.lock()
        cached = key
        refusedNow = said
        cacheLock.unlock()
        return key
    }

    private static func found(_ stored: Stored, create: Bool) -> SymmetricKey? {
        switch stored {
        case .key(let key): return key
        case .unavailable: return nil
        case .missing:
            guard create else { return nil }
            let key = SymmetricKey(size: .bits256)
            if store(key) { return key }
            if case .key(let made) = self.stored() { return made }   // made at the same moment elsewhere
            return nil
        }
    }

    // peek: only whether the item is there (asking for attributes shows no prompt), so a refusal is told from a missing key.
    private static func stored(peek: Bool = false) -> Stored {
        guard usesKeychain else {
            guard FileManager.default.fileExists(atPath: keyFile.path) else { return .missing }
            guard let data = try? Data(contentsOf: keyFile), data.count == 32 else { return .unavailable }
            return .key(SymmetricKey(data: data))
        }
        var out: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                          kSecAttrAccount as String: account, (peek ? kSecReturnAttributes : kSecReturnData) as String: true,
                                          kSecMatchLimit as String: kSecMatchLimitOne] as CFDictionary, &out)
        if status == errSecItemNotFound { return .missing }
        if peek { return .unavailable }   // there (or the Keychain is locked): not missing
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
