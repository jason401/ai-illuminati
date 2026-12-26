import AppKit
import Foundation
import AIAccounts
import AILocalization

// Eye of Providence's persistent screen guidance overlays (W5) and answer speech bubbles (W6):
// - One click-through transparent NSPanel per display (ignoresMouseEvents = true), each drawing the marks on its own
//   display (the selected display may be a second monitor), excluded from EyeScreen's capture
//   automatically because it belongs to AI Illuminati's PID.
// - Each annotation stays until cleared ("지워", Settings [모두 지우기], or clicking its own small clickable X window).
// - Stores `lastPointed` so "그거 눌러" clicks the target Eye just pointed at.
// - Customizable background/foreground colors via UserDefaults and voice ("메모 배경 노랗게").
public struct EyeOverlayStyle: Equatable {
    public var bgName: String
    public var fgName: String

    static let namedColors: [String: NSColor] = [
        "yellow": .systemYellow, "노랑": .systemYellow, "노랗게": .systemYellow, "노란": .systemYellow, "노란색": .systemYellow,
        "blue": .systemBlue, "파랑": .systemBlue, "파랗게": .systemBlue, "파란": .systemBlue, "파란색": .systemBlue,
        "green": .systemGreen, "초록": .systemGreen, "초록색": .systemGreen, "녹색": .systemGreen,
        "red": .systemRed, "빨강": .systemRed, "빨갛게": .systemRed, "빨간": .systemRed, "빨간색": .systemRed,
        "orange": .systemOrange, "주황": .systemOrange, "주황색": .systemOrange,
        "purple": .systemPurple, "보라": .systemPurple, "보라색": .systemPurple,
        "white": .white, "하양": .white, "하얗게": .white, "흰": .white, "흰색": .white,
        "black": .black, "검정": .black, "검게": .black, "검은": .black, "검은색": .black,
    ]

    var backgroundColor: NSColor { Self.namedColors[bgName.lowercased()] ?? .systemYellow }
    var foregroundColor: NSColor { Self.namedColors[fgName.lowercased()] ?? .black }

    static func load() -> EyeOverlayStyle {
        EyeOverlayStyle(
            bgName: UserDefaults.app.string(forKey: "eyeOverlayBG") ?? "yellow",
            fgName: UserDefaults.app.string(forKey: "eyeOverlayFG") ?? "black"
        )
    }

    func save() {
        UserDefaults.app.set(bgName, forKey: "eyeOverlayBG")
        UserDefaults.app.set(fgName, forKey: "eyeOverlayFG")
    }

    /// Parses a spoken color request ("메모 배경 노랗게", "글자 색 흰색으로", "background blue") into updated style.
    static func applying(_ text: String, to current: EyeOverlayStyle) -> EyeOverlayStyle? {
        let lower = text.lowercased()
        guard let color = namedColors.keys.sorted(by: { $0.count > $1.count }).first(where: { lower.contains($0) }) else { return nil }
        var next = current
        if lower.contains("글자") || lower.contains("텍스트") || lower.contains("text") || lower.contains("font") {
            next.fgName = color
        } else {
            next.bgName = color
        }
        return next
    }
}

struct EyeAnnotation: Identifiable, Equatable {
    enum Kind: Equatable { case circle, box, arrow, note, bubble }
    let id: UUID
    let kind: Kind
    let rect: CGRect          // global CG coordinates (top-left origin)
    let text: String
    var faded: Bool = false
    let mark: EyeMark?
}

@MainActor public final class EyeOverlay {
    public static let shared = EyeOverlay()

    private(set) var items: [EyeAnnotation] = []
    public private(set) var style = EyeOverlayStyle.load()
    private(set) var lastPointed: (mark: EyeMark?, point: CGPoint)?

    private var canvases: [(panel: NSPanel, view: EyeOverlayCanvas)] = []   // one per display, in NSScreen.screens' order
    private var dismissWindows: [UUID: NSPanel] = [:]
    private var cursorPanel: NSPanel?

    // MARK: Style

    public func setStyle(_ newStyle: EyeOverlayStyle) {
        style = newStyle
        style.save()
        redraw()
    }

    @discardableResult
    func applyStyle(from text: String) -> Bool {
        guard let updated = EyeOverlayStyle.applying(text, to: style) else { return false }
        setStyle(updated)
        return true
    }

    // MARK: Annotations

    @discardableResult
    func showPointer(rect: CGRect, text: String, mark: EyeMark? = nil) -> UUID {
        let id = UUID()
        let item = EyeAnnotation(id: id, kind: .circle, rect: rect, text: text.isEmpty ? L("여기", "Here") : text, mark: mark)
        items.append(item)
        lastPointed = (mark, CGPoint(x: rect.midX, y: rect.midY))
        redraw()
        return id
    }

