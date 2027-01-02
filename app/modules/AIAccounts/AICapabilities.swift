import Foundation

public enum AICapability: String, CaseIterable {
    // outside: asking for run_outside_sandbox's card (on or off only; with the terminal off it is off too).
    // userSettings: Claude's own ~/.claude hooks, allow rules and personal MCP (off by default, since they bypass the
    // app's AutoGuard; always off for Enterprise accounts).
    case terminal, outside, web, screen, input, apps, chrome, userSettings

    fileprivate var defaultRule: CapabilityRule { self == .userSettings ? .off : .on }
}

public enum CapabilityRule: String, CaseIterable {
    case off, ask, on
}

// One app-wide value per capability (2027-01-01, the user's decision): every AI follows it. Only what an account cannot
// have stays per account: Claude in Chrome and My Claude Code settings are Claude's alone, the latter never for Enterprise.
public enum AICapabilities {
    public static func rule(_ capability: AICapability) -> CapabilityRule {
        (PermissionSwitches.value(key(capability)) as? String).flatMap(CapabilityRule.init(rawValue:)) ?? capability.defaultRule
    }

    public static func set(_ rule: CapabilityRule, _ capability: AICapability) {
        PermissionSwitches.set(rule.rawValue, forKey: key(capability))
    }

    // What this account gets of the app-wide value.
    public static func rule(_ account: Account, _ capability: AICapability) -> CapabilityRule {
        guard allows(account, capability) else { return .off }
        if capability == .outside && rule(.terminal) == .off { return .off }
        return rule(capability)
    }

    // Whether the capability exists for this account at all (Settings by AI shows "Claude only" for the two that do not).
    public static func allows(_ account: Account, _ capability: AICapability) -> Bool {
        switch capability {
        case .chrome: return account.provider == .claude
        case .userSettings: return account.provider.traits.userSettings && !account.isSchool
        case .terminal, .outside, .web, .screen, .input, .apps: return true
        }
    }

    public static func key(_ capability: AICapability) -> String { "capability.\(capability.rawValue)" }

    // Once: the per-AI values of the old grid ("aiCapabilities.<capability>.<account id>") are dropped, so every AI starts
    // from the app-wide defaults above.
    public static let migratedKey = "capabilitiesAppWide"
    public static func migrateToAppWide(defaults: UserDefaults = .app) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("aiCapabilities.") { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: migratedKey)
    }
}
