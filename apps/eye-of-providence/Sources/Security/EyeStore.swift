import Foundation
import Darwin

// Independent data/settings isolation for Eye of Providence.
// Only Sources/App/main.swift calls EyeStore.useRealHome(); tests and previews always use a throwaway home
// (or EYE_TEST_HOME / AI_ILLUMINATI_TEST_HOME) and never touch real UserDefaults, Keychain, or real app data.
enum EyeStore {
    static let bundleID = "local.aiilluminati.eyeofprovidence"
    static let illuminatiBundleID = "local.aiilluminati"

    private static let lock = NSLock()
    private static var realHomeEnabled = false
    private static var throwawayHome: String = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("eye-of-providence-test-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8))",
                                    isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.path
    }()

    static var usesRealHome: Bool { lock.withLock { realHomeEnabled } }

    /// Called exclusively by Sources/App/main.swift at real app launch.
    static func useRealHome() {
        lock.withLock { realHomeEnabled = true }
    }

    static var home: String {
        if let env = ProcessInfo.processInfo.environment["EYE_TEST_HOME"], !env.isEmpty { return env }
        if let env = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"], !env.isEmpty { return env }
        if usesRealHome { return FileManager.default.homeDirectoryForCurrentUser.path }
        return throwawayHome
    }

    static var supportDir: String {
        let dir = home + "/Library/Application Support/Eye of Providence"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    static var logsDir: String {
        let dir = home + "/Library/Logs/Eye of Providence"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    static var tempImageDir: String {
        let dir = supportDir + "/tmp-images"
        // Our own 0700 folder, never followed: a link or a file put in its place is removed (unlink drops the link, not
        // what it points at) and the folder made again.
        var st = stat()
        if lstat(dir, &st) == 0, (st.st_mode & S_IFMT) != S_IFDIR { unlink(dir) }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if lstat(dir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid() { chmod(dir, 0o700) }
        return dir
    }

    /// Removes the screen pictures a call left behind: only this app's `eye-*.png` entries in its own folder, each by
    /// unlink (never a folder, never through a link).
    static func purgeTempImages() {
        let dir = tempImageDir
        var st = stat()
        guard lstat(dir, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == geteuid(),
              let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for item in items where item.hasPrefix("eye-") && item.hasSuffix(".png") {
            let path = dir + "/" + item
            if lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFDIR { unlink(path) }
        }
    }

    /// Location of AI Illuminati's ModelHub Unix domain socket.
    static var modelHubSocketPath: String {
        if let override = ProcessInfo.processInfo.environment["EYE_MODELHUB_SOCK"], !override.isEmpty { return override }
        return home + "/Library/Application Support/AI Illuminati/modelhub.sock"
    }

    private static var testDefaultsCache: [String: UserDefaults] = [:]

    static var defaults: UserDefaults {
        if usesRealHome,
           ProcessInfo.processInfo.environment["EYE_TEST_HOME"] == nil,
           ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] == nil {
            return UserDefaults(suiteName: bundleID) ?? .standard
        }
        let key = home
        return lock.withLock {
            if let existing = testDefaultsCache[key] { return existing }
            let suite = "eye.test." + String(abs(key.hashValue))
            let ud = UserDefaults(suiteName: suite) ?? UserDefaults()
            testDefaultsCache[key] = ud
            return ud
        }
    }

    static func resetTestDefaults() {
        precondition(!usesRealHome)
        let suite = "eye.test." + String(abs(home.hashValue))
        defaults.removePersistentDomain(forName: suite)
    }
}

extension UserDefaults {
    static var app: UserDefaults { EyeStore.defaults }
}

/// One-time read-only migration of non-sensitive preferences from AI Illuminati's domain.
/// Security switches (`eyeHandsFull`, `eyeHandsMode`, `eyeCloudConsent`) are NEVER migrated; Eye always starts safe (.risky).
enum EyeMigration {
    static let migratedKey = "eyeMigrated"
    static let nonSensitiveKeys: [String] = [
        "eyeVoiceLanguage",
        "eyeSpeed",
        "eyeSound",
        "eyeSpeakAnswers",
        "eyeListenMinimized",
        "eyeOverlayBG",
        "eyeOverlayFG",
        "eyeShortcut",
        "eyeDisplay",
        "eyeLimit",
        "eyeInstructions"
    ]
    // eyeBenchInbox is not copied: a folder that hands goals to the hands is named to this app on purpose, and the
    // old in-app Eye may still watch the same folder (both would take the same task).
    static let forbiddenSensitiveKeys: Set<String> = [
        "eyeHandsFull",
        "eyeHandsMode",
        "eyeCloudConsent",
        "eyeCloudAgreed",
        "permissionSeal",
        "modelHubClients",
        "eyeBenchInbox"
    ]

    static func migrateOnceIfNeeded(from source: UserDefaults? = nil, to target: UserDefaults = .app) {
        guard !target.bool(forKey: migratedKey) else { return }
        let legacy: UserDefaults?
        if let source {
            legacy = source
        } else if EyeStore.usesRealHome {
            legacy = UserDefaults(suiteName: EyeStore.illuminatiBundleID)
        } else {
            legacy = nil
        }
        if let legacy {
            for key in nonSensitiveKeys where !forbiddenSensitiveKeys.contains(key) {
                if target.object(forKey: key) == nil, let value = legacy.object(forKey: key) {
                    target.set(value, forKey: key)
                }
            }
        }
        target.set(true, forKey: migratedKey)
    }
}
