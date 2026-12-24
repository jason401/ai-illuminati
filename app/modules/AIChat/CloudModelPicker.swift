import SwiftUI
import AIAccounts
import AILocalization
import AIRuntime

func canRefreshCloudModels(_ account: Account) -> Bool {
    [.appServer, .list].contains(account.provider.traits.catalog)
}

// One Mac picker for chat overrides and account defaults. A popover keeps the cached rows visible
// while the CLI runs, and can redraw in place when the new catalog arrives.
public struct CloudModelPicker<Label: View>: View {
    let account: Account
    let picked: String?
    let autoTitle: String
    let choose: (String?) -> Void
    let other: (() -> Void)?
    let label: (String) -> Label
    private final class PickerState: ObservableObject {
        @Published var open = false
    }
    @StateObject private var state = PickerState()

    public init(account: Account, picked: String?, autoTitle: String, choose: @escaping (String?) -> Void,
                other: (() -> Void)? = nil, @ViewBuilder label: @escaping (String) -> Label) {
        self.account = account
        self.picked = picked
        self.autoTitle = autoTitle
        self.choose = choose
        self.other = other
        self.label = label
    }

    public var body: some View {
        let choices = CloudModels.choices(account)
        let status = CloudModels.catalogStatus(account)
        let canRefresh = canRefreshCloudModels(account)
        let selected = choices.first { $0.id == picked }
        let title = picked.map { selected?.title ?? CloudModels.choiceTitle(account, id: $0, fallback: $0) } ?? L("자동", "Auto")
        return Button {
            CloudModels.refreshCatalog(account)
            state.open = true
        } label: { label(title) }
        .buttonStyle(.plainHit)
        .popover(isPresented: $state.open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                if let message = status.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if picked != nil, selected == nil, status.hasList {
                    Text(L("현재 목록에 없음 · \(title)", "Not in the current list · \(title)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                row(autoTitle, checked: picked == nil) { select(nil) }
                if !choices.isEmpty {
                    Divider()
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(choices, id: \.id) { choice in
                                row(choice.title, checked: picked == choice.id) { select(choice.id) }
                            }
                        }
                    }
                    .frame(height: CGFloat(min(choices.count, 9)) * 26)
                }
                if other != nil || canRefresh {
                    Divider()
                    if let other {
                        row(L("직접 입력…", "Other…"), checked: false) { state.open = false; DispatchQueue.main.async(execute: other) }
                    }
                    if canRefresh {
                        row(L("지금 새로고침", "Refresh now"), checked: false) { CloudModels.refreshCatalog(account, force: true) }
                            .disabled(status.refreshing)
                    }
                }
            }
            .padding(10)
            .frame(width: 250, alignment: .leading)
        }
        .onChange(of: account.id) { _ in state.open = false }
        .onReceive(NotificationCenter.default.publisher(for: CloudModels.catalogChanged)) { _ in state.objectWillChange.send() }
    }

    private func select(_ id: String?) {
        state.open = false
        choose(id)
    }

    private func row(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if checked { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 4)
            .frame(height: 26)
        }
        .buttonStyle(.plainHit)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}
