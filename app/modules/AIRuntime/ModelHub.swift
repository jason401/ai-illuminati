import Foundation
import AIAccounts
import AILocalization
import AIModels

/// Role choices are persistent. Background picks share the menu's latest accounts and quota readings.
public enum ModelHub {
    private static let lock = NSLock()
    private static var latest: (accounts: [Account], usage: [String: AIUsage]) = ([], [:])

    public static func update(accounts: [Account], usage: [String: AIUsage]) {
        lock.withLock { latest = (accounts, usage) }
    }

    public static func choice(_ role: ModelRole) -> ModelChoice { ModelStore.choice(for: role) }
    public static func set(_ role: ModelRole, _ choice: ModelChoice) { ModelStore.set(role, choice: choice) }

    public static func pick(_ role: ModelRole, _ ask: ModelAsk) -> ModelPick {
        let snapshot = lock.withLock { latest }
        return pick(role, ask, accounts: snapshot.accounts, usage: snapshot.usage, online: CloudPick.online,
                    models: { CloudModels.choices($0).map(\.id) }, googleReachable: GeminiUsage.googleReachable)
    }

    static func pick(_ role: ModelRole, _ ask: ModelAsk, accounts: [Account], usage: [String: AIUsage], online: Bool,
                     models: (Account) -> [String], googleReachable: () -> Bool) -> ModelPick {
        let eye = role == .eyeStep
        func allowed(_ account: Account) -> Bool {
            account.isCloud && !account.isSchool && (!eye || EyeCloud.allowed(account)) && ask.allowed(account)
        }
        var need = ask.need
        if eye { need.formUnion([.vision, .ephemeral]) }
        switch choice(role) {
        case .fixed(.cloud(let id, let model, let effort)):
            // A fixed choice never reaches either fallback, even if the account disappeared.
            guard let account = accounts.first(where: { $0.id == id }) else {
                return .unavailable(L("계정이 없어요 (삭제됨)", "The account is gone"))
            }
            guard allowed(account) else { return .unavailable(L("허용되지 않은 계정이에요", "Account not allowed")) }
            let pick = CloudPick.Pick(account: account, model: model, effort: effort)
            return CloudResolver.fixed(pick, usage: usage[id], online: online, need: need, skip: ask.skip,
                                       models: models, googleReachable: googleReachable)
        case .fixed(.local(let id)):
            return LocalResolver.fixed(id, role: role, ask: ask)
        case .auto(let tier):
            let providers = Account.Provider.allCases.filter { $0.traits.kind == .cloud }
            if online, let pick = CloudResolver.best(accounts, usage: usage, providers: providers, tier: tier,
                                                     allowed: allowed, models: models, googleReachable: googleReachable,
                                                     need: need, skip: ask.skip, score: ask.score) {
                return .picked(CloudResolver.info(pick), note: nil)
            }
        case .localOnly: break
        }
        return LocalResolver.pick(role, ask)
    }
}
