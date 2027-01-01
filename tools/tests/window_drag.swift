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
    chat.minimumContentSize = ChatViewSize.minSize
    chat.setContentSize(NSSize(width: 1040, height: 720))
    chat.contentView?.needsUpdateConstraints = true
    chat.contentView?.layoutSubtreeIfNeeded()
    chat.contentMinSize = .zero
    expect(chat.contentMinSize == NSSize(width: 565, height: 480), "the chat window keeps its minimum size (chat 520 + rail) after the hosting view resets it")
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
    // A chat's title starts 12pt inside the chat column (or right after the sidebar button), whatever the panel does.
    let slot = NSRect(x: 120, y: 0, width: 1200, height: 24)
    for right: CGFloat in [1320 - 341, 1320 - 45] {
        for left: CGFloat in [0, ChatViewSize.sidebarWidth + 1] {
            let layout = ChatHeaderLayout(slot: slot, left: left, right: right, leading: true, titleWidth: 220, marksWidth: 80)
            expect(layout.marks.maxX == right - ChatHeaderLayout.marksGap, "the controls end 12pt inside the chat column")
            expect(layout.title.minX == max(slot.minX, left + ChatHeaderLayout.titleInset) && layout.title.width == 220,
                   "the title starts at the chat column's left, the same with a short or long panel")
        }
    }
    let centered = ChatHeaderLayout(slot: slot, left: 251, right: 1275, leading: false, titleWidth: 200, marksWidth: 80)
    expect(abs(centered.title.midX - (251 + 1275) / 2) < 1, "other screens' titles stay centered over the column")
    // The title gives way first: it stops 8pt before the controls, and under 28pt it falls back beside the button.
    let tight = ChatHeaderLayout(slot: slot, left: 251, right: 251 + 12 + 28 + 8 + 80 + 12, leading: true, titleWidth: 220, marksWidth: 80)
    expect(tight.title.minX == 263 && tight.title.width == 28 && tight.title.maxX == tight.marks.minX - 8, "the title keeps 28pt inside the column")
    let tighter = ChatHeaderLayout(slot: slot, left: 251, right: 251 + 12 + 27 + 8 + 80 + 12, leading: true, titleWidth: 220, marksWidth: 80)
    expect(tighter.title.minX == slot.minX, "one point less falls back beside the sidebar button")
    let narrow = ChatHeaderLayout(slot: slot, left: 0, right: 520, leading: true, titleWidth: 800, marksWidth: 130)
    expect(narrow.title.minX == slot.minX && narrow.title.maxX == narrow.marks.minX - 8 && narrow.marks.width == 130, "a long title yields to the controls")
    testPanelLayout()
}