    @discardableResult
    func showBox(rect: CGRect, text: String, mark: EyeMark? = nil) -> UUID {
        let id = UUID()
        items.append(EyeAnnotation(id: id, kind: .box, rect: rect, text: text, mark: mark))
        lastPointed = (mark, CGPoint(x: rect.midX, y: rect.midY))
        redraw()
        return id
    }

    @discardableResult
    func showNote(at point: CGPoint, text: String) -> UUID {
        let id = UUID()
        let rect = CGRect(x: point.x, y: point.y, width: 220, height: 64)
        items.append(EyeAnnotation(id: id, kind: .note, rect: rect, text: text, mark: nil))
        redraw()
        return id
    }

    @discardableResult
    func showBubble(text: String, on display: CGRect? = nil) -> UUID {
        // Replace any previous answer bubble so answers stay tidy while keeping pinned notes/pointers.
        items.removeAll { $0.kind == .bubble }
        let id = UUID()
        let screen = display ?? NSScreen.screens.first.map { _ in CGDisplayBounds(CGMainDisplayID()) } ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let w: CGFloat = min(460, screen.width - 80)
        let rect = CGRect(x: screen.midX - w / 2, y: screen.minY + 260, width: w, height: 96)
        items.append(EyeAnnotation(id: id, kind: .bubble, rect: rect, text: text, mark: nil))
        redraw()
        return id
    }

    func fadeAll() {
        for i in items.indices { items[i].faded = true }
        redraw()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        dismissWindows.removeValue(forKey: id)?.orderOut(nil)
        redraw()
    }

    @discardableResult
    public func clearAll() -> Int {
        let n = items.count
        items.removeAll()
        lastPointed = nil
        dismissWindows.values.forEach { $0.orderOut(nil) }
        dismissWindows.removeAll()
        canvases.forEach { $0.panel.orderOut(nil) }
        return n
    }

    // MARK: Eye Cursor Dot (W9 + W5)

    /// V7: keeps every Eye overlay window (canvas, dismiss button, cursor dot) out of all macOS screen captures.
    static func configureCleanCapture(_ panel: NSPanel) {
        panel.sharingType = .none
    }

    var captureWindows: [NSWindow] {
        canvases.map(\.panel) + Array(dismissWindows.values) + [cursorPanel].compactMap { $0 }
    }

    func showCursor(at cgPoint: CGPoint) {
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return }
        if cursorPanel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 18, height: 18), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            Self.configureCleanCapture(p)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let dot = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 9
            dot.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.65).cgColor
            dot.layer?.borderColor = NSColor.white.cgColor
            dot.layer?.borderWidth = 2
            p.contentView = dot
            cursorPanel = p
        }
        let cocoaY = mainHeight - cgPoint.y - 9
        cursorPanel?.setFrameOrigin(NSPoint(x: cgPoint.x - 9, y: cocoaY))
        cursorPanel?.orderFrontRegardless()
    }

    func hideCursor() { cursorPanel?.orderOut(nil) }

    // MARK: Rendering (only when AppKit has a running screen)

    private func redraw() {
        guard NSApp?.isRunning == true, let main = NSScreen.screens.first else { return }
        if items.isEmpty {
            canvases.forEach { $0.panel.orderOut(nil) }
            dismissWindows.values.forEach { $0.orderOut(nil) }
            dismissWindows.removeAll()
            return
        }
        // Every display gets its canvas (Eye may look at a second one), drawing only the marks that fall on it.
        let screens = NSScreen.screens
        while canvases.count < screens.count {
            let p = NSPanel(contentRect: screens[canvases.count].frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            Self.configureCleanCapture(p)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let v = EyeOverlayCanvas(frame: NSRect(origin: .zero, size: screens[canvases.count].frame.size))
            p.contentView = v
            canvases.append((p, v))
        }
        for (i, canvas) in canvases.enumerated() {
            guard i < screens.count else { canvas.panel.orderOut(nil); continue }
            let frame = screens[i].frame
            let mine = items.filter { Self.onDisplay($0.rect, frame: frame, mainHeight: main.frame.height) }
            guard !mine.isEmpty else { canvas.panel.orderOut(nil); continue }
            canvas.panel.setFrame(frame, display: false)
            canvas.view.frame = NSRect(origin: .zero, size: frame.size)
            canvas.view.items = mine
            canvas.view.style = style
            canvas.view.mainHeight = main.frame.height
            canvas.view.origin = frame.origin
            canvas.view.needsDisplay = true
            canvas.panel.orderFrontRegardless()
        }
        syncDismissButtons(screenHeight: main.frame.height)
    }

    /// Whether a mark (global CG rectangle, top-left origin of the main display) shows on the display at Cocoa `frame`,
    /// its label above it included.
    nonisolated static func onDisplay(_ rect: CGRect, frame: CGRect, mainHeight: CGFloat) -> Bool {
        let cocoa = CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
        return cocoa.insetBy(dx: -12, dy: -40).intersects(frame)
    }

    // Each annotation gets its own tiny clickable X window at its top-left corner because the main overlay passes clicks through.
    private func syncDismissButtons(screenHeight: CGFloat) {
        let validIDs = Set(items.map(\.id))
        for (id, win) in dismissWindows where !validIDs.contains(id) {
            win.orderOut(nil)
            dismissWindows.removeValue(forKey: id)
        }
        for item in items {
            let win: NSPanel
            if let existing = dismissWindows[item.id] {
                win = existing
            } else {
                let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
                Self.configureCleanCapture(p)
                p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
                p.isOpaque = false
                p.backgroundColor = .clear
                p.ignoresMouseEvents = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                let btn = EyeDismissButton(id: item.id)
                btn.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
                p.contentView = btn
                dismissWindows[item.id] = p
                win = p
            }
            let x = item.rect.minX - 10
            let y = screenHeight - item.rect.minY - 10
            win.setFrameOrigin(NSPoint(x: x, y: y))
            win.orderFrontRegardless()
        }
    }
}

