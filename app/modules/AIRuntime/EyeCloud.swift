import Foundation
import AIAccounts
import AILocalization

// Compatibility helpers for Eye's cloud model rules: Eye itself runs cloud steps through ModelHub.stream/ask with
// EyePrompt (AIIntegrations, 25/40 & 27/40) and chooses models through ModelHub.pick/candidates (26/40). Only the
// general cloud-screen wrappers (`allowed`, `pick`, `midWords`/`midModel`, `supports`, `unusable`, `entries`, `excluded`,
// `key`, `needsCredits`) kept for existing hub/Eye parity tests and `CodexCLI.readsScreen` (`parts`/`notForEye`) remain
// here until those tests move to ModelHub (29/40+).
public enum EyeCloud {

    /// Who may see the screen: a personal account (never Enterprise), its own screen rule in AI Settings not off.
    public static func allowed(_ account: Account) -> Bool {
        account.provider.traits.ephemeral && account.provider.traits.pictures == .inline && !account.isSchool
            && AICapabilities.rule(account, .screen) != .off
    }

    /// The account and model for the next step; nil when offline or no account may (Eye then uses its local model).
    /// Auto · fast is the chat's cheapest pick (Claude Haiku, then a small ChatGPT model); Auto · accurate is Claude
    /// Sonnet, then a mid ChatGPT model (`midModel`: Terra, else Sol), an account without one skipped. Of each kind the
    /// account with the most usage left. `consented`: the accounts the user agreed to send the screen to (the App's).
    public static func pick(_ accounts: [Account], usage: [String: AIUsage], online: Bool = CloudPick.online, accurate: Bool = false,
                            models: (Account) -> [String] = { CloudModels.choices($0).map(\.id) },
                            consented: (Account) -> Bool = { _ in true }) -> CloudPick.Pick? {
        guard online else { return nil }
        return CloudResolver.best(accounts, usage: usage, providers: [.claude, .codex], tier: accurate ? .medium : .small,
                                  allowed: { allowed($0) && consented($0) }, models: models)
    }

    // MARK: The model the user picked (Settings › Eye, the panel's menu)

    /// Name words of mid ChatGPT models for Auto · accurate, in order: both answered all 20 bench steps (2026-12), Terra
    /// (made for screen work) faster.
    public static let midWords = CloudResolver.midWords
    /// The first mid model a catalog lists; nil: none. Whole parts of the name only, as CloudPick.smallModel.
    public static func midModel(_ ids: [String]) -> String? {
        CloudResolver.midModel(ids)
    }
    static func parts(_ id: String) -> [String] { CloudResolver.parts(id) }
    /// Catalog models that cannot read a screen and answer in text (pictures, voice, search): never in Eye's menu.
    static let notForEye = ["image", "audio", "realtime", "tts", "transcribe", "embedding", "search"]
    /// Whether Eye can send the screen to this model of this kind of account (Claude's four, ChatGPT's text models).
    public static func supports(_ provider: Account.Provider, model: String) -> Bool {
        CLIAdapters.adapter(provider)?.readsScreen(model: model) ?? false
    }

    /// Why this account and model cannot take the screen now, in the user's words; nil when it can. The panel's menu,
    /// the settings card and every step of a model the user picked ask this same question, so a model the menu offers is
    /// one the step may call. `broken`: "<account id>|<model>" → why, models that refused a call (usage credits).
    /// It checks no picture: nothing is sent.
    public static func unusable(_ account: Account?, model: String, usage: [String: AIUsage], online: Bool = CloudPick.online,
                                broken: [String: String] = [:],
                                models: (Account) -> [String] = { CloudModels.choices($0).map(\.id) }) -> String? {
        ModelHub.unusable(account, model: model, need: [.vision, .ephemeral], personal: true, usage: usage, online: online,
                          broken: broken, listed: account.map(models) ?? []) {
            AICapabilities.rule($0, .screen) == .off ? L("AI별 권한에서 '화면'이 꺼져 있어요", "Screen is off in AI Settings") : nil
        }
    }
    /// The key of `broken`.
    public static func key(_ account: Account, _ model: String) -> String { CloudResolver.key(account, model) }
    /// A reply or failure that says the model needs usage credits (Claude Fable on a subscription answers this as text).
    public static func needsCredits(_ text: String) -> Bool { text.lowercased().contains("usage credits") }

    /// One model in the menu: its account, id, title and why it cannot be picked now (nil: it can). Its bench tag is
    /// Eye's (EyeBench.tag of the model).
    public struct Entry: Equatable {
        public let account: Account, model: String, title: String, unusable: String?
        public static func == (a: Entry, b: Entry) -> Bool {
            a.account.id == b.account.id && a.model == b.model && a.title == b.title && a.unusable == b.unusable
        }
    }
    /// The menu's cloud models: each personal Claude or ChatGPT account (in the accounts' order) with every model its list
    /// has that Eye supports. School accounts and Gemini have no entries (`excluded` names them).
    public static func entries(_ accounts: [Account], usage: [String: AIUsage], online: Bool = CloudPick.online, broken: [String: String] = [:],
                               choices: (Account) -> [CloudModels.Choice] = CloudModels.choices) -> [Entry] {
        accounts.filter { [.claude, .codex].contains($0.provider) && !$0.isSchool }.flatMap { account -> [Entry] in
            let list = choices(account), ids = list.map(\.id)
            return list.filter { supports(account.provider, model: $0.id) }.map { choice in
                Entry(account: account, model: choice.id, title: choice.title,
                      unusable: unusable(account, model: choice.id, usage: usage, online: online, broken: broken, models: { _ in ids }))
            }
        }
    }
    /// Accounts that never get Eye's screen, with why: school or work, and Gemini (it reads pictures through a tool).
    public static func excluded(_ accounts: [Account]) -> [(account: Account, why: String)] {
        accounts.compactMap { account in
            if account.provider == .ollama { return nil }
            if account.isSchool { return (account, L("학교 계정은 화면을 받지 않음", "School accounts never get the screen")) }
            if account.provider == .gemini { return (account, L("지원 안 함", "Not supported")) }
            return nil
        }
    }
}