// What folds at which width (PanelLayout): the chat keeps 520pt, then the panel shrinks to 340, then the pinned sidebar
// folds, then the panel goes to its 44pt rail; only what the width folded returns, the user's choices stay.
private func testPanelLayout() {
    let side = ChatViewSize.sidebarWidth + 1
    func at(_ width: CGFloat, pinned: Bool = true, open: Bool = true, preferred: CGFloat = 340) -> PanelLayout {
        PanelLayout(width: width, pinned: pinned, open: open, preferred: preferred)
    }
    expect(ChatViewSize.chatMin == 520 && ChatViewSize.panelMin == 340 && ChatViewSize.panelMax == 760 && ChatViewSize.railWidth == 44
           && ChatViewSize.minSize.width == 565, "sizes: chat 520, panel 340–760, rail 44, window at least chat + rail")
    let three = at(side + 521 + 340)
    expect(three.sidebar && three.panel == 340 && three.chatRight - three.chatLeft == 520, "1112pt: sidebar, chat and panel")
    let two = at(side + 521 + 339)
    expect(!two.sidebar && two.panel == 340 && two.chatLeft == 0, "one point less: the sidebar folds, the panel stays")
    let shrink = at(1300, preferred: 600)
    expect(shrink.sidebar && shrink.panel == 1300 - side - 521 && shrink.chatRight - shrink.chatLeft == 520, "a wide panel gives way before the chat goes under 520")
    let alone = at(861)
    expect(!alone.sidebar && alone.panel == 340 && alone.chatRight == 520, "861pt: chat and panel")
    let rail = at(860)
    expect(!rail.sidebar && rail.panel == nil && rail.chatRight == 860 - 45, "one point less: the panel folds to its rail")
    let minimum = at(ChatViewSize.minSize.width)
    expect(minimum.panel == nil && minimum.chatRight - minimum.chatLeft == 520, "the smallest window: chat and rail")
    expect(at(816, open: false).sidebar && !at(815, open: false).sidebar, "the rail by choice: the pinned sidebar fits from 816pt")
    expect(!at(1600, pinned: false).sidebar && at(1600, open: false).panel == nil, "the user's choices stay: unpinned, or the rail")
    for width in stride(from: CGFloat(565), through: 1800, by: 7) {
        for pinned in [false, true] {
            for open in [false, true] {
                let p = at(width, pinned: pinned, open: open, preferred: 700)
                expect(p.chatRight - p.chatLeft >= 520 && p.chatLeft + 520 + 1 + (p.panel ?? 44) <= width + 0.001 && (p.panel.map { $0 >= 340 && $0 <= 700 } ?? true),
                       "never under the chat's minimum, never over the window (\(width) \(pinned) \(open))")
            }
        }
    }
    let widening = [860, 861, 1111, 1112].map { at($0) }
    expect(widening.map(\.sidebar) == [false, false, false, true] && widening.map { $0.panel != nil } == [false, true, true, true],
           "widening returns the panel first, then the sidebar")
    expect(PanelLayout.clamp(100) == 340 && PanelLayout.clamp(900) == 760 && PanelLayout.widest(width: 1400, sidebar: false) == 760
           && PanelLayout.widest(width: 1400, sidebar: true) == 1400 - side - 521, "drag limits: 340–760 and the chat's minimum")
    // ChatLayout publishes only the folds, and the toolbar's placement follows the same math.
    let store = UserDefaults.app   // the test home's (AccountStore.place), never the real app's
    let id = "test-" + UUID().uuidString, other = "other-" + UUID().uuidString
    let width = PanelWidth(window: id, defaults: store)
    let layout = ChatLayout(panelWidth: width)
    layout.wants(pinned: true, open: true)
    layout.measure(1111)
    expect(!layout.wide && layout.panel && layout.wideRail, "1111pt: the sidebar folds beside the panel, it would fit beside the rail")
    layout.measure(1112)
    expect(layout.wide && layout.placement == at(1112), "1112pt: it returns")
    layout.measure(860)
    expect(!layout.panel && !layout.wide, "860pt: the panel folds to its rail")
    layout.wants(pinned: true, open: false)
    expect(layout.wide && layout.placement.sidebar, "folded by hand, the pinned sidebar fits beside the rail")
    // The dragged width: saved for the window only when a drag ends; a double click resets it.
    expect(width.preferred == ChatViewSize.panelDefault, "the default width")
    width.drag(to: 520, widest: 760)
    expect(width.preferred == 520 && store.object(forKey: width.key) == nil, "dragging is not saved until the drag ends")
    width.save()
    expect(PanelWidth(window: id, defaults: store).preferred == 520 && PanelWidth(window: other, defaults: store).preferred == 340,
           "the width is remembered per window")
    width.drag(to: 2000, widest: 600)
    expect(width.preferred == 600, "a drag stops where the chat would go under its minimum")
    width.drag(to: 10, widest: 600)
    expect(width.preferred == 340, "and at the panel's minimum")
    width.reset()
    expect(width.preferred == 340 && PanelWidth(window: id, defaults: store).preferred == 340, "a double click resets it")
    // The border: a press never moves the window, a drag to the left widens, a double click resets.
    let handle = PanelResizeBorder.Handle(frame: NSRect(x: 0, y: 0, width: 8, height: 400))
    handle.width = width
    handle.widest = { 760 }
    func event(_ kind: NSEvent.EventType, x: CGFloat, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    expect(!handle.mouseDownCanMoveWindow && handle.acceptsFirstMouse(for: nil) && handle.accessibilityRole() == .splitter,
           "the border never drags the window, takes the first click and is a splitter for VoiceOver")
    handle.mouseDown(with: event(.leftMouseDown, x: 500)); handle.mouseDragged(with: event(.leftMouseDragged, x: 380))
    handle.mouseUp(with: event(.leftMouseUp, x: 380))
    expect(width.preferred == 460 && store.double(forKey: width.key) == 460, "dragging 120pt left widens the panel by 120 and saves it")
    expect(handle.accessibilityPerformDecrement() && width.preferred == 440, "VoiceOver narrows it by 20")
    handle.mouseDown(with: event(.leftMouseDown, x: 380, clicks: 2)); handle.mouseDragged(with: event(.leftMouseDragged, x: 100))
    expect(width.preferred == 340, "a double click resets it (and no drag follows)")
    store.removeObject(forKey: width.key)
}
