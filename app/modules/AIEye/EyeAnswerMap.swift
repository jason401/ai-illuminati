import CoreGraphics

/// A model's answer (local or cloud, already in screen points) as the one EyeHands action the goal loop proposes, or nil
/// when it cannot be done. No screen capture, so testEye runs every verb EyePrompt.prompt shows through it; the
/// loop's own checks (fresh picture, label match, guardAction, cards) still run on what it returns.
enum EyeAnswerMap {
    /// `screen` is the display in global points; answer points are relative to its top left. `apps` finds an app the
    /// answer names (the installed ones; tests pass a fixed list).
    static func action(_ a: EyeAnswer, screen: CGRect, marks: EyeMarkSnapshot?,
                       apps: (String) -> EyeAppMatch = { EyeApps.shared.match($0) }) -> EyeHands.Action? {
        let inside = CGRect(origin: .zero, size: screen.size)
        func global(_ p: CGPoint) -> CGPoint { CGPoint(x: screen.minX + p.x, y: screen.minY + p.y) }
        if let n = a.mark, let hit = marks?.mark(n) {
            switch a.action {
            // click_type clicks its mark here; EyeRun.bundle adds the typing as the second action.
            case "click", "click_type": return .mark(n, label: hit.label, right: false, double: false)
            case "double_click": return .mark(n, label: hit.label, right: false, double: true)
            case "right_click": return .mark(n, label: hit.label, right: true, double: false)
            default: return nil
            }
        }
        if let p = a.point {
            guard inside.contains(p) else { return nil }
            switch a.action {
            case "click": return .unverifiedClick(global(p), right: false, double: false)
            case "double_click": return .unverifiedClick(global(p), right: false, double: true)
            case "right_click": return .unverifiedClick(global(p), right: true, double: false)
            case "drag":
                guard let end = a.destination, inside.contains(end) else { return nil }
                return .drag(global(p), to: global(end))
            case "scroll": return .scroll(global(p), up: a.direction == "up")
            default: return nil
            }
        }
        switch a.action {
        case "key_type":
            return a.keys.map { .key($0) }
        case "open_app":
            guard let said = a.text, case .one(let info) = apps(said) else { return nil }
            return .openApp(info.bundleID)
        // EyePrompt.web let only an http(s) address through; guardAction and its card still run on it.
        case "open_url": return a.url.map { .openURL($0) }
        case "type": return a.text.map { .type($0) }
        case "key": return a.text.map { .key($0) }
        default: return nil
        }
    }
}
