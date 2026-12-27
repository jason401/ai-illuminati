import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
public enum MacControl {
    @MainActor private static var capturing = false

    static let screenNames: Set<String> = ["mac_screenshot", "mac_windows", "mac_ui", "mac_wait"]
    static let inputNames: Set<String> = ["mac_click", "mac_drag", "mac_scroll", "mac_type", "mac_key", "mac_run"]
    static let handNames: Set<String> = inputNames.union(["mac_open"])
    /// Eye's own verbs: run by perform for a session that turned their flag on, never offered in tools().
    static let eyeVerbs: Set<String> = ["mac_menu", "mac_place_window", "mac_hover"]
    static func verbOn(_ name: String, _ session: Session) -> Bool {
        switch name {
        case "mac_menu": return session.menuPress
        case "mac_place_window": return session.placeWindow
        case "mac_hover": return session.richClicks
        default: return !eyeVerbs.contains(name)
        }
    }
    /// Names the bridge waits longer for: hands (a card, the user's input), mac_wait (up to 30 s) and mac_run.
    public static let slowNames: Set<String> = handNames.union(["mac_wait"])
    /// How long the app waits for one call before it gives up and cancels it.
    public static func callWait(_ name: String) -> TimeInterval {
        name == "mac_run" ? runBudget + 20 : handNames.contains(name) || eyeVerbs.contains(name) ? approvalWait + 50 : name == "mac_wait" ? 45 : 12
    }

    /// Any Mac tool for this account: viewing (on), or hands (ask or on). Of the models on this Mac only Illuminati (by its
    /// switches, off until turned on); an entry of the old kind has none.
    public static func enabled(_ account: Account?) -> Bool {
        guard let account, account.isCloud || account.id == "illuminati-ai" || account.id == EyeHands.accountID else { return false }
        return AICapabilities.rule(account, .screen) == .on || AICapabilities.rule(account, .input) != .off
            || AICapabilities.rule(account, .apps) != .off
    }

    static func allowed(_ name: String, _ account: Account?) -> Bool {
        guard enabled(account), let account else { return false }
        if screenNames.contains(name) { return AICapabilities.rule(account, .screen) == .on }
        if inputNames.contains(name) || eyeVerbs.contains(name) { return AICapabilities.rule(account, .input) != .off }
        return name == "mac_open" && AICapabilities.rule(account, .apps) != .off
    }

