import AppKit
import ApplicationServices
import AILocalization

// H8. AX takes global top-left points. AppKit's origin is the bottom left of the primary display.
struct MacWindow {
    let app: NSRunningApplication
    let window: AXUIElement
    let original: CGRect
    let destination: CGRect

    static func usable(_ visible: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: visible.minX, y: primaryHeight - visible.maxY, width: visible.width, height: visible.height)
    }

    static func layout(_ position: String, window: CGRect, areas: [CGRect]) -> CGRect? {
        func overlap(_ area: CGRect) -> CGFloat {
            let shared = area.intersection(window)
            return shared.isEmpty ? 0 : shared.width * shared.height
        }
        guard !window.isEmpty, let area = areas.max(by: { overlap($0) < overlap($1) }), overlap(area) > 0 else { return nil }
        let half = floor(area.width / 2)
        switch position {
        case "left": return CGRect(x: area.minX, y: area.minY, width: half, height: area.height)
        case "right": return CGRect(x: area.minX + half, y: area.minY, width: area.width - half, height: area.height)
        case "maximize": return area
        case "center":
            let w = min(area.width, window.width), h = min(area.height, window.height)
            return CGRect(x: floor(area.midX - w / 2), y: floor(area.midY - h / 2), width: w, height: h)
        default: return nil
        }
    }

    @MainActor init?(_ app: NSRunningApplication, position: String) {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = MacControl.related(root, kAXFocusedWindowAttribute),
              MacControl.ax(window, kAXRoleAttribute) as? String == "AXWindow",
              MacControl.ax(window, "AXFullScreen") as? Bool != true,
              let frame = MacControl.frame(window), let main = NSScreen.screens.first,
              let destination = Self.layout(position, window: frame, areas: NSScreen.screens.map({
                  Self.usable($0.visibleFrame, primaryHeight: main.frame.height)
              })) else { return nil }
        self.app = app
        self.window = window
        self.original = frame
        self.destination = destination
    }

    @MainActor func place(_ session: MacControl.Session) throws -> String {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        let stale = MacControl.HandError(message: EyeRecovery.targetChanged)
        func check() throws {
            try Task.checkCancellation()
            try Hands.shared.check(session)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
                  let current = MacControl.related(root, kAXFocusedWindowAttribute), CFEqual(window, current),
                  !MacControl.secureFocus() else { throw stale }
        }
        var size = destination.size, point = destination.origin
        guard MacControl.frame(window) == original, let extent = AXValueCreate(.cgSize, &size),
              let origin = AXValueCreate(.cgPoint, &point) else { throw stale }
        // Shrink before moving to the right edge. Report the app's actual constraints, even if it clamps the size.
        for (name, value, needed) in [(kAXSizeAttribute, extent, size != original.size),
                                      (kAXPositionAttribute, origin, point != original.origin || size != original.size)] where needed {
            try check()
            guard AXUIElementSetAttributeValue(window, name as CFString, value) == .success else {
                throw MacControl.HandError(message: L("창 배치를 확인할 수 없어요. 다시 시도하지 말고 화면을 확인하세요.",
                                                    "Could not confirm window placement. Do not retry."))
            }
        }
        guard let actual = MacControl.frame(window), !actual.isEmpty else { throw stale }
        return L("창 배치", "Placed window") + " x=\(actual.minX) y=\(actual.minY) width=\(actual.width) height=\(actual.height)"
    }
}
