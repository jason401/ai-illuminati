import AppKit
import SwiftUI
import AIAccounts
import AILocalization
import AIModels
@preconcurrency import AIRuntime
import AIEye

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
@MainActor struct EyeModelCard: View {
    @ObservedObject var eye: EyeController

    var body: some View {
        SettingsCard(title: L("판단 모델", "Model"),
                     help: L("자동 · 빠름: Haiku → ChatGPT 소형 → 로컬. 자동 · 정확: Sonnet → Terra(없으면 Sol) → 로컬. 직접 고른 클라우드 모델은 못 쓰면 멈추고 다른 계정·모델로 보내지 않아요. 로컬 모델은 화면이 이 Mac 밖으로 나가지 않아요. 클라우드는 모델이 필요한 단계마다 화면을 보내고 구독 사용량을 써요. 학교·회사 계정, Gemini, AI별 권한에서 '화면'이 꺼진 계정은 쓰지 않아요. 앱 열기·스크롤·단축키 같은 규칙 단계는 모델 없이 바로 해요.",
                             "Auto · fast: Haiku → small ChatGPT → local. Auto · accurate: Sonnet → Terra (else Sol) → local. A cloud model you pick stops when it cannot answer and nothing goes to another account or model. A local model keeps the screen on this Mac. A cloud model gets the screen at each step that needs a model and uses your subscription. School or work accounts, Gemini and accounts whose Screen permission is off are never used. Rule steps (opening apps, scrolling, shortcuts) need no model.")) {
            let rows = eye.menuRows()
            SettingsRow(title: L("모델", "Model")) {
                Menu {
                    ForEach(rows) { row in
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
            SettingsRow(title: L("오프라인용 로컬", "Local when offline")) {
                let ref = ModelHub.screenModel
                Text(ModelRecord.shortTitle(EyeController.screenRepo(ref))).foregroundStyle(eye.isAuto ? .primary : .secondary)
                if !ModelHub.screenEngineReady {
                    Button(L("엔진 설치", "Install Engine")) { EyePanel.shared.show(focus: false); eye.install() }.disabled(eye.busy || eye.isOn)
                } else if !ModelHub.screenModelReady(ref) {
                    Button(L("모델 받기", "Get Model")) { EyePanel.shared.show(focus: false); eye.pullModel() }.disabled(eye.busy || eye.isOn)
                }
                Spacer()
                Button(L("모델 관리…", "Manage Models…")) { eye.link?.openEyeModels() }
            }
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
    }

    /// The bench line of the model that decides (or would): the same words as its tooltip.
    private var benchLine: String? {
        if let pick = eye.cloud ?? eye.cloudPick() { return EyeBench.benchNote(pick.model ?? "", title: EyeController.modelTitle(pick)) }
        if let (_, model) = eye.fixedCloud { return EyeBench.benchNote(model, title: model) }
        let repo = EyeController.screenRepo()
        return EyeBench.benchNote(repo, title: ModelRecord.shortTitle(repo))
    }
}
