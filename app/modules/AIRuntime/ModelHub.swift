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

    /// An account of the menu's latest list (`update`), for a call by reference.
    static func account(_ id: String) -> Account? { lock.withLock { latest.accounts.first { $0.id == id } } }
    static func snapshot() -> (accounts: [Account], usage: [String: AIUsage]) { lock.withLock { latest } }

    public static func choice(_ role: ModelRole) -> ModelChoice { ModelStore.choice(for: role) }
    public static func set(_ role: ModelRole, _ choice: ModelChoice) { ModelStore.set(role, choice: choice) }

    public static func pick(_ role: ModelRole, _ ask: ModelAsk) -> ModelPick {
        let snapshot = lock.withLock { latest }
        return pick(role, ask, accounts: snapshot.accounts, usage: snapshot.usage)
    }

    /// Picks from explicit accounts and usage readings (a chat's model or Settings status on the main thread).
    /// `probe`: false skips network reachability checks (e.g. Google for Gemini) so UI code never blocks. `choice`: one
    /// not saved yet instead of the role's (Eye's menu tries a new one and saves it only once the switch worked).
    public static func pick(_ role: ModelRole, _ ask: ModelAsk, accounts: [Account], usage: [String: AIUsage],
                            probe: Bool = true, choice: ModelChoice? = nil) -> ModelPick {
        pick(role, ask, accounts: accounts, usage: usage, online: CloudPick.online,
             models: { CloudModels.choices($0).map(\.id) },
             googleReachable: probe ? GeminiUsage.googleReachable : { true }, choice: choice)
    }

    static func pick(_ role: ModelRole, _ ask: ModelAsk, accounts: [Account], usage: [String: AIUsage], online: Bool,
                     models: (Account) -> [String], googleReachable: () -> Bool, choice picked: ModelChoice? = nil) -> ModelPick {
        if role.engines == [.image] { return LocalResolver.picture(role, ask) }
        let eye = role.engines == [.eye]
        func allowed(_ account: Account) -> Bool {
            account.isCloud && (!eye || ScreenCloudPolicy.allowed(account)) && ask.allowed(account)
        }
        let need = needs(role, ask)
        switch picked ?? choice(role) {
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
                                                     need: need, skip: ask.skip, score: ask.score,
                                                     previous: ask.previous, moment: ask.moment) {
                return .picked(CloudResolver.info(pick), note: nil)
            }
        case .localOnly: break
        }
        return LocalResolver.pick(role, ask)
    }

    /// What the role always needs on top of the feature's ask: Eye's step sends the screen and keeps no transcript.
    static func needs(_ role: ModelRole, _ ask: ModelAsk) -> Set<ModelAbility> {
        role == .eyeStep ? ask.need.union([.vision, .ephemeral]) : ask.need
    }

    // MARK: List and capability (A9)

    public static var online: Bool { CloudPick.online }
    /// The last usage reading the menu fed (`update`); nil before one.
    public static func usage(_ account: Account) -> AIUsage? { lock.withLock { latest.usage[account.id] } }
    /// Why `account`'s `model` cannot answer now (gone, not personal, missing required `need`, caller's `allow` rule,
    /// failed in this run, not in the account's list, offline, signed out, no usage left); nil when it can.
    public static func unusable(_ account: Account?, model: String?, need: Set<ModelAbility> = [], personal: Bool = false,
                                usage: [String: AIUsage], broken: [String: String] = [:],
                                allow: ((Account) -> String?)? = nil) -> String? {
        unusable(account, model: model, need: need, personal: personal, usage: usage, online: CloudPick.online,
                 broken: broken, listed: account.map { CloudModels.choices($0).map(\.id) } ?? [], allow: allow)
    }
    static func unusable(_ account: Account?, model: String?, need: Set<ModelAbility>, personal: Bool,
                         usage: [String: AIUsage], online: Bool, broken: [String: String], listed: [String],
                         allow: ((Account) -> String?)?) -> String? {
        guard let account else { return L("계정이 없어요 (삭제됨)", "The account is gone") }
        if personal, account.isSchool { return L("학교·회사 계정은 화면을 받지 않아요", "School and work accounts never get the screen") }
        if !need.isEmpty {
            let has = account.isLocal ? info(account).abilities : CloudResolver.abilities(account.provider, model: model)
            if !need.isSubset(of: has) {
                return account.provider.traits.pictures == .files
                    ? L("\(account.provider.title)는 지원하지 않아요", "\(account.provider.title) is not supported")
                    : L("화면을 읽지 못하는 모델이에요", "This model cannot read the screen")
            }
        }
        if let why = allow?(account) { return why }
        return CloudResolver.unusable(account, model: model, usage: usage, online: online, broken: broken, listed: listed)
    }

    /// Every model of one entry: a cloud account's catalog (CloudModels.choices), or the local AI's models
    /// (Illuminati.models), each with its tier, abilities and why it cannot answer now.
    public static func models(for account: Account) -> [ModelInfo] {
        let usage = lock.withLock { latest.usage }
        return models(for: account, usage: usage, online: CloudPick.online, skip: [], choices: CloudModels.choices)
    }
    static func models(for account: Account, usage: [String: AIUsage], online: Bool, skip: Set<String>,
                       choices: (Account) -> [CloudModels.Choice]) -> [ModelInfo] {
        if account.isLocal { return Illuminati.isIt(account) ? Illuminati.models.map(localInfo) : [localInfo(Illuminati.spec(account))] }
        let list = choices(account), ids = list.map(\.id)
        return list.map { cloudInfo(account, model: $0.id, effort: nil, title: $0.title, usage: usage, online: online, skip: skip, listed: ids) }
    }

    /// The model the entry answers with now: a cloud account's set model (nil in `ref`: its CLI's default), the local
    /// AI's Settings pick (else its first model), or an old local entry's own model.
    public static func info(_ account: Account) -> ModelInfo {
        let usage = lock.withLock { latest.usage }
        if account.isLocal {
            guard Illuminati.unresolved(account) else { return localInfo(Illuminati.spec(of: account) ?? Illuminati.spec(account)) }
            if let spec = Illuminati.defaultModel.flatMap(Illuminati.spec(id:)) ?? Illuminati.models.first { return localInfo(spec) }
            // The local AI with no model yet: its name, never a made-up model.
            return ModelInfo(ref: .local(recordID: account.id), title: account.name, shortTitle: account.name, kind: .local,
                             company: account.provider, tier: .small, abilities: [], personal: true,
                             unusable: L("이 Mac에 받은 모델이 없어요", "No model on this Mac yet"))
        }
        let ids = CloudModels.choices(account).map(\.id)
        return cloudInfo(account, model: nil, effort: nil, title: nil, usage: usage, online: CloudPick.online, skip: [], listed: ids)
    }

    /// One model by its reference; nil when its account is gone or the local model is not on this Mac.
    public static func info(_ ref: ModelRef) -> ModelInfo? {
        switch ref {
        case .cloud(let id, let model, let effort):
            let snapshot = lock.withLock { latest }
            guard let account = snapshot.accounts.first(where: { $0.id == id }) else { return nil }
            let list = CloudModels.choices(account)
            return cloudInfo(account, model: model, effort: effort, title: list.first { $0.id == model }?.title,
                             usage: snapshot.usage, online: CloudPick.online, skip: [], listed: list.map(\.id))
        case .local(let id):
            if let spec = Illuminati.spec(id: id) { return localInfo(spec) }
            return LocalResolver.found(id).map { LocalResolver.row(id, $0.record, $0.account) }
        }
    }

    /// The models a role's menu shows, in the accounts' order, then this Mac's: grey ones too (`unusable` says why). A
    /// cloud account the role can never use (school or work for Eye, or missing capabilities) is one grey row
    /// without a model; a model without what it needs is left out. `ask.allowed` false greys the account's models;
    /// `ask.skip` greys the models that failed. A fixed choice no longer listed is not a candidate: the menu shows it
    /// from `choice(role)`.
    public static func candidates(_ role: ModelRole, _ ask: ModelAsk) -> [ModelInfo] {
        let snapshot = lock.withLock { latest }
        return candidates(role, ask, accounts: snapshot.accounts, usage: snapshot.usage)
    }
    /// The same from explicit accounts and usage readings, as `pick` takes them (Eye's menu and its steps read one source).
    /// An ask that refuses the local AI (chat routing's menu: cloud accounts only) lists none of this Mac's models, so a
    /// menu drawn on the main thread never scans the disk for rows it would only grey out.
    public static func candidates(_ role: ModelRole, _ ask: ModelAsk, accounts: [Account], usage: [String: AIUsage]) -> [ModelInfo] {
        let local = role.engines == [.eye] || ask.allowed(Illuminati.account) ? localModels(role) : []
        return candidates(role, ask, accounts: accounts, usage: usage, online: CloudPick.online, choices: CloudModels.choices, local: local)
    }
    static func candidates(_ role: ModelRole, _ ask: ModelAsk, accounts: [Account], usage: [String: AIUsage], online: Bool,
                           choices: (Account) -> [CloudModels.Choice],
                           local: [(id: String, record: ModelRecord, account: Account)]) -> [ModelInfo] {
        let need = needs(role, ask)
        let refused = L("허용되지 않은 계정이에요", "Account not allowed"), failed = L("이 모델은 이번 실행에서 실패했어요", "This model failed during this run")
        var rows: [ModelInfo] = []
        if role.kinds.contains(.cloud) {
            for account in accounts where account.isCloud {
                if role.engines == [.eye] && account.isSchool {
                    rows.append(accountRow(account, why: L("학교·회사 계정은 쓰지 않아요", "School and work accounts are not used"))); continue
                }
                guard need.isSubset(of: CloudResolver.abilities(account.provider, model: nil)) else {
                    rows.append(accountRow(account, why: L("필요한 기능이 없어요", "Required capability missing"))); continue
                }
                let allowed = ask.allowed(account)
                rows += models(for: account, usage: usage, online: online, skip: ask.skip, choices: choices)
                    .filter { need.isSubset(of: $0.abilities) }.map { allowed ? $0 : greyed($0, refused) }
            }
        }
        if role.kinds.contains(.local) {
            for (id, record, account) in local where role.fits(record) {
                let row = LocalResolver.row(id, record, account)
                guard need.isSubset(of: row.abilities) else { continue }
                rows.append(!ask.allowed(account) ? greyed(row, refused) : ask.skip.contains(id) ? greyed(row, failed) : row)
            }
        }
        return rows
    }
    /// This Mac's models a role may list: Eye's ready models, else the installed records (one scan).
    static func localModels(_ role: ModelRole) -> [(id: String, record: ModelRecord, account: Account)] {
        guard role.kinds.contains(.local) else { return [] }
        if role.engines == [.eye] {
            guard EyeEngine.engineReady else { return [] }
            return EyeEngine.choices.filter(EyeEngine.modelReady).compactMap { repo in
                let id = ModelRecord.id(.eye, repo)
                return LocalResolver.found(id).map { (id, $0.record, $0.account) }
            }
        }
        return ModelStore.scan().filter { $0.installed && $0.status != .unsupported && role.fits($0) }.map { ($0.id, $0, Illuminati.account) }
    }

    /// The local model in memory and the Mac's memory (LocalWatch's last reading; read it on the main thread).
    public static var localLoad: LocalLoad {
        let watch = LocalWatch.shared
        return localLoad(watch.loaded, watch.memory, answering: watch.answering)
    }
    static func localLoad(_ loaded: LocalModel.Loaded?, _ memory: LocalGauge.Memory?, answering: Bool) -> LocalLoad {
        guard let loaded else { return LocalLoad() }
        let pressure = LocalLoad.Pressure(rawValue: memory?.pressure.rawValue ?? 0) ?? .normal
        return LocalLoad(model: loaded.name, title: loaded.title, engine: loaded.engine, accountID: loaded.account, pair: loaded.pair,
                         answering: answering, until: loaded.until,
                         memory: memory.map { LocalLoad.Memory(total: $0.total, used: $0.used, model: $0.model, free: $0.free,
                                                                swap: $0.swap, pressure: pressure) })
    }

    // MARK: Rows

    static func cloudInfo(_ account: Account, model: String?, effort: String?, title: String?, usage: [String: AIUsage],
                          online: Bool, skip: Set<String>, listed: [String]) -> ModelInfo {
        let row = CloudResolver.info(CloudPick.Pick(account: account, model: model, effort: effort))
        let failed = Dictionary(skip.map { ($0, L("이 모델은 이번 실행에서 실패했어요", "This model failed during this run")) }) { a, _ in a }
        let why = CloudResolver.unusable(account, model: model ?? CloudModels.model(account), usage: usage, online: online,
                                         broken: failed, listed: listed)
        return ModelInfo(ref: row.ref, title: title.map { account.name + " · " + $0 } ?? row.title, shortTitle: title ?? row.shortTitle,
                         kind: row.kind, company: row.company, tier: row.tier, abilities: row.abilities, personal: row.personal,
                         pair: row.pair, promptBudget: row.promptBudget, unusable: why)
    }

    static func localInfo(_ spec: Illuminati.Spec) -> ModelInfo {
        let size = Illuminati.tier(spec)
        let tier: ModelTier = size == .large ? .large : size == .medium ? .medium : .small
        var abilities: Set<ModelAbility> = [.streams]
        if spec.vision == true { abilities.insert(.vision) }
        if spec.tools != false { abilities.insert(.tools) }
        return ModelInfo(ref: .local(recordID: spec.id), title: spec.title, shortTitle: spec.title, kind: .local, company: .ollama,
                         tier: tier, abilities: abilities, personal: true, pair: spec.isPair, promptBudget: LocalModel.budget(size).context)
    }

    /// A cloud account the role never uses: its name, no model.
    static func accountRow(_ account: Account, why: String) -> ModelInfo {
        ModelInfo(ref: .cloud(accountID: account.id, model: nil, effort: nil), title: account.name, shortTitle: account.name,
                  kind: .cloud, company: account.provider, tier: .large, abilities: [], personal: !account.isSchool, unusable: why)
    }

    static func greyed(_ row: ModelInfo, _ why: String) -> ModelInfo {
        ModelInfo(ref: row.ref, title: row.title, shortTitle: row.shortTitle, kind: row.kind, company: row.company, tier: row.tier,
                  abilities: row.abilities, personal: row.personal, pair: row.pair, promptBudget: row.promptBudget, unusable: why)
    }
}
