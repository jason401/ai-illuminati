import AppKit
import ApplicationServices
import AILocalization

// H8 · josh J9 (PilotMac.swift PilotWindowMove/PilotArranger): the front window moved by AX position and size, and the frame
// it really reached. H9 · josh J9 (PilotController.openSite, PilotTabs): an open tab of the site instead of a new one, and the
// site's front page for an address nobody gave. Both only for a session that turned their flag on.
enum MacWindow {
    enum Place: String, Equatable { case left, right, top, bottom, maximize, center, rect }

    static func place(named value: Any?) -> Place? {
        guard let text = (value as? String)?.lowercased().trimmingCharacters(in: .whitespaces) else { return nil }
        switch text.replacingOccurrences(of: " ", with: "_") {
        case "left", "left_half", "왼쪽": return .left
        case "right", "right_half", "오른쪽": return .right
        case "top", "top_half", "위": return .top
        case "bottom", "bottom_half", "아래": return .bottom
        case "maximize", "maximise", "max", "fill", "full", "최대화": return .maximize
        case "center", "centre", "가운데": return .center
        case "rect", "frame": return .rect
        default: return nil
        }
    }

    /// Where the window goes in `usable` (the display's part windows may fill), top-left points. Kept on that part by moving
    /// it before making it any smaller. nil: a rect without a size.
    static func frame(_ place: Place, window: CGRect, usable: CGRect, rect: CGRect? = nil) -> CGRect? {
        let half = CGSize(width: (usable.width / 2).rounded(.down), height: (usable.height / 2).rounded(.down))
        var frame: CGRect
        switch place {
        case .left: frame = CGRect(x: usable.minX, y: usable.minY, width: half.width, height: usable.height)
        case .right: frame = CGRect(x: usable.maxX - half.width, y: usable.minY, width: half.width, height: usable.height)
        case .top: frame = CGRect(x: usable.minX, y: usable.minY, width: usable.width, height: half.height)
        case .bottom: frame = CGRect(x: usable.minX, y: usable.maxY - half.height, width: usable.width, height: half.height)
        case .maximize: frame = usable
        case .center:
            frame = window
            frame.origin = CGPoint(x: (usable.midX - window.width / 2).rounded(), y: (usable.midY - window.height / 2).rounded())
        case .rect:
            guard let rect, rect.width >= 1, rect.height >= 1, rect.minX.isFinite, rect.minY.isFinite else { return nil }
            frame = rect
        }
        frame.size = CGSize(width: min(frame.width, usable.width), height: min(frame.height, usable.height))
        frame.origin.x = max(usable.minX, min(frame.minX, usable.maxX - frame.width))
        frame.origin.y = max(usable.minY, min(frame.minY, usable.maxY - frame.height))
        return frame
    }

