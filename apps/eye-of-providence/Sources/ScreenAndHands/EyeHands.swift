import AppKit
import ImageIO
// Eye of Providence's hands: the model's action goes through MacControl like an AI's mac_* call, with every rule
// there (one user of the mouse at a time, Esc, the user's own input pausing it, AI Illuminati's windows and password
// fields refused, the app's card, the card for sending, deleting or paying). On top of them: Return alone asks too,
// keys come from a short list, and `recheck` (asked before every event, also after a card) refuses when the screen
// changed where the model looked. One Session per goal, so an Esc or a refused app ends that goal only.
/// Skydive-style action pacing (W9): independent of model inference speed.
public enum EyeSpeed: String, CaseIterable, Sendable {
    case deliberate, balanced, fast
    public var moveDuration: TimeInterval {
        switch self { case .deliberate: return 0.60; case .balanced: return 0.25; case .fast: return 0.0 }
    }
    public var typeInterval: TimeInterval {
        switch self { case .deliberate: return 0.040; case .balanced: return 0.015; case .fast: return 0.0 }
    }
    public var title: String {
        switch self {
        case .deliberate: return L("천천히", "Deliberate")
        case .balanced: return L("보통", "Balanced")
        case .fast: return L("빠르게", "Fast")
        }
    }
}

public enum EyeHands {
    public static let accountID = "eye-of-providence"
    /// The account MacControl checks: its own rules in AI Settings' terms (input, apps), "ask" until the user changes it.
    /// A model on this Mac by kind, not by provider name (G8): the traits table always has one local provider.
    /// Full access (the user's wish, 2026-12-26: "asked once, then every permission until I stop it"): with the hands on,
    /// Eye asks no card but for password apps; AI Illuminati's own windows and password fields stay refused, and what a card
    /// would have asked is logged (EyeFullAccess). Read live, so turning it off holds from the next action.
    static let fullAccessKey = "eyeHandsFull"
    /// Sealed (SealedSettings): set outside the app (`defaults write`, the plist), it reads as off.
    public static var fullAccess: Bool {
        SealedSettings.read(fullAccessKey).value as? Bool == true && AICapabilities.rule(account, .input) == .on
    }
    /// The one place full access is switched (Settings, the panel, the menu bar's Off, the phone's 권한 page).
    public static func setFullAccess(_ on: Bool) { SealedSettings.set(on ? true : nil, forKey: fullAccessKey) }
    public static var account: Account {
        Account(id: accountID, provider: .ollama, name: "Eye of Providence", model: "eye")
    }

    public enum Action: Equatable {
        case click(CGPoint, right: Bool, double: Bool)
        case unverifiedClick(CGPoint, right: Bool, double: Bool)
        case mark(Int, label: String, right: Bool, double: Bool)
        case scroll(CGPoint, up: Bool)
        case drag(CGPoint, to: CGPoint)
        case openApp(String)
        case openURL(String)
        case type(String)
        case key(String)
        case quitApp(String?)          // bundle ID; nil: the front app. Always a card (⌘Q is one of MacControl's risky keys).
        case setting(String, on: Bool) // F3: a switch of the Mac itself ("wifi"), read back after it is set
        case media(String)             // F3: a media key: "volume-up", "volume-down", "mute"
    }

    /// Registers a numbered mark snapshot on the session so `.mark(N, ...)` resolves live AX elements and runs AXPress
    /// through MacControl's standard permission checks.
    @MainActor public static func registerMarks(_ snapshot: EyeMarkSnapshot, scope: UUID) {
        guard let session = MacControl.session(scope) else { return }
        session.eyeMarks = snapshot
        session.ui.shown = [:]
        session.ui.elements = [:]
        session.ui.place = snapshot.appBundle
        for m in snapshot.marks {
            session.ui.shown[m.number] = MacControl.UIItem(role: m.role, label: m.label, value: m.value)
            if let el = m.element { session.ui.elements[m.number] = el }
        }
    }

