import Foundation

// What each provider can do, in one table: code asks `provider.traits.streams` instead of `provider != .gemini`.
// Only "does this provider do X"; how its CLI does it (arguments, output) stays with the runner (AIRuntime).
// Names follow ModelAbility (docs/THREE_PART_PLAN.md 2.3), which later joins these with each model's own values.
public struct ProviderTraits: Equatable {
    public enum Kind: Equatable { case cloud, local }
    // How pictures reach the model: inline with the call (Claude, Codex, this Mac), or as files copied into a folder
    // the prompt names (Gemini).
    public enum Pictures: Equatable { case inline, files, none }
    // Where the model list comes from: fixed names (Claude), Codex's app-server, agy's list (Gemini), this Mac's disk.
    public enum Catalog: Equatable { case fixed, appServer, list, disk }
    // How its CLI takes the app's tool bridge and folder rules (AIWorkspace writes them): Claude's flags (--allowedTools,
    // --settings and its sandbox), Codex's -c config (under its managed policy), agy's plugin and policy files in the
    // launch folder, or none (this Mac's models read files through the app).
    public enum ToolRules: Equatable { case flags, config, plugin, app }

    public let kind: Kind
    public let streams: Bool            // sends the reply as it is written (Gemini: only at the end)
    public let searchOnly: Bool         // can search the web without reading pages (Claude, Codex)
    public let pictures: Pictures
    public let effort: Bool             // has thinking levels (CloudEffort); this Mac uses LocalThinking instead
    public let sessions: Bool           // a native session the next answer can resume
    public let ephemeral: Bool          // a run that keeps no transcript (--no-session-persistence / --ephemeral): Eye needs it
    public let userSettings: Bool       // the user's own CLI settings (~/.claude hooks, rules, MCP): AICapability.userSettings
    public let catalog: Catalog
    public let maxPromptBytes: Int?     // the longest prompt its CLI takes (Gemini 180000)
    public let paints: Bool             // draws pictures with its own image tool (Codex, Gemini)
    public let youtube: Bool            // reads YouTube pages and search results (Gemini)
    public let toolRules: ToolRules
}

extension Account.Provider {
    // The one place that knows each provider's traits.
    public var traits: ProviderTraits {
        switch self {
        case .claude:
            return ProviderTraits(kind: .cloud, streams: true, searchOnly: true, pictures: .inline, effort: true, sessions: true,
                                  ephemeral: true, userSettings: true, catalog: .fixed, maxPromptBytes: nil, paints: false, youtube: false,
                                  toolRules: .flags)
        case .codex:
            return ProviderTraits(kind: .cloud, streams: true, searchOnly: true, pictures: .inline, effort: true, sessions: true,
                                  ephemeral: true, userSettings: false, catalog: .appServer, maxPromptBytes: nil, paints: true, youtube: false,
                                  toolRules: .config)
        case .gemini:
            return ProviderTraits(kind: .cloud, streams: false, searchOnly: false, pictures: .files, effort: true, sessions: false,
                                  ephemeral: false, userSettings: false, catalog: .list, maxPromptBytes: 180_000, paints: true, youtube: true,
                                  toolRules: .plugin)
        case .ollama:
            return ProviderTraits(kind: .local, streams: true, searchOnly: false, pictures: .inline, effort: false, sessions: false,
                                  ephemeral: false, userSettings: false, catalog: .disk, maxPromptBytes: nil, paints: false, youtube: false,
                                  toolRules: .app)
        }
    }
}

extension Account {
    public var isCloud: Bool { provider.traits.kind == .cloud }
    public var isLocal: Bool { provider.traits.kind == .local }
}
