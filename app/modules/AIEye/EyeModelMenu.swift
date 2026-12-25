import Foundation
import AIAccounts
import AILocalization
import AIModels
@preconcurrency import AIRuntime

/// The accounts the user agreed to send Eye's screen to, and how far: "small" (Auto · fast's small models) or "any"
/// (Auto · accurate and a picked model). Saved as [account id: scope] under "eyeCloudConsent"; the old one agreement
/// ("eyeCloudAgreed", Auto's smallest models) becomes "small" for the personal Claude and ChatGPT accounts there are.
enum EyeConsent {
    static let key = "eyeCloudConsent", oldKey = "eyeCloudAgreed"

    /// Personal Claude and ChatGPT accounts: the ones Auto may ever send to (their screen rule is checked per step).
    static func personal(_ accounts: [Account]) -> [Account] {
        accounts.filter { $0.provider.traits.ephemeral && $0.provider.traits.pictures == .inline && !$0.isSchool }
    }
    /// The agreements, the old one moved over once (only when the accounts are known, so none is lost at start).
    static func read(accounts: [Account], defaults: UserDefaults = .app) -> [String: String] {
        if let saved = defaults.dictionary(forKey: key) as? [String: String] { return saved }
        guard defaults.bool(forKey: oldKey), !accounts.isEmpty else { return [:] }
        let moved = Dictionary(personal(accounts).map { ($0.id, "small") }, uniquingKeysWith: { a, _ in a })
        defaults.set(moved, forKey: key)
        return moved
    }
    static func covers(_ consent: [String: String], _ account: String, any: Bool) -> Bool {
        consent[account] == "any" || (!any && consent[account] == "small")
    }
    static func agree(_ accounts: [String], any: Bool, defaults: UserDefaults = .app) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        for id in accounts where all[id] != "any" { all[id] = any ? "any" : "small" }
        defaults.set(all, forKey: key)
    }
}

/// One row of the menu.
public struct EyeMenuRow: Identifiable {
    public enum Kind { case header, pick(ModelChoice, repo: String?), info, recheck, manage }
    public let id: String
    public let kind: Kind
    public let title: String
    public private(set) var detail: String? = nil       // the order, a tag, or why it cannot be picked
    public private(set) var tip: String? = nil          // the bench's numbers
    public private(set) var enabled = true
    public private(set) var checked = false
}

