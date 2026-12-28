import Cocoa
import SwiftUI
import AILocalization

// The chat window's title bar holds a toolbar (.unifiedCompact): the sidebar button sits right of the traffic lights and
// stays there pinned, hidden or peeking. The title bar stays opaque and has no drag view of ours (WindowDrag.swift):
// empty toolbar space moves the window natively.
final class ChatToolbar: NSObject, NSToolbarDelegate {
    static let shared = ChatToolbar()   // NSToolbar keeps its delegate weakly
    static let identifier = NSToolbar.Identifier("chat.toolbar")
    static let sidebar = NSToolbarItem.Identifier("chat.sidebar")
    private static let items: [NSToolbarItem.Identifier] = [sidebar, .flexibleSpace]

    // One surface from the title bar down, like the desktop chat apps. Opaque on purpose: a transparent one jumps between displays.
    static func style(_ w: NSWindow) {
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarSeparatorStyle = .none
        w.titleVisibility = .hidden
        let toolbar = NSToolbar(identifier: identifier)
        toolbar.delegate = shared
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        w.toolbar = toolbar
        w.toolbarStyle = .unifiedCompact   // full screen keeps it shown (render_chat.sh --fullscreen)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.items }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.items }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.sidebar else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = L("사이드바", "Sidebar")
        item.isBordered = false
        item.view = SidebarHover(StillHostingView(rootView: SidebarButton()))
        return item
    }
}

// Click: pin or hide. Resting on it peeks (SidebarPin); SidebarHover tracks the pointer.
struct SidebarButton: View {
    @ObservedObject private var pin = SidebarPin.shared
    @ObservedObject private var layout = ChatLayout.shared   // showsPinned reads `wide`
    var body: some View {
        Button(action: { pin.click() }) { Image(systemName: "sidebar.left").frame(width: 24, height: 24) }
            .buttonStyle(.plainHit).foregroundColor(pin.showsPinned ? .accentColor : .secondary)
            .help(pin.showsPinned ? L("사이드바 숨기기", "Hide sidebar") : L("사이드바 고정 (올려두면 잠깐 보여요)", "Pin sidebar (rest the pointer here to peek)"))
    }
}

// A press on the button clicks it; it never starts a window drag from the title bar.
private final class StillHostingView<V: View>: NSHostingView<V> {
    override var mouseDownCanMoveWindow: Bool { false }
}

// A tracking area of our own around the hosting view: SwiftUI's onHover inside a toolbar item is not relied on.
final class SidebarHover: NSView {
    init(_ content: NSView) {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        widthAnchor.constraint(equalToConstant: 24).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with event: NSEvent) { SidebarPin.shared.hover("button", true) }
    override func mouseExited(with event: NSEvent) { SidebarPin.shared.hover("button", false) }
}
