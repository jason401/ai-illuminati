import Combine
import SwiftUI
import AIAccounts
import AIEye
import AILocalization
import AIModels
import AIRuntime

// The models window's Cloud tab: each cloud account's model list (ModelHub.models), read again with ↻ where the CLI
// gives it, and what uses each model: a role fixed on it and the account's own chat model. Nothing to delete or pin.
// Account-wide states (list, sign-in, usage, offline, school or work) show once per box, never on every row.
struct ModelsCloudTab: View {
    @ObservedObject var model: AppModel
    @ObservedObject var eye: EyeController     // Eye's model picked in Settings or the panel changes "used by"
    // A role picked on the Roles tab changes "used by"; a list read again redraws through it too (no @State: the
    // command line build lacks its macro plugin).
    @ObservedObject private var list = ModelListStore.shared

    private var accounts: [Account] { model.accounts.filter(\.isCloud) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("클라우드 계정 \(accounts.count)개 · 목록은 각 계정 CLI에서 읽어요 · 지우기 없음",
                   "\(accounts.count) cloud accounts · lists come from each account's CLI · nothing to delete"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if accounts.isEmpty {
                        LocalNote(text: L("클라우드 계정이 없어요. 설정 › 계정에서 추가해요", "No cloud accounts. Add one in Settings › Accounts"))
                    }
                    ForEach(accounts, id: \.id) { account in box(account) }
                }
            }
        }
        // The catalog reads only when a picker opens, at sign-in or on ↻: an account never read would stay empty. It
        // skips a list read today or a try in the last 15 minutes by itself.
        .onAppear { for account in accounts where ModelHub.canRefreshModels(account) { ModelHub.refreshModels(account) } }
        .onReceive(NotificationCenter.default.publisher(for: ModelHub.modelsChanged)) { _ in list.objectWillChange.send() }
        // An account's chat model or thinking level picked in Settings by AI is only saved in the settings.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)) { _ in list.objectWillChange.send() }
    }

    @ViewBuilder private func box(_ account: Account) -> some View {
        let state = ModelHub.modelListState(account), status = ModelHub.modelListStatus(account)
        let models = ModelHub.models(for: account), canRefresh = ModelHub.canRefreshModels(account)
        let detail = status.message ?? (canRefresh ? L("모델 \(models.count)개", "\(models.count) models")
                                                   : L("앱에 들어 있는 목록 · \(models.count)개", "Built into the app · \(models.count)"))
        LocalBox(title: ModelListStore.who(account), detail: detail, warn: state == .signedOut || state == .restricted,
                 accessory: canRefresh ? AnyView(refreshButton(account, reading: status.refreshing)) : nil) {
            if account.isSchool {
                LocalNote(text: L("Eye는 이 계정을 쓰지 않아요. 잠금이 없거나 이 조직으로 잠긴 채팅에서는 판정에 쓸 수 있어요.",
                                  "Eye never uses this account. It can judge messages in unlocked chats and chats locked to this organization."))
            }
            switch state {
            case .signingIn: EmptyView()   // the list was cleared at sign-in; the header says so
            case .signedOut:
                LocalNote(text: L("다시 로그인하면 목록을 읽어요 (로그아웃되면 앱이 이전 목록을 지워요)",
                                  "The list is read after you sign in again (signing out clears the old list)"), warn: true)
            case .restricted:
                LocalNote(text: L("이 계정의 채팅은 CLI 기본 모델로 해요", "This account's chats use the CLI's default model"))
            default:
                // Offline, signed out by usage, no usage left: once for the account, the rows stay as they are.
                if let why = ModelHub.unusable(account, model: nil, usage: model.latestUsage) { LocalNote(text: why, warn: true) }
                rows(account, models, listed: status.hasList)
            }
            if account.provider.traits.pictures == .files {
                LocalNote(text: L("Eye 후보 아님: 지원 안 함(그림을 파일로만 읽어요)", "Not an Eye choice: not supported (reads pictures only as files)"))
            }
        }
    }

    private func refreshButton(_ account: Account, reading: Bool) -> some View {
        Group {
            if reading { ProgressView().controlSize(.small) }
            else {
                Button { ModelHub.refreshModels(account, force: true) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plainHit).foregroundStyle(.secondary).disabled(!ModelHub.online)
                    .help(L("모델 목록 다시 읽기", "Read the model list again"))
            }
        }
    }

    // The chat's Auto (the CLI's default) first when the account picks no model, the list, then the models in use that
    // the list lacks (a typed name, one dropped from the list). No list yet (first read): those models are only named.
    @ViewBuilder private func rows(_ account: Account, _ models: [ModelInfo], listed hasList: Bool) -> some View {
        let chat = chatModel(account), listed = models.compactMap(Self.id)
        let extra = ([chat.model].compactMap { $0 } + fixedRoles(account).map(\.model)).reduce(into: [String]()) { out, id in
            if !listed.contains(id), !out.contains(id) { out.append(id) }
        }
        if chat.model == nil {
            LocalRow(title: L("자동 (CLI 기본 모델)", "Auto (the CLI's default)"),
                     detail: L("모델을 고르지 않은 채팅이 써요", "Chats that pick no model use it"), note: usedBy(account, nil)) { EmptyView() }
        }
        ForEach(models, id: \.ref) { info in
            let id = Self.id(info) ?? ""
            LocalRow(title: info.shortTitle, detail: modelDetail(account, id, info.tier), note: usedBy(account, id),
                     vision: info.abilities.contains(.vision)) { EmptyView() }
        }
        ForEach(extra, id: \.self) { id in
            LocalRow(title: ModelHub.modelTitle(account, id), detail: hasList ? L("목록에 없는 모델", "Not in the list") : "", note: usedBy(account, id)) { EmptyView() }
        }
    }

    private static func id(_ info: ModelInfo) -> String? { if case .cloud(_, let m, _) = info.ref { return m }; return nil }

    private func chatModel(_ account: Account) -> (model: String?, effort: String?) {
        if case .cloud(_, let m, let effort) = ModelHub.chatModel(account) { return (m, effort) }
        return (nil, nil)
    }

    // Roles fixed on one of this account's models. What an Auto role picks now changes by the minute: the Roles tab says it.
    private func fixedRoles(_ account: Account) -> [(role: ModelRole, model: String, effort: String?)] {
        ModelRole.all.compactMap { role in
            guard case .fixed(.cloud(let id, let m?, let effort)) = ModelHub.choice(role), id == account.id else { return nil }
            return (role, m, effort)
        }
    }

    // "sonnet · medium · thinking low–max"
    private func modelDetail(_ account: Account, _ id: String, _ tier: ModelTier) -> String {
        let size = tier == .large ? L("큰 모델", "large") : tier == .medium ? L("중간 모델", "medium") : L("작은 모델", "small")
        let levels = ModelHub.efforts(account, model: id)
        let thinking = levels.first.map { first in L("생각 ", "thinking ") + first + (levels.count > 1 ? "–" + levels.last! : "") }
        return ([id, size] + [thinking].compactMap { $0 }).joined(separator: " · ")
    }

    // `model` nil: the chat's Auto row.
    private func usedBy(_ account: Account, _ model: String?) -> String {
        var uses = fixedRoles(account).filter { $0.model == model }.map { $0.role.title + ($0.effort.map { " (\($0))" } ?? "") }
        let chat = chatModel(account)
        if chat.model == model {
            uses.append(L("이 계정의 채팅", "this account's chats") + (chat.effort.map { L(" (생각 \($0))", " (thinking \($0))") } ?? ""))
        }
        return uses.isEmpty ? "" : L("쓰는 곳: ", "used by: ") + uses.joined(separator: ", ")
    }
}