@MainActor private final class EyeDismissButton: NSButton {
    private let annotationID: UUID
    init(id: UUID) {
        self.annotationID = id
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        title = "×"
        font = .systemFont(ofSize: 12, weight: .bold)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        contentTintColor = .white
        target = self
        action = #selector(pressed)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { EyeOverlay.shared.remove(annotationID) }
}

private final class EyeOverlayCanvas: NSView {
    var items: [EyeAnnotation] = []
    var style = EyeOverlayStyle.load()
    var mainHeight: CGFloat = 900                // the main display's height: CG's top-left origin to Cocoa's
    var origin: CGPoint = .zero                  // this canvas's display in Cocoa coordinates

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        let bg = style.backgroundColor
        let fg = style.foregroundColor
        for item in items {
            let alpha: CGFloat = item.faded ? 0.35 : 0.95
            let cocoaRect = NSRect(x: item.rect.minX - origin.x, y: mainHeight - item.rect.maxY - origin.y, width: item.rect.width, height: item.rect.height)
            switch item.kind {
            case .circle:
                let pad: CGFloat = 8
                let ring = cocoaRect.insetBy(dx: -pad, dy: -pad)
                let path = NSBezierPath(ovalIn: ring)
                path.lineWidth = 3.5
                bg.withAlphaComponent(alpha).setStroke()
                path.stroke()
                drawPill(item.text, at: NSPoint(x: ring.minX, y: ring.maxY + 4), bg: bg.withAlphaComponent(alpha), fg: fg)
            case .box:
                let path = NSBezierPath(roundedRect: cocoaRect.insetBy(dx: -4, dy: -4), xRadius: 8, yRadius: 8)
                path.lineWidth = 3
                bg.withAlphaComponent(alpha).setStroke()
                path.stroke()
                if !item.text.isEmpty {
                    drawPill(item.text, at: NSPoint(x: cocoaRect.minX, y: cocoaRect.maxY + 6), bg: bg.withAlphaComponent(alpha), fg: fg)
                }
            case .arrow:
                let path = NSBezierPath(roundedRect: cocoaRect, xRadius: 6, yRadius: 6)
                path.lineWidth = 3
                bg.withAlphaComponent(alpha).setStroke()
                path.stroke()
            case .note, .bubble:
                let bubbleBG = item.kind == .bubble ? NSColor.windowBackgroundColor.withAlphaComponent(alpha) : bg.withAlphaComponent(alpha)
                let bubbleFG = item.kind == .bubble ? NSColor.labelColor : fg
                let path = NSBezierPath(roundedRect: cocoaRect, xRadius: 12, yRadius: 12)
                bubbleBG.setFill()
                path.fill()
                bg.withAlphaComponent(alpha).setStroke()
                path.lineWidth = 2
                path.stroke()
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: bubbleFG]
                NSAttributedString(string: item.text, attributes: attrs).draw(in: cocoaRect.insetBy(dx: 12, dy: 10))
            }
        }
    }

    private func drawPill(_ text: String, at origin: NSPoint, bg: NSColor, fg: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: fg]
        let s = NSAttributedString(string: text, attributes: attrs)
        let sz = s.size()
        let rect = NSRect(x: origin.x, y: origin.y, width: sz.width + 14, height: sz.height + 6)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        bg.setFill()
        path.fill()
        s.draw(at: NSPoint(x: rect.minX + 7, y: rect.minY + 3))
    }
}