extension EyeController {
    /// The menu's rows, in order (EyeController owns the choice; the rows are only what the menu shows).
    public func menuRows() -> [EyeMenuRow] {
        let (accounts, usage) = link?.eyeSource ?? ([], [:])
        var rows: [EyeMenuRow] = []
        for tier in [ModelTier.small, .medium] {
            let auto = ModelChoice.auto(tier)
            rows.append(EyeMenuRow(id: auto.saved, kind: .pick(auto, repo: nil), title: Self.autoTitle(tier), detail: Self.autoOrder(tier),
                                   tip: tier == .medium ? L("목표마다 조금 느리지만 더 정확한 모델 순서", "A little slower a step, more accurate models") : nil,
                                   checked: choice == auto))
        }
        // Every model is listed, also the accounts not agreed to yet: picking one asks (agree). Grey: Eye's own check.
        let listed = ModelHub.candidates(.eyeStep, ModelAsk(need: [.vision, .ephemeral], skip: Set(broken.keys)), accounts: accounts, usage: usage)
        var group: String?, shown = Set<String>(), local: [String] = [], excluded: [EyeMenuRow] = []
        for row in listed {
            switch row.ref {
            case .local(let id):
                local.append(String(id.dropFirst(ModelRecord.id(.eye, "").count)))
            case .cloud(let id, let model, _):
                guard let account = accounts.first(where: { $0.id == id }) else { continue }
                // An account that never gets the screen: school or work, or a kind that keeps a transcript (Gemini).
                guard let model else {
                    let why = account.isSchool ? L("학교 계정은 화면을 받지 않음", "School accounts never get the screen") : L("지원 안 함", "Not supported")
                    excluded.append(EyeMenuRow(id: "x-" + id, kind: .info, title: Self.who(account), detail: why, tip: why, enabled: false))
                    continue
                }
                if group != id {
                    group = id
                    rows.append(EyeMenuRow(id: "h-" + id, kind: .header,
                                           title: Self.who(account) + " · ☁︎ " + L("화면을 이 계정으로 보냄", "the screen goes to this account")))
                }
                let pick = ModelChoice.fixed(.cloud(accountID: id, model: model, effort: "low"))
                // Eye's own words first (its screen rule, a refused call's reason), then the hub's (sign-in, usage, list, offline).
                let why = AICapabilities.rule(account, .screen) == .off ? L("AI별 권한에서 '화면'이 꺼져 있어요", "Screen is off in AI Settings")
                    : broken[id + "|" + model] ?? row.unusable
                shown.insert(id + "|" + model)
                rows.append(EyeMenuRow(id: pick.saved, kind: .pick(pick, repo: nil), title: row.shortTitle, detail: why ?? EyeBench.tag(model)?.title,
                                       tip: why ?? EyeBench.benchNote(model, title: row.shortTitle), enabled: why == nil, checked: choice == pick))
            }
        }
        // A picked model no longer in any list (account removed, model gone): shown, never swapped for another.
        if let (id, model) = fixedCloud, !shown.contains(id + "|" + model) {
            rows.append(EyeMenuRow(id: choice.saved, kind: .pick(choice, repo: nil), title: model, detail: pickedProblem ?? L("사용 불가", "Unavailable"),
                                   enabled: false, checked: true))
        }
        rows.append(EyeMenuRow(id: "h-local", kind: .header, title: L("이 Mac · 화면이 Mac 밖으로 나가지 않음", "This Mac · the screen never leaves it")))
        let currentRepo = Self.screenRepo()
        for repo in local {
            let title = ModelRecord.shortTitle(repo)
            rows.append(EyeMenuRow(id: "local:" + repo, kind: .pick(.localOnly, repo: repo), title: title, detail: EyeBench.tag(repo)?.title,
                                   tip: EyeBench.benchNote(repo, title: title), checked: !isAuto && !isFixedCloud && currentRepo == repo))
        }
        if local.isEmpty {
            rows.append(EyeMenuRow(id: "local-none", kind: .info, title: !ModelHub.screenEngineReady ? L("엔진 없음", "No engine") : L("받은 모델 없음", "No model installed"),
                                   detail: L("모델 관리…에서 받기", "Get one in Manage Models…"), enabled: false))
        }
        if !excluded.isEmpty {
            rows.append(EyeMenuRow(id: "h-none", kind: .header, title: L("쓸 수 없음", "Not available")))
            rows += excluded
        }
        // A picked model that cannot answer, or one a refused call greyed out: check connection, permission and usage again.
        if pickedProblem != nil || !broken.isEmpty {
            rows.append(EyeMenuRow(id: "recheck", kind: .recheck, title: L("다시 확인", "Check Again"),
                                   detail: pickedProblem, tip: L("연결·권한·사용량과 모델 목록만 다시 봐요. 행동을 다시 하지 않아요.", "Looks at connection, permission, usage and the model lists again; no action is redone.")))
        }
        rows.append(EyeMenuRow(id: "manage", kind: .manage, title: L("모델 관리…", "Manage Models…")))
        return rows
    }

    /// What the menu button says: Auto with the model it would use now, a picked model, or the local one.
    public var choiceTitle: String {
        switch choice {
        case .auto(let tier):
            let now = (cloud ?? (isOn ? nil : cloudPick())).map(Self.modelTitle) ?? (isOn || !localReady ? L("로컬", "local") : ModelRecord.shortTitle(Self.screenRepo()))
            return Self.autoTitle(tier) + " — " + now
        case .fixed(.cloud(let id, let model, _)):
            let model = model ?? ""
            let account = (link?.eyeSource.accounts ?? []).first { $0.id == id }
            let title = account.map { Self.who($0) + " · " + Self.modelTitle($0, model) } ?? model
            return "☁︎ " + title + (pickedProblem == nil ? "" : " — " + L("사용 불가", "unavailable"))
        case .localOnly, .fixed(.local):
            return ModelRecord.shortTitle(Self.screenRepo())
        }
    }

    /// The menu's pick, from the panel or the settings card.
    public func picked(_ row: EyeMenuRow) {
        switch row.kind {
        case .pick(let choice, let repo): setChoice(choice, local: repo)
        case .manage: link?.openEyeModels()
        case .recheck: recheck()
        case .header, .info: break
        }
    }
}