    public static func tools(_ account: Account?) -> [[String: Any]] {
        let point: [String: Any] = ["type": "number", "minimum": 0]
        let all: [[String: Any]] = [
            ["name": "mac_ui",
             "description": "Read the front app's window as text: its buttons, fields, checkboxes, links and texts as numbered elements (#N), no image. Much faster and cheaper than mac_screenshot: start with this. After the first call in an answer only changes come back (+ new, - gone, ~ changed); numbers stay the same within the answer. Use them with mac_click or mac_type element, or many steps at once with mac_run. AI Illuminati itself is skipped (the app behind it is read). Use mac_screenshot only when the list lacks what you need (pictures, canvases, apps that list almost nothing).",
             "inputSchema": ["type": "object", "properties": ["app": ["type": "string", "description": "A running app's name or bundle ID instead of the front one"],
                                                             "full": ["type": "boolean", "description": "The whole list instead of the changes"]], "additionalProperties": false]],
            ["name": "mac_wait",
             "description": "Wait, without looking again yourself, until an element whose name or value contains text appears in the front app (or is gone with gone: true), at most timeout seconds (default 10, up to 30). Returns the changes like mac_ui. Use it after an action that loads, instead of taking screenshots.",
             "inputSchema": ["type": "object", "properties": ["text": ["type": "string"], "gone": ["type": "boolean"], "app": ["type": "string"],
                                                             "timeout": ["type": "number", "minimum": 0.5, "maximum": 30]],
                             "required": ["text"], "additionalProperties": false]],
            ["name": "mac_screenshot",
             "description": "View the primary display or one window from mac_windows. The image and its screen-coordinate scale are returned. AI Illuminati windows are excluded. Coordinates for mac_click, mac_drag and mac_scroll are pixels of the newest screenshot of this answer. ocr: true returns only the text on it with each line's box in those pixels (no image; much cheaper), for apps mac_ui reads poorly.",
             "inputSchema": ["type": "object", "properties": ["window_id": ["type": "integer", "minimum": 1], "ocr": ["type": "boolean"]], "additionalProperties": false]],
            ["name": "mac_windows",
             "description": "List running apps, the frontmost app, and shareable windows with IDs for mac_screenshot. Hidden untitled windows are left out unless all is true.",
             "inputSchema": ["type": "object", "properties": ["all": ["type": "boolean"]], "additionalProperties": false]],
            ["name": "mac_click",
             "description": "Click element #N of the newest mac_ui list (preferred), or at x, y: pixels of the newest mac_screenshot of this answer (screen points when there is none). Give element or x and y. AI Illuminati's own windows and password fields are refused; the user may be asked first, and always before sending, deleting, paying or submitting.",
             "inputSchema": ["type": "object", "properties": ["element": ["type": "integer", "minimum": 1], "x": point, "y": point,
                                                             "button": ["type": "string", "enum": ["left", "right"]], "double": ["type": "boolean"]],
                             "additionalProperties": false]],
            ["name": "mac_drag",
             "description": "Drag with the left button from x, y to to_x, to_y (pixels of the newest mac_screenshot).",
             "inputSchema": ["type": "object", "properties": ["x": point, "y": point, "to_x": point, "to_y": point],
                             "required": ["x", "y", "to_x", "to_y"], "additionalProperties": false]],
            ["name": "mac_scroll",
             "description": "Scroll at x, y (pixels of the newest mac_screenshot) by amount lines (default 3).",
             "inputSchema": ["type": "object", "properties": ["x": point, "y": point, "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                                                             "amount": ["type": "integer", "minimum": 1, "maximum": 50]],
                             "required": ["x", "y", "direction"], "additionalProperties": false]],
            ["name": "mac_type",
             "description": "Type text into field #N of the newest mac_ui list (element; clear: true replaces what is in it first), or else into the frontmost app's focused field. At most 1000 characters; newline presses Return. Password fields are refused.",
             "inputSchema": ["type": "object", "properties": ["text": ["type": "string", "maxLength": 1000], "element": ["type": "integer", "minimum": 1],
                                                             "clear": ["type": "boolean"]], "required": ["text"], "additionalProperties": false]],
            ["name": "mac_key",
             "description": "Press one key or shortcut in the frontmost app, e.g. \"return\", \"escape\", \"cmd+s\", \"cmd+shift+t\", \"down\".",
             "inputSchema": ["type": "object", "properties": ["keys": ["type": "string"]], "required": ["keys"], "additionalProperties": false]],
            ["name": "mac_open",
             "description": "Open an app by name or bundle ID (app), or an http(s) address in its default browser (url). Give one of them.",
             "inputSchema": ["type": "object", "properties": ["app": ["type": "string"], "url": ["type": "string"]], "additionalProperties": false]],
            ["name": "mac_run",
             "description": "Run up to 20 Mac steps in one call, in order, stopping at the first that fails: each step is {\"tool\": \"mac_click\" | \"mac_type\" | \"mac_key\" | \"mac_open\" | \"mac_scroll\" | \"mac_drag\" | \"mac_wait\", ...that tool's arguments}. E.g. [{\"tool\": \"mac_click\", \"element\": 4}, {\"tool\": \"mac_type\", \"element\": 7, \"text\": \"hello\"}, {\"tool\": \"mac_wait\", \"text\": \"Sent\"}]. Each step is checked and asked about like the tool alone. Returns each step's result and, when screen viewing is on, what changed on the screen (like mac_ui). Plan the steps from one mac_ui list instead of looking after every action.",
             "inputSchema": ["type": "object", "properties": ["steps": ["type": "array", "minItems": 1, "maxItems": 20,
                                                                         "items": ["type": "object", "properties": ["tool": ["type": "string", "enum": Array(runTools).sorted()]],
                                                                                   "required": ["tool"]]]],
                             "required": ["steps"], "additionalProperties": false]]]
        return all.filter { allowed($0["name"] as? String ?? "", account) }
    }

    @MainActor public static func perform(_ name: String, _ arguments: [String: Any], scope: UUID? = nil) async -> [String: Any] {
        if name == "mac_run" { return await run(arguments, scope: scope) }
        if handNames.contains(name) || eyeVerbs.contains(name) { return await hand(name, arguments, session: scope.flatMap(session)) }
        // Viewing is "on" only: a name left out of the list is refused when called anyway.
        if let account = scope.flatMap(session)?.account, !allowed(name, account) {
            return failure(L("이 AI는 이 기능이 꺼져 있어요(AI별 설정).", "This AI has this feature off (AI Settings)."))
        }
        // Accessibility only, no screen recording: the window's elements as text.
        if name == "mac_ui" || name == "mac_wait" { return await look(name, arguments, memory: scope.flatMap(session)?.ui ?? UIMemory()) }
        guard CGPreflightScreenCaptureAccess() else { return permissionFailure() }
        let wantsScreenshot = name == "mac_screenshot"
        if wantsScreenshot {
            guard !capturing else {
                return failure(L("스크린샷을 찍는 중이에요. 잠시 후 다시 시도해 주세요.",
                                 "A screenshot is in progress. Try again shortly."))
            }
            capturing = true
        }
        // The capture may outlive the socket timeout. Keep the slot until ScreenCaptureKit returns.
        defer { if wantsScreenshot { capturing = false } }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            try Task.checkCancellation()
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excluded = content.applications.filter { app in
                app.processID == ownPID || Self.isProtectedOwnBundle(app.bundleIdentifier)
            }
            let windows = content.windows.filter { window in
                guard window.windowLayer == 0, !window.frame.isEmpty, let owner = window.owningApplication else { return false }
                return owner.processID != ownPID && !Self.isProtectedOwnBundle(owner.bundleIdentifier)
            }
            switch name {
            case "mac_windows":
                return try windowList(windows, all: arguments["all"] as? Bool == true)
            case "mac_screenshot":
                guard #available(macOS 14.0, *) else {
                    return failure(L("스크린샷은 macOS 14 이상에서 쓸 수 있어요.", "Screenshots require macOS 14 or later."))
                }
                let filter: SCContentFilter
                let origin: CGPoint
                let windowCapture = arguments["window_id"] != nil
                if windowCapture {
                    guard let value = arguments["window_id"] as? NSNumber,
                          CFGetTypeID(value) != CFBooleanGetTypeID(),
                          let id = CGWindowID(exactly: value.doubleValue), id != 0 else {
                        return failure(L("창 ID는 양의 정수여야 해요.", "The window ID must be a positive integer."))
                    }
                    guard let window = windows.first(where: { $0.windowID == id }) else {
                        return failure(L("볼 수 있는 창이 아니에요. mac_windows로 창 목록을 다시 확인해 주세요.",
                                         "This window cannot be captured. Refresh the list with mac_windows."))
                    }
                    filter = SCContentFilter(desktopIndependentWindow: window)
                    origin = window.frame.origin
                } else {
                    guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                        return failure(L("기본 화면을 찾을 수 없어요.", "The primary display is unavailable."))
                    }
                    filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                    origin = display.frame.origin
                }
                let (result, mapping) = try await screenshot(filter, origin: origin, window: windowCapture, ocr: arguments["ocr"] as? Bool == true)
                scope.flatMap(session)?.mapping = mapping
                return result
            default:
                return failure(L("쓸 수 없는 화면 도구예요.", "This screen tool is unavailable."))
            }
        } catch {
            if !CGPreflightScreenCaptureAccess() || (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == -3801 {
                return permissionFailure()
            }
            return failure(L("화면 정보를 가져오지 못했어요.", "Could not get screen information."))
        }
    }

    @MainActor private static func windowList(_ windows: [SCWindow], all: Bool) throws -> [String: Any] {
        func app(_ running: NSRunningApplication) -> [String: Any] {
            ["pid": running.processIdentifier, "name": running.localizedName ?? "", "bundle_id": running.bundleIdentifier ?? ""]
        }
        let workspace = NSWorkspace.shared
        // Hidden untitled windows are app internals (about 290 of 316 on a real Mac, ~27k characters): list only what a person could pick, unless asked for all
        // (an untitled window on another Space).
        let listed: [[String: Any]] = windows.filter { all || $0.isOnScreen || !($0.title ?? "").isEmpty }.map { window in
            ["window_id": window.windowID, "title": window.title ?? "", "app": window.owningApplication?.applicationName ?? "",
             "pid": window.owningApplication?.processID ?? 0, "on_screen": window.isOnScreen]
        }
        let frontmost: Any = workspace.frontmostApplication.map { app($0) as Any } ?? NSNull()
        let data = try JSONSerialization.data(withJSONObject: ["apps": workspace.runningApplications.filter { $0.activationPolicy == .regular }.map(app),
                                                               "frontmost_app": frontmost, "windows": listed], options: [.sortedKeys])
        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
    }

    @available(macOS 14.0, *)
    private static func screenshot(_ filter: SCContentFilter, origin: CGPoint, window: Bool, ocr: Bool = false) async throws -> ([String: Any], Mapping) {
        let size = filter.contentRect.size
        guard size.width > 0, size.height > 0 else { throw CaptureError.unavailable }
        // OCR reads small text better from more pixels; no image goes to the model, so the size costs nothing there.
        let scale = min(CGFloat(filter.pointPixelScale), (ocr ? 3000 : 1360) / max(size.width, size.height))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((size.width * scale).rounded()))
        configuration.height = max(1, Int((size.height * scale).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = window
        configuration.ignoreGlobalClipSingleWindow = window
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let x0 = size.width / CGFloat(image.width), y0 = size.height / CGFloat(image.height)
        let scaled = Mapping(origin: origin, scale: CGSize(width: x0, height: y0), size: CGSize(width: image.width, height: image.height))
        if ocr {
            let lines = try await recognizeText(image)
            let text = (lines.isEmpty ? L("글자를 찾지 못했어요.", "No text found.") : ocrReport(lines, limit: 300))
                + "\n" + L("상자는 이 그림의 픽셀(왼쪽 위 기준)이에요. mac_click은 상자 가운데를 주세요.", "Boxes are pixels of this capture (top-left origin); click a box's center with mac_click.")
            return (["content": [["type": "text", "text": text]]], scaled)
        }
        let data = NSMutableData()
        guard let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CaptureError.unavailable }
        CGImageDestinationAddImage(png, image, nil)
        guard CGImageDestinationFinalize(png) else { throw CaptureError.unavailable }
        let x = size.width / CGFloat(image.width), y = size.height / CGFloat(image.height)
        let mapping = "Screen points = (\(origin.x), \(origin.y)) + (image_x × \(x), image_y × \(y)); origin at top left. Mouse tools take image pixels of this screenshot."
        return (["content": [["type": "image", "mimeType": "image/png", "data": data.base64EncodedString()],
                             ["type": "text", "text": mapping]]],
                Mapping(origin: origin, scale: CGSize(width: x, height: y), size: CGSize(width: image.width, height: image.height)))
    }

    private enum CaptureError: Error { case unavailable }

    private static func permissionFailure() -> [String: Any] {
        failure(L("화면 기록 권한이 꺼져 있어요: Eye of Providence 설정 › 권한에서 켜 주세요",
                  "Screen Recording access is off. Turn it on in Eye of Providence Settings › Permissions."))
    }

    static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }
}

