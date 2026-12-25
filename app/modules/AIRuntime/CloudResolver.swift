import AIAccounts
import AILocalization
import AIModels

enum CloudResolver {
    typealias Pick = CloudPick.Pick
    // The CLI's quick pick includes the small-model word order, Google probe and provider-specific effort.
    private enum Rule { case quick, named(String), mid }
    private static let rules: [ModelTier: [ProviderTraits.Catalog: Rule]] = [
        .small: [.fixed: .quick, .appServer: .quick, .list: .quick],
        .medium: [.fixed: .named("sonnet"), .appServer: .mid, .list: .mid]
    ]

    static func best(_ accounts: [Account], usage: [String: AIUsage], providers: [Account.Provider], tier: ModelTier,
                     allowed: (Account) -> Bool, models: (Account) -> [String], googleReachable: () -> Bool = { false },
                     need: Set<ModelAbility> = [], skip: Set<String> = [], score: ((ModelInfo) -> Double?)? = nil) -> Pick? {
        guard let policy = rules[tier] else { return nil }
        var winner: Pick?, high: Double?
        var google: Bool?
        func reachable() -> Bool {
            if let google { return google }
            let result = googleReachable()
            google = result
            return result
        }
        // Stable sort preserves menu order on ties. Without scores stop before probing a later provider.
        for provider in providers {
            guard let rule = policy[provider.traits.catalog], let cli = CLIAdapters.adapter(provider) else { continue }
            let ready = accounts.compactMap { account -> (Account, Double)? in
                guard account.provider == provider, allowed(account) else { return nil }
                let reading = usage[account.id], left = reading?.leftNow ?? 50
                return reading?.needsLogin != true && left > 0 ? (account, left) : nil
            }.sorted { $0.1 > $1.1 }
            for (account, _) in ready {
                let pick: Pick
                switch rule {
                case .quick:
                    guard let quick = cli.quickPick({ models(account) }, googleReachable: reachable) else { continue }
                    pick = Pick(account: account, model: quick.model, effort: quick.effort)
                case .named(let model):
                    pick = Pick(account: account, model: model, effort: "low")
                case .mid:
                    guard provider.traits.catalog != .list || reachable(),
                          let model = midModel(models(account)) else { continue }
                    pick = Pick(account: account, model: model, effort: "low")
                }
                guard !skipped(pick, skip) else { continue }
                if need.isEmpty && score == nil { return pick }
                let row = info(pick)
                guard need.isSubset(of: row.abilities) else { continue }
                guard let score else { return pick }
                if winner == nil { winner = pick }
                if let value = score(row), high.map({ value > $0 }) ?? true {
                    winner = pick
                    high = value
                }
            }
        }
        return winner
    }

    static let midWords = ["terra", "sol"]
    static func midModel(_ ids: [String]) -> String? { firstModel(ids, words: midWords) }
    static func parts(_ id: String) -> [String] { id.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    static func firstModel(_ ids: [String], words: [String]) -> String? {
        for word in words {
            if let id = ids.first(where: { parts($0).contains(word) }) { return id }
        }
        return nil
    }

    private static func skipped(_ pick: Pick, _ skip: Set<String>) -> Bool {
        guard !skip.isEmpty else { return false }
        let prefix = pick.account.id + "|"
        if skip.contains(prefix + (pick.model ?? "")) { return true }
        // A nil override runs the account's configured model, which may itself have failed.
        guard pick.model == nil, let model = CloudModels.model(pick.account) else { return false }
        return skip.contains(prefix + model)
    }

    static func fixed(_ pick: Pick, usage: AIUsage?, online: Bool, need: Set<ModelAbility>, skip: Set<String>,
                      models: (Account) -> [String], googleReachable: () -> Bool) -> ModelPick {
        guard online else { return .unavailable(L("오프라인이에요", "Offline")) }
        if usage?.needsLogin == true { return .unavailable(L("다시 로그인해야 해요", "Sign in again")) }
        if let left = usage?.leftNow, left <= 0 { return .unavailable(L("사용량이 남지 않았어요", "No usage left")) }
        if skipped(pick, skip) { return .unavailable(L("이 모델은 이번 실행에서 실패했어요", "This model failed during this run")) }
        if let model = pick.model {
            let ids = models(pick.account)
            guard CloudModels.valid(model), ids.isEmpty || ids.contains(model) else {
                return .unavailable(L("이 계정의 모델 목록에 없어요", "Not in this account's model list"))
            }
        }
        let row = info(pick)
        guard need.isSubset(of: row.abilities) else { return .unavailable(L("필요한 기능이 없어요", "Required capability missing")) }
        if pick.account.provider.traits.catalog == .list && !googleReachable() {
            return .unavailable(L("Google에 연결할 수 없어요", "Cannot reach Google"))
        }
        return .picked(row, note: nil)
    }

    static func info(_ pick: Pick) -> ModelInfo {
        let account = pick.account, traits = account.provider.traits
        let name = pick.model ?? CloudModels.model(account)
        let ids = name.map { [$0] } ?? []
        let tier: ModelTier
        if name == "haiku" || CloudPick.smallModel(ids) != nil { tier = .small }
        else if name == "sonnet" || midModel(ids) != nil { tier = .medium }
        else { tier = .large }
        return ModelInfo(ref: .cloud(accountID: account.id, model: pick.model, effort: pick.effort),
                         title: account.name + (name.map { " · " + $0 } ?? ""), shortTitle: name ?? account.name,
                         kind: .cloud, company: account.provider, tier: tier, abilities: abilities(account.provider, model: name),
                         personal: !account.isSchool, promptBudget: traits.maxPromptBytes)
    }

    /// The kind's traits, and vision when this model reads pictures (the only ability that depends on the model).
    /// `model` nil: the account's default, unnamed (every kind reads pictures then).
    static func abilities(_ provider: Account.Provider, model: String?) -> Set<ModelAbility> {
        let traits = provider.traits
        var abilities: Set<ModelAbility> = [.tools, .web]
        if traits.pictures == .files || CLIAdapters.adapter(provider)?.readsScreen(model: model ?? "") == true {
            abilities.insert(.vision)
        }
        if traits.paints { abilities.insert(.pictures) }
        if traits.searchOnly { abilities.insert(.searchOnly) }
        if traits.streams { abilities.insert(.streams) }
        if traits.sessions { abilities.insert(.sessions) }
        if traits.effort { abilities.insert(.effort) }
        if traits.ephemeral { abilities.insert(.ephemeral) }
        if traits.youtube { abilities.insert(.youtube) }
        return abilities
    }

    /// Why this account's model cannot answer now, in the user's words; nil when it can. Not a feature's own rule
    /// (consent, screen permission): callers check those first. `broken`: `key` → why, models that refused a call
    /// (usage credits). `listed`: the account's model list (empty: not known, never a reason).
    static func unusable(_ account: Account, model: String?, usage: [String: AIUsage], online: Bool,
                         broken: [String: String], listed: [String]) -> String? {
        if let model, let why = broken[key(account, model)] { return why }
        if let model, !listed.isEmpty, !listed.contains(model) { return L("이 계정의 모델 목록에 없어요", "Not in this account's model list") }
        guard online else { return L("오프라인이에요", "Offline") }
        if usage[account.id]?.needsLogin == true { return L("다시 로그인해야 해요", "Sign in again") }
        if let left = usage[account.id]?.leftNow, left <= 0 { return L("사용량이 남지 않았어요", "No usage left") }
        return nil
    }
    /// "<account id>|<model>": a model that failed (`broken`, `ModelAsk.skip`).
    static func key(_ account: Account, _ model: String) -> String { account.id + "|" + model }
}
