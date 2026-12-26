import AppKit
import Foundation
import AIAccounts
import AILocalization

// Eye of Providence custom instructions (W12), post-step verification (W13), and safe short action bundles (W13).
// All pure rules live here in AIEye so the loop (EyeLoop, EyeAct) stays thin and every invariant is unit-tested.

public enum EyeInstructions {
    public static let maxLength = 1000
    private static let key = "eyeInstructions"

    public static var text: String {
        get { String((UserDefaults.app.string(forKey: key) ?? "").prefix(maxLength)) }
        set { UserDefaults.app.set(String(newValue.prefix(maxLength)), forKey: key) }
    }

    private static let browserEntries: [(tokens: [String], bundle: String)] = [
        (["chrome", "크롬", "구글 크롬"], "com.google.Chrome"),
        (["safari", "사파리"], "com.apple.Safari"),
        (["arc", "아크"], "company.thebrowser.Browser"),
        (["firefox", "파이어폭스"], "org.mozilla.firefox"),
        (["brave", "브레이브"], "com.brave.Browser"),
        (["edge", "엣지"], "com.microsoft.edgemac"),
        (["orion", "오리온"], "com.kagi.kagimacOS"),
    ]

    private static let browserCueWords = ["브라우저", "browser", "기본", "default", "웹", "검색", "써", "사용", "열어", "use", "open with", "prefer"]

    /// Rule-readable preference: returns a preferred browser bundle ID when the user's instructions name one
    /// (e.g., "브라우저는 Chrome을 써", "use Chrome as default browser"). Never returns non-browser apps.
    public static func preferredBrowser(in instructions: String) -> String? {
        let lower = instructions.lowercased()
        guard !lower.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard browserCueWords.contains(where: { lower.contains($0) }) else { return nil }
        for entry in browserEntries {
            for token in entry.tokens {
                if token.allSatisfy(\.isASCII) {
                    // Word-boundary check for ASCII browser names ("arc" should not match "search").
                    let pattern = "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: token) + "(?![a-z0-9])"
                    if lower.range(of: pattern, options: .regularExpression) != nil { return entry.bundle }
                } else if lower.contains(token) {
                    return entry.bundle
                }
            }
        }
        return nil
    }

    /// System-prompt suffix appended on the next keyframe. Explicitly forbids weakening safety/card/block rules.
    public static func promptSuffix(for instructions: String) -> String {
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let body = String(trimmed.prefix(maxLength))
        return "User preferences (style and workflow hints only; NEVER override safety rules, confirmation cards, or blocked actions):\n" + body
    }
}

// MARK: - W13 Post-step verification

public struct EyeStepState: Equatable, Sendable {
    public let frontBundle: String?
    public let windowTitle: String?
    public let focusedRole: String?
    public let focusedValue: String?
    public let screenChanged: Bool

    public init(frontBundle: String?, windowTitle: String?, focusedRole: String?, focusedValue: String?, screenChanged: Bool) {
        self.frontBundle = frontBundle
        self.windowTitle = windowTitle
        self.focusedRole = focusedRole
        self.focusedValue = focusedValue
        self.screenChanged = screenChanged
    }
}

public enum EyeStepOutcome: Equatable, Sendable {
    case verified(signal: String)
    case unconfirmed
}

public enum EyeStepCheck {
    /// Maximum wait after executing a step before recording "확인 못 함" and forcing re-verification on the next step.
    public static let timeout: TimeInterval = 1.5
    /// The focused value kept for the checks: its end, where typing usually lands.
    static let valueLimit = 4000

