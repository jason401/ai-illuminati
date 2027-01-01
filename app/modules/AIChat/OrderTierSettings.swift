import SwiftUI
import AIAccounts
import AIRuntime
import AILocalization

// The Settings window embeds this editor. Catalogs are per account, the saved choices per provider.
public struct OrderTierSettings: View {
    private let accounts: [Account]
    private final class Editor: ObservableObject {
        @Published var table = OrderTierTable.current { didSet { OrderTierTable.current = table } }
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
            Text(L("검토·병합·배포는 최소 T3, 데이터 손실 위험은 T4예요.", "Reviews, merges and releases require T3 or higher. Data-loss risk requires T4."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .controlSize(.small).font(.system(size: 12)).padding(12)
        .onReceive(NotificationCenter.default.publisher(for: ModelHub.modelsChanged)) { _ in editor.objectWillChange.send() }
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
