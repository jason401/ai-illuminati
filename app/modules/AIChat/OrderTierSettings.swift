import SwiftUI
import AIAccounts
import AIRuntime
import AILocalization

// Settings → Chat and Settings by AI embed this editor. Catalogs are per account, the saved choices per provider.
// Every copy follows UserDefaults, so an edit in one shows in the other.
public struct OrderTierSettings: View {
    private let accounts: [Account]
    private final class Editor: ObservableObject {
        @Published var table = OrderTierTable.current { didSet { if OrderTierTable.current != table { OrderTierTable.current = table } } }
        @Published var stats = OrderTierStats()
        @Published var draft: Draft?
    }
    // A model typed by hand for one cell: a release the catalog does not list yet.
    private struct Draft: Identifiable {
        let provider: Account.Provider, tier: OrderTier
        var model: String, effort: String
        var id: String { provider.rawValue + tier.label }
    }
    @StateObject private var editor = Editor()
    public init(accounts: [Account]) { self.accounts = accounts }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle(L("새 지시에 적용", "Apply to new orders"), isOn: $editor.table.enabled).toggleStyle(.switch)
                Spacer()
                Button(L("기본값 복원", "Restore defaults")) { editor.table.overrides = [:] }
            }
            Text(L("사용량으로 계정을 고른 뒤 모델과 thinking을 정해요.", "Orders choose an account by usage first, then the model and thinking."))
                .foregroundStyle(.secondary)
            Divider()
            HStack(spacing: 6) {
                Text(L("단계", "Tier")).frame(width: 70, alignment: .leading)
                ForEach(OrderTierTable.providers, id: \.self) { p in Text(p.title).frame(maxWidth: .infinity) }
            }.font(.system(size: 12, weight: .semibold))
            ForEach(OrderTier.allCases, id: \.self) { tier in
                Divider()
                HStack(spacing: 6) {
                    Text(tier.label + "  " + [L("가벼움", "Light"), L("보통", "Normal"), L("어려움", "Hard"), L("최고", "Max")][tier.rawValue - 1])
                        .fontWeight(.medium).frame(width: 70, alignment: .leading)
                    ForEach(OrderTierTable.providers, id: \.self) { p in cell(p, tier) }
                }
            }
            Text(L("기본은 T2예요. push는 T1, 병합·검토는 T2부터, 위험 작업(risk)만 T4예요. T3·T4는 코디네이터가 이유를 적어야 하고, 남은 사용량이 30% 아래면 자동 지시의 단계를 낮춰요.",
                   "T2 by default. Push is T1, merges and reviews start at T2, only risk work starts at T4. T3 and T4 need the coordinator's reason, and under 30% usage left automatic orders run lower."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Divider()
            usage
        }
        .controlSize(.small).font(.system(size: 12)).padding(12)
        .onAppear { editor.stats = OrderTierStats.read() }
        .onReceive(NotificationCenter.default.publisher(for: ModelHub.modelsChanged)) { _ in editor.objectWillChange.send() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            let now = OrderTierTable.current
            if now != editor.table { editor.table = now }
        }
        .sheet(item: $editor.draft) { draft in customSheet(draft) }
    }

    private func customSheet(_ draft: Draft) -> some View {
        let catalog = draft.provider.traits.catalog
        let model = Binding(get: { editor.draft?.model ?? "" }, set: { editor.draft?.model = $0 })
        let effort = Binding(get: { editor.draft?.effort ?? "" }, set: { editor.draft?.effort = $0 })
        let id = model.wrappedValue.trimmingCharacters(in: .whitespaces)
        let valid = ModelHub.isModelName(id)
        return VStack(alignment: .leading, spacing: 10) {
            Text(draft.provider.title + " · " + draft.tier.label + " — " + L("모델 직접 입력", "Custom model")).font(.system(size: 13, weight: .semibold))
            Text(L("목록에 아직 없는 새 모델의 ID를 적어요. 저장하면 이 단계에 쓰여요.", "Type the ID of a new model the list does not have yet. Saved, it is used for this tier."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(catalog == .list ? "gemini-…-high" : L("모델 ID", "Model ID"), text: model).textFieldStyle(.roundedBorder)
            if catalog != .list {
                Picker(L("생각 깊이", "Thinking"), selection: effort) {
                    Text(L("지정 안 함", "Not set")).tag("")
                    ForEach(OrderChoice.levels, id: \.self) { Text($0).tag($0) }
                }
            }
            HStack {
                Spacer()
                Button(L("취소", "Cancel")) { editor.draft = nil }.keyboardShortcut(.cancelAction)
                Button(L("저장", "Save")) {
                    editor.table[draft.provider, draft.tier] = OrderChoice(id, catalog == .list || effort.wrappedValue.isEmpty ? nil : effort.wrappedValue)
                    editor.draft = nil
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.controlSize(.small).padding(16).frame(width: 340)
    }

    private var usage: some View {
        HStack(spacing: 10) {
            Text(L("최근 7일", "Last 7 days")).fontWeight(.medium)
            ForEach(OrderTier.allCases, id: \.self) { tier in Text(tier.label + " \(editor.stats.counts[tier] ?? 0)") }
            Spacer()
            Text(L("T4 비율 ", "T4 share ") + "\(Int((editor.stats.highestShare * 100).rounded()))%")
                .fontWeight(editor.stats.tooHigh ? .semibold : .regular)
                .foregroundStyle(editor.stats.tooHigh ? Color.orange : Color.secondary)
                .help(editor.stats.tooHigh ? L("T4가 10%를 넘어요. 코디네이터가 T4를 너무 자주 고르는지 확인해 주세요.", "T4 is above 10%. Check whether the coordinator picks T4 too often.") : "")
        }.font(.system(size: 11))
    }

    private func cell(_ provider: Account.Provider, _ tier: OrderTier) -> some View {
        let group = accounts.filter { $0.provider == provider }
        let choice = editor.table[provider, tier]
        let presets = OrderTierTable.defaults[provider.traits.catalog] ?? []
        let models = Set(group.flatMap { ChatModelChoices.listed($0).map(\.id) } + presets.map(\.model) + [choice.model])
        let parts = choice.label.components(separatedBy: " · ")
        return VStack(spacing: 3) {
            Menu {
                ForEach(models.sorted(), id: \.self) { id in
                    if provider.traits.catalog == .list {
                        Button(id) { editor.table[provider, tier] = OrderChoice(id) }
                    } else {
                        Menu(id) {
                            ForEach(levels(group, id, presets), id: \.self) { level in
                                Button(level) { editor.table[provider, tier] = OrderChoice(id, level) }
                            }
                        }
                    }
                }
                Divider()
                Button(L("직접 입력…", "Custom…")) {
                    editor.draft = Draft(provider: provider, tier: tier, model: choice.model, effort: choice.effort ?? "")
                }
                Divider()
                ForEach(group, id: \.id) { account in
                    let ids = ChatModelChoices.listed(account).map(\.id)
                    let supports = ids.contains(choice.model) && (choice.effort.map { ModelHub.efforts(account, model: choice.model).contains($0) } ?? true)
                    Text(account.name + " · " + (ids.isEmpty ? L("목록 미확인", "Unknown") : supports ? L("목록에 있음", "Listed") : L("대체 필요", "Fallback needed")))
                }
            } label: { Text(parts[0]).lineLimit(1).minimumScaleFactor(0.8) }
            .menuStyle(.borderlessButton).frame(maxWidth: .infinity)
            if parts.count > 1 { Text(parts[1]).fontWeight(.medium).foregroundStyle(Color.accentColor) }
        }
        .padding(.vertical, 6).frame(maxWidth: .infinity)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        .help(choice.label)
    }

    private func levels(_ group: [Account], _ id: String, _ presets: [OrderChoice]) -> [String] {
        let offered = Set(group.flatMap { ModelHub.efforts($0, model: id) })
        return offered.isEmpty ? OrderChoice.levels.filter { level in presets.contains { $0.effort == level } }
            : OrderChoice.levels.filter(offered.contains) + offered.subtracting(OrderChoice.levels).sorted()
    }
}