// MARK: Hands: click, drag, scroll, type, keys and opening apps (docs/MODULES.md "MacControl").
// Clicks cannot be undone like file edits, so: one answer at a time (InputLock), Esc or the band's Stop ends the answer,
// the user's own mouse or keys pause the AI, AI Illuminati's windows and password fields are always refused, and an app
// is asked about once per answer (rule "ask", or always for settings, keychain, terminals and IDEs).
extension MacControl {
    /// One answer's use of the Mac, from the app's per-answer screen grant until the answer ends (`begin`/`end`).
    public final class Session: @unchecked Sendable {
        let account: Account
        let room: UUID?
        let speaker: String
        let stop: () -> Void
        let note: (String) -> Void
        // Main actor only.
        var pendingText: MacOCRClick.Request?
        var webAccessibility = false
        var switchRequest: SwitchRequest?
        var goalWords: String?              // Eye: the request its goal runs, for H7's switch state
        var verifiedInput = false
        var selectedField: AXUIElement?
        var singlePress = false
        var checkWindows = false
        // Eye v3 hands (docs/EYE_SKYFALL_PLAN.md), all off for the chat's mac_* tools.
        var realKeys = false                // H3: real keys / paste in web editors that ignore Unicode events
        var menuPress = false               // H6: mac_menu
        var placeWindow = false             // H8: mac_place_window
        var reuseTabs = false               // H9: mac_open url brings an open tab of the site forward; "known"
        var richClicks = false              // H10: mac_click modifiers/count, mac_hover
        var dialogRisk = false              // H14: irreversible dialogs, Return in chat/mail/terminal
        var mapping: Mapping?               // the newest mac_screenshot of this answer
        var allowedApps: Set<String> = []   // bundle IDs allowed on a card in this answer
        var refusedApps: Set<String> = []   // refused or unanswered: not asked again in this answer
        let ui = UIMemory()                 // mac_ui numbers and the newest list of this answer
        var eyeMarks: EyeMarkSnapshot?      // Eye of Providence's newest numbered marks (W4)
        /// Asked right before every event (and after every card): a reason not to act now, e.g. Eye of Providence's
        /// "the screen changed where the model looked". Main actor only.
        var eyeCard: ((Bool) -> Void)?
        var posting = false   // after the first character or mouse-down, until the gesture ends
        public var recheck: (() -> String?)?
        /// Return and Enter alone ask too unless focus is a confirmed search/address field (Eye of Providence).
        public var riskyReturn = false
        /// Re-ask sensitive apps (Terminal, Settings, Keychain, password managers) on every action even if allowed once.
        public var reaskSensitive = false
        /// Never fail after 30 s when the user keeps using mouse/keyboard: stay paused until quiet (Eye sessions).
        public var infiniteUserPause = false
        /// Require Esc twice within 1.0 s to stop instead of single Esc (Eye sessions only; other AIs stay single Esc).
        public var doubleEscStop = false
        /// Eye's full access (Settings › Eye › Hands, read live): no card at all but for password apps; what a card would
        /// have asked is noted as allowed (the action log and `fullAccessDone`) when it is allowed, before it runs; the
        /// action's own line follows only once it ran. The chat's mac_* tools never have it.
        var fullAccess: () -> Bool = { false }
        var fullAccessDone: (String, Bool) -> Void = { _, _ in }
        /// Action pacing for Eye cursor movement and typing (seconds; 0 = instant for non-Eye AIs).
        public var moveDuration: TimeInterval = 0
        public var typeInterval: TimeInterval = 0.008
        /// Optional callback to show Eye's cursor moving toward a point.
        public var cursorMove: ((CGPoint) -> Void)?
        // Read from any thread too: a card waiting off the main thread ends when the answer stops.
        private let flag = NSLock()
        private var ended = false
        var stopped: Bool {
            get { flag.withLock { ended } }
            set { flag.withLock { ended = newValue } }
        }
        /// `stop` ends the answer (Esc, the band's Stop); `note` adds a line to the answer's action log.
        public init(account: Account, room: UUID?, speaker: String, stop: @escaping () -> Void = {}, note: @escaping (String) -> Void = { _ in }) {
            self.account = account; self.room = room; self.speaker = speaker; self.stop = stop; self.note = note
        }
    }

    /// One approval card: the app shows it in the chat and the inbox and returns the user's answer (no answer in
    /// `approvalWait` = no). Called off the main thread; it may block.
    public struct Approval: Sendable {
        public let room: UUID?
        public let title: String
        public let detail: String
        /// true once the answer stopped (Esc, Stop, its end): the card goes at once instead of waiting out its time.
        public var ended: @Sendable () -> Bool = { false }
        /// A password app, or any card of Eye's (its own hands setting decides, never the chat's approval timer):
        /// the approval timer never allows it (AutoApproval's floor).
        public var neverAuto = false
    }
    public static var approve: (Approval) -> Bool = { _ in false }
    public static var approvalWait: TimeInterval = 60

    private static let sessionLock = NSLock()
    private static var sessions: [UUID: Session] = [:]
    public static func begin(_ scope: UUID, _ session: Session) { sessionLock.withLock { sessions[scope] = session } }
    /// The answer ended: its grant, the input lock and the band go.
    public static func end(_ scope: UUID) {
        guard let session = sessionLock.withLock({ sessions.removeValue(forKey: scope) }) else { return }
        Task { @MainActor in session.stopped = true; Hands.shared.release(session) }
    }
    static func session(_ scope: UUID) -> Session? { sessionLock.withLock { sessions[scope] } }

    static var webScopes: Set<UUID> {
        sessionLock.withLock { Set(sessions.compactMap { $0.value.webAccessibility ? $0.key : nil }) }
    }

    // MARK: Pure rules (tested)

    struct Mapping: Equatable {
        var origin: CGPoint   // screen point of the image's top left
        var scale: CGSize     // screen points per image pixel
        var size: CGSize      // image pixels
    }

    /// Image pixels of the newest screenshot → screen points (top-left origin, as CGEvent takes them). nil: outside it.
    /// Without a screenshot the numbers are screen points already.
    static func screenPoint(_ x: Double, _ y: Double, _ mapping: Mapping?) -> CGPoint? {
        guard x.isFinite, y.isFinite, x >= 0, y >= 0 else { return nil }
        guard let mapping else { return CGPoint(x: x, y: y) }
        guard x <= mapping.size.width, y <= mapping.size.height else { return nil }
        return CGPoint(x: mapping.origin.x + x * mapping.scale.width, y: mapping.origin.y + y * mapping.scale.height)
    }

    enum Verdict: Equatable { case allow, ask, block(String) }

