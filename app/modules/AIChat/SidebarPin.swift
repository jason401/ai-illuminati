import Cocoa
import AIAccounts

// The chat sidebar (one chat window, like ChatLayout). Pinned (saved) sits beside the chat; pinning in a narrow window
// widens it, or the sidebar floats over the chat when it cannot (screen edge, full screen, Split View). Peek: resting on
// the sidebar button slides it over the chat until the pointer has left button and sidebar. A window too narrow for it
// (PanelLayout) folds a pinned sidebar away and brings it back when wide again. Pinned where it fits only beside the right
// panel's rail, the panel waits on its rail (ChatNavigation.panelYield) until a chat is picked or the panel asked for.
final class SidebarPin: ObservableObject {
    static let shared = SidebarPin()
    static let pinnedKey = "chat.sidebarPinned"
    @Published var pinned = UserDefaults.app.object(forKey: pinnedKey) as? Bool ?? true { didSet { UserDefaults.app.set(pinned, forKey: Self.pinnedKey) } }
    @Published var floating = false
    @Published var peek = false
    private var inside: Set<String> = []   // "button" (in the toolbar, ChatToolbar), "panel"
    private var holds = false              // searching in the sidebar
    private var suppressedAt: NSPoint?     // just unpinned under the pointer: no peek until it moves off (else it flashes back)
    private var pending: DispatchWorkItem?
    private var menus = 0
    private var monitor: Any?
    private var widened: (from: NSRect, to: NSRect)?
    private var window: NSWindow? { NSApp.windows.first { $0 is ChatDragWindow && $0.isVisible } }
    var yield: (() -> Void)?   // the window's right panel steps aside to its rail (set by ChatView)

    init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in self?.menus += 1 }
        _ = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in self.map { $0.menus = max(0, $0.menus - 1) } }
        _ = center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.close() }
    }

    var showsPinned: Bool { pinned && (ChatLayout.shared.wide || floating) }

    func click() {
        if showsPinned {
            close(); pinned = false; floating = false
            // Back to the width before, unless the window was moved or resized meanwhile.
            if let widened, let w = window, w.frame == widened.to { w.setFrame(widened.from, display: true, animate: true) }
            widened = nil
            suppressedAt = NSEvent.mouseLocation
        } else {
            let layout = ChatLayout.shared, folded = !layout.wide
            let floats = folded && !layout.wideRail && !widen()   // widened while the peek still shows, so it does not blink
            close(); pinned = true; floating = floats
            if folded && !floats && layout.open { yield?() }
        }
    }

    func hover(_ part: String, _ isInside: Bool, holds: Bool = false) {
        if isInside { inside.insert(part) } else { inside.remove(part) }
        self.holds = holds
        // Unpinned under a still pointer: only moving off ends the hold.
        if let at = suppressedAt {
            let now = NSEvent.mouseLocation
            guard hypot(now.x - at.x, now.y - at.y) >= 20 else { return }
            suppressedAt = nil
        }
        if peek {
            if inside.isEmpty { later(0.3) { $0.leave() } } else { pending?.cancel() }
        } else if inside.contains("button") && !showsPinned {
            later(0.15) { pin in
                guard pin.inside.contains("button"), !pin.showsPinned else { return }
                pin.peek = true; pin.watch()
            }
        } else { pending?.cancel() }
    }

    func close() {
        pending?.cancel()
        inside.remove("panel")
        if peek { peek = false }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    // Held while busy in the sidebar: a context menu, the rename sheet, a drag (a button held), the search.
    private func leave() {
        guard peek, inside.isEmpty else { return }
        if menus > 0 || NSApp.modalWindow != nil || NSEvent.pressedMouseButtons != 0 || holds { later(0.3) { $0.leave() } } else { close() }
    }

    private func later(_ seconds: Double, _ run: @escaping (SidebarPin) -> Void) {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in self.map(run) }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // While peeking, a click beside the sidebar (it still reaches the chat) or Esc in the chat window closes it.
    private func watch() {
        monitor = monitor ?? NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, peek, NSApp.modalWindow == nil, event.window === window else { return event }
            if event.type == .keyDown ? event.keyCode == 53 : inside.isEmpty { close() }
            return event
        }
    }

    // Widens the window by what the sidebar lacks; false when it cannot, or a size limit stops it short (undone then).
    private func widen() -> Bool {
        guard let w = window, !w.styleMask.contains(.fullScreen), let screen = w.screen,
              let frame = Self.widened(w.frame, content: w.contentView?.bounds.width ?? w.frame.width, visible: screen.visibleFrame) else { return false }
        guard frame != w.frame else { return true }
        let from = w.frame
        w.setFrame(frame, display: true, animate: true)
        guard (w.contentView?.bounds.width ?? 0) >= ChatViewSize.sidebarFits - 0.5 else { w.setFrame(from, display: true, animate: true); return false }
        widened = (from, w.frame)
        return true
    }

    // To the left so the chat stays put (to the right at the screen's edge; `rightward` for the right panel: the other
    // way round) until the content is `target` wide; nil when the screen has no room.
    static func widened(_ frame: NSRect, content: CGFloat, visible: NSRect, to target: CGFloat = ChatViewSize.sidebarFits, rightward: Bool = false) -> NSRect? {
        let need = ceil(target - content)
        guard need > 0 else { return frame }
        let x = rightward ? min(frame.minX, visible.maxX - frame.width - need) : frame.minX - need
        let wider = NSRect(x: max(visible.minX, x), y: frame.minY, width: frame.width + need, height: frame.height)
        return wider.maxX <= visible.maxX + 0.5 ? wider : nil
    }
}