    /// Cocoa's bottom-left coordinates (of the primary display) → AX/CGEvent's top-left ones.
    static func topLeft(_ cocoa: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: cocoa.minX, y: primaryHeight - cocoa.maxY, width: cocoa.width, height: cocoa.height)
    }

    /// The usable part of the display that holds most of `frame` (else its center); nil when it is on none.
    static func usable(for frame: CGRect, displays: [(frame: CGRect, visible: CGRect)]) -> CGRect? {
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        let best = displays.max { area($0.frame.intersection(frame)) < area($1.frame.intersection(frame)) }
        if let best, area(best.frame.intersection(frame)) > 0 { return best.visible }
        return displays.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }?.visible
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// perform("mac_place_window", ["place": "left" | "right" | "top" | "bottom" | "maximize" | "center" | "rect",
    /// "x", "y", "width", "height" for rect, screen points with the top-left origin]).
    @MainActor static func place(_ arguments: [String: Any], _ session: MacControl.Session) async throws -> [String: Any] {
        guard let place = place(named: arguments["place"]) else {
            throw MacControl.HandError(message: L("place는 left, right, top, bottom, maximize, center, rect 중 하나예요.",
                                                  "place is left, right, top, bottom, maximize, center or rect."))
        }
        var rect: CGRect?
        if place == .rect {
            guard let x = MacControl.number(arguments, "x"), let y = MacControl.number(arguments, "y"),
                  let w = MacControl.number(arguments, "width"), let h = MacControl.number(arguments, "height"),
                  [x, y, w, h].allSatisfy(\.isFinite), w >= 1, h >= 1 else {
                throw MacControl.HandError(message: L("rect에는 x, y, width, height(화면 점)를 주세요.", "rect needs x, y, width and height (screen points)."))
            }
            rect = CGRect(x: x, y: y, width: w, height: h)
        }
        let say = session.speaker
        let action = L("창 배치", "Place window") + " " + place.rawValue
        let target = try await MacControl.permit(session, capability: .input, action: action,
                                                 verb: { L(MacControl.subject(say) + " \($0)의 창을 옮기려고 해요", "\(say) wants to move a window of \($0)") },
                                                 detail: MacControl.windowDetail(NSWorkspace.shared.frontmostApplication), typing: false,
                                                 resolve: { MacControl.target(NSWorkspace.shared.frontmostApplication) })
        try Hands.shared.check(session)
        let noWindow = MacControl.HandError(message: L("옮길 수 있는 앞 창이 없어요.", "There is no front window that can be moved."))
        guard let app = target.app, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { throw noWindow }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        guard let window = MacControl.related(root, kAXFocusedWindowAttribute) ?? MacControl.related(root, kAXMainWindowAttribute) else { throw noWindow }
        if MacControl.ax(window, "AXFullScreen") as? Bool == true {
            throw MacControl.HandError(message: L("전체 화면 창이에요. 먼저 전체 화면을 끄세요.", "That window is full screen. Take it out of full screen first."))
        }
        if MacControl.ax(window, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        var movable: DarwinBoolean = false, sizable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &movable)
        AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &sizable)
        guard movable.boolValue, let now = MacControl.frame(window) else { throw noWindow }
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let displays = NSScreen.screens.map { (frame: topLeft($0.frame, primaryHeight: primary), visible: topLeft($0.visibleFrame, primaryHeight: primary)) }
        guard let usable = usable(for: rect ?? now, displays: displays),
              let goal = frame(place, window: now, usable: usable, rect: rect) else {
            throw MacControl.HandError(message: L("그 영역은 화면 밖이에요.", "That area is off the screens."))
        }
        func set(_ name: String, _ value: AXValue?) { if let value { AXUIElementSetAttributeValue(window, name as CFString, value) } }
        var origin = goal.origin, size = goal.size
        // Position, size, position again: a window may refuse a size that runs off its display at the old place.
        set(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
        if sizable.boolValue { set(kAXSizeAttribute, AXValueCreate(.cgSize, &size)) }
        set(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
        try await Task.sleep(nanoseconds: 120_000_000)
        guard let reached = MacControl.frame(window) else { throw noWindow }
        let numbers = [reached.minX, reached.minY, reached.width, reached.height].map { Double($0.rounded()) }
        let shown = "(\(Int(numbers[0])), \(Int(numbers[1])), \(Int(numbers[2]))×\(Int(numbers[3])))"
        let limited = close(reached, goal) ? "" : L(" · 앱이 크기나 위치를 제한했어요", " · the app limited its size or place")
        session.note(action + " · " + target.name)
        return MacControl.done(action + " · " + target.name + " · " + L("놓인 곳 ", "reached ") + shown + limited)
            .merging(["frame": numbers]) { $1 }
    }

    // MARK: H9

    static func isFrontPage(_ url: URL) -> Bool { ["", "/"].contains(url.path) && (url.query ?? "").isEmpty && (url.fragment ?? "").isEmpty }

    /// "example.com slash prices" and "example.com/prices" are the same.
    static func squeezed(_ text: String) -> String {
        let plain = (text.removingPercentEncoding ?? text).lowercased()
        return plain.replacingOccurrences(of: " forward slash ", with: "/").replacingOccurrences(of: " slash ", with: "/").filter { !$0.isWhitespace }
    }

    /// The part after the site's name: path and query, without a closing slash.
    static func rest(of url: URL) -> String {
        let whole = url.path + (url.query.map { "?" + $0 } ?? "")
        return squeezed(whole.hasSuffix("/") ? String(whole.dropLast()) : whole)
    }

    /// Whether that part comes from the user's request or the screen's words (`known`), and isn't made up.
    static func given(_ url: URL, known: [String]) -> Bool {
        let rest = rest(of: url)
        return rest.isEmpty || known.contains { squeezed($0).contains(rest) }
    }

    static func frontPage(_ url: URL) -> URL? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        return URL(string: scheme + "://" + host + (url.port.map { ":\($0)" } ?? "") + "/")
    }

    static func known(_ value: Any?) -> [String]? {
        if let list = value as? [String] { return list }
        return (value as? String).map { [$0] }
    }

    static func site(_ host: String?) -> String {
        var parts = (host ?? "").lowercased().split(separator: ".").map(String.init)
        if let first = parts.first, ["www", "m"].contains(first), parts.count > 2 { parts.removeFirst() }
        return parts.joined(separator: ".")
    }

    /// The very page: same site, path (closing slash aside) and query.
    static func samePage(_ shown: String?, _ url: URL) -> Bool {
        guard let shown, let page = URL(string: shown), !site(page.host).isEmpty, site(page.host) == site(url.host) else { return false }
        return rest(of: page) == rest(of: url)
    }

    /// Whether a tab or window title is a page of `host`'s site: titles begin or end with the site's name
    /// ("How to build a shed - YouTube" is on youtube.com).
    static func isOn(_ host: String, _ title: String) -> Bool {
        var parts = host.lowercased().split(separator: ".").map(String.init)
        if let first = parts.first, ["www", "m"].contains(first) { parts.removeFirst() }
        // "co.uk" and the like count as one ending; with more in front, the name is not known.
        if parts.count == 3, parts[1].count <= 3, parts[2].count == 2 { parts.removeLast() }
        guard parts.count == 2, let name = parts.first, name.count > 2 else { return false }
        let pieces = title.lowercased().components(separatedBy: CharacterSet(charactersIn: "|·•,:–—")).flatMap { $0.components(separatedBy: " - ") }
        let plainName = name.filter { $0.isLetter || $0.isNumber }
        return pieces.contains { $0.filter { $0.isLetter || $0.isNumber } == plainName }
    }

    /// A tab's and a window's title about the same page: browsers shorten long titles and add a sign for sound.
    static func isSame(_ a: String, _ b: String) -> Bool {
        func plain(_ title: String) -> String { String(title.lowercased().prefix { $0 != "…" }.filter { $0.isLetter || $0.isNumber }) }
        let a = plain(a), b = plain(b)
        guard !a.isEmpty, !b.isEmpty else { return a == b }
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    struct Tab { let title: String; let element: AXUIElement; let selected: Bool }
    struct BrowserWindow { let element: AXUIElement; let title: String; let tabs: [Tab]; let url: String? }

    /// The browser's windows with their tab strips (the browser's own AX, never the page's) and the page each one shows.
    /// Works for tabs along the top and in a side list. Empty when the browser does not tell.
    static func browserWindows(_ pid: pid_t, budget: TimeInterval = 0.6) -> [BrowserWindow] {
        let end = ProcessInfo.processInfo.systemUptime + budget
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let windows = MacControl.ax(root, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        func text(_ e: AXUIElement, _ name: String) -> String? { MacControl.ax(e, name) as? String }
        func children(_ e: AXUIElement) -> [AXUIElement] { MacControl.ax(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        func tab(_ e: AXUIElement) -> Tab? {
            guard let title = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap({ text(e, $0) }).first(where: { !$0.isEmpty }) else { return nil }
            let selected = MacControl.ax(e, kAXValueAttribute) as? Bool == true || MacControl.ax(e, kAXSelectedAttribute) as? Bool == true
            return Tab(title: title.trimmingCharacters(in: .whitespaces), element: e, selected: selected)
        }
        return windows.prefix(12).compactMap { window in
            guard ProcessInfo.processInfo.systemUptime < end, let title = text(window, kAXTitleAttribute) else { return nil }
            var tabs: [Tab] = [], url: String?
            func read(_ e: AXUIElement, _ depth: Int) {
                guard depth < 12, ProcessInfo.processInfo.systemUptime < end else { return }
                let role = text(e, kAXRoleAttribute) ?? ""
                // What is in the page isn't the browser's: only its address.
                if role == "AXWebArea" {
                    if url == nil, let value = MacControl.ax(e, kAXURLAttribute) { url = (value as? URL)?.absoluteString ?? value as? String }
                    return
                }
                let parts = children(e)
                if tabs.isEmpty {
                    var group: [Tab] = []
                    if role == "AXTabGroup" || parts.contains(where: { text($0, kAXSubroleAttribute) == "AXTabButton" }) {
                        group = parts.filter { ["AXRadioButton", "AXTab", "AXButton"].contains(text($0, kAXRoleAttribute) ?? "") }.compactMap(tab)
                    } else if ["AXOutline", "AXTable", "AXList"].contains(role) {
                        group = parts.filter { text($0, kAXRoleAttribute) == "AXRow" }.compactMap(tab)
                    }
                    // The list with the window's own title in it is the one with the tabs.
                    if group.contains(where: { isSame($0.title, title) }) { tabs = group }
                }
                for part in parts { read(part, depth + 1) }
            }
            read(window, 0)
            return BrowserWindow(element: window, title: title, tabs: tabs, url: url)
        }
    }

    /// An open tab of the site comes forward instead of a new one: the window showing this very page, or, for a site's front
    /// page, a tab on that site. nil: none found (open it as usual). One AXPress on the tab, never a second try.
    @MainActor static func bringForward(_ url: URL, in app: NSRunningApplication, _ session: MacControl.Session) async throws -> String? {
        let host = url.host ?? ""
        let windows = browserWindows(app.processIdentifier)
        func raise(_ window: BrowserWindow) {
            app.activate()
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        func frontTitle() -> String? {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.3)
            return MacControl.related(root, kAXMainWindowAttribute).flatMap { MacControl.ax($0, kAXTitleAttribute) as? String }
        }
        if let window = windows.first(where: { samePage($0.url, url) }) {
            try Hands.shared.check(session)
            raise(window)
            return L("그 페이지가 이미 열려 있어 그 창을 앞으로 가져왔어요.", "That page was open already: its window is in front now.")
        }
        guard isFrontPage(url) else { return nil }
        if let window = windows.first(where: { !site($0.url.flatMap { URL(string: $0)?.host }).isEmpty && site($0.url.flatMap { URL(string: $0)?.host }) == site(host) }) {
            try Hands.shared.check(session)
            raise(window)
            return L("그 사이트가 이미 열려 있어 그 창을 앞으로 가져왔어요. 첫 페이지가 아닐 수 있어요.",
                     "That site was open already: its window is in front now. It may not be on its front page.")
        }
        for window in windows {
            guard let tab = window.tabs.last(where: { isOn(host, $0.title) }) else { continue }
            var actions: CFArray?
            guard tab.selected || (AXUIElementCopyActionNames(tab.element, &actions) == .success
                                   && (actions as? [String])?.contains(kAXPressAction) == true) else { continue }
            try Hands.shared.check(session)
            raise(window)
            if !tab.selected, AXUIElementPerformAction(tab.element, kAXPressAction as CFString) != .success {
                return L("그 사이트 탭을 눌렀지만 결과를 확인할 수 없어요. 다시 시도하지 말고 화면을 보세요.",
                         "Pressed that site's tab but could not confirm it. Do not retry; look at the screen.")
            }
            var shown = false
            for _ in 0..<9 {
                if frontTitle().map({ isSame($0, tab.title) }) == true { shown = true; break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            // A title only names the site; another site's page can carry "YouTube" too. The address must agree, else the
            // URL opens as usual (the tab that came forward did nothing else).
            let address = browserWindows(app.processIdentifier).first { isSame($0.title, tab.title) }?.url
            guard shown, let address, site(URL(string: address)?.host) == site(host) else { return nil }
            return L("그 사이트가 이미 탭에 열려 있어 그 탭으로 왔어요. 첫 페이지가 아닐 수 있어요.",
                     "That site was open in a tab already: that tab is in front now. It may not be on its front page.")
        }
        return nil
    }
}
