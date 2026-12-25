import AppKit
import SwiftUI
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
struct EyeMenuRow: Identifiable {
    enum Kind { case header, pick(ModelChoice, repo: String?), info, recheck, manage }
    let id: String
    let kind: Kind
    let title: String
    private(set) var detail: String? = nil       // the order, a tag, or why it cannot be picked
    private(set) var tip: String? = nil          // the bench's numbers
    private(set) var enabled = true
    private(set) var checked = false
}

extension EyeController {
    /// The menu's rows, in order (EyeController owns the choice; the rows are only what the menu shows).
    func menuRows() -> [EyeMenuRow] {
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
    var choiceTitle: String {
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
    func picked(_ row: EyeMenuRow) {
        switch row.kind {
        case .pick(let choice, let repo): setChoice(choice, local: repo)
        case .manage: link?.openEyeModels()
        case .recheck: recheck()
        case .header, .info: break
        }
    }
}

// Eye's model menu, one list for the panel's second line and Settings › Eye › Model: Auto · fast and Auto · accurate,
// each personal Claude or ChatGPT account's models that Eye supports (the model hub's eye.step candidates, greyed with
// the same check every step of a picked model runs), the local models this Mac has, and the accounts that never get the
// screen, grey with why.
// Tags come from the 2026-12 bench; its numbers are only in the tooltips (they belong to that date and those screens).

/// The panel's menu as an AppKit menu: a pull-down whose first item is the button's title.
@MainActor enum EyeModelMenu {
    static func fill(_ menu: NSMenu, rows: [EyeMenuRow], title: String, target: AnyObject, action: Selector) {
        menu.removeAllItems()
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        for row in rows {
            switch row.kind {
            case .header:
                if menu.items.count > 1 { menu.addItem(.separator()) }
                let item = NSMenuItem(title: row.title, action: nil, keyEquivalent: "")
                item.isEnabled = false
                item.attributedTitle = NSAttributedString(string: row.title, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
                menu.addItem(item)
            case .manage, .recheck:
                if menu.items.last?.representedObject as? String != "recheck" { menu.addItem(.separator()) }
                fallthrough
            case .pick, .info:
                let item = NSMenuItem(title: row.title, action: row.enabled ? action : nil, keyEquivalent: "")
                item.target = target
                item.isEnabled = row.enabled
                item.state = row.checked ? .on : .off
                item.toolTip = row.tip
                item.representedObject = row.id
                if let detail = row.detail {
                    let text = NSMutableAttributedString(string: row.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
                    text.append(NSAttributedString(string: "   " + detail, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
                    item.attributedTitle = text
                }
                item.setAccessibilityLabel([row.title, row.detail].compactMap { $0 }.joined(separator: ", "))
                menu.addItem(item)
            }
        }
    }
}

/// Settings › Eye › Model: the same menu, the offline local model (Auto only), who decides now and the bench line.
/// App lays it out in its own settings card and rows (`card`, `row`), so the page keeps one look.
@MainActor public struct EyeModelCard<Card: View, Row: View>: View {
    @ObservedObject var eye: EyeController
    let card: (_ title: String, _ help: String, _ content: AnyView) -> Card
    let row: (_ title: String, _ content: AnyView) -> Row

    public init(eye: EyeController, card: @escaping (_ title: String, _ help: String, _ content: AnyView) -> Card,
                row: @escaping (_ title: String, _ content: AnyView) -> Row) {
        self.eye = eye; self.card = card; self.row = row
    }

    public var body: some View {
        card(L("판단 모델", "Model"),
             L("자동 · 빠름: Haiku → ChatGPT 소형 → 로컬. 자동 · 정확: Sonnet → Terra(없으면 Sol) → 로컬. 직접 고른 클라우드 모델은 못 쓰면 멈추고 다른 계정·모델로 보내지 않아요. 로컬 모델은 화면이 이 Mac 밖으로 나가지 않아요. 클라우드는 모델이 필요한 단계마다 화면을 보내고 구독 사용량을 써요. 학교·회사 계정, Gemini, AI별 권한에서 '화면'이 꺼진 계정은 쓰지 않아요. 앱 열기·스크롤·단축키 같은 규칙 단계는 모델 없이 바로 해요.",
             "Auto · fast: Haiku → small ChatGPT → local. Auto · accurate: Sonnet → Terra (else Sol) → local. A cloud model you pick stops when it cannot answer and nothing goes to another account or model. A local model keeps the screen on this Mac. A cloud model gets the screen at each step that needs a model and uses your subscription. School or work accounts, Gemini and accounts whose Screen permission is off are never used. Rule steps (opening apps, scrolling, shortcuts) need no model."),
             AnyView(content))
    }

    @ViewBuilder private var content: some View {
        row(L("모델", "Model"), AnyView(EyeModelButton(eye: eye, manage: true)))
        row(L("오프라인용 로컬", "Local when offline"), AnyView(Group {
            let ref = ModelHub.screenModel
            Text(ModelRecord.shortTitle(EyeController.screenRepo(ref))).foregroundStyle(eye.isAuto ? .primary : .secondary)
            if !ModelHub.screenEngineReady {
                Button(L("엔진 설치", "Install Engine")) { EyePanel.shared.show(focus: false); eye.install() }.disabled(eye.busy || eye.isOn)
            } else if !ModelHub.screenModelReady(ref) {
                Button(L("모델 받기", "Get Model")) { EyePanel.shared.show(focus: false); eye.pullModel() }.disabled(eye.busy || eye.isOn)
            }
            Spacer()
            Button(L("모델 관리…", "Manage Models…")) { eye.link?.openEyeModels() }
        }))
        Text(eye.isFixedCloud ? L("직접 고른 클라우드 모델은 못 쓰면 멈춰서 로컬을 쓰지 않아요", "A picked cloud model stops instead of using the local one")
             : eye.isAuto ? L("자동일 때 클라우드를 못 쓰면 이 모델을 써요", "Auto uses it when no cloud model can answer")
             : L("지금 판단하는 모델이에요", "It decides now"))
            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10)
        Divider()
        VStack(alignment: .leading, spacing: 3) {
            Text(eye.brainLine)
            if let note = benchLine { Text(note) }
            Text(L("목표당 클라우드 호출 최대 \(EyeController.cloudLimit)번", "At most \(EyeController.cloudLimit) cloud calls a goal"))
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    /// The bench line of the model that decides (or would): the same words as its tooltip.
    private var benchLine: String? {
        if let pick = eye.cloud ?? eye.cloudPick() { return EyeBench.benchNote(pick.model ?? "", title: EyeController.modelTitle(pick)) }
        if let (_, model) = eye.fixedCloud { return EyeBench.benchNote(model, title: model) }
        let repo = EyeController.screenRepo()
        return EyeBench.benchNote(repo, title: ModelRecord.shortTitle(repo))
    }
}

/// The menu as a SwiftUI button: the settings card's, and the models window's without Manage Models… (`manage` false).
@MainActor struct EyeModelButton: View {
    @ObservedObject var eye: EyeController
    let manage: Bool

    var body: some View {
        Menu {
            ForEach(eye.menuRows().filter { row in if case .manage = row.kind { return manage }; return true }) { row in
                switch row.kind {
                case .header: Divider(); Text(row.title)
                case .manage, .recheck: Divider(); Button(row.title) { eye.picked(row) }.help(row.tip ?? "")
                case .pick, .info:
                    Button { eye.picked(row) } label: {
                        if row.checked { Image(systemName: "checkmark") }
                        Text(row.title + (row.detail.map { "   " + $0 } ?? ""))
                    }.disabled(!row.enabled).help(row.tip ?? "")
                }
            }
        } label: { Text(eye.choiceTitle).lineLimit(1).truncationMode(.middle) }
            .disabled(!eye.canSwitch)
            .help(eye.canSwitch ? "" : L("작업 중에는 바꿀 수 없어요", "Locked while Eye is working"))
    }
}

/// The models window's Roles tab row for eye.step: the role's name, Eye's choice and the same menu as Settings › Eye ›
/// Model, so both read and save one choice (consent, engine switch and undo stay in Eye). App lays the row out in its own
/// `LocalRow` (`row`: title, detail, note, menu).
@MainActor public struct EyeModelRoleRow<Row: View>: View {
    @ObservedObject var eye: EyeController
    let row: (_ title: String, _ detail: String, _ note: String, _ menu: AnyView) -> Row

    public init(eye: EyeController, row: @escaping (_ title: String, _ detail: String, _ note: String, _ menu: AnyView) -> Row) {
        self.eye = eye; self.row = row
    }

    public var body: some View {
        row(ModelRole.eyeStep.title, eye.choiceTitle,
            L("설정 › Eye › 모델과 같은 메뉴 · 고른 클라우드가 안 되면 멈춰요", "Same menu as Settings › Eye › Model · a picked cloud model stops"),
            AnyView(EyeModelButton(eye: eye, manage: false)))
    }
}
