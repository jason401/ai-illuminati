import AppKit
import AIAccounts
import AILocalization

// Eye of Providence's hands: the model's action goes through MacControl like an AI's mac_* call, with every rule
// there (one user of the mouse at a time, Esc, the user's own input pausing it, AI Illuminati's windows and password
// fields refused, the app's card, the card for sending, deleting or paying). On top of them: Return alone asks too,
// keys come from a short list, and `recheck` (asked before every event, also after a card) refuses when the screen
// changed where the model looked. One Session per goal, so an Esc or a refused app ends that goal only.
public enum EyeHands {
    public static let accountID = "eye-of-providence"
    /// The account MacControl checks: its own rules in AI Settings' terms (input, apps), "ask" until the user changes it.
    public static var account: Account { Account(id: accountID, provider: .ollama, name: "Eye of Providence", model: "eye") }

    public enum Action: Equatable {
        case click(CGPoint, right: Bool, double: Bool)
        case scroll(CGPoint, up: Bool)
        case type(String)
        case key(String)
    }

    // Keys a small model may press: moving, editing, closing a menu, and common shortcuts. cmd+return, delete with cmd
    // and the like still go through MacControl's card for hard-to-undo actions.
    static let keys: Set<String> = ["return", "enter", "escape", "tab", "shift+tab", "space", "up", "down", "left", "right", "pageup", "pagedown",
                                    "home", "end", "delete", "cmd+a", "cmd+c", "cmd+v", "cmd+x", "cmd+z", "cmd+f", "cmd+l", "cmd+t", "cmd+w",
                                    "cmd+n", "cmd+s", "cmd+return", "cmd+shift+t", "cmd+tab"]
    public static func allowedKey(_ keys: String) -> Bool { Self.keys.contains(keys.lowercased().replacingOccurrences(of: " ", with: "")) }

    /// One goal's use of the Mac; end it with `finish`. `stop`: Esc or the band's Stop.
    public static func begin(room: UUID?, stop: @escaping () -> Void, note: @escaping (String) -> Void) -> UUID {
        let scope = UUID()
        let session = MacControl.Session(account: account, room: room, speaker: "Eye of Providence", stop: stop, note: note)
        session.riskyReturn = true
        MacControl.begin(scope, session)
        return scope
    }
    /// The user's own mouse pauses a goal (Skydive does the same): Eye waits until it has been still this long.
    public static let resumeAfter: TimeInterval = 2
    /// An event MacControl posted itself (its marker), which never counts as the user's.
    public static func isOwn(_ event: NSEvent) -> Bool { event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.marker }

    /// Whether macOS keeps ⌃Space for itself: "Select the previous input source" (symbolic hot key 60) on with that key.
    /// `hotKeys`: com.apple.symbolichotkeys' AppleSymbolicHotKeys.
    public static func systemTakesControlSpace(_ hotKeys: [String: Any]?) -> Bool {
        guard let hotKeys else { return false }                                   // could not read: do not warn
        guard let entry = hotKeys["60"] as? [String: Any] else { return true }    // never changed: on by default
        guard (entry["enabled"] as? NSNumber)?.boolValue == true else { return false }
        let parameters = ((entry["value"] as? [String: Any])?["parameters"] as? [NSNumber])?.map(\.intValue) ?? []
        return parameters.count < 3 || (parameters[1] == 49 && parameters[2] == 0x40000)
    }

    @MainActor public static func setRecheck(_ scope: UUID, _ check: @escaping () -> String?) { MacControl.session(scope)?.recheck = check }
    public static func finish(_ scope: UUID) { MacControl.end(scope) }

    /// Runs one action; the message says what happened or why not (for the HUD and the model's next turn).
    @MainActor public static func perform(_ action: Action, scope: UUID) async -> (done: Bool, message: String) {
        let result: [String: Any]
        switch action {
        case .click(let point, let right, let double):
            var arguments: [String: Any] = ["x": Double(point.x), "y": Double(point.y)]
            if right { arguments["button"] = "right" }
            if double { arguments["double"] = true }
            result = await MacControl.perform("mac_click", arguments, scope: scope)
        case .scroll(let point, let up):
            result = await MacControl.perform("mac_scroll", ["x": Double(point.x), "y": Double(point.y), "direction": up ? "up" : "down", "amount": 3], scope: scope)
        case .type(let text):
            guard !text.contains("\n"), !text.contains("\r") else {
                return (false, L("줄바꿈은 입력하지 않아요. Return은 key로 따로 눌러요.", "No newlines in typing: Return is its own key."))
            }
            result = await MacControl.perform("mac_type", ["text": text], scope: scope)
        case .key(let keys):
            guard allowedKey(keys) else { return (false, L("허용하지 않은 키예요: ", "That key is not allowed: ") + keys) }
            result = await MacControl.perform("mac_key", ["keys": keys], scope: scope)
        }
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (result["isError"] as? Bool != true, text)
    }
}
