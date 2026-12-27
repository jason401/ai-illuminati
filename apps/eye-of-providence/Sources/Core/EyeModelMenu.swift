import AppKit
import SwiftUI

// Dynamic model menu for Eye of Providence, populated strictly from ModelHubClient's models.list snapshot.
struct EyeMenuRow: Identifiable {
    enum Kind { case header, pick(ModelChoice, repo: String?), info, recheck, openHub }
    let id: String
    let kind: Kind
    let title: String
    var detail: String? = nil
    var tip: String? = nil
    var enabled = true
    var checked = false
}

extension EyeController {
    func menuRows() -> [EyeMenuRow] {
        guard client.isConnected else {
            return [
                EyeMenuRow(id: "disconnected", kind: .info, title: L("ModelHub 미연결", "ModelHub disconnected"),
                           detail: L("AI Illuminati를 열어 주세요", "Open AI Illuminati"), enabled: false),
                EyeMenuRow(id: "open-hub", kind: .openHub, title: L("AI Illuminati 열기…", "Open AI Illuminati…"))
            ]
        }
        let snap = client.snapshot
        var rows: [EyeMenuRow] = []
        for tier in [ModelTier.small, .medium] {
            let auto = ModelChoice.auto(tier)
            rows.append(EyeMenuRow(id: auto.saved, kind: .pick(auto, repo: nil), title: Self.autoTitle(tier),
                                   detail: Self.autoOrder(tier),
                                   tip: tier == .medium ? L("목표마다 조금 느리지만 더 정확한 모델 순서", "A little slower per step, more accurate models") : nil,
                                   checked: choice == auto))
        }

        var group: String?, shown = Set<String>(), local: [String] = []
        let localPrefix = ModelRecord.id(.eye, "")
        for row in snap.models {
            switch row.ref {
            case .local(let id):
                if id.hasPrefix(localPrefix) { local.append(String(id.dropFirst(localPrefix.count))) }
            case .cloud(let id, let model, _):
                guard let account = snap.accounts.first(where: { $0.id == id }), let model else { continue }
                if group != id {
                    group = id
                    rows.append(EyeMenuRow(id: "h-" + id, kind: .header,
                                           title: Self.who(account) + " · ☁︎ " + L("화면을 이 계정으로 보냄", "screen goes to this account")))
                }
                let pick = ModelChoice.fixed(.cloud(accountID: id, model: model, effort: "low"))
                let why = broken["\(id)|\(model)"] ?? row.unusable
                shown.insert("\(id)|\(model)")
                rows.append(EyeMenuRow(id: pick.saved, kind: .pick(pick, repo: nil), title: row.shortTitle,
                                       detail: why ?? EyeBench.tag(model)?.title,
                                       tip: why ?? EyeBench.benchNote(model, title: row.shortTitle),
                                       enabled: why == nil, checked: choice == pick))
            }
        }

        if let (id, model) = fixedCloud, !shown.contains("\(id)|\(model)") {
            rows.append(EyeMenuRow(id: choice.saved, kind: .pick(choice, repo: nil), title: model,
                                   detail: pickedProblem ?? L("사용 불가", "Unavailable"), enabled: false, checked: true))
        }

        rows.append(EyeMenuRow(id: "h-local", kind: .header, title: L("이 Mac · 화면이 Mac 밖으로 나가지 않음", "This Mac · screen never leaves it")))
        let currentRepo = currentScreenRepo()
        for repo in local {
            let title = ModelRecord.shortTitle(repo)
            rows.append(EyeMenuRow(id: "local:" + repo, kind: .pick(.localOnly, repo: repo), title: title,
                                   detail: EyeBench.tag(repo)?.title, tip: EyeBench.benchNote(repo, title: title),
                                   checked: !isAuto && !isFixedCloud && currentRepo == repo))
        }
        if local.isEmpty {
            rows.append(EyeMenuRow(id: "local-none", kind: .info,
                                   title: !client.hubStatus.screenEngineReady ? L("엔진 없음", "No engine") : L("받은 모델 없음", "No model installed"),
                                   detail: L("AI Illuminati에서 받기", "Install in AI Illuminati"), enabled: false))
        }

        if !snap.excluded.isEmpty {
            rows.append(EyeMenuRow(id: "h-none", kind: .header, title: L("쓸 수 없음", "Not available")))
            for ex in snap.excluded {
                rows.append(EyeMenuRow(id: "x-" + ex.accountId, kind: .info, title: ex.name, detail: ex.why, tip: ex.why, enabled: false))
            }
        }

        if pickedProblem != nil || !broken.isEmpty {
            rows.append(EyeMenuRow(id: "recheck", kind: .recheck, title: L("다시 확인", "Check Again"), detail: pickedProblem))
        }
        rows.append(EyeMenuRow(id: "open-hub", kind: .openHub, title: L("AI Illuminati에서 모델 관리…", "Manage Models in AI Illuminati…")))
        return rows
    }

    var choiceTitle: String {
        guard client.isConnected else { return L("ModelHub 미연결", "ModelHub disconnected") }
        switch choice {
        case .auto(let tier):
            let now = (cloud ?? (isOn ? nil : cloudPick())).map { modelTitle($0) }
                ?? (isOn || !localReady ? L("로컬", "local") : ModelRecord.shortTitle(currentScreenRepo()))
            return Self.autoTitle(tier) + " — " + now
        case .fixed(.cloud(let id, let model, _)):
            let model = model ?? ""
            let acc = client.snapshot.accounts.first { $0.id == id }
            let label = acc.map { Self.who($0) + " · " + modelTitle($0, model) } ?? model
            return "☁︎ " + label + (pickedProblem == nil ? "" : " — " + L("사용 불가", "unavailable"))
        case .localOnly, .fixed(.local):
            return ModelRecord.shortTitle(currentScreenRepo())
        }
    }

    func picked(_ row: EyeMenuRow) {
        switch row.kind {
        case .pick(let choice, let repo): setChoice(choice, local: repo)
        case .recheck: recheck()
        case .openHub: openAIIlluminati()
        case .header, .info: break
        }
    }
}

@MainActor struct EyeModelMenuButton: View {
    @ObservedObject var eye: EyeController

    var body: some View {
        Menu {
            ForEach(eye.menuRows()) { row in
                switch row.kind {
                case .header:
                    Divider()
                    Text(row.title)
                case .recheck, .openHub:
                    Divider()
                    Button(row.title) { eye.picked(row) }.help(row.tip ?? "")
                case .pick, .info:
                    Button { eye.picked(row) } label: {
                        if row.checked { Image(systemName: "checkmark") }
                        Text(row.title + (row.detail.map { "   " + $0 } ?? ""))
                    }
                    .disabled(!row.enabled)
                    .help(row.tip ?? "")
                }
            }
        } label: {
            Text(eye.choiceTitle).lineLimit(1).truncationMode(.middle)
        }
        .disabled(!eye.canSwitch)
        .help(eye.canSwitch ? "" : L("작업 중에는 바꿀 수 없어요", "Locked while The Eye is working"))
    }
}
