import Cocoa
import SwiftUI
@testable import AIChat

private final class DragProbeWindow: ChatDragWindow {
    var zooms = 0, minimizes = 0
    override func performZoom(_ sender: Any?) { zooms += 1 }
    override func performMiniaturize(_ sender: Any?) { minimizes += 1 }
}

func testWindowDrag() {
    _ = NSApplication.shared
    let window = DragProbeWindow(contentRect: NSRect(x: 200, y: 200, width: 820, height: 520),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 520))
    window.contentView = content
    let drag = WindowDragView(frame: NSRect(x: 100, y: 300, width: 200, height: 30))
    content.addSubview(drag)
    var drags = 0
    drag.startDrag = { w, e in if w === window && e.type == .leftMouseDown { drags += 1 } }
    func event(_ kind: NSEvent.EventType, _ clicks: Int = 1, local: NSPoint = .zero) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: local, modifierFlags: [], timestamp: 0,
                          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
    }
    let initial = window.frame.origin
    drag.mouseDown(with: event(.leftMouseDown, local: NSPoint(x: 800, y: 500)))
    expect(drags == 1, "a single click in an empty header area hands the drag to macOS (performDrag)")
    window.setFrameOrigin(initial)
    drag.doubleClickAction = { .zoom }; drag.mouseDown(with: event(.leftMouseDown, 2))
    drag.doubleClickAction = { .minimize }; drag.mouseDown(with: event(.leftMouseDown, 2))
    drag.doubleClickAction = { .none }; drag.mouseDown(with: event(.leftMouseDown, 2))
    expect(window.zooms == 1 && window.minimizes == 1 && drags == 1 && window.frame.origin == initial, "empty-area double-click respects zoom/minimize/no-action without starting a drag")
    expect(WindowDoubleClickAction.resolve("Maximize") == .zoom && WindowDoubleClickAction.resolve("Minimize") == .minimize && WindowDoubleClickAction.resolve("None") == .none && WindowDoubleClickAction.resolve("Fill") == .fill && WindowDoubleClickAction.resolve(nil, legacyMinimize: true) == .minimize, "system preference values and legacy fallback")
    expect(drag.acceptsFirstMouse(for: nil) && !drag.mouseDownCanMoveWindow, "drag view accepts inactive-window clicks; dragging starts only through performDrag")
    let frame = window.contentView!.superview!
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        let button = window.standardWindowButton(kind)!
        let rect = button.convert(button.bounds, to: frame)
        let hit = frame.hitTest(NSPoint(x: rect.midX, y: rect.midY))
        expect(hit === button || hit?.isDescendant(of: button) == true, "traffic-light hit testing remains native")
    }
    expect(!frame.subviews.contains { $0 is WindowDragView }, "no drag view of ours inside the title bar")
    expect(window.styleMask.contains(.resizable) && window.isMovable && !window.titlebarAppearsTransparent, "native movement and resize stay enabled; title bar is opaque")
    // The chat's hosting view (sizingOptions = []) writes a zero minimum on layout; the floor must survive it.
    let host = NSHostingController(rootView: Color.clear.frame(minWidth: 10, minHeight: 10))
    host.sizingOptions = []
    let chat = ChatDragWindow(contentViewController: host)
    chat.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    chat.minimumContentSize = NSSize(width: 560, height: 480)
    chat.setContentSize(NSSize(width: 1040, height: 720))
    chat.contentView?.needsUpdateConstraints = true
    chat.contentView?.layoutSubtreeIfNeeded()
    chat.contentMinSize = .zero
    expect(chat.contentMinSize == NSSize(width: 560, height: 480), "the chat window keeps its minimum size after the hosting view resets it")
    // The chat window's title bar (ChatToolbar.style): a toolbar with the sidebar button, still opaque, no drag view of ours.
    let styled = ChatDragWindow(contentViewController: NSHostingController(rootView: Color.clear))
    ChatToolbar.style(styled, discussion: Discussion(model: AppModel(persist: false)))
    let toolbar = styled.toolbar
    expect(styled.toolbarStyle == .unifiedCompact && toolbar?.allowsUserCustomization == false && toolbar?.displayMode == .iconOnly
           && toolbar?.items.map(\.itemIdentifier) == [ChatToolbar.sidebar, ChatToolbar.controls]
           && toolbar?.items.first?.view is SidebarHover, "the sidebar and flexible header stay in the native toolbar")
    let header = toolbar?.items.last?.view as? ChatHeader
    expect(toolbar?.items.last?.visibilityPriority == .high && header?.path.mouseDownCanMoveWindow == false
           && header?.controls.mouseDownCanMoveWindow == false && header?.toggle.mouseDownCanMoveWindow == false,
           "the title and controls share one high-priority item and never start window drags")
    testChatHeader()
    func dragViews(_ view: NSView) -> Bool { view is WindowDragView || view.subviews.contains(where: dragViews) }
    expect(!styled.titlebarAppearsTransparent && styled.isMovable && styled.styleMask.contains(.fullSizeContentView)
           && !dragViews(styled.contentView!.superview!), "the toolbar keeps the title bar opaque and native-dragged")
    let button = toolbar?.items.first?.view
    expect(button?.mouseDownCanMoveWindow == false && button?.subviews.first?.mouseDownCanMoveWindow == false, "pressing the sidebar button never drags the window")
    styled.toggleToolbarShown(nil)
    let hide = NSMenuItem(title: "Hide Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)), keyEquivalent: "")
    expect(toolbar?.isVisible == true && !styled.validateMenuItem(hide) && !styled.validateUserInterfaceItem(hide),
           "the toolbar cannot be hidden: it holds the sidebar button")
    print("PASS: native window drag from empty header areas (performDrag, double-click preferences, traffic lights and resize edges)")
}

