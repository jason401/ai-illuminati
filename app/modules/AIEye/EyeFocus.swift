import AppKit
import AILocalization

/// A repaint is not proof that typing now goes to the intended control.
enum EyeFocus {
    static func isClick(_ action: EyeHands.Action) -> Bool {
        switch action { case .click, .unverifiedClick, .mark: return true; default: return false }
    }
    static func needsField(after action: EyeHands.Action, next: EyeHands.Action) -> Bool {
        switch next {
        case .type: break
        case .key(let key) where ["return", "enter", "cmd+return"].contains(key.lowercased()): break
        default: return false
        }
        if case .key(let keys) = action { return ["cmd+l", "cmd+f"].contains(keys.lowercased()) }
        return isClick(action)
    }
    /// The focus may land on the clicked control itself or on the field it holds (a click on a search box's
    /// frame focuses its text field): the same element, or a focused field whose frame holds the click point.
    static func matches(sameProcess: Bool, editable: Bool, secure: Bool, sameElement: Bool, holdsPoint: Bool, shortcut: Bool) -> Bool {
        sameProcess && editable && !secure && (sameElement || holdsPoint || shortcut)
    }
    @MainActor static func accepts(_ action: EyeHands.Action, seen: EyeHands.Observation, marks: EyeMarkSnapshot?) -> Bool {
        guard let current = EyeHands.target(nil), NSWorkspace.shared.frontmostApplication?.processIdentifier == seen.front,
              let role = MacControl.ax(current.element, kAXRoleAttribute) as? String else { return false }
        let expected: AXUIElement?
        var point: CGPoint?
        var shortcut = false
        switch action {
        case .mark(let n, _, _, _):
            expected = marks?.mark(n)?.element
            point = marks?.mark(n).map { CGPoint(x: $0.box.midX, y: $0.box.midY) }
        case .click(let p, _, _), .unverifiedClick(let p, _, _): expected = EyeHands.target(p)?.element; point = p
        case .key(let keys):
            expected = nil
            shortcut = ["cmd+l", "cmd+f"].contains(keys.lowercased()) && MacControl.isSafeReturnFocusNow()
        default: return false
        }
        let frame = MacControl.frame(current.element)
        return matches(sameProcess: current.pid == seen.front,
                       editable: ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role),
                       secure: MacControl.secureFocus(), sameElement: expected.map { CFEqual($0, current.element) } == true,
                       holdsPoint: point.map { p in frame.map { $0.insetBy(dx: -2, dy: -2).contains(p) } == true } == true,
                       shortcut: shortcut)
    }
}

enum EyeInputSafety {
    static let messaging: Set<String> = ["com.apple.mail", "com.apple.MobileSMS", "com.microsoft.Outlook",
                                         "com.tinyspeck.slackmacgap", "com.kakao.KakaoTalkMac", "com.hnc.Discord"]
    static func blocked(_ action: EyeHands.Action, goal: String, bundle: String) -> Bool {
        let key = EyeIntents.compact(goal)
        switch action {
        case .key(let keys):
            let command = keys.lowercased().replacingOccurrences(of: " ", with: "")
            if command == "cmd+return" {
                return !["전송", "보내", "발송", "send", "cmd+return"].contains(where: key.contains)
            }
            if command == "cmd+w" {
                return !["닫", "close", "cmd+w"].contains(where: key.contains)
            }
            if command == "cmd+v", MacControl.asksAlways(bundle) { return true }
        case .type(let text) where MacControl.asksAlways(bundle):
            let pattern = #"(?i)(?:^|[\s;&|()])(?:[^\s;|&]*/)?(?:sudo|rm|rmdir|mkfs(?:\.\w+)?|diskutil|dd|chmod|chown|shutdown|reboot|osascript|eval|exec|bash|sh|zsh|curl|wget)(?:\s|$)|[>|;&\x60]|\$\("#
            return text.range(of: pattern, options: .regularExpression) != nil
        default: break
        }
        return false
    }
}
