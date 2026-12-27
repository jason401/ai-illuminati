import Cocoa

// Independent copy of UsagePanelHover rules for Eye of Providence's 400pt menu bar hover panel.
// - Hovering on the menu bar icon opens the panel; moving off closes it after closeDelay.
// - Clicking the panel pins it for typing; Esc or clicking outside closes it.
// - Hotkey (⌃Space / ⌥⌘E) opens pinned and focuses the input field.
// - While The Eye is executing a goal (`suppressAutoOpen == true`), hovering the icon never auto-opens the panel
//   so it cannot obscure the screen being controlled.
enum EyeHoverRules {
    static let panelWidth: CGFloat = 400
    static let openDelay: TimeInterval = 0.15
    static let closeDelay: TimeInterval = 0.35
    static let iconSlack: CGFloat = 2
    static let panelSlack: CGFloat = 12
    static let drop: CGFloat = 6
    static let margin: CGFloat = 8

    static func near(_ mouse: NSPoint, icon: NSRect, panel: NSRect) -> Bool {
        icon.insetBy(dx: -iconSlack, dy: -iconSlack).contains(mouse)
            || panel.insetBy(dx: -panelSlack, dy: -panelSlack).contains(mouse)
    }

    static func due(_ since: TimeInterval?, _ now: TimeInterval, _ delay: TimeInterval) -> Bool {
        guard let since else { return false }
        return now - since >= delay - 1e-6
    }

    static func panelFrame(size: NSSize, icon: NSRect, screen: NSRect) -> NSRect {
        let x = max(screen.minX + margin, min(icon.midX - size.width / 2, screen.maxX - margin - size.width))
        let y = max(screen.minY + margin, icon.minY - drop - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}

struct EyeHoverMachine: Equatable {
    enum Step: Equatable { case wait, open, close, stop }
    private(set) var shown = false
    private(set) var pinned = false
    private var restingSince: TimeInterval?
    private var outsideSince: TimeInterval?
    private var waitForExit = false

    /// `blocked`: mouse button or ⌘ held down; `suppressAutoOpen`: The Eye is currently executing a goal.
    mutating func tick(now: TimeInterval, mouse: NSPoint, icon: NSRect, panel: NSRect,
                       blocked: Bool, suppressAutoOpen: Bool) -> Step {
        guard shown else {
            guard icon.contains(mouse) else { waitForExit = false; restingSince = nil; return .stop }
            guard !waitForExit, !blocked, !suppressAutoOpen else { restingSince = nil; return .wait }
            if restingSince == nil { restingSince = now }
            return EyeHoverRules.due(restingSince, now, EyeHoverRules.openDelay) ? .open : .wait
        }
        guard !pinned else { return .wait }
        if EyeHoverRules.near(mouse, icon: icon, panel: panel) {
            outsideSince = nil
        } else if outsideSince == nil {
            outsideSince = now
        } else if EyeHoverRules.due(outsideSince, now, EyeHoverRules.closeDelay) {
            return .close
        }
        return .wait
    }

    mutating func opened(pinned: Bool = false) {
        shown = true
        self.pinned = pinned
        restingSince = nil
        outsideSince = nil
    }

    mutating func pin() {
        if shown { pinned = true; outsideSince = nil }
    }

    mutating func closed(pointerOnIcon: Bool) {
        shown = false
        pinned = false
        restingSince = nil
        outsideSince = nil
        waitForExit = pointerOnIcon
    }
}
