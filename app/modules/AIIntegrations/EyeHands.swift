import AppKit
import ImageIO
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
        case drag(CGPoint, to: CGPoint)
        case openApp(String)
        case type(String)
        case key(String)
    }

    // Only whole, unambiguous commands can skip vision inference. No URLs, shell commands or fuzzy app names.
    @MainActor public static func direct(_ goal: String, display: CGRect) -> Action? {
        let words = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = words.lowercased().filter { !$0.isWhitespace }
        if let request = literal(words) { return request }
        return locate(words, compact: compact, display: display)
    }

    // Saying how to open varies ("사파리 좀 열어줘", "크롬 띄워봐", "open Safari"): the app's name, then particles, then one
    // of these verbs, nothing else.
    static let openVerbs: Set<String> = ["열어", "열어줘", "열어봐", "열어줘봐", "열어주세요", "열어요", "열기", "켜", "켜줘", "켜봐", "켜줘봐",
                                         "켜주세요", "띄워", "띄워줘", "띄워봐", "띄워주세요", "실행", "실행해", "실행해줘", "실행해봐",
                                         "실행해주세요", "실행시켜", "실행시켜줘", "시작해", "시작해줘", "open", "launch", "start"]
    static let openNames = ["사파리": "Safari", "safari": "Safari", "크롬": "Chrome", "chrome": "Chrome", "구글크롬": "Chrome", "googlechrome": "Chrome",
                            "계산기": "Calculator", "calculator": "Calculator", "텍스트편집기": "TextEdit", "텍스트편집": "TextEdit",
                            "텍스트에디트": "TextEdit", "textedit": "TextEdit", "미리보기": "Preview", "preview": "Preview"]

    static func literal(_ words: String) -> Action? {
        let compact = words.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        for (key, name) in openNames.sorted(by: { $0.key.count > $1.key.count }) {
            for verb in ["open", "launch", "start"] where compact == verb + key { return .openApp(name) }
            guard compact.hasPrefix(key) else { continue }
            var rest = Substring(compact.dropFirst(key.count))
            while let particle = ["을", "를", "좀", "한번", "앱"].first(where: { rest.hasPrefix($0) }) { rest = rest.dropFirst(particle.count) }
            if openVerbs.contains(String(rest)) { return .openApp(name) }
        }
        if ["새탭열어", "newtab"].contains(compact) { return .key("cmd+t") }
        if ["주소창선택", "주소창클릭해", "commandl눌러"].contains(compact) { return .key("cmd+l") }
        let text: String
        if words.lowercased().hasPrefix("type ") {
            text = String(words.dropFirst(5))
        } else if let suffix = ["이라고 입력해", "라고 입력해"].first(where: { words.hasSuffix($0) }) {
            text = String(words.dropLast(suffix.count))
        } else { return nil }
        if !text.isEmpty && text.count <= 200 && text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil {
            return .type(text)
        }
        return nil
    }

    @MainActor private static func locate(_ words: String, compact: String, display: CGRect) -> Action? {
        guard let app = NSWorkspace.shared.frontmostApplication, supported(app.bundleIdentifier), AXIsProcessTrusted() else { return nil }
        let up = ["scrollup", "위로스크롤해", "위로스크롤"].contains(compact)
        if up || ["scrolldown", "아래로스크롤해", "아래로스크롤"].contains(compact) {
            guard let window = MacControl.window(app), let frame = MacControl.frame(window) else { return nil }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard display.contains(center), target(center)?.pid == app.processIdentifier else { return nil }
            return .scroll(center, up: up)
        }
        let drag = words.lowercased().hasPrefix("drag ") ? words.lowercased().dropFirst(5).components(separatedBy: " to ") : []
        let click = clickLabel(words)
        guard click != nil || drag.count == 2, let snapshot = MacControl.readWindow(app), snapshot.complete else { return nil }
        func unique(_ label: String) -> CGPoint? {
            let hits = zip(snapshot.items, snapshot.elements).filter { item, _ in
                !item.state.contains("disabled") && (MacControl.pressRoles.contains(item.role)
                    || ["searchfield", "textfield", "combobox", "slider"].contains(item.role)) && item.label.lowercased() == label
            }
            guard !label.isEmpty, hits.count == 1, let element = hits.first?.1, let box = MacControl.frame(element) else { return nil }
            let center = CGPoint(x: box.midX, y: box.midY)
            guard display.contains(center), MacControl.hits(element, at: center) else { return nil }
            return center
        }
        if let click, !words.lowercased().hasSuffix(" in the popup"), let center = unique(click) { return .click(center, right: false, double: false) }
        if drag.count == 2, let from = unique(drag[0]), let to = unique(drag[1]) { return .drag(from, to: to) }
        return nil
    }

    public static func clickLabel(_ words: String) -> String? {
        var text = words.lowercased()
        if text.hasPrefix("click ") {
            text.removeFirst(6)
            if text.hasPrefix("the ") { text.removeFirst(4) }
            if text.hasSuffix(" in the popup") { text.removeLast(" in the popup".count) }
            if text.hasSuffix(" button") { text.removeLast(7) }
        } else if let suffix = [" 클릭해", " 눌러", " 클릭"].first(where: { text.hasSuffix($0) }) {
            text.removeLast(suffix.count)
            if text.hasSuffix(" 버튼") { text.removeLast(3) }
        } else { return nil }
        return text.isEmpty ? nil : text
    }

    /// A single visible label can locate a click even when the model points at an older image.
    public static func namedPoint(_ goal: String, png: Data, rect: CGRect) async -> CGPoint? {
        guard let label = clickLabel(goal), !rect.isEmpty,
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let lines = try? await MacControl.recognizeText(image) else { return nil }
        // Vision often reads an icon as a single character. This only proposes a location.
        // Execution still needs the unique, enabled AX control with the exact label at this point.
        let hits = lines.filter {
            let text = $0.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            return text == label || (text.count == label.count + 2 && text.hasSuffix(" " + label))
        }
        guard hits.count == 1, let box = hits.first?.box else { return nil }
        return CGPoint(x: rect.minX + box.midX * rect.width / CGFloat(image.width),
                       y: rect.minY + box.midY * rect.height / CGFloat(image.height))
    }

    @MainActor public static func matchesLabel(_ label: String, at point: CGPoint) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, supported(app.bundleIdentifier),
              let snapshot = MacControl.readWindow(app), snapshot.complete else { return false }
        let matches = zip(snapshot.items, snapshot.elements).filter { item, _ in
            item.label.lowercased() == label && !item.state.contains("disabled") && MacControl.pressRoles.contains(item.role)
        }
        return matches.count == 1 && MacControl.hits(matches[0].1, at: point)
    }

    // Keys a small model may press: moving, editing, closing a menu, and common shortcuts. cmd+return, delete with cmd
    // and the like still go through MacControl's card for hard-to-undo actions.
    static let keys: Set<String> = ["return", "enter", "escape", "tab", "shift+tab", "space", "up", "down", "left", "right", "pageup", "pagedown",
                                    "home", "end", "delete", "cmd+a", "cmd+c", "cmd+v", "cmd+x", "cmd+z", "cmd+f", "cmd+l", "cmd+t", "cmd+w",
                                    "cmd+n", "cmd+s", "cmd+return", "cmd+shift+t", "cmd+tab"]
    public static func allowedKey(_ keys: String) -> Bool { Self.keys.contains(keys.lowercased().replacingOccurrences(of: " ", with: "")) }

    static let applications = ["Safari": "com.apple.Safari", "Chrome": "com.google.Chrome",
                               "TextEdit": "com.apple.TextEdit", "Calculator": "com.apple.calculator",
                               "Preview": "com.apple.Preview"]

    static func supported(_ bundle: String?) -> Bool {
        guard let bundle else { return false }
        return applications.values.contains(bundle)
    }

    // Retain the actual AX object. Two fields in the same app can have identical labels.
    struct Target {
        let element: AXUIElement
        let pid: pid_t
        let labels: [String]
        let enabled: Bool?
        func matches(_ other: Target?) -> Bool {
            guard let other else { return false }
            return pid == other.pid && CFEqual(element, other.element) && labels == other.labels && enabled == other.enabled && enabled != false
        }
    }

    @MainActor static func target(_ point: CGPoint?) -> Target? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.4)
        var hit: AXUIElement?
        if let point {
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        } else {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            hit = (ref as! AXUIElement)
        }
        var pid: pid_t = 0
        guard let hit, AXUIElementGetPid(hit, &pid) == .success else { return nil }
        // Do not compare the field's value: typing itself changes it.
        var enabled: CFTypeRef?
        AXUIElementCopyAttributeValue(hit, kAXEnabledAttribute as CFString, &enabled)
        return Target(element: hit, pid: pid, labels: point.map { MacControl.labels(at: $0) } ?? [], enabled: enabled as? Bool)
    }

    public struct Observation {
        let front: pid_t?
        let field: Target?
        let display: CGRect
    }

    @MainActor public static func observe(display: CGRect) -> Observation {
        Observation(front: NSWorkspace.shared.frontmostApplication?.processIdentifier, field: target(nil), display: display)
    }

    // The point is known only after inference. Pin it before asking permission, then test again at dispatch.
    @MainActor public static func guardAction(_ action: Action, scope: UUID, seen: Observation,
                                              check: @escaping () -> String?, card: @escaping (Bool) -> Void) -> String? {
        let stale = L("앱이나 조작 대상이 바뀌었어요.", "The app or target changed.")
        let covered = L("AI Illuminati 창이 대상을 가리고 있어요.", "An AI Illuminati window covers the target.")
        let point: CGPoint?
        var destination: CGPoint?
        switch action {
        case .openApp(let name):
            guard applications[name] != nil, let session = MacControl.session(scope), AXIsProcessTrusted(),
                  let front = seen.front else { return stale }
            session.eyeCard = card
            session.recheck = {
                if let why = check() { return why }
                return NSWorkspace.shared.frontmostApplication?.processIdentifier == front ? nil : stale
            }
            return session.recheck?()
        case .drag(let from, let to):
            guard from != to, seen.display.contains(to) else { return stale }
            point = from
            destination = to
        case .click(let p, _, _), .scroll(let p, _): point = p
        case .key, .type: point = nil
        }
        guard let session = MacControl.session(scope), let front = seen.front, AXIsProcessTrusted() else {
            return L("손쉬운 사용 권한과 앞의 앱을 확인하세요.", "Check Accessibility access and the front app.")
        }
        let original = point == nil ? seen.field : target(point)
        guard let original else { return L("손쉬운 사용으로 대상을 확인하지 못했어요.", "Could not verify the Accessibility target.") }
        if original.pid == ProcessInfo.processInfo.processIdentifier { return covered }
        guard let app = NSRunningApplication(processIdentifier: original.pid), supported(app.bundleIdentifier) else {
            return L("Eye는 아직 이 앱을 못 다뤄요 (Safari, Chrome, TextEdit, 계산기, 미리보기만).", "Eye cannot use this app yet (only Safari, Chrome, TextEdit, Calculator, Preview).")
        }
        guard original.pid == front, point.map({ seen.display.contains($0) }) ?? true else { return stale }
        let drop = destination.flatMap { target($0) }
        if destination != nil {
            guard let drop, drop.pid == original.pid, original.pid == front else {
                return L("앞에 있는 앱 안에서만 드래그할 수 있어요.", "Drag within the front app only.")
            }
        }
        session.eyeCard = card
        session.recheck = {
            if let why = check() { return why }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front, !app.isTerminated else { return stale }
            let now = target(point)
            if now?.pid == ProcessInfo.processInfo.processIdentifier { return covered }
            guard original.matches(now) else { return stale }
            if let destination, drop?.matches(target(destination)) != true { return stale }
            if point == nil {
                guard !MacControl.secureFocus(), let field = now?.element else { return stale }
                var position: CFTypeRef?
                guard AXUIElementCopyAttributeValue(field, kAXPositionAttribute as CFString, &position) == .success,
                      let position, CFGetTypeID(position) == AXValueGetTypeID() else { return stale }
                var p = CGPoint.zero
                guard AXValueGetValue(position as! AXValue, .cgPoint, &p), seen.display.contains(p) else {
                    return L("입력 대상이 선택한 화면 밖에 있어요.", "Focus is outside the selected display.")
                }
            }
            return nil
        }
        return session.recheck?()
    }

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

    /// AX identity, secure focus, the destination and user takeover remain guarded throughout input.
    @MainActor public static func isPosting(_ scope: UUID) -> Bool { MacControl.session(scope)?.posting == true }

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
        case .openApp(let name):
            guard let bundle = applications[name] else {
                return (false, L("허용하지 않은 앱이에요.", "This app is not allowed."))
            }
            result = await MacControl.perform("mac_open", ["app": bundle], scope: scope)
        case .drag(let from, let to):
            result = await MacControl.perform("mac_drag", ["x": Double(from.x), "y": Double(from.y),
                                               "to_x": Double(to.x), "to_y": Double(to.y)], scope: scope)
        case .scroll(let point, let up):
            result = await MacControl.perform("mac_scroll", ["x": Double(point.x), "y": Double(point.y), "direction": up ? "up" : "down", "amount": 3], scope: scope)
        case .type(let text):
            guard text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                return (false, L("줄바꿈은 입력하지 않아요. Return은 key로 따로 눌러요.", "No newlines in typing: Return is its own key."))
            }
            result = await MacControl.perform("mac_type", ["text": text], scope: scope)
        case .key(let keys):
            guard allowedKey(keys) else { return (false, L("허용하지 않은 키예요: ", "That key is not allowed: ") + keys) }
            result = await MacControl.perform("mac_key", ["keys": keys.lowercased().replacingOccurrences(of: " ", with: "")], scope: scope)
        }
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (result["isError"] as? Bool != true, text)
    }
}
