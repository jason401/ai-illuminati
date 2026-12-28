import Foundation

// The permission switches (auto-approval, Settings by AI, ModelHub's external apps) in UserDefaults like any setting.
// Every change the app makes goes through `set`, so the App logs it and tells the iPhone of a widening wherever it was made.
// An AI's command that would change them waits for the user (AutoApproval.switches). The HMAC seal with a secret in the
// Keychain (2026-12-27) was taken out (2026-12-28, the user's decision): once the Keychain could not be read, every switch
// read off and nothing could be saved, with no way back from the app.
public enum PermissionSwitches {
    static let names: Set<String> = ["autoApprovalUntil", "autoApprovalWait", "autoApprovalScope", "modelHubClients"]
    static let prefixes = ["aiCapabilities."]
    public static func isSwitch(_ key: String) -> Bool { names.contains(key) || prefixes.contains { key.hasPrefix($0) } }

    // Every change the app makes (key, the value that held before, the new one), on the main thread: the App logs it and
    // tells the iPhone of a widening. A change made on the main thread is told at once, so the App knows who made it.
    public static var onChange: ((String, Any?, Any?) -> Void)?

    public static func value(_ key: String, defaults: UserDefaults = .app) -> Any? { defaults.object(forKey: key) }

    public static func set(_ value: Any?, forKey key: String, defaults: UserDefaults = .app) {
        let before = defaults.object(forKey: key)
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        let after = defaults.object(forKey: key)
        guard let tell = onChange else { return }
        if Thread.isMainThread { tell(key, before, after) } else { DispatchQueue.main.async { tell(key, before, after) } }
    }
}