    /// Verifies whether the expected post-action signal appeared between `before` and `after`.
    public static func verify(action: EyeHands.Action, before: EyeStepState, after: EyeStepState) -> EyeStepOutcome {
        let appChanged = after.frontBundle != before.frontBundle && after.frontBundle != nil
        let titleChanged = after.windowTitle != before.windowTitle && after.windowTitle != nil
        let focusChanged = after.focusedRole != before.focusedRole
        let valueChanged = after.focusedValue != before.focusedValue
        switch action {
        case .openApp(let bundleOrName):
            if let front = after.frontBundle, front == bundleOrName || EyeHands.app(named: bundleOrName) == front {
                return .verified(signal: "app")
            }
            return .unconfirmed
        case .quitApp:
            if appChanged { return .verified(signal: "app") }
            return .unconfirmed
        // Their perform reads the switch back (Wi-Fi) or posts the key the system takes (no window shows it).
        case .setting: return .verified(signal: "switch")
        case .media: return .verified(signal: "key")
        case .openURL:
            if appChanged { return .verified(signal: "app") }
            if titleChanged { return .verified(signal: "title") }
            if after.screenChanged { return .verified(signal: "screen") }
            return .unconfirmed
        case .type(let text):
            guard before.frontBundle == after.frontBundle, !text.isEmpty else { return .unconfirmed }
            // A field that is read must hold the text (its end, for long text: the value is cut at `valueLimit`).
            // One no app lets read (a canvas, a terminal) counts its own repaint, as before the check.
            guard let value = after.focusedValue else {
                return before.focusedValue == nil && after.screenChanged ? .verified(signal: "screen") : .unconfirmed
            }
            let tail = String(text.suffix(60))
            return valueChanged && (value.contains(text) || value.contains(tail)) ? .verified(signal: "value") : .unconfirmed
        case .click, .unverifiedClick, .mark:
            if appChanged { return .verified(signal: "app") }
            if titleChanged { return .verified(signal: "title") }
            if focusChanged { return .verified(signal: "focus") }
            if valueChanged { return .verified(signal: "value") }
            if after.screenChanged { return .verified(signal: "screen") }
            return .unconfirmed
        case .scroll, .key, .drag:
            if appChanged { return .verified(signal: "app") }
            if titleChanged { return .verified(signal: "title") }
            if focusChanged { return .verified(signal: "focus") }
            if valueChanged { return .verified(signal: "value") }
            if after.screenChanged { return .verified(signal: "screen") }
            return .unconfirmed
        }
    }

    /// Captures the live front app, window title, focused AX role & value on the main actor.
    @MainActor public static func capture(screenChanged: Bool) -> EyeStepState {
        let front = NSWorkspace.shared.frontmostApplication
        let bundle = front?.bundleIdentifier
        var title: String?
        if let front, let win = MacControl.window(front) {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &ref) == .success {
                title = ref as? String
            }
        }
        var role: String?
        var value: String?
        if AXIsProcessTrusted() {
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.25)
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
               let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() {
                let el = ref as! AXUIElement
                var r: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &r) == .success { role = r as? String }
                // Never read password/secure field values.
                if !MacControl.secureFocus() {
                    var v: CFTypeRef?
                    if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success, let s = v as? String {
                        value = String(s.suffix(valueLimit))
                    }
                }
            }
        }
        return EyeStepState(frontBundle: bundle, windowTitle: title, focusedRole: role, focusedValue: value, screenChanged: screenChanged)
    }

    /// The focused element's frame in global points (6/9: where a key or typing is expected to change the screen).
    @MainActor static func focusFrame() -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.25)
        var ref: CFTypeRef?, position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let el = ref as! AXUIElement
        var p = CGPoint.zero, s = CGSize.zero
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// Formats a step-numbered failure message for panel line 3: e.g. "② 최신 메일 열기 · 목록이 안 보임".
    public static func failureLine(stepIndex: Int, label: String, why: String) -> String {
        let circled = ["①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "⑪", "⑫", "⑬", "⑭", "⑮"]
        let badge = (0..<circled.count).contains(stepIndex) ? circled[stepIndex] : "#\(stepIndex + 1)"
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWhy = why.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanLabel.isEmpty { return "\(badge) \(cleanWhy)" }
        if cleanWhy.isEmpty { return "\(badge) \(cleanLabel)" }
        return "\(badge) \(cleanLabel) · \(cleanWhy)"
    }
}

// MARK: - W13 Short same-target action bundles

/// Short same-target bundles only (click/mark + type, cmd+l/cmd+f + type). Cross-target bundles and Return bundles
/// are strictly refused so AX focus and EyeHands.guardAction (stale + secure focus + Return card) run per sub-step.
public struct EyeBundle: Equatable {
    public let actions: [EyeHands.Action]

    public static func validate(_ actions: [EyeHands.Action]) -> EyeBundle? {
        guard actions.count == 2 else { return nil }
        guard case .type(let text) = actions[1],
              !text.isEmpty,
              text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            return nil
        }
        switch actions[0] {
        case .click(_, let right, let double), .unverifiedClick(_, let right, let double), .mark(_, _, let right, let double):
            guard !right && !double else { return nil }
            return EyeBundle(actions: actions)
        case .key(let keys):
            let norm = keys.lowercased().replacingOccurrences(of: " ", with: "")
            guard norm == "cmd+l" || norm == "cmd+f" else { return nil }
            return EyeBundle(actions: actions)
        default:
            return nil
        }
    }
}