    // Asked every answer even when the rule is On: settings, the keychain, password managers, terminals and IDEs.
    static let alwaysAsk: Set<String> = [
        "com.apple.systempreferences", "com.apple.Settings", "com.apple.keychainaccess", "com.apple.Passwords",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
        "com.lastpass.LastPass", "com.dashlane.Dashlane",
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm", "com.apple.dt.Xcode", "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed", "com.sublimetext.4",
        "com.panic.Nova", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.ActivityMonitor"]
    static func asksAlways(_ bundle: String) -> Bool {
        alwaysAsk.contains(bundle) || bundle.hasPrefix("com.jetbrains.") || bundle.hasPrefix("com.google.android.studio")
    }
    // System Settings, the keychain, and password managers: ALWAYS asked with a card even in Full Access (neverAuto).
    static let passwordApps: Set<String> = [
        "com.apple.systempreferences", "com.apple.Settings",
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.lastpass.LastPass", "com.dashlane.Dashlane"
    ]

    /// Bundles whose windows Eye of Providence can NEVER click or type into (itself AND AI Illuminati).
    static let protectedOwnBundles: Set<String> = [EyeStore.bundleID, EyeStore.illuminatiBundleID]
    static func isProtectedOwnBundle(_ bundle: String?) -> Bool {
        guard let bundle, !bundle.isEmpty else { return false }
        return protectedOwnBundles.contains(bundle) || bundle == Bundle.main.bundleIdentifier
    }

    /// What one action may do. own: the target is Eye of Providence or AI Illuminati; secure: typing would go into a password field.
    /// full: The Eye's full access, every other app without a card except System Settings and password apps (own windows and password fields stay refused).
    static func verdict(rule: CapabilityRule, bundle: String, own: Bool, secure: Bool, allowed: Set<String>, refused: Set<String>,
                        reaskSensitive: Bool = false, full: Bool = false) -> Verdict {
        if rule == .off { return .block(L("손 권한이 꺼져 있어요(Eye of Providence 설정).", "Hands are off in Eye of Providence Settings.")) }
        if own || isProtectedOwnBundle(bundle) {
            return .block(L("Eye of Providence와 AI Illuminati 창은 누르거나 입력할 수 없어요. 다른 앱을 쓰세요.",
                            "Eye of Providence and AI Illuminati windows cannot be clicked or typed into. Use another app."))
        }
        if secure { return .block(L("비밀번호 칸에는 입력할 수 없어요. 사용자에게 직접 입력해 달라고 하세요.",
                                    "Password fields cannot be typed into. Ask the user to type it themselves.")) }
        if refused.contains(bundle) {
            return .block(L("이 답에서 사용자가 이 앱 사용을 허락하지 않았어요. 다시 시도하지 말고 결과에 남기세요.",
                            "The user did not allow this app in this answer. Do not retry; say so in your result."))
        }
        if full && rule == .on { return passwordApps.contains(bundle) ? .ask : .allow }
        if reaskSensitive && asksAlways(bundle) { return .ask }
        if allowed.contains(bundle) { return .allow }
        return rule == .ask || asksAlways(bundle) ? .ask : .allow
    }

    /// One answer holds the mouse and keyboard at a time.
    final class InputLock {
        private(set) var holder: Session?
        /// nil: this session holds it now. Otherwise the session that holds it.
        func claim(_ session: Session) -> Session? {
            if let holder, holder !== session { return holder }
            holder = session
            return nil
        }
        func release(_ session: Session) { if holder === session { holder = nil } }
    }

    /// Korean subject particle for a name like "Claude (개인)": 이 after a final consonant, else 가.
    static func subject(_ name: String) -> String {
        guard let last = name.unicodeScalars.last(where: { CharacterSet.alphanumerics.contains($0) }) else { return name + "이(가)" }
        guard (0xAC00...0xD7A3).contains(last.value) else { return name + "이(가)" }
        return name + ((last.value - 0xAC00) % 28 == 0 ? "가" : "이")
    }

    // MARK: Tool calls

    @MainActor static func hand(_ name: String, _ arguments: [String: Any], session: Session?) async -> [String: Any] {
        guard let session, !session.stopped else { return failure(L("이 답의 맥 조작이 끝났어요.", "Mac control for this answer has ended.")) }
        guard verbOn(name, session) else { return failure(L("쓸 수 없는 맥 도구예요.", "This Mac tool is unavailable.")) }
        guard allowed(name, session.account) else { return failure(L("이 AI는 이 기능이 꺼져 있어요(AI별 설정).", "This AI has this feature off (AI Settings).")) }
        guard AXIsProcessTrusted() else {
            return failure(L("손쉬운 사용 권한이 꺼져 있어요: Eye of Providence 설정 › 권한에서 켜 주세요.",
                             "Accessibility access is off. Turn it on in Eye of Providence Settings › Permissions."))
        }
        let hands = Hands.shared
        if let other = hands.lock.claim(session) {
            return failure(L("다른 AI(\(other.speaker))가 화면을 쓰는 중이에요. 그 답이 끝난 뒤 다시 시도하세요.",
                             "Another AI (\(other.speaker)) is using the screen. Try again after its answer ends."))
        }
        hands.show(session)
        do {
            switch name {
            case "mac_open": return try await open(arguments, session)
            case "mac_menu": return try await MacMenus.press(arguments, session)
            case "mac_place_window": return try await MacWindow.place(arguments, session)
            default: return try await input(name, arguments, session)
            }
        } catch {
            return failure((error as? HandError)?.message ?? L("맥 조작을 하지 못했어요.", "Could not control the Mac."))
        }
    }

    struct HandError: Error { let message: String }

    struct Target { let app: NSRunningApplication?; let bundle: String; let name: String; let own: Bool }

    @MainActor static func target(_ app: NSRunningApplication?) -> Target {
        let own = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || isProtectedOwnBundle(app?.bundleIdentifier)
        let bundle = app?.bundleIdentifier ?? "com.apple.finder"
        return Target(app: app, bundle: bundle, name: app?.localizedName ?? L("데스크톱", "Desktop"), own: own)
    }

    // The app that gets a click at a screen point. Accessibility's hit test first: the window list alone is fooled by
    // see-through windows (the Dock keeps one over the whole main display, layer 20). Then normal windows front to back;
    // the desktop is Finder's.
    @MainActor static func app(at point: CGPoint) -> NSRunningApplication? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 1)
        var element: AXUIElement?, pid: pid_t = 0
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success, let element,
           AXUIElementGetPid(element, &pid) == .success, let app = NSRunningApplication(processIdentifier: pid) { return app }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard (window[kCGWindowAlpha as String] as? Double ?? 1) > 0, window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(point),
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            if let app = NSRunningApplication(processIdentifier: pid) { return app }
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }

    // H4 · Kamil K10. Public AX doesn't always expose a window number. In that case
    // require one unambiguous match by owner and frame, including same-app overlaps.
    struct WindowRef: Equatable {
        let pid: pid_t
        let id: CGWindowID
        let rect: CGRect

        func fits(_ bounds: CGRect) -> Bool {
            abs(rect.minX - bounds.minX) <= 1 && abs(rect.minY - bounds.minY) <= 1
                && abs(rect.maxX - bounds.maxX) <= 1 && abs(rect.maxY - bounds.maxY) <= 1
        }
    }

    static func matchingWindow(_ windows: [WindowRef], pid: pid_t, frame: CGRect, id: CGWindowID?) -> WindowRef? {
        let matches = windows.filter { $0.pid == pid && $0.fits(frame) && (id == nil || $0.id == id) }
        return matches.count == 1 ? matches[0] : nil
    }

    static func uncovered(_ point: CGPoint, windows: [WindowRef], pid: pid_t, frame: CGRect, id: CGWindowID?) -> Bool {
        guard let first = windows.first(where: { $0.rect.contains(point) }) else { return false }
        return first == matchingWindow(windows, pid: pid, frame: frame, id: id)
    }

    @MainActor static func visibleWindows() -> [WindowRef] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        let passthrough = Set(NSApp.windows.filter(\.ignoresMouseEvents).map(\.windowNumber))
        return list.compactMap { w in
            guard (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  !rect.isEmpty, !(pid == own && passthrough.contains(Int(id))) else { return nil }
            // The Dock keeps a transparent layer-20 surface over the entire display.
            if w[kCGWindowLayer as String] as? Int == 20, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock",
               NSScreen.screens.contains(where: { $0.frame.size == rect.size }) { return nil }
            return WindowRef(pid: pid, id: id, rect: rect)
        }
    }

    static func ax(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func related(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = ax(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func containingWindow(_ element: AXUIElement) -> AXUIElement? {
        if let window = related(element, kAXWindowAttribute) { return window }
        return ax(element, kAXRoleAttribute) as? String == "AXWindow" ? element : nil
    }

    @MainActor static func requireUncovered(_ point: CGPoint, in session: Session, expected: AXUIElement? = nil) throws {
        guard session.checkWindows else { return }
        guard let hit = EyeHands.target(point), hit.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let window = containingWindow(hit.element), let bounds = frame(window),
              expected.map({ element in containingWindow(element).map { CFEqual($0, window) } == true }) ?? true,
              uncovered(point, windows: visibleWindows(), pid: hit.pid, frame: bounds,
                        id: ax(window, "AXWindowNumber") as? CGWindowID) else {
            throw HandError(message: L("다른 창이 가리거나 대상 창을 확인할 수 없어요.", "The target window is covered or could not be verified."))
        }
    }

    // A password field has the focus: AX says so, or macOS turned on secure input.
    static func secureFocus() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return false }
        for attribute in [kAXSubroleAttribute, kAXRoleAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element as! AXUIElement, attribute as CFString, &value) == .success,
               value as? String == "AXSecureTextField" { return true }
        }
        return false
    }

    /// element: a #number from mac_ui, a positive whole number (a huge or broken one must not crash or round to another element).
    static func elementNumber(_ arguments: [String: Any]) throws -> Int? {
        guard arguments["element"] != nil else { return nil }
        guard let value = number(arguments, "element"), value.isFinite, value >= 1, value <= 1_000_000, let n = Int(exactly: value) else {
            throw HandError(message: L("element는 mac_ui의 #번호(양의 정수)예요.", "element is a #number from mac_ui (a positive whole number)."))
        }
        return n
    }

    // H10 · josh's click verbs. "modifiers": ["cmd", "shift"] or "cmd+shift"; "count": 1–3 (3 = triple click).
    static func clickFlags(_ value: Any?) -> CGEventFlags? {
        let parts: [String]
        switch value {
        case nil: return []
        case let text as String: parts = text.split(separator: "+").map(String.init)
        case let list as [String]: parts = list
        default: return nil
        }
        var flags: CGEventFlags = []
        for part in parts.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !part.isEmpty {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            default: return nil
            }
        }
        return flags
    }

    static func clickExtras(_ arguments: [String: Any]) throws -> (count: Int, flags: CGEventFlags) {
        guard let flags = clickFlags(arguments["modifiers"]) else {
            throw HandError(message: L("modifiers는 cmd, shift, option, ctrl 중에서 주세요.", "modifiers are cmd, shift, option or ctrl."))
        }
        guard arguments["count"] != nil else { return (arguments["double"] as? Bool == true ? 2 : 1, flags) }
        guard let value = number(arguments, "count"), let count = Int(exactly: value), (1...3).contains(count) else {
            throw HandError(message: L("count는 1, 2, 3 중 하나예요.", "count must be 1, 2 or 3."))
        }
        return (count, flags)
    }

    static func clickKind(right: Bool, count: Int, flags: CGEventFlags) -> String {
        let held = [(CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
            .filter { flags.contains($0.0) }.map(\.1).joined()
        let kind = right ? L("오른쪽 클릭", "Right-click") : count == 3 ? L("세 번 클릭", "Triple-click")
            : count == 2 ? L("두 번 클릭", "Double-click") : L("클릭", "Click")
        return held.isEmpty ? kind : held + "-" + kind
    }

    static func number(_ arguments: [String: Any], _ key: String) -> Double? {
        guard let value = arguments[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value.doubleValue
    }

    @MainActor private static func point(_ arguments: [String: Any], _ x: String, _ y: String, _ session: Session) throws -> CGPoint {
        guard let px = number(arguments, x), let py = number(arguments, y),
              px.isFinite, py.isFinite,
              let point = (session.account.id == EyeHands.accountID ? CGPoint(x: px, y: py) : screenPoint(px, py, session.mapping)) else {
            throw HandError(message: L("좌표가 최근 스크린샷 밖이에요. mac_screenshot을 다시 찍고 그 그림의 픽셀로 주세요.",
                                       "The point is outside the newest screenshot. Take mac_screenshot again and use its pixels."))
        }
        guard NSScreen.screens.contains(where: { screen in
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return id.map { CGDisplayBounds(CGDirectDisplayID($0.uint32Value)).insetBy(dx: -1, dy: -1).contains(point) } ?? false
        }) else { throw HandError(message: L("그 좌표는 화면 밖이에요.", "That point is off the screen.")) }
        return point
    }

    // Waits for a clear yes before acting: the user's own input to settle, then the rule and, when asked, the card.
    // risky: what this action does that is hard to undo (a Send or Delete button, cmd+return): asked every time, even in an
    // allowed app (card ④); when the app's own card is due too, one card asks both.
    @MainActor static func permit(_ session: Session, capability: AICapability, action: String, verb: (String) -> String,
                                  detail: String, typing: Bool, risky: String? = nil, resolve: @escaping () -> Target) async throws -> Target {
        try await Hands.shared.waitForQuiet(session)
        var target = resolve()
        var asked = false, confirmed = risky == nil
        while true {
            let rule = AICapabilities.rule(session.account, capability), full = session.fullAccess()
            let secure = typing && secureFocus()
            let decision = verdict(rule: rule, bundle: target.bundle, own: target.own, secure: secure,
                                   allowed: session.allowedApps, refused: session.refusedApps, reaskSensitive: session.reaskSensitive, full: full)
            if case .block(let why) = decision {
                session.note(L("막음 · ", "Refused · ") + action + " · " + target.name)
                throw HandError(message: why)
            }
            // Full access: no card. What one would have asked (a risky action, or an app asked about) is logged instead.
            if full, decision == .allow, !confirmed || verdict(rule: rule, bundle: target.bundle, own: target.own, secure: secure,
                                                               allowed: session.allowedApps, refused: session.refusedApps,
                                                               reaskSensitive: session.reaskSensitive) == .ask {
                let line = fullAccessLine(risky: confirmed ? nil : risky, action: action, app: target.name)
                session.note(line)
                session.fullAccessDone(line, !confirmed)
                return target
            }
            if full, decision == .allow { return target }
            if (decision == .allow || (asked && session.reaskSensitive && asksAlways(target.bundle))) && confirmed { return target }
            let appCard = decision == .ask
            guard !(appCard && asked) else { throw HandError(message: L("허락을 받지 못했어요.", "Not allowed.")) }
            if appCard { asked = true }
            let title = risky.map { riskyTitle(session.speaker, target.name, $0) } ?? verb(target.name)
            let before = target
            let yes = await card(session, title: title,
                                 detail: action + "\n" + L("앱: ", "App: ") + target.name + " (" + target.bundle + ")" + (detail.isEmpty ? "" : "\n" + detail),
                                 bundle: target.bundle)
            guard !session.stopped else { throw HandError(message: L("사용자가 멈췄어요.", "The user stopped it.")) }
            guard yes else {
                // A refused app is not asked about again in this answer; a refused risky action leaves the app allowed.
                if appCard { session.refusedApps.insert(before.bundle) }
                session.note(L("허락 못 받음 · ", "Not allowed · ") + action + " · " + before.name)
                throw HandError(message: L("허락을 못 받았어요(거절 또는 \(Int(approvalWait))초 무응답). 다시 시도하지 말고 결과에 \"허락을 못 받았다\"고 남기세요.",
                                           "Not allowed (refused or no answer in \(Int(approvalWait)) seconds). Do not retry; say in your result that permission was not given."))
            }
            if appCard { session.allowedApps.insert(before.bundle) }
            confirmed = true
            // Answering the card brought AI Illuminati forward: give the screen back to the app that was asked about.
            if let app = before.app, NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                app.activate()
                try await Task.sleep(nanoseconds: 400_000_000)
            }
            try await Hands.shared.waitForQuiet(session)
            target = resolve()
            if target.bundle != before.bundle { asked = false; confirmed = risky == nil }
        }
    }

    /// The action log's line for what full access allowed without a card: "전권 허용 · 보내기 버튼 · Mail".
    static func fullAccessLine(risky: String?, action: String, app: String) -> String {
        L("전권 허용 · ", "Allowed by full access · ") + (risky ?? action) + " · " + app
    }

    // One card; the user's answer (no answer in approvalWait = no). The card leaves as soon as the answer stops.
    @MainActor private static func card(_ session: Session, title: String, detail: String, bundle: String = "") async -> Bool {
        session.eyeCard?(true)
        defer { session.eyeCard?(false) }
        var card = Approval(room: session.room, title: title, detail: detail)
        card.ended = { [session] in session.stopped }
        card.neverAuto = passwordApps.contains(bundle) || session.account.id == EyeHands.accountID
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: approve(card)) }
        }
    }

    @MainActor private static func input(_ name: String, _ arguments: [String: Any], _ session: Session) async throws -> [String: Any] {
        let say = session.speaker
        switch name {
        case "mac_click":
            let right = arguments["button"] as? String == "right"
            // H10: modifiers and a triple click only for a session that asked for them; the chat's clicks stay as they were.
            let (count, flags) = session.richClicks ? try clickExtras(arguments) : (arguments["double"] as? Bool == true ? 2 : 1, [])
            let twice = count == 2
            let kind = clickKind(right: right, count: count, flags: flags)
            if let n = try elementNumber(arguments) {
                return try await clickElement(n, kind: kind, right: right, twice: twice, count: count, flags: flags, session)
            }
            guard number(arguments, "x") != nil, number(arguments, "y") != nil else {
                throw HandError(message: L("element(mac_ui의 #번호)나 x, y를 주세요.", "Give element (a #number from mac_ui) or x and y."))
            }
            let at = try point(arguments, "x", "y", session)
            let action = kind + " (\(Int(at.x)), \(Int(at.y)))"
            let unverified = arguments["unverified"] as? Bool == true
            let asked = (right ? nil : riskyAt(at))
                ?? (session.dialogRisk && !right ? riskyDialogAt(at) : nil)
                ?? (unverified ? L("확인 안 된 좌표 클릭", "Unverified coordinate click") : nil)
            let target = try await permit(session, capability: .input, action: action,
                                          verb: { L(subject(say) + " \($0)에서 클릭하려고 해요", "\(say) wants to click in \($0)") },
                                          detail: windowDetail(app(at: at)), typing: false, risky: asked, resolve: { self.target(app(at: at)) })
            // The screen may have changed while waiting: what is under the point now must not need a card it did not get.
            if !right, asked == nil, riskyAt(at) != nil {
                throw HandError(message: L("그 자리의 버튼이 바뀌었어요. 화면을 다시 보세요.", "What is at that point has changed. Look at the screen again."))
            }
            try await Hands.moveCursor(to: at, session)
            try Hands.shared.check(session)
            if session.singlePress && !unverified {
                if let note = try eyeClick(at, element: nil, right: right, twice: twice, count: count, flags: flags, session) { return done(note) }
            } else {
                try requireUncovered(at, in: session)
                if let request = session.switchRequest, let hit = EyeHands.target(at),
                   let note = try checkSwitch(hit.element, request: request) { return done(note) }
                Hands.click(at, right: right, count: count, flags: flags)
            }
            session.note(action + " · " + target.name)
            return done(action + " · " + target.name)
        case "mac_hover":
            if let n = try elementNumber(arguments) { return try await hoverElement(n, session) }
            let at = try point(arguments, "x", "y", session)
            let action = L("마우스 올리기", "Hover") + " (\(Int(at.x)), \(Int(at.y)))"
            let target = try await permit(session, capability: .input, action: action,
                                          verb: { L(subject(say) + " \($0)에서 마우스를 올리려고 해요", "\(say) wants to hover in \($0)") },
                                          detail: "", typing: false, resolve: { self.target(app(at: at)) })
            try await Hands.moveCursor(to: at, session)
            try Hands.shared.check(session)
            Hands.hover(at)
            session.note(action + " · " + target.name)
            return done(action + " · " + target.name)
        case "mac_drag":
            let from = try point(arguments, "x", "y", session), to = try point(arguments, "to_x", "to_y", session)
            let action = L("끌기", "Drag") + " (\(Int(from.x)), \(Int(from.y))) → (\(Int(to.x)), \(Int(to.y)))"
            // Both ends count: the app it starts in and the app it drops onto are each checked (and asked) on their own.
            let verb: (String) -> String = { L(subject(say) + " \($0)에서 끌어 옮기려고 해요", "\(say) wants to drag in \($0)") }
            // Eye also checks labels at both ends (and Finder drag to Trash), even for an already permitted app.
            let dropLabels = labels(at: to)
            let finderTrash = (app(at: from)?.bundleIdentifier == "com.apple.finder" || app(at: to)?.bundleIdentifier == "com.apple.finder")
                && dropLabels.contains { $0.lowercased().contains("trash") || $0.contains("휴지통") }
            let risk = session.account.id == EyeHands.accountID
                ? ((labels(at: from) + dropLabels).compactMap(risky).first ?? (finderTrash ? L("휴지통으로 끌기", "Drag to Trash") : nil))
                : nil
            let target = try await permit(session, capability: .input, action: action, verb: verb, detail: "", typing: false,
                                          risky: risk, resolve: { self.target(app(at: from)) })
            let drop = try await permit(session, capability: .input, action: action, verb: verb, detail: L("놓는 곳", "Drop target"), typing: false,
                                        resolve: { self.target(app(at: to)) })
            let apps = target.bundle == drop.bundle ? target.name : target.name + " → " + drop.name
            try Hands.shared.check(session)
            try requireUncovered(from, in: session)
            try requireUncovered(to, in: session)
            try await Hands.drag(from, to, session)
            session.note(action + " · " + apps)
            return done(action + " · " + apps)
        case "mac_scroll":
            let at = try point(arguments, "x", "y", session)
            let direction = arguments["direction"] as? String ?? ""
            guard ["up", "down", "left", "right"].contains(direction) else { throw HandError(message: L("방향은 up, down, left, right 중 하나예요.", "Direction must be up, down, left or right.")) }
            let amount = Int(max(1, min(50, (number(arguments, "amount") ?? 3).rounded())))   // clamped before Int: a huge number must not crash
            let action = L("스크롤", "Scroll") + " \(direction) \(amount) (\(Int(at.x)), \(Int(at.y)))"
            let target = try await permit(session, capability: .input, action: action,
                                          verb: { L(subject(say) + " \($0)에서 스크롤하려고 해요", "\(say) wants to scroll in \($0)") },
                                          detail: "", typing: false, resolve: { self.target(app(at: at)) })
            try Hands.shared.check(session)
            try requireUncovered(at, in: session)
            Hands.scroll(at, direction: direction, amount: amount)
            session.note(action + " · " + target.name)
            return done(action + " · " + target.name)
        case "mac_type":
            guard let text = arguments["text"] as? String, !text.isEmpty else { throw HandError(message: L("입력할 글자가 없어요.", "There is no text to type.")) }
            guard text.count <= 1000 else { throw HandError(message: L("한 번에 1000자까지 입력할 수 있어요.", "Up to 1000 characters at a time.")) }
            // Only the length: what is typed may be secret, so neither the card nor the log keeps it.
            let action = L("글자 입력 \(text.count)자", "Type \(text.count) characters")
            if let n = try elementNumber(arguments) {
                return try await typeInto(n, text: text, clear: arguments["clear"] as? Bool == true, action: action, session)
            }
            let target = try await permit(session, capability: .input, action: action,
                                          verb: { L(subject(say) + " \($0)에 글자를 입력하려고 해요", "\(say) wants to type in \($0)") },
                                          detail: "", typing: true, resolve: { self.target(NSWorkspace.shared.frontmostApplication) })
            if session.verifiedInput { try await MacInput.type(text, session) }
            else { try await Hands.type(text, session) }
            session.note(action + " · " + target.name)
            return done(action + " · " + target.name)
        case "mac_key":
            guard let keys = arguments["keys"] as? String, let combo = Hands.combo(keys) else {
                throw HandError(message: L("모르는 키예요. 예: return, escape, tab, cmd+s, cmd+shift+t, down", "Unknown key. Examples: return, escape, tab, cmd+s, cmd+shift+t, down"))
            }
            let action = L("키", "Key") + " " + keys.lowercased()
            let normalizedKey = keys.lowercased().trimmingCharacters(in: .whitespaces)
            let isReturn = ["return", "enter"].contains(normalizedKey)
            let returnNeedsCard = session.riskyReturn && isReturn && !isSafeReturnFocusNow()
            // H14: a key that answers a dialog saying it cannot be undone; Return where it sends (chat, mail, a terminal).
            let dialogKey = session.dialogRisk && (["return", "enter", "space"].contains(normalizedKey) && riskyDialogNow()
                || isReturn && returnSendsNow())
            let target = try await permit(session, capability: .input, action: action,
                                          verb: { L(subject(say) + " \($0)에서 키를 누르려고 해요", "\(say) wants to press keys in \($0)") },
                                          detail: windowDetail(NSWorkspace.shared.frontmostApplication), typing: true,
                                          risky: riskyKeys(keys) || returnNeedsCard || dialogKey ? normalizedKey : nil,
                                          resolve: { self.target(NSWorkspace.shared.frontmostApplication) })
            try Hands.shared.check(session)
            if session.verifiedInput {
                session.selectedField = normalizedKey == "cmd+a" ? EyeHands.target(nil)?.element : nil
            }
            Hands.press(combo.key, flags: combo.flags)
            session.note(action + " · " + target.name)
            return done(action + " · " + target.name)
        default:
            throw HandError(message: L("쓸 수 없는 맥 도구예요.", "This Mac tool is unavailable."))
        }
    }

    @MainActor private static func open(_ arguments: [String: Any], _ session: Session) async throws -> [String: Any] {
        let say = session.speaker
        let workspace = NSWorkspace.shared
        if var address = arguments["url"] as? String, !address.isEmpty {
            // Only web pages: a file or custom scheme could run anything.
            guard var url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
                throw HandError(message: L("http 또는 https 주소만 열 수 있어요.", "Only http or https addresses can be opened."))
            }
            // H9 · josh J9: a path in neither the request nor the screen's words is made up; the site's front page instead.
            var madeUp: String?
            if session.reuseTabs, let known = MacWindow.known(arguments["known"]), !MacWindow.isFrontPage(url),
               !MacWindow.given(url, known: known), let front = MacWindow.frontPage(url) {
                url = front
                address = front.absoluteString
                madeUp = L("아무도 주지 않은 경로라 사이트 첫 페이지를 열었어요. 그 사이트의 검색과 링크로 찾아가세요.",
                           "Opened the site's front page instead: nobody gave the rest of that address. Find the way from its own search and links.")
            }
            let preferred = (arguments["browser"] as? String).flatMap { EyeHands.browsers.contains($0) ? workspace.urlForApplication(withBundleIdentifier: $0) : nil }
            guard let handler = preferred ?? workspace.urlForApplication(toOpen: url) else { throw HandError(message: L("이 주소를 열 앱이 없어요.", "No app opens this address.")) }
            let bundle = Bundle(url: handler)?.bundleIdentifier ?? handler.lastPathComponent
            let name = FileManager.default.displayName(atPath: handler.path).replacingOccurrences(of: ".app", with: "")
            let action = L("주소 열기", "Open address") + " " + String(address.prefix(120))
            let target = try await permit(session, capability: .apps, action: action,
                                          verb: { L(subject(say) + " \($0)에서 주소를 열려고 해요", "\(say) wants to open an address in \($0)") },
                                          detail: address, typing: false, resolve: {
                Target(app: nil, bundle: bundle, name: name, own: bundle == Bundle.main.bundleIdentifier)
            })
            try Hands.shared.check(session)
            let extra = madeUp.map { " · " + $0 } ?? ""
            // H9: an open tab of the site comes forward through the browser's own AX tab strip (no AppleScript needed).
            if session.reuseTabs, EyeHands.browsers.contains(bundle),
               let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first(where: { $0.activationPolicy == .regular }),
               let note = try await MacWindow.bringForward(url, in: running, session) {
                session.note(action + " · " + target.name)
                return done(action + " · " + target.name + " · " + note + extra)
                    .merging(["url": address, "reused": true, "front_page": madeUp != nil]) { $1 }
            }
            if let preferred {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                do { _ = try await workspace.open([url], withApplicationAt: preferred, configuration: cfg) }
                catch { throw HandError(message: L("주소를 열지 못했어요.", "Could not open the address.")) }
            } else {
                guard workspace.open(url) else { throw HandError(message: L("주소를 열지 못했어요.", "Could not open the address.")) }
            }
            session.note(action + " · " + target.name)
            let result = done(action + " · " + target.name + extra)
            return session.reuseTabs ? result.merging(["url": address, "reused": false, "front_page": madeUp != nil]) { $1 } : result
        }
        guard let wanted = (arguments["app"] as? String)?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty else {
            throw HandError(message: L("app이나 url 중 하나를 주세요.", "Give app or url."))
        }
        guard let location = application(wanted),
              session.account.id != EyeHands.accountID || Bundle(url: location)?.bundleIdentifier == wanted else {
            throw HandError(message: L("'\(wanted)' 앱을 찾지 못했어요. mac_windows로 이름을 확인하세요.", "Could not find the app '\(wanted)'. Check its name with mac_windows."))
        }
        let bundle = Bundle(url: location)?.bundleIdentifier ?? location.lastPathComponent
        let name = FileManager.default.displayName(atPath: location.path).replacingOccurrences(of: ".app", with: "")
        let action = L("앱 열기", "Open app")
        let target = try await permit(session, capability: .apps, action: action,
                                      verb: { L(subject(say) + " \($0)을(를) 열려고 해요", "\(say) wants to open \($0)") },
                                      detail: location.path, typing: false, resolve: {
            Target(app: nil, bundle: bundle, name: name, own: bundle == Bundle.main.bundleIdentifier)
        })
        try Hands.shared.check(session)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do { _ = try await workspace.openApplication(at: location, configuration: configuration) }
        catch { throw HandError(message: L("앱을 열지 못했어요.", "Could not open the app.")) }
        session.note(action + " · " + target.name)
        return done(action + " · " + target.name + L(". 화면이 바뀌었으니 mac_screenshot을 다시 찍으세요.", ". The screen changed: take mac_screenshot again."))
    }

    // An app by bundle ID, running name or file name in the usual folders.
    @MainActor private static func application(_ wanted: String) -> URL? {
        let workspace = NSWorkspace.shared
        if wanted.contains("."), let url = workspace.urlForApplication(withBundleIdentifier: wanted) { return url }
        let lower = wanted.lowercased().replacingOccurrences(of: ".app", with: "")
        if let running = workspace.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == lower }),
           let url = running.bundleURL { return url }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", home + "/Applications"] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            if let hit = names.first(where: { $0.lowercased() == lower + ".app" }) { return URL(fileURLWithPath: folder).appendingPathComponent(hit) }
        }
        return nil
    }

    static func done(_ text: String) -> [String: Any] { ["content": [["type": "text", "text": text]]] }
}

