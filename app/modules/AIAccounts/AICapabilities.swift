import Foundation

public enum AICapability: String, CaseIterable {
    // outside: asking for run_outside_sandbox's card (on or off only; with the terminal off it is off too).
    // userSettings: Claude's own ~/.claude hooks, allow rules and personal MCP (off by default; always off for Enterprise accounts).
    case terminal, outside, web, screen, input, apps, chrome, userSettings

    fileprivate var defaultRule: CapabilityRule {
        switch self {
        case .terminal, .outside, .web: return .on
        case .screen, .input, .apps, .chrome, .userSettings: return .off
        }
    }
}

public enum CapabilityRule: String, CaseIterable {
    case off, ask, on
}

public enum AICapabilities {
    public static func rule(_ account: Account, _ capability: AICapability) -> CapabilityRule {
        if capability == .userSettings && (!account.provider.traits.userSettings || account.isSchool) { return .off }
        let saved = UserDefaults.app.string(forKey: key(account, capability))
        return saved.flatMap(CapabilityRule.init(rawValue:)) ?? capability.defaultRule
    }

    public static func set(_ rule: CapabilityRule, for account: Account, _ capability: AICapability) {
        if capability == .userSettings && (!account.provider.traits.userSettings || account.isSchool) { return }
        UserDefaults.app.set(rule.rawValue, forKey: key(account, capability))
    }

    private static func key(_ account: Account, _ capability: AICapability) -> String {
        "aiCapabilities.\(capability.rawValue).\(account.id)"
    }
}