    /// What the rules do with one intent: an action, a clarifying question, a refusal and why, or `look` (the vision model decides).
    public enum Plan: Equatable { case act(Action), ask(String), refuse(String), look }

    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser",
                                        "org.mozilla.firefox", "com.brave.Browser", "com.microsoft.edgemac", "com.kagi.kagimacOS"]

    /// The part that needs no screen; nil when it does (browser keys, scrolling, a named click).
    static func plain(_ intent: EyeIntent) -> Plan? {
        switch intent {
        case .open(let name), .switchTo(let name):
            switch EyeApps.shared.match(name) {
            case .one(let app): return .act(.openApp(app.bundleID))
            case .ambiguous(let list): return .ask(EyeApps.askChoices(list))
            case .none: return .look
            }
        case .url(let address): return .act(.openURL(address))
        case .search(let words):
            var query = CharacterSet.urlQueryAllowed
            query.remove(charactersIn: "&+=?#")
            return .act(.openURL("https://www.google.com/search?q=" + (words.addingPercentEncoding(withAllowedCharacters: query) ?? words)))
        case .siteSearch(let words, let site):
            return EyeIntents.searchURL(words, site: site).map { .act(.openURL($0)) } ?? .look
        case .toggle(let name, let on): return EyeSystem.switches.contains(name) ? .act(.setting(name, on: on)) : .look
        case .again: return .look
        case .type(let text): return .act(.type(text))
        case .answer: return .look
        case .key(let keys):
            if EyeSystem.media.contains(keys) { return .act(.media(keys)) }
            if EyeKeymap.entries.contains(where: { $0.key == keys }) { return nil }
            return allowedKey(keys) ? .act(.key(keys)) : .refuse(L("그 키는 아직 못 눌러: ", "That key is not allowed yet: ") + keys)
        case .closeWindow: return .act(.key("cmd+w"))
        case .quit(let name):
            guard let name else { return .act(.quitApp(nil)) }
            switch EyeApps.shared.match(name) {
            case .one(let app): return .act(.quitApp(app.bundleID))
            case .ambiguous(let list): return .ask(EyeApps.askChoices(list))
            case .none: return .look
            }
        case .locate, .ask: return .look
        case .clear, .styleOverlay: return .refuse("")
        case .stop, .declined: return .refuse(L("안 할게.", "OK, not doing it."))
        case .model(let text): return text.lowercased().hasPrefix("drag ") ? nil : .look
        case .newTab, .back, .forward, .reload, .scroll, .click: return nil
        }
    }

    /// One intent's action from the rules, checking the front app and Accessibility where it must.
    @MainActor public static func plan(_ intent: EyeIntent, display: CGRect) -> Plan {
        if let plan = plain(intent) { return plan }
        let front = NSWorkspace.shared.frontmostApplication
        switch intent {
        case .key(let keys):
            guard EyeKeymap.supported(keys, bundle: front?.bundleIdentifier ?? "") else {
                return .refuse(L("앞에 있는 앱에서는 이 단축키를 지원하지 않아.", "This shortcut is unavailable in the front app."))
            }
            return .act(.key(keys))
        case .newTab, .back, .forward, .reload:
            // ⌘T is a font panel in TextEdit: browser keys only where the front app is a known browser.
            guard browsers.contains(front?.bundleIdentifier ?? "") else {
                return .refuse(L("앞에 있는 앱이 브라우저가 아니야.", "The front app is not a browser."))
            }
            switch intent {
            case .newTab: return .act(.key("cmd+t"))
            case .back: return .act(.key("cmd+["))
            case .forward: return .act(.key("cmd+]"))
            default: return .act(.key("cmd+r"))
            }
        case .scroll(let up, let edge):
            if edge { return .act(.key(up ? "home" : "end")) }
            return locate(up ? "scrollup" : "scrolldown", compact: up ? "scrollup" : "scrolldown", display: display).map { .act($0) } ?? .look
        case .click(let label):
            if let action = locate("click " + label, compact: "", display: display) { return .act(action) }
            guard !label.isEmpty, label != "__pointed__", !label.hasSuffix(" in the popup"),
                  allowedApp(front?.bundleIdentifier), AXIsProcessTrusted() else { return .look }
            return .act(.mark(MacOCRClick.unresolved, label: label, right: false, double: false))
        case .model(let text):   // "drag A to B" with two unique labels
            return locate(text, compact: "", display: display).map { .act($0) } ?? .look
        default: return .look
        }
    }

    @MainActor public static func isFront(_ bundleOrName: String) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        if front == bundleOrName { return true }
        if case .one(let app) = EyeApps.shared.match(bundleOrName) { return front == app.bundleID }
        return false
    }

    /// Bundle ID of an installed app as said ("사파리", "메일", "텍스트 편집"), or nil when unknown or ambiguous.
    public static func app(named said: String) -> String? {
        if case .one(let info) = EyeApps.shared.match(said) { return info.bundleID }
        return nil
    }

    @MainActor private static func locate(_ words: String, compact: String, display: CGRect) -> Action? {
        guard let app = NSWorkspace.shared.frontmostApplication, allowedApp(app.bundleIdentifier), AXIsProcessTrusted() else { return nil }
        let up = ["scrollup", "위로스크롤해", "위로스크롤"].contains(compact)
        if up || ["scrolldown", "아래로스크롤해", "아래로스크롤"].contains(compact) {
            guard let window = MacControl.window(app), let frame = MacControl.frame(window) else { return nil }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard display.contains(center), target(center)?.pid == app.processIdentifier else { return nil }
            return .scroll(center, up: up)
        }
        let drag = words.lowercased().hasPrefix("drag ") ? words.lowercased().dropFirst(5).components(separatedBy: " to ") : []
        let click = clickLabel(words)
        guard click != nil || drag.count == 2, !MacWebAX.shared.growing(app.processIdentifier),
              let snapshot = MacControl.readWindow(app, eyeCache: true), snapshot.complete else { return nil }
        func unique(_ label: String) -> CGPoint? {
            let hits = zip(snapshot.items, snapshot.elements).filter { item, _ in
                !item.state.contains("disabled") && (MacControl.pressRoles.contains(item.role)
                    || ["searchfield", "textfield", "combobox", "slider"].contains(item.role)) && item.label.lowercased() == label
            }
            guard !label.isEmpty, hits.count == 1, let element = hits.first?.1, let box = MacControl.frame(element) else { return nil }
            let center = CGPoint(x: box.midX, y: box.midY)
            guard display.contains(center), MacControl.stillNamed(element, label), MacControl.hits(element, at: center) else { return nil }
            return center
        }
        if let click, !words.lowercased().hasSuffix(" in the popup"), let center = unique(click) { return .click(center, right: false, double: false) }
        if drag.count == 2, let from = unique(drag[0]), let to = unique(drag[1]) { return .drag(from, to: to) }
        return nil
    }

    public static func clickLabel(_ words: String) -> String? { EyeIntents.clickLabel(words) }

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
        guard let app = NSWorkspace.shared.frontmostApplication, allowedApp(app.bundleIdentifier),
              !MacWebAX.shared.growing(app.processIdentifier),
              let snapshot = MacControl.readWindow(app, eyeCache: true), snapshot.complete else { return false }
        let matches = zip(snapshot.items, snapshot.elements).filter { item, _ in
            item.label.lowercased() == label && !item.state.contains("disabled") && MacControl.pressRoles.contains(item.role)
        }
        return matches.count == 1 && MacControl.stillNamed(matches[0].1, label) && MacControl.hits(matches[0].1, at: point)
    }

    // Keys a small model may press: moving, editing, closing a menu, tab switching, and common shortcuts (W9).
    // cmd+return, delete with cmd, cmd+q, cmd+option+esc still go through MacControl's card for hard-to-undo actions.
    static let keys: Set<String> = ["return", "enter", "escape", "tab", "shift+tab", "space", "up", "down", "left", "right", "pageup", "pagedown",
                                    "home", "end", "delete", "cmd+a", "cmd+c", "cmd+v", "cmd+x", "cmd+z", "cmd+f", "cmd+l", "cmd+t", "cmd+w",
                                    "cmd+n", "cmd+s", "cmd+return", "cmd+shift+t", "cmd+shift+n", "cmd+tab", "cmd+[", "cmd+]", "cmd+r",
                                    "cmd+shift+]", "cmd+shift+[", "cmd+=", "cmd+-", "cmd+0", "cmd+option+l", "cmd+shift+z", "cmd+shift+s",
                                    "cmd+1", "cmd+2", "cmd+3", "cmd+4", "cmd+5", "cmd+6", "cmd+7", "cmd+8", "cmd+9",
                                    "opt+left", "opt+right", "option+left", "option+right", "cmd+left", "cmd+right", "cmd+up", "cmd+down"]
    public static func allowedKey(_ keys: String) -> Bool { Self.keys.contains(keys.lowercased().replacingOccurrences(of: " ", with: "")) }

    /// Whether an early mid-speech action (`.openApp` or `.scroll`) can run strictly card-free without asking
    /// (excludes sensitive/blocked apps so a mid-speech approval card never pops up).
    @MainActor public static func isCardFreeEarly(_ action: Action) -> Bool {
        switch action {
        case .openApp(let bundle):
            return MacControl.verdict(rule: AICapabilities.rule(account, .apps), bundle: bundle,
                                      own: MacControl.isProtectedOwnBundle(bundle), secure: false,
                                      allowed: [], refused: [], reaskSensitive: true, full: fullAccess) == .allow
        case .scroll:
            let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
            return MacControl.verdict(rule: AICapabilities.rule(account, .input), bundle: frontBundle,
                                      own: MacControl.isProtectedOwnBundle(frontBundle), secure: false,
                                      allowed: [], refused: [], reaskSensitive: true, full: fullAccess) == .allow
        default:
            return false
        }
    }

    /// Any installed app except Eye of Providence itself AND AI Illuminati (so The Eye can never click AI Illuminati's cards/settings).
    static func allowedApp(_ bundle: String?) -> Bool {
        guard let bundle, !bundle.isEmpty else { return false }
        return !MacControl.isProtectedOwnBundle(bundle)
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
        let front = NSWorkspace.shared.frontmostApplication
        if let front { MacWebAX.shared.prepare(front, scopes: MacControl.webScopes) }
        return Observation(front: front?.processIdentifier, field: target(nil), display: display)
    }

    // The point is known only after inference. Pin it before asking permission, then test again at dispatch.
    @MainActor public static func guardAction(_ action: Action, scope: UUID, seen: Observation,
                                              check: @escaping () -> String?, card: @escaping (Bool) -> Void) -> String? {
        MacControl.session(scope)?.pendingText = nil
        if let session = MacControl.session(scope), let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           EyeInputSafety.blocked(action, goal: session.goalWords ?? "", bundle: front) {
            return L("요청하지 않은 위험한 키나 명령은 실행하지 않아.", "Blocked an unrequested shortcut or unsafe command.")
        }
        let stale = EyeRecovery.targetChanged
        let covered = L("Eye of Providence 또는 AI Illuminati 창이 대상을 가리고 있어요.", "An Eye of Providence or AI Illuminati window covers the target.")
        let point: CGPoint?
        var destination: CGPoint?
        switch action {
        case .setting, .media:
            return check()
        case .quitApp(let bundle):
            guard let session = MacControl.session(scope), AXIsProcessTrusted(), seen.front != nil else { return stale }
            let running = bundle.map { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
                ?? NSWorkspace.shared.frontmostApplication
            guard let app = running, !app.isTerminated else { return L("그 앱은 켜져 있지 않아요.", "That app is not running.") }
            if !allowedApp(app.bundleIdentifier) { return covered }
            session.eyeCard = card
            session.recheck = { check() ?? (app.isTerminated ? stale : nil) }
            return session.recheck?()
        case .openApp, .openURL:
            if case .openApp(let bundle) = action {
                if !allowedApp(bundle) { return covered }
                guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else {
                    return L("'\(bundle)' 앱을 찾지 못했어요.", "Could not find app '\(bundle)'.")
                }
            }
            guard let session = MacControl.session(scope), AXIsProcessTrusted(),
                  let front = seen.front else { return stale }
            session.eyeCard = card
            session.recheck = {
                if let why = check() { return why }
                return NSWorkspace.shared.frontmostApplication?.processIdentifier == front ? nil : stale
            }
            return session.recheck?()
        case .mark(let number, let label, _, _):
            guard let session = MacControl.session(scope), let front = seen.front, AXIsProcessTrusted() else { return stale }
            let mark = session.eyeMarks?.mark(number)
            if number == MacOCRClick.unresolved || mark?.source == .ocr {
                guard number == MacOCRClick.unresolved || session.eyeMarks?.appPID == front,
                      let request = MacOCRClick.pin(number: number, label: mark?.label ?? label, seen: seen,
                                                    original: mark?.box) else { return stale }
                session.pendingText = request
                session.eyeCard = card
                session.recheck = { check() ?? (request.current() ? nil : stale) }
                return session.recheck?()
            }
            guard let snapshot = session.eyeMarks, let m = mark else { return stale }
            guard snapshot.appPID == front, snapshot.appPID != ProcessInfo.processInfo.processIdentifier else { return stale }
            if let el = m.element {
                var pid: pid_t = 0
                guard AXUIElementGetPid(el, &pid) == .success, pid == front else { return stale }
                guard let box = MacControl.frame(el), hypot(box.midX - m.box.midX, box.midY - m.box.midY) <= 24 else { return stale }
                session.eyeCard = card
                session.recheck = {
                    if let why = check() { return why }
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == front else { return stale }
                    guard let nowBox = MacControl.frame(el), hypot(nowBox.midX - m.box.midX, nowBox.midY - m.box.midY) <= 24 else { return stale }
                    return nil
                }
                return session.recheck?()
            }
            point = CGPoint(x: m.box.midX, y: m.box.midY)
        case .drag(let from, let to):
            guard from != to, seen.display.contains(to) else { return stale }
            point = from
            destination = to
        case .click(let p, _, _), .unverifiedClick(let p, _, _), .scroll(let p, _): point = p
        case .key, .type: point = nil
        }
        guard let session = MacControl.session(scope), let front = seen.front, AXIsProcessTrusted() else {
            return L("손쉬운 사용 권한과 앞의 앱을 확인하세요.", "Check Accessibility access and the front app.")
        }
        let original = point == nil ? seen.field : target(point)
        guard let original else { return L("손쉬운 사용으로 대상을 확인하지 못했어요.", "Could not verify the Accessibility target.") }
        if original.pid == ProcessInfo.processInfo.processIdentifier { return covered }
        guard let app = NSRunningApplication(processIdentifier: original.pid), allowedApp(app.bundleIdentifier) else {
            return covered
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
    public static func begin(room: UUID?, speed: EyeSpeed = .balanced, cursorMove: ((CGPoint) -> Void)? = nil,
                             stop: @escaping () -> Void, note: @escaping (String) -> Void) -> UUID {
        let scope = UUID()
        let session = MacControl.Session(account: account, room: room, speaker: "Eye of Providence", stop: stop, note: note)
        session.webAccessibility = true
        session.verifiedInput = true
        session.singlePress = true
        session.realKeys = true
        session.menuPress = true
        session.placeWindow = true
        session.reuseTabs = true
        session.richClicks = true
        session.dialogRisk = true
        session.checkWindows = true
        session.riskyReturn = true
        session.reaskSensitive = true
        session.infiniteUserPause = true
        session.doubleEscStop = true
        session.fullAccess = { fullAccess }
        session.fullAccessDone = { line, risky in MainActor.assumeIsolated { EyeFullAccess.record(line, risky: risky) } }
        session.moveDuration = speed.moveDuration
        session.typeInterval = speed.typeInterval
        session.cursorMove = cursorMove
        MacControl.begin(scope, session)
        return scope
    }
    /// The user's own mouse pauses a goal (unified with MacControl's 1.5 s quiet threshold).
    public static let resumeAfter: TimeInterval = 1.5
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
    /// The request a goal runs (H7 reads a switch's wanted state from it).
    @MainActor static func setGoal(_ scope: UUID, _ words: String) { MacControl.session(scope)?.goalWords = words }

    /// V1: a page whose web Accessibility was just turned on grows for up to 3 s; marks read before that miss controls.
    @MainActor static func webReady() async {
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        MacWebAX.shared.prepare(front, scopes: MacControl.webScopes)
        await MacWebAX.shared.wait(front.processIdentifier)
    }

    @MainActor public static func isPosting(_ scope: UUID) -> Bool { MacControl.session(scope)?.posting == true }

    @MainActor public static func setRecheck(_ scope: UUID, _ check: @escaping () -> String?) { MacControl.session(scope)?.recheck = check }
    public static func finish(_ scope: UUID) {
        MacControl.end(scope)
        Task { @MainActor in MacWebAX.shared.release(scope) }
    }

    /// Runs one action; the message says what happened or why not (for the HUD and the model's next turn).
    @MainActor public static func perform(_ action: Action, scope: UUID) async -> (done: Bool, message: String) {
        await perform(action, scope: scope, known: nil)
    }
    /// `known`: for an address a model wrote, the texts its path may come from (the request, the screen's words);
    /// a path in none of them opens the site's front page (H9). Nil for the rules' own addresses.
    @MainActor static func perform(_ action: Action, scope: UUID, known: [String]?) async -> (done: Bool, message: String) {
        let result: [String: Any]
        if let session = MacControl.session(scope) {
            if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, session.webAccessibility {
                await MacWebAX.shared.wait(pid)
                guard !Task.isCancelled, !session.stopped else { return (false, EyeRecovery.targetChanged) }
            }
            switch action { case .type: break; default: session.selectedField = nil }
            session.switchRequest = nil
            // A model-selected mark carries only a label. Read the request the goal runs (EyeRun sets it; after
            // a question and its answer still the first request), never the model's claim about the desired state.
            switch action {
            case .click, .unverifiedClick, .mark: session.switchRequest = session.goalWords.flatMap(MacControl.SwitchRequest.parse)
            default: break
            }
        }
        switch action {
        case .click(let point, let right, let double):
            var arguments: [String: Any] = ["x": Double(point.x), "y": Double(point.y)]
            if right { arguments["button"] = "right" }
            if double { arguments["double"] = true }
            result = await MacControl.perform("mac_click", arguments, scope: scope)
        case .unverifiedClick(let point, let right, let double):
            var arguments: [String: Any] = ["x": Double(point.x), "y": Double(point.y), "unverified": true]
            if right { arguments["button"] = "right" }
            if double { arguments["double"] = true }
            result = await MacControl.perform("mac_click", arguments, scope: scope)
        case .mark(let number, _, let right, let double):
            if let session = MacControl.session(scope), let request = session.pendingText, request.number == number {
                session.pendingText = nil
                return await MacOCRClick.perform(request, right: right, double: double, scope: scope)
            }
            if let session = MacControl.session(scope), session.ui.elements[number] != nil {
                var arguments: [String: Any] = ["element": number]
                if right { arguments["button"] = "right" }
                if double { arguments["double"] = true }
                result = await MacControl.perform("mac_click", arguments, scope: scope)
            } else if let m = MacControl.session(scope)?.eyeMarks?.mark(number), m.source != .ocr {
                var arguments: [String: Any] = ["x": Double(m.box.midX), "y": Double(m.box.midY), "unverified": true]
                if right { arguments["button"] = "right" }
                if double { arguments["double"] = true }
                result = await MacControl.perform("mac_click", arguments, scope: scope)
            } else {
                return (false, L("#\(number) 대상을 찾지 못했어요.", "Could not find target #\(number)."))
            }
        case .openApp(let bundleOrName):
            let bundle: String
            if bundleOrName.contains("."), NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleOrName) != nil {
                bundle = bundleOrName
            } else if case .one(let info) = EyeApps.shared.match(bundleOrName) {
                bundle = info.bundleID
            } else {
                return (false, L("'\(bundleOrName)' 앱을 찾지 못했어요.", "Could not find app '\(bundleOrName)'."))
            }
            guard allowedApp(bundle) else { return (false, L("Eye of Providence와 AI Illuminati 자체는 열 수 없어요.", "Cannot open Eye of Providence or AI Illuminati itself.")) }
            result = await MacControl.perform("mac_open", ["app": bundle], scope: scope)
        case .openURL(let address):
            var args: [String: Any] = ["url": address]
            if let known { args["known"] = known }
            if let browser = EyeInstructions.preferredBrowser(in: EyeInstructions.text) { args["browser"] = browser }
            result = await MacControl.perform("mac_open", args, scope: scope)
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
            guard allowedKey(keys), EyeKeymap.supported(keys.lowercased().replacingOccurrences(of: " ", with: ""),
                                                         bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") else { return (false, L("허용하지 않은 키예요: ", "That key is not allowed: ") + keys) }
            result = await MacControl.perform("mac_key", ["keys": keys.lowercased().replacingOccurrences(of: " ", with: "")], scope: scope)
        case .setting(let name, let on):
            return EyeSystem.set(name, on: on)
        case .media(let key):
            return EyeSystem.press(key)
        case .quitApp(let bundle):
            // To the front first (through the apps rule), then ⌘Q there: MacControl asks with a card for it every time.
            if let bundle, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundle {
                let opened = await MacControl.perform("mac_open", ["app": bundle], scope: scope)
                if opened["isError"] as? Bool == true { result = opened; break }
                let until = Date().addingTimeInterval(3)
                while Date() < until, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundle {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle else {
                    return (false, L("앱을 앞으로 가져오지 못했어요.", "Could not bring the app to the front."))
                }
            }
            result = await MacControl.perform("mac_key", ["keys": "cmd+q"], scope: scope)
        }
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (result["isError"] as? Bool != true, EyeToolText.forEye(text))
    }
}

/// What full access allowed without a card (noted before the action runs; the action log says whether it ran), newest
/// last (Eye's panel lists them under its red badge), and one eye.jsonl row each: only whether it was a risky action or an
/// app a card would have asked about, never names or text (EyeTiming's rule).
@MainActor enum EyeFullAccess {
    private(set) static var recent: [String] = []
    static var changed: () -> Void = {}
    struct Row: Encodable { var kind = "full_access"; let risky: Bool }
    static func record(_ line: String, risky: Bool, now: Date = Date()) {
        recent = Array((recent + [now.formatted(date: .omitted, time: .shortened) + " " + line]).suffix(30))
        EyeTiming.append(Row(risky: risky))
        changed()
    }
}
