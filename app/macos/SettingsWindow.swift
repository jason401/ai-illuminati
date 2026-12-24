import Cocoa
import SwiftUI
import AILocalization
import AIChat

// One Settings window, reused. Its own tab bar gives the six tabs the same width (toolbar tabs follow their
// label's width and pushed the last ones under »); the tab view below still holds the pages.
final class SettingsWindow {
    static var wantedTab: Int?   // the next show opens this tab (2: Accounts, 4: MCP)
    private static weak var shown: SettingsWindow?
    // Settings is open on Accounts (MLXStore keeps the link card fresh only then, or while the models window is open).
    static var accountsShown: Bool { shown.map { $0.window?.isVisible == true && $0.tabs?.selectedTabViewItemIndex == 2 } ?? false }
    private var window: NSWindow?
    private var tabs: NSTabViewController?
    private let bar = SettingsTabBarState()
    static let size = NSSize(width: 440, height: 540)   // one page; the tab bar sits above it
    static let barHeight: CGFloat = 56

    private func tab<V: View>(_ content: V, symbol: String) -> NSTabViewItem {
        let size = Self.size
        let host = NSHostingController(rootView: content.frame(width: size.width, height: size.height))
        host.sizingOptions = []
        host.view.frame = NSRect(origin: .zero, size: size)
        host.preferredContentSize = size
        let item = NSTabViewItem(viewController: host)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    func updateLanguage() {
        guard let items = tabs?.tabViewItems, items.count == 6 else { return }
        let titles = [L("일반", "General"), L("모양", "Appearance"), L("계정", "Accounts"), L("채팅", "Chat"), "MCP", "Eye"]
        for (item, title) in zip(items, titles) {
            item.label = title
            item.viewController?.title = title
        }
        bar.titles = titles
        if let selected = tabs?.tabView.selectedTabViewItem { window?.title = selected.label }
    }

    private func select(_ index: Int) {
        guard let tabs, index >= 0, index < tabs.tabViewItems.count else { return }
        tabs.selectedTabViewItemIndex = index
        bar.selected = index
        window?.title = tabs.tabViewItems[index].label
    }

    func show(model: AppModel, discussion: Discussion) {
        if window == nil {
            let t = NSTabViewController()
            t.tabStyle = .unspecified
            t.transitionOptions = []
            t.canPropagateSelectedChildViewControllerTitle = false
            t.addTabViewItem(tab(GeneralSettingsTab(model: model), symbol: "gearshape"))
            t.addTabViewItem(tab(AppearanceSettingsTab(model: model), symbol: "paintbrush"))
            t.addTabViewItem(tab(AccountsSettingsTab(model: model), symbol: "person.2"))
            t.addTabViewItem(tab(ChatSettingsTab(model: model, discussion: discussion), symbol: "bubble.left.and.bubble.right"))
            t.addTabViewItem(tab(MCPSettingsTab(model: model), symbol: "puzzlepiece.extension"))
            MainActor.assumeIsolated { t.addTabViewItem(tab(EyeSettingsTab(model: model), symbol: "eye")) }
            tabs = t
            bar.symbols = ["gearshape", "paintbrush", "person.2", "bubble.left.and.bubble.right", "puzzlepiece.extension", "eye"]
            let page = NSSize(width: Self.size.width, height: Self.size.height + Self.barHeight)
            let top = NSHostingView(rootView: SettingsTabBar(state: bar) { [weak self] in self?.select($0) })
            let root = NSViewController()
            root.view = NSView(frame: NSRect(origin: .zero, size: page))
            root.addChild(t)
            for view in [top, t.view] {
                view.translatesAutoresizingMaskIntoConstraints = false
                root.view.addSubview(view)
            }
            NSLayoutConstraint.activate([
                top.topAnchor.constraint(equalTo: root.view.topAnchor), top.heightAnchor.constraint(equalToConstant: Self.barHeight),
                top.leadingAnchor.constraint(equalTo: root.view.leadingAnchor), top.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
                t.view.topAnchor.constraint(equalTo: top.bottomAnchor), t.view.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
                t.view.leadingAnchor.constraint(equalTo: root.view.leadingAnchor), t.view.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            ])
            let w = NSWindow(contentViewController: root)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.setContentSize(page)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            updateLanguage()
            select(0)
        }
        if let wanted = Self.wantedTab { select(wanted) }
        Self.wantedTab = nil
        Self.shown = self
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// The tab bar's titles and selection (no @State: this Mac's Command Line Tools cannot build SwiftUI's @State macro).
final class SettingsTabBarState: ObservableObject {
    @Published var titles: [String] = []
    @Published var symbols: [String] = []
    @Published var selected = 0
}

// Six cells of one width (icon over label), like System Settings' old toolbar but even; ⌘1–⌘6 pick a tab.
private struct SettingsTabBar: View {
    @ObservedObject var state: SettingsTabBarState
    let select: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(zip(state.titles.indices, state.titles)), id: \.0) { index, title in
                    let selected = index == state.selected
                    Button(action: { select(index) }) {
                        VStack(spacing: 3) {
                            Image(systemName: index < state.symbols.count ? state.symbols[index] : "circle")
                                .font(.system(size: 17)).frame(height: 22)
                            Text(title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundColor(selected ? .accentColor : .secondary)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .help("\(title) (⌘\(index + 1))")
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            Divider()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