// The live side of the hands: the lock, the band on top of the screen, Esc and the user's own input, and the events.
@MainActor final class Hands {
    static let shared = Hands()
    let lock = MacControl.InputLock()
    // Our own events carry this, so watching the user's input never sees them.
    nonisolated static let marker: Int64 = 0x4149_4C4C
    private var monitors: [Any] = []
    private var band: NSPanel?
    private var label: NSTextField?
    private var lastUserInput = Date.distantPast
    private var escGuard = EyeEscGuard()

    func show(_ session: MacControl.Session) {
        guard lock.holder === session else { return }
        escGuard.reset()
        if monitors.isEmpty { watch() }
        if band == nil { makeBand() }
        let escHint = session.doubleEscStop ? L("Esc 두 번으로 멈추기", "Press Esc twice to stop") : L("Esc로 멈추기", "Esc to stop")
        label?.stringValue = L(MacControl.subject(session.speaker) + " 화면을 쓰는 중 · " + escHint,
                               "\(session.speaker) is using the screen · " + escHint)
        place()
        band?.orderFrontRegardless()
    }

    func release(_ session: MacControl.Session) {
        guard lock.holder === session else { return }
        lock.release(session)
        escGuard.reset()
        band?.orderOut(nil)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    // Esc or Stop: the answer ends at once and no more actions run.
    func stopCurrent() {
        guard let session = lock.holder else { return }
        session.stopped = true
        session.note(L("사용자가 멈춤", "Stopped by the user"))
        release(session)
        session.stop()
    }

    func check(_ session: MacControl.Session) throws {
        if session.stopped || lock.holder !== session { throw MacControl.HandError(message: L("사용자가 멈췄어요.", "The user stopped it.")) }
        if let why = session.recheck?() { throw MacControl.HandError(message: why) }
    }

    // Pauses while the user moves the mouse or types, until 1.5 seconds pass without it (at most 30 s unless infiniteUserPause).
    func waitForQuiet(_ session: MacControl.Session) async throws {
        let started = Date()
        while Date().timeIntervalSince(lastUserInput) < 1.5 {
            try check(session)
            if !session.infiniteUserPause && Date().timeIntervalSince(started) > 30 {
                throw MacControl.HandError(message: L("사용자가 마우스·키보드를 계속 쓰고 있어 기다리다 멈췄어요. 잠시 뒤 다시 시도하세요.",
                                                      "The user kept using the mouse or keyboard. Try again a little later."))
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        try check(session)
    }

    private func watch() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
                                           .rightMouseDragged, .scrollWheel, .keyDown]
        let seen: (NSEvent) -> Void = { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Hands.marker else { return }
            self?.lastUserInput = Date()
            if event.type == .keyDown && event.keyCode == UInt16(kVK_Escape) {
                guard let self else { return }
                if self.lock.holder?.doubleEscStop == true {
                    if self.escGuard.press(at: Date()) { self.stopCurrent() }
                } else {
                    self.stopCurrent()
                }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: seen) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { seen($0); return $0 }) { monitors.append(local) }
    }

    private func makeBand() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 34), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.borderColor = NSColor.systemRed.cgColor
        background.layer?.borderWidth = 1.5
        let dot = NSTextField(labelWithString: "●")
        dot.textColor = .systemRed
        let text = NSTextField(labelWithString: "")
        text.font = .systemFont(ofSize: 12, weight: .semibold)
        text.lineBreakMode = .byTruncatingTail
        let stop = NSButton(title: L("멈추기", "Stop"), target: self, action: #selector(stopPressed))
        stop.bezelStyle = .rounded
        stop.controlSize = .small
        let row = NSStackView(views: [dot, text, stop])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: background.leadingAnchor), row.trailingAnchor.constraint(equalTo: background.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: background.topAnchor), row.bottomAnchor.constraint(equalTo: background.bottomAnchor)])
        panel.contentView = background
        band = panel; label = text
    }

    private func place() {
        guard let band, let screen = NSScreen.screens.first else { return }
        let frame = screen.visibleFrame
        band.setFrameOrigin(NSPoint(x: frame.midX - band.frame.width / 2, y: frame.maxY - band.frame.height - 6))
    }

    @objc private func stopPressed() { stopCurrent() }

    // MARK: Events (CGEvent, posted at the HID level with our marker)

    private static let source = CGEventSource(stateID: .hidSystemState)
    private static func post(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.post(tap: .cghidEventTap)
    }

    static func moveCursor(to target: CGPoint, _ session: MacControl.Session) async throws {
        let dur = session.moveDuration
        guard dur > 0.01 else {
            session.cursorMove?(target)
            return
        }
        let start = CGEvent(source: nil)?.location ?? target
        let steps = max(4, min(24, Int((dur / 0.025).rounded())))
        let stepNS = UInt64((dur / Double(steps)) * 1_000_000_000)
        for i in 1...steps {
            try shared.check(session)
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t)
            post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
            session.cursorMove?(p)
            try await Task.sleep(nanoseconds: stepNS)
        }
    }

    /// flags (H10): ⌘/⇧/⌥/⌃ held for the click, on every event of it, so nothing stays held afterwards.
    static func click(_ point: CGPoint, right: Bool, count: Int, flags: CGEventFlags = []) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        let button: CGMouseButton = right ? .right : .left
        for n in 1...count {
            for type in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                if !flags.isEmpty { event?.flags = flags }
                post(event)
            }
        }
    }

    /// H10: the pointer rests on the point (menus and tooltips that open on hover); nothing is pressed.
    static func hover(_ point: CGPoint) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
    }

    static func drag(_ from: CGPoint, _ to: CGPoint, _ session: MacControl.Session) async throws {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: from, mouseButton: .left))
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left))
        // Stopped halfway: back to where it started and let go there, so nothing is dropped on the way.
        session.posting = true
        var finished = false
        defer {
            session.posting = false
            let end = finished ? to : from
            if !finished { post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: from, mouseButton: .left)) }
            post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left))
        }
        for step in 1...12 {
            try await Task.sleep(nanoseconds: 25_000_000)
            try shared.check(session)
            let t = CGFloat(step) / 12
            let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left))
        }
        finished = true
    }

    static func scroll(_ point: CGPoint, direction: String, amount: Int) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        let vertical = direction == "up" ? amount : direction == "down" ? -amount : 0
        let horizontal = direction == "left" ? amount : direction == "right" ? -amount : 0
        let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(vertical), wheel2: Int32(horizontal), wheel3: 0)
        event?.location = point
        post(event)
    }

    static func unicode(_ text: String) {
        let units = Array(text.utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            post(event)
        }
    }

    // Character by character, checking Stop, the user's input and the target between them.
    static func type(_ text: String, _ session: MacControl.Session) async throws {
        let wanted = NSWorkspace.shared.frontmostApplication?.processIdentifier
        defer { session.posting = false }
        for character in text {
            try shared.check(session)
            if Date().timeIntervalSince(shared.lastUserInput) < 1.5 { try await shared.waitForQuiet(session) }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == wanted, !MacControl.secureFocus() else {
                throw MacControl.HandError(message: L("입력하던 앱이 바뀌었거나 비밀번호 칸이 되어 멈췄어요.", "Stopped: the app changed or a password field took the focus."))
            }
            switch character {
            case "\n", "\r\n": press(CGKeyCode(kVK_Return), flags: [])
            case "\t": press(CGKeyCode(kVK_Tab), flags: [])
            default:
                unicode(String(character))
            }
            session.posting = true
            let pause = session.typeInterval
            if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
        }
    }

    /// H3: one real key with the character it makes, so pages that read key codes and those that read text both get it.
    static func stroke(_ stroke: MacInput.Stroke) {
        switch stroke {
        case .returnKey: press(CGKeyCode(kVK_Return), flags: [])
        case .tab: press(CGKeyCode(kVK_Tab), flags: [])
        case .unicode(let text): unicode(text)
        case .key(let code, let flags, let text):
            let units = Array(text.utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                event?.flags = flags
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(event)
            }
        }
    }

    static func press(_ key: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            post(event)
        }
    }

    // "cmd+shift+t" → the key and its modifiers (US layout key codes).
    nonisolated static func combo(_ text: String) -> (key: CGKeyCode, flags: CGEventFlags)? {
        let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var flags: CGEventFlags = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            case "fn": flags.insert(.maskSecondaryFn)
            default: return nil
            }
        }
        guard let key = keyCodes[last] else { return nil }
        return (CGKeyCode(key), flags)
    }

    nonisolated static let keyCodes: [String: Int] = {
        var codes: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
            "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
            "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
            "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
            "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
            "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "backspace": kVK_Delete,
            "forwarddelete": kVK_ForwardDelete, "escape": kVK_Escape, "esc": kVK_Escape, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "up": kVK_UpArrow, "down": kVK_DownArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown]
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, code) in functions.enumerated() { codes["f\(i + 1)"] = code }
        return codes
    }()
}