private func testChatHeader() {
    let now = Date(timeIntervalSince1970: 1000)
    func short(_ seconds: Double) -> String? { AutoApprovalChip.shortLeft(now.timeIntervalSince1970 + seconds, now: now) }
    expect(short(10800) == "3h" && short(10700) == "3h" && short(2700) == "45m" && short(1) == "1m", "short approval countdown")
    expect(AutoApprovalChip.shortLeft(Date.distantFuture.timeIntervalSince1970, now: now) == "∞"
           && AutoApprovalChip.shortLeft(0, now: now) == nil && short(0) == nil, "indefinite, off and expired approval")
    let slot = NSRect(x: 120, y: 0, width: 1200, height: 24)
    for open in [false, true] {
        let right = slot.maxX - (open ? ChatViewSize.panelWidth : 0)
        for pinned in [false, true] {
            let layout = ChatHeaderLayout(width: slot.maxX, slot: slot, pinned: pinned, panel: open, titleWidth: 220, marksWidth: 80)
            expect(layout.marks.maxX == right - (open ? ChatHeaderLayout.panelGap : 0),
                   "marks leave a gap before the panel and otherwise use the whole slot")
            let left = pinned ? ChatViewSize.sidebarWidth + 1 : 0
            expect(abs(layout.title.midX - (left + right) / 2) < 1 && layout.title.minX >= slot.minX,
                   "the title centers over the chat, from the window edge when the sidebar is hidden or peeking")
        }
    }
    // With both panels present, the last 28pt of title and 8pt of separation must fit after the inset.
    let left = ChatViewSize.sidebarWidth + 1
    let threshold = left + 28 + 8 + 80 + ChatHeaderLayout.panelGap + ChatViewSize.panelWidth
    func atWidth(_ width: CGFloat) -> ChatHeaderLayout {
        ChatHeaderLayout(width: width, slot: slot, pinned: true, panel: true, titleWidth: 220, marksWidth: 80)
    }
    let exact = atWidth(threshold)
    expect(exact.title.minX == left && exact.title.width == 28 && exact.title.maxX == exact.marks.minX - 8,
           "the title stays inside the chat when exactly 28pt fit")
    expect(atWidth(threshold - 1).title.minX == slot.minX, "one point less falls back beside the sidebar button")
    let floating = ChatHeaderLayout(width: 560, slot: slot, pinned: true, panel: true, titleWidth: 100, marksWidth: 50)
    expect(floating.title.minX == slot.minX && floating.title.width >= 28, "overlapping floating panels leave space beside the button")
    let narrow = ChatHeaderLayout(width: 560, slot: slot, pinned: false, panel: false, titleWidth: 800, marksWidth: 130)
    expect(narrow.title.maxX < narrow.marks.minX && narrow.marks.width == 130, "title yields to the controls")
    expect(narrow.title.minX == slot.minX, "a narrow window starts the title beside the sidebar button")
    let wide = NSRect(x: 200, y: 0, width: 1200, height: 24)
    let short = ChatHeaderLayout(width: 560, slot: wide, pinned: false, panel: false, titleWidth: 200, marksWidth: 130)
    expect(short.title.minX == wide.minX && short.title.width == 200, "the center never moves left of the sidebar button")
}
