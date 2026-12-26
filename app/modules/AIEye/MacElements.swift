import AppKit
import ApplicationServices
import Vision
import AIAccounts
import AILocalization

// MARK: Seeing an app as text (docs/MAC_CONTROL_PLAN.md): mac_ui, mac_wait, OCR, card ④ and mac_run.
// A screenshot costs the model about 1,500 tokens and a guess at coordinates; the window's Accessibility elements as
// numbered lines cost tens and name exactly what to press. After the first list only changes go back.
extension MacControl {
    /// One element as the AI sees it. Pure value: numbering, lines and changes are tested.
    struct UIItem: Equatable {
        var role: String
        var label: String
        var value: String? = nil
        var state: [String] = []
    }

    /// One answer's mac_ui memory (main actor only): an element keeps its number for the whole answer, so a number from an
    /// earlier list still means the same button after a diff that did not mention it.
    final class UIMemory {
        var numbers: [String: Int] = [:]
        var next = 1
        var shown: [Int: UIItem] = [:]          // the newest list
        var elements: [Int: AXUIElement] = [:]  // the newest list's live elements
        var place: String?                      // app and window of the newest list
    }

    // MARK: Pure rules (tested)

    /// Numbers for a list in reading order. The key is role, label and which of the same role and label it is.
    static func number(_ items: [UIItem], numbers: inout [String: Int], next: inout Int) -> [Int] {
        var seen: [String: Int] = [:]
        return items.map { item in
            let base = item.role + "\u{1F}" + item.label
            let nth = seen[base, default: 0]
            seen[base] = nth + 1
            let key = base + "\u{1F}\(nth)"
            if let known = numbers[key] { return known }
            numbers[key] = next
            next += 1
            return next - 1
        }
    }

    static func uiLine(_ number: Int, _ item: UIItem) -> String {
        var line = "#\(number) \(item.role)"
        if !item.label.isEmpty { line += " \"\(item.label)\"" }
        if let value = item.value { line += " = \"\(value)\"" }
        if !item.state.isEmpty { line += " (" + item.state.joined(separator: ", ") + ")" }
        return line
    }

    static func uiDiff(old: [Int: UIItem], new: [(Int, UIItem)]) -> [String] {
        var lines: [String] = []
        for (number, item) in new {
            guard let before = old[number] else { lines.append("+ " + uiLine(number, item)); continue }
            if before != item { lines.append("~ " + uiLine(number, item)) }
        }
        let now = Set(new.map(\.0))
        for number in old.keys.sorted() where !now.contains(number) { lines.append("- " + uiLine(number, old[number]!)) }
        return lines
    }

    /// The whole list the first time, for another app or window, or when most of it changed; otherwise only the changes.
    static func uiReport(place: String, previous: String?, old: [Int: UIItem], new: [(Int, UIItem)], more: Int, full: Bool) -> String {
        let cut = more > 0 ? "\n" + L("(+\(more)개 더 있음: 스크롤하거나 창을 줄여 보세요)", "(+\(more) more not listed: scroll, or narrow the window)") : ""
        if new.isEmpty {
            return place + "\n" + L("요소가 없어요: 이 앱은 손쉬운 사용 정보를 거의 주지 않아요. mac_screenshot(ocr: true면 글자만)을 쓰세요.",
                                    "No elements: this app shares almost nothing through Accessibility. Use mac_screenshot (ocr: true for its text only).")
        }
        let changes = uiDiff(old: old, new: new)
        if full || previous != place || old.isEmpty || changes.count * 2 > new.count {
            return place + " · " + L("요소 \(new.count)개", "\(new.count) elements") + "\n"
                + new.map { uiLine($0.0, $0.1) }.joined(separator: "\n") + cut
        }
        if changes.isEmpty { return place + " · " + L("지난 mac_ui 뒤로 바뀐 것 없음", "no change since the last mac_ui") + cut }
        return place + " · " + L("바뀐 것만(+ 새로, - 사라짐, ~ 바뀜). 나머지 번호는 그대로예요", "changes only (+ new, - gone, ~ changed); other numbers stay as before")
            + "\n" + changes.joined(separator: "\n") + cut
    }

    static let uiRoles: [String: String] = [
        "AXButton": "button", "AXTextField": "textfield", "AXTextArea": "textarea", "AXCheckBox": "checkbox", "AXRadioButton": "radio",
        "AXPopUpButton": "popup", "AXMenuButton": "menubutton", "AXComboBox": "combobox", "AXSlider": "slider", "AXLink": "link",
        "AXMenuItem": "menuitem", "AXMenuBarItem": "menu", "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper",
        "AXColorWell": "colorwell", "AXStaticText": "text", "AXHeading": "heading", "AXImage": "image"]
    static let uiSubroles: [String: String] = ["AXSearchField": "searchfield", "AXSecureTextField": "password", "AXSwitch": "switch",
                                               "AXToggle": "toggle", "AXTabButton": "tab"]
    static let pressRoles: Set<String> = ["button", "checkbox", "radio", "popup", "menubutton", "menuitem", "menu", "link", "disclosure",
                                          "switch", "toggle", "tab"]

    /// One element's attributes → its line, or nil when it is a container or says nothing. A password field never shows its value.
    static func uiItem(role: String, subrole: String?, title: String?, description: String?, value: Any?, placeholder: String?,
                       help: String?, enabled: Bool?, focused: Bool?, selected: Bool?) -> UIItem? {
        guard let base = uiRoles[role] else { return nil }
        let kind = subrole.flatMap { uiSubroles[$0] } ?? base
        let text = value as? String
        let named = [title, description].lazy.compactMap { $0.map(clip) }.first { !$0.isEmpty }
        var item = UIItem(role: kind, label: "")
        switch kind {
        case "text", "heading":
            guard let words = named ?? text.map(clip), !words.isEmpty else { return nil }
            item.label = words
        case "textfield", "textarea", "searchfield", "combobox", "password":
            item.label = named ?? placeholder.map(clip) ?? help.map(clip) ?? ""
            if kind != "password", let text, !text.isEmpty { item.value = clip(text) }
        case "checkbox", "radio", "switch", "toggle":
            guard let label = named ?? help.map(clip), !label.isEmpty else { return nil }
            item.label = label
            if let on = value as? NSNumber { item.state.append(on.intValue == 0 ? "off" : "on") }
        default:
            guard let label = named ?? help.map(clip), !label.isEmpty else { return nil }
            item.label = label
            if let text, !text.isEmpty, kind == "popup" || kind == "menubutton" { item.value = clip(text) }
            if kind == "slider", let number = value as? NSNumber { item.value = number.stringValue }
        }
        if enabled == false { item.state.append("disabled") }
        if focused == true { item.state.append("focused") }
        if selected == true { item.state.append("selected") }
        return item
    }

    /// One line, at most 80 characters.
    static func clip(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: "\"", with: "'")
        return flat.count > 80 ? String(flat.prefix(79)) + "…" : flat
    }

    static func matches(_ item: UIItem, _ text: String) -> Bool {
        item.label.localizedCaseInsensitiveContains(text) || (item.value?.localizedCaseInsensitiveContains(text) ?? false)
    }

    // Card ④: words on a button whose action is hard to undo. English by whole word ("Unsend" is not "send");
    // Korean by part of the word ("보내기 예약"), minus exports ("내보내기"). Also icon-only send/trash identifiers.
    static let riskyWords: Set<String> = ["send", "delete", "remove", "erase", "trash", "bin", "discard", "pay", "purchase", "buy", "checkout",
                                          "order", "submit", "transfer", "publish", "post", "subscribe", "donate", "sell", "withdraw",
                                          "uninstall", "reset", "overwrite", "paperplane"]
    static let riskyKorean = ["전송", "발송", "삭제", "지우기", "제거", "휴지통", "버리기", "결제", "구매", "구입", "주문",
                              "제출", "송금", "이체", "게시하기", "발행", "구독", "기부", "판매", "탈퇴", "초기화", "덮어쓰기", "영구"]
    static let alertConfirmWords: Set<String> = ["ok", "confirm", "continue", "allow", "done", "yes", "확인", "완료", "계속", "허용", "예"]

    /// The label itself when pressing it is hard to undo, else nil.
    static func risky(_ label: String) -> String? {
        let lower = label.lowercased()
        let words = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        if words.contains(where: riskyWords.contains) { return label }
        let korean = lower.replacingOccurrences(of: "내보내기", with: "")
        if riskyKorean.contains(where: korean.contains) || korean.contains("보내") { return label }
        return nil
    }

    /// Alert/sheet default buttons ("확인", "OK", "완료") also require a card when inside an alert/sheet dialog (W9).
    static func riskyAlertButton(_ label: String, inAlert: Bool) -> String? {
        if let r = risky(label) { return r }
        guard inAlert else { return nil }
        let key = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return alertConfirmWords.contains(key) ? label : nil
    }

    /// Shortcuts that send, delete or quit/force-quit: cmd+return/enter/delete/q, cmd+shift+d/delete, cmd+option+esc.
    static func riskyKeys(_ keys: String) -> Bool {
        let parts = Set(keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) })
        guard parts.contains("cmd") || parts.contains("command") || parts.contains("⌘") else { return false }
        if !parts.isDisjoint(with: ["return", "enter", "delete", "backspace", "forwarddelete", "q"]) { return true }
        if parts.contains("d") && (parts.contains("shift") || parts.contains("⇧")) { return true }
        if !parts.isDisjoint(with: ["esc", "escape"]) && !parts.isDisjoint(with: ["opt", "option", "alt", "⌥"]) { return true }
        return false
    }

    /// Return without a card ONLY when focus is a confirmed search field or browser address/URL bar (W9).
    static func isSafeReturnFocus(role: String?, subrole: String?, label: String?, bundle: String?) -> Bool {
        guard let bundle, !MacControl.asksAlways(bundle), !EyeInputSafety.messaging.contains(bundle) else { return false }
        if subrole == "AXSearchField" { return true }
        guard EyeHands.browsers.contains(bundle), role == "AXTextField" else { return false }
        let l = (label ?? "").lowercased()
        return ["address", "url", "search", "location", "주소", "검색"].contains { l.contains($0) }
    }

    @MainActor static func isSafeReturnFocusNow() -> Bool {
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let el = focused, CFGetTypeID(el) == AXUIElementGetTypeID() else { return false }
        let m = attributes(el as! AXUIElement)
        let role = m[kAXRoleAttribute] as? String
        let subrole = m[kAXSubroleAttribute] as? String
        let label = [m[kAXTitleAttribute], m[kAXDescriptionAttribute], m["AXPlaceholderValue"], m[kAXHelpAttribute]]
            .compactMap { $0 as? String }.joined(separator: " ")
        return isSafeReturnFocus(role: role, subrole: subrole, label: label, bundle: bundle)
    }

    @MainActor static func isInAlert(_ element: AXUIElement) -> Bool {
        var cur = element
        for _ in 0..<8 {
            let m = attributes(cur)
            let role = m[kAXRoleAttribute] as? String ?? ""
            let subrole = m[kAXSubroleAttribute] as? String ?? ""
            if role == "AXSheet" || subrole == "AXDialog" || subrole == "AXSystemDialog" || subrole == "AXStandardAlert" { return true }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(cur, kAXParentAttribute as CFString, &parent) == .success, let parent,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            cur = parent as! AXUIElement
        }
        return false
    }

    @MainActor static func riskyAt(_ point: CGPoint) -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.4)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit {
            let alert = isInAlert(hit)
            var el = hit
            for _ in 0..<3 {
                let m = attributes(el)
                for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute, "AXIdentifier"] {
                    if let s = m[key] as? String, !s.isEmpty, let r = riskyAlertButton(s, inAlert: alert) { return r }
                }
                var parent: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let parent,
                      CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                el = parent as! AXUIElement
            }
        }
        return labels(at: point).lazy.compactMap(risky).first
    }

    static func riskyTitle(_ speaker: String, _ app: String, _ label: String) -> String {
        L(subject(speaker) + " \(app)에서 되돌리기 어려운 동작을 하려고 해요: \(clip(label))",
          "\(speaker) wants to do something hard to undo in \(app): \(clip(label))")
    }

    // MARK: H14 · Kamil K17 (Safety.swift:156-274). Off unless Session.dialogRisk.

    /// A dialog that says agreeing cannot be taken back.
    static let irreversibleWords = ["cannot be undone", "can't be undone", "can not be undone", "cannot undo", "can't undo",
                                    "permanently", "permanent", "irreversible", "will be lost", "can't be recovered",
                                    "cannot be recovered", "되돌릴 수 없", "취소할 수 없", "복구할 수 없", "실행 취소할 수 없", "영구"]
    static func irreversibleDialog(_ text: String?) -> Bool {
        guard let text else { return false }
        let plain = text.lowercased().replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return irreversibleWords.contains(where: plain.contains)
    }

    // A button that backs out (Cancel, Keep, 취소) does not agree; "Don't Save" does: it is the refusal that loses work.
    static let backsOutExact: Set<String> = ["close", "취소", "닫기", "아니요", "아니오", "뒤로", "뒤로 가기", "저장", "저장하기",
                                             "도움말", "더 알아보기", "자세히 보기"]
    static let backsOutFirst: Set<String> = ["cancel", "no", "don't", "dont", "not", "never", "keep", "back", "dismiss", "later",
                                             "save", "help", "learn", "show"]
    static let backsOutParts = ["않음", "않기", "나중에", "안 함", "안함", "유지"]
    static let losesWork: Set<String> = ["don't save", "dont save", "저장 안 함", "저장 안함", "저장안함", "저장하지 않음", "저장하지 않기"]
    static func agreesToDialog(_ label: String) -> Bool {
        let key = label.lowercased().replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard key.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        if losesWork.contains(key) { return true }
        if backsOutExact.contains(key) || backsOutParts.contains(where: key.contains) { return false }
        let first = key.split(whereSeparator: { !$0.isLetter && $0 != "'" }).first.map(String.init) ?? ""
        return !backsOutFirst.contains(first)
    }

    /// The button's label when it agrees to a dialog that cannot be undone ("OK", "Continue", "Erase"), else nil.
    static func riskyDialogButton(_ label: String, dialog: String?) -> String? {
        irreversibleDialog(dialog) && agreesToDialog(label) ? label : nil
    }

    // Return sends here: chat and mail apps and terminals (by bundle, and by name for the translated ones).
    static let sendingApps: Set<String> = ["com.apple.mail", "com.apple.MobileSMS", "com.microsoft.Outlook", "com.tinyspeck.slackmacgap",
                                           "com.kakao.KakaoTalkMac", "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.teams",
                                           "ru.keepcoder.Telegram", "net.whatsapp.WhatsApp", "org.whispersystems.signal-desktop",
                                           "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
                                           "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "co.zeit.hyper", "com.github.wez.wezterm"]
    static let sendingNames = ["mail", "outlook", "messages", "slack", "discord", "telegram", "whatsapp", "signal", "teams",
                               "terminal", "iterm", "warp", "kitty", "alacritty", "ghostty", "wezterm",
                               "메일", "메시지", "카카오톡", "터미널"]
    static func returnSends(bundle: String?, name: String?, searchField: Bool) -> Bool {
        guard !searchField else { return false }
        if let bundle, sendingApps.contains(bundle) { return true }
        let lower = name?.lowercased() ?? ""
        return sendingNames.contains(where: lower.contains)
    }

    /// The words of the dialog or sheet an element is in, read from its texts (at most 60 nodes); nil outside one.
    @MainActor static func dialogText(_ element: AXUIElement) -> String? {
        var node = element
        for _ in 0..<8 {
            let role = ax(node, kAXRoleAttribute) as? String ?? "", subrole = ax(node, kAXSubroleAttribute) as? String ?? ""
            if role == "AXSheet" || ["AXDialog", "AXSystemDialog", "AXStandardAlert"].contains(subrole) {
                return texts(in: node)
            }
            guard let parent = related(node, kAXParentAttribute) else { break }
            node = parent
        }
        return nil
    }

    @MainActor private static func texts(in root: AXUIElement) -> String {
        var words: [String] = [], seen = 0
        func walk(_ node: AXUIElement, _ depth: Int) {
            guard depth < 6, seen < 60 else { return }
            seen += 1
            let values = attributes(node)
            if ["AXStaticText", "AXTextArea", "AXHeading"].contains(values[kAXRoleAttribute] as? String ?? "") {
                for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                    if let text = values[key] as? String, !text.isEmpty { words.append(text) }
                }
            }
            for child in values[kAXChildrenAttribute] as? [AXUIElement] ?? [] { walk(child, depth + 1) }
        }
        walk(root, 0)
        if let title = ax(root, kAXTitleAttribute) as? String { words.append(title) }
        return words.joined(separator: " ")
    }

    @MainActor static func riskyDialogAt(_ point: CGPoint) -> String? {
        guard let hit = EyeHands.target(point)?.element, let dialog = dialogText(hit) else { return nil }
        let label = currentLabels(hit).first ?? ""
        return riskyDialogButton(label, dialog: dialog)
    }

    /// A key would answer the front app's dialog or sheet that cannot be undone.
    @MainActor static func riskyDialogNow() -> Bool {
        if let focus = EyeHands.target(nil)?.element, irreversibleDialog(dialogText(focus)) { return true }
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let window = related(root, kAXFocusedWindowAttribute) else { return false }
        let subrole = ax(window, kAXSubroleAttribute) as? String ?? ""
        if ["AXDialog", "AXSystemDialog"].contains(subrole), irreversibleDialog(texts(in: window)) { return true }
        let sheets = (ax(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).filter { ax($0, kAXRoleAttribute) as? String == "AXSheet" }
        return sheets.contains { irreversibleDialog(texts(in: $0)) }
    }

    @MainActor static func returnSendsNow() -> Bool {
        let app = NSWorkspace.shared.frontmostApplication
        let focus = EyeHands.target(nil)?.element
        let search = focus.map { ax($0, kAXSubroleAttribute) as? String == "AXSearchField" } ?? false
        return returnSends(bundle: app?.bundleIdentifier, name: app?.localizedName, searchField: search)
    }

    static let runTools: Set<String> = ["mac_click", "mac_type", "mac_key", "mac_open", "mac_scroll", "mac_drag", "mac_wait"]
    static let runBudget: TimeInterval = 600

    /// mac_run's steps: 1 to 20, each a tool it may run and that tool's arguments.
    static func runSteps(_ value: Any?) throws -> [(tool: String, arguments: [String: Any])] {
        guard let steps = value as? [[String: Any]], (1...20).contains(steps.count) else {
            throw HandError(message: L("steps는 1~20개의 단계 목록이에요.", "steps must be a list of 1 to 20 steps."))
        }
        return try steps.enumerated().map { index, step in
            guard let tool = step["tool"] as? String, runTools.contains(tool) else {
                throw HandError(message: L("\(index + 1)단계: tool은 ", "Step \(index + 1): tool must be one of ") + runTools.sorted().joined(separator: ", ")
                                + L(" 중 하나예요.", "."))
            }
            var arguments = step
            arguments["tool"] = nil
            return (tool, arguments)
        }
    }

    static func ocrReport(_ lines: [(text: String, box: CGRect)], limit: Int) -> String {
        let sorted = lines.sorted { abs($0.box.minY - $1.box.minY) > 6 ? $0.box.minY < $1.box.minY : $0.box.minX < $1.box.minX }
        var out = sorted.prefix(limit).map { "\"\(clip($0.text))\" (\(Int($0.box.minX)), \(Int($0.box.minY)), \(Int($0.box.width))×\(Int($0.box.height)))" }
        if sorted.count > limit { out.append(L("(+\(sorted.count - limit)줄 더)", "(+\(sorted.count - limit) more lines)")) }
        return out.joined(separator: "\n")
    }

    // MARK: Reading the window (Accessibility)

    struct UISnapshot {
        var place: String; var items: [UIItem]; var elements: [AXUIElement]; var more: Int
        var complete = true   // false: cut by the limit or the time, so "gone" cannot be told
    }

    // The app to read: a named running app, else the front one, else (AI Illuminati is in front because the user typed there)
    // the app whose window is next behind it.
    @MainActor static func uiTarget(_ wanted: String?) -> NSRunningApplication? {
        let own = ProcessInfo.processInfo.processIdentifier, ownBundle = Bundle.main.bundleIdentifier
        func other(_ app: NSRunningApplication) -> Bool { app.processIdentifier != own && (ownBundle == nil || app.bundleIdentifier != ownBundle) }
        let workspace = NSWorkspace.shared
        if let wanted = wanted?.trimmingCharacters(in: .whitespaces).lowercased(), !wanted.isEmpty {
            return workspace.runningApplications.first { other($0) && ($0.bundleIdentifier?.lowercased() == wanted || $0.localizedName?.lowercased() == wanted) }
        }
        if let front = workspace.frontmostApplication, other(front) { return front }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular, other(app) else { continue }
            return app
        }
        return nil
    }

    private static let attributeNames = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                                         "AXPlaceholderValue", kAXHelpAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute,
                                         kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as [String]

    // All of one element's attributes in one message; a missing one is nil.
    private static func attributes(_ element: AXUIElement) -> [String: Any] {
        AXUIElementSetMessagingTimeout(element, 0.5)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributeNames as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = values as? [Any], list.count == attributeNames.count else { return [:] }
        var out: [String: Any] = [:]
        for (name, value) in zip(attributeNames, list) {
            let ref = value as CFTypeRef
            if CFGetTypeID(ref) == AXValueGetTypeID() && AXValueGetType(ref as! AXValue) == .axError { continue }
            out[name] = value
        }
        return out
    }

    static func frame(_ element: AXUIElement) -> CGRect? { frame(attributes(element)) }

    private static func frame(_ values: [String: Any]) -> CGRect? {
        guard let position = values[kAXPositionAttribute], let size = values[kAXSizeAttribute] else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    @MainActor static func window(_ app: NSRunningApplication) -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, attribute as CFString, &value) == .success, let value,
               CFGetTypeID(value) == AXUIElementGetTypeID() { return (value as! AXUIElement) }
        }
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windows) == .success,
              let first = (windows as? [AXUIElement])?.first else { return nil }
        return first
    }

    /// The app's front window, in reading order: elements that are on it, at most `limit` (the rest counted). A slow or hung
    /// app (each element may wait 0.5 s) stops the walk after 3 seconds with what it has.
    @MainActor static func readWindow(_ app: NSRunningApplication, limit: Int = 250, eyeCache: Bool = false) -> UISnapshot? {
        guard let window = window(app) else { return nil }
        if eyeCache, let cached = MacWebAX.shared.cached(app.processIdentifier, window: window, limit: limit) { return cached }
        let top = attributes(window)
        let bounds = frame(top)
        let title = (top[kAXTitleAttribute] as? String).map(clip) ?? ""
        let place = (app.localizedName ?? "") + " (" + (app.bundleIdentifier ?? "") + ")" + (title.isEmpty ? "" : " · " + L("창", "window") + " \"\(title)\"")
        var items: [UIItem] = [], elements: [AXUIElement] = [], more = 0, visited = 0, complete = true
        let deadline = Date().addingTimeInterval(3)
        // parent: the label of the control around it, so a button's own text is not listed twice.
        // The limits are checked before an element is asked anything, so a cut walk sends no more messages.
        func walk(_ element: AXUIElement, _ known: [String: Any]?, depth: Int, parent: String?) {
            guard complete else { return }
            visited += 1
            guard visited <= 4000, Date() < deadline else { complete = false; return }
            guard depth <= 40 else { return }
            let values = known ?? attributes(element)
            var label = parent
            if let role = values[kAXRoleAttribute] as? String,
               let item = uiItem(role: role, subrole: values[kAXSubroleAttribute] as? String, title: values[kAXTitleAttribute] as? String,
                                 description: values[kAXDescriptionAttribute] as? String, value: values[kAXValueAttribute],
                                 placeholder: values["AXPlaceholderValue"] as? String, help: values[kAXHelpAttribute] as? String,
                                 enabled: values[kAXEnabledAttribute] as? Bool, focused: values[kAXFocusedAttribute] as? Bool,
                                 selected: values[kAXSelectedAttribute] as? Bool),
               let box = frame(values), box.width > 1, box.height > 1, bounds.map({ $0.intersects(box) }) ?? true,
               !(item.role == "text" && item.label == parent) {
                if items.count < limit { items.append(item); elements.append(element) } else { more += 1 }
                if item.role != "text" { label = item.label }
            }
            for child in values[kAXChildrenAttribute] as? [AXUIElement] ?? [] {
                guard complete else { return }
                walk(child, nil, depth: depth + 1, parent: label)
            }
        }
        walk(window, top, depth: 0, parent: nil)
        let snapshot = UISnapshot(place: place, items: items, elements: elements, more: more, complete: complete && more == 0)
        if eyeCache { MacWebAX.shared.store(snapshot, pid: app.processIdentifier, window: window, limit: limit) }
        return snapshot
    }

    @MainActor static func record(_ snapshot: UISnapshot, _ memory: UIMemory, full: Bool) -> String {
        let numbers = number(snapshot.items, numbers: &memory.numbers, next: &memory.next)
        let new = Array(zip(numbers, snapshot.items))
        let text = uiReport(place: snapshot.place, previous: memory.place, old: memory.shown, new: new, more: snapshot.more, full: full)
        memory.shown = Dictionary(new, uniquingKeysWith: { first, _ in first })
        memory.elements = Dictionary(Array(zip(numbers, snapshot.elements)), uniquingKeysWith: { first, _ in first })
        memory.place = snapshot.place
        return text
    }

    private static func seconds(_ since: Date) -> String { String(format: "%.2f s", Date().timeIntervalSince(since)) }

    // mac_ui and mac_wait.
    @MainActor static func look(_ name: String, _ arguments: [String: Any], memory: UIMemory) async -> [String: Any] {
        guard AXIsProcessTrusted() else {
            return failure(L("손쉬운 사용 권한이 꺼져 있어요: AI별 설정 ▸ 손쉬운 사용에서 AI Illuminati를 켜 주세요.",
                             "Accessibility access is off. In AI Settings, turn on Accessibility for AI Illuminati."))
        }
        let started = Date()
        let wanted = arguments["app"] as? String
        let missing = failure(L("읽을 앱 창을 찾지 못했어요. mac_windows로 앱 이름을 확인하세요.", "No app window to read. Check the app's name with mac_windows."))
        guard name == "mac_wait" else {
            guard let app = uiTarget(wanted), let snapshot = readWindow(app) else { return missing }
            return done(record(snapshot, memory, full: arguments["full"] as? Bool == true) + "\n" + L("읽은 시간 ", "Read in ") + seconds(started))
        }
        guard let text = (arguments["text"] as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else {
            return failure(L("기다릴 글자(text)를 주세요.", "Give the text to wait for."))
        }
        let gone = arguments["gone"] as? Bool == true
        let limit = max(0.5, min(30, number(arguments, "timeout") ?? 10))
        while true {
            let snapshot = uiTarget(wanted).flatMap { readWindow($0) }
            let found = snapshot?.items.contains { matches($0, text) } ?? false
            // Gone only from a whole list: no window, a failed read or a cut list proves nothing.
            let met = gone ? snapshot?.complete == true && !found : found
            let waited = Date().timeIntervalSince(started)
            if met || waited >= limit || Task.isCancelled {
                let head = met ? L("됐어요", "Done") + " (\(seconds(started))): " + (gone ? L("'\(text)' 사라짐", "'\(text)' is gone") : L("'\(text)' 나타남", "'\(text)' appeared"))
                    : L("\(Int(limit.rounded()))초 안에 안 됐어요: ", "Not within \(Int(limit.rounded())) s: ") + (gone ? L("'\(text)'이(가) 아직 있어요", "'\(text)' is still there") : L("'\(text)'이(가) 없어요", "no '\(text)'"))
                let list = snapshot.map { record($0, memory, full: false) } ?? ""
                let result = done(head + (list.isEmpty ? "" : "\n" + list))
                return met ? result : result.merging(["isError": true]) { $1 }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    // Labels at a screen point (the element and two around it), for card ④ on a click by coordinates.
    @MainActor static func labels(at point: CGPoint) -> [String] {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, var element = hit else { return [] }
        var out: [String] = []
        for _ in 0..<3 {
            let values = attributes(element)
            for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
                if let text = values[key] as? String, !text.isEmpty { out.append(text) }
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success, let parent,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return out
    }

    // The app's front window title for a card, so "Send" says which message.
    @MainActor static func windowDetail(_ app: NSRunningApplication?) -> String {
        guard let app, let window = window(app), let title = attributes(window)[kAXTitleAttribute] as? String, !title.isEmpty else { return "" }
        return L("창: ", "Window: ") + clip(title)
    }

    // MARK: Acting on an element

    @MainActor private static func live(_ number: Int, _ session: Session) throws -> (AXUIElement, UIItem, NSRunningApplication?) {
        guard let element = session.ui.elements[number], let item = session.ui.shown[number] else {
            throw HandError(message: L("#\(number) 요소가 최근 mac_ui 목록에 없어요. mac_ui로 다시 보세요.",
                                       "#\(number) is not in the newest mac_ui list. Look again with mac_ui."))
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, let box = frame(element), box.width > 0, box.height > 0 else {
            throw HandError(message: L("#\(number) 요소가 이제 화면에 없어요. mac_ui로 다시 보세요.", "#\(number) is no longer on the screen. Look again with mac_ui."))
        }
        return (element, item, NSRunningApplication(processIdentifier: pid))
    }

    static func stillNamed(_ element: AXUIElement, _ label: String) -> Bool {
        let values = attributes(element)
        guard values[kAXEnabledAttribute] as? Bool != false else { return false }
        return [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute]
            .compactMap { values[$0] as? String }.contains { clip($0).lowercased() == label }
    }

    // What the element says now (the list may be older than the screen), for card ④.
    @MainActor private static func currentLabels(_ element: AXUIElement) -> [String] {
        let values = attributes(element)
        return [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { values[$0] as? String }.filter { !$0.isEmpty }
    }

    /// The element is what is at the point: the hit element itself or one of its parents.
    @MainActor static func hits(_ element: AXUIElement, at point: CGPoint) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, var current = hit else { return false }
        for _ in 0..<8 {
            if CFEqual(current, element) { return true }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success, let parent,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            current = parent as! AXUIElement
        }
        return false
    }

    // Brings the element's app forward and checks that the element is what a click at its center would hit.
    @MainActor private static func center(_ number: Int, _ element: AXUIElement, _ app: NSRunningApplication?, _ session: Session) async throws -> CGPoint {
        if let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        try Hands.shared.check(session)
        guard let box = frame(element) else { throw HandError(message: L("#\(number) 요소가 이제 화면에 없어요. mac_ui로 다시 보세요.", "#\(number) is no longer on the screen. Look again with mac_ui.")) }
        let point = CGPoint(x: box.midX, y: box.midY)
        guard let app, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier, hits(element, at: point) else {
            throw HandError(message: L("#\(number) 위를 다른 창이 가리고 있어요.", "Another window covers #\(number)."))
        }
        return point
    }

    // H7 · Kamil K7. Only a request for a specific state is idempotent.
    struct SwitchRequest: Equatable {
        let label: String
        let on: Bool

        static func parse(_ words: String) -> SwitchRequest? {
            let phrase = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".!")))
            guard !phrase.contains("?"), EyeIntents.split(phrase).count == 1 else { return nil }
            func request(_ name: String, _ on: Bool) -> SwitchRequest? {
                let bare = name.hasPrefix("the ") ? String(name.dropFirst(4)) : name
                var key = EyeApps.compact(bare)
                if key.hasSuffix("를") || key.hasSuffix("을") { key.removeLast() }
                return key.isEmpty ? nil : SwitchRequest(label: key, on: on)
            }
            for (word, on) in [("on", true), ("off", false)] {
                for verb in ["turn ", "switch "] where phrase.hasPrefix(verb) {
                    let rest = String(phrase.dropFirst(verb.count))
                    if rest.hasPrefix(word + " ") { return request(String(rest.dropFirst(word.count + 1)), on) }
                    if rest.hasSuffix(" " + word) { return request(String(rest.dropLast(word.count + 1)), on) }
                }
            }
            for (lead, on) in [("enable ", true), ("disable ", false)] where phrase.hasPrefix(lead) {
                return request(String(phrase.dropFirst(lead.count)), on)
            }
            let key = EyeApps.compact(phrase)
            for (verb, on) in [("켜", true), ("꺼", false), ("켜기", true), ("끄기", false)] {
                for tail in ["주세요", "줘", ""] where key.hasSuffix(verb + tail) {
                    return request(String(key.dropLast(verb.count + tail.count)), on)
                }
            }
            return nil
        }

        enum Decision { case already, press, unknown }
        func decision(_ value: Any?) -> Decision {
            let current: Bool
            switch (value as? NSNumber)?.stringValue ?? (value as? String)?.lowercased() {
            case "1", "true", "on": current = true
            case "0", "false", "off": current = false
            default: return .unknown    // mixed and missing states must never toggle
            }
            return current == on ? .already : .press
        }
    }

    @MainActor static func checkSwitch(_ element: AXUIElement, request: SwitchRequest?) throws -> String? {
        guard let request else { return nil }
        var current = element
        for _ in 0..<5 {
            let role = ax(current, kAXRoleAttribute) as? String ?? ""
            let subrole = ax(current, kAXSubroleAttribute) as? String ?? ""
            if ["AXSwitch", "AXToggle", "AXCheckBox"].contains(role) || ["AXSwitch", "AXToggle"].contains(subrole) {
                let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].compactMap { ax(current, $0) as? String }
                guard labels.contains(where: { EyeApps.compact($0) == request.label }) else {
                    throw HandError(message: EyeRecovery.targetChanged)
                }
                switch request.decision(ax(current, kAXValueAttribute)) {
                case .already: return request.on ? L("이미 켜져 있어요.", "Already on.") : L("이미 꺼져 있어요.", "Already off.")
                case .press: return nil
                case .unknown: throw HandError(message: L("스위치 상태를 확인할 수 없어요.", "Cannot verify switch state."))
                }
            }
            guard let parent = related(current, kAXParentAttribute) else { break }
            current = parent
        }
        return nil
    }

    static func inWebArea(_ element: AXUIElement) -> Bool {
        var node = element
        for _ in 0..<40 {
            guard let parent = related(node, kAXParentAttribute) else { break }
            let role = ax(parent, kAXRoleAttribute) as? String
            if role == "AXWebArea" { return true }
            if role == "AXWindow" { break }
            node = parent
        }
        return false
    }

    /// The address of the page an element is in (its AXWebArea's AXURL), for H3.
    static func webURL(_ element: AXUIElement) -> String? {
        var node = element
        for _ in 0..<40 {
            if ax(node, kAXRoleAttribute) as? String == "AXWebArea" {
                guard let url = ax(node, kAXURLAttribute) else { return nil }
                return (url as? URL)?.absoluteString ?? url as? String
            }
            guard let parent = related(node, kAXParentAttribute), ax(node, kAXRoleAttribute) as? String != "AXWindow" else { return nil }
            node = parent
        }
        return nil
    }

    // H1 · Kamil K9 (fc7ce1a). Decide before sending. Even an AX error can mean
    // the target acted and failed to reply. Never send a second event to find out.
    static func pressOnce(role: String, web: Bool, canPress: Bool, press: () -> Bool, mouse: () throws -> Void) throws {
        if canPress && !(role == "AXRow" && web) {
            guard press() else { throw HandError(message: L("누르기 결과를 확인할 수 없어요. 다시 시도하지 말고 화면을 확인하세요.",
                                                           "Could not confirm the press. Do not retry.")) }
        } else {
            try mouse()
        }
    }

    /// count/flags (H10): a modified or triple click is the mouse's, never AXPress.
    @MainActor static func eyeClick(_ point: CGPoint, element: AXUIElement?, right: Bool, twice: Bool, count: Int? = nil,
                                    flags: CGEventFlags = [], _ session: Session) throws -> String? {
        let clicks = count ?? (twice ? 2 : 1)
        let hit = EyeHands.target(point)?.element
        guard let node = element ?? hit else { throw HandError(message: EyeRecovery.targetChanged) }
        let role = ax(node, kAXRoleAttribute) as? String ?? ""
        let webRow = role == "AXRow" && inWebArea(node)
        var names: CFArray?
        let knownControl = element != nil || pressRoles.contains(uiRoles[role] ?? "") || role == "AXRow"
        let canPress = knownControl && !right && clicks == 1 && flags.isEmpty && !webRow && AXUIElementCopyActionNames(node, &names) == .success
            && (names as? [String])?.contains(kAXPressAction) == true
        try Hands.shared.check(session)
        try requireUncovered(point, in: session, expected: node)
        guard ax(node, kAXEnabledAttribute) as? Bool != false else { throw HandError(message: EyeRecovery.targetChanged) }
        if let note = try checkSwitch(node, request: session.switchRequest) { return note }
        if session.switchRequest != nil, clicks > 1 || right || !flags.isEmpty { throw HandError(message: EyeRecovery.targetChanged) }
        try pressOnce(role: role, web: webRow, canPress: canPress, press: {
            AXUIElementPerformAction(node, kAXPressAction as CFString) == .success
        }, mouse: {
            if element != nil && !webRow && !hits(node, at: point) { throw HandError(message: EyeRecovery.targetChanged) }
            Hands.click(point, right: right, count: clicks, flags: flags)
        })
        return nil
    }

    @MainActor static func clickElement(_ number: Int, kind: String, right: Bool, twice: Bool, count: Int? = nil,
                                        flags: CGEventFlags = [], _ session: Session) async throws -> [String: Any] {
        let clicks = count ?? (twice ? 2 : 1)
        let (element, item, app) = try live(number, session)
        let say = session.speaker
        let action = kind + " " + uiLine(number, UIItem(role: item.role, label: item.label))
        let alert = isInAlert(element)
        let pointRisk: String? = session.singlePress && !right ? frame(element).flatMap {
            riskyAt(CGPoint(x: $0.midX, y: $0.midY))
        } : nil
        let dialogRisk: String? = session.dialogRisk && !right ? riskyDialogButton(item.label, dialog: dialogText(element)) : nil
        let asked = right ? nil : (riskyAlertButton(item.label, inAlert: alert)
            ?? currentLabels(element).lazy.compactMap { riskyAlertButton($0, inAlert: alert) }.first ?? pointRisk ?? dialogRisk)
        let target = try await permit(session, capability: .input, action: action,
                                      verb: { L(subject(say) + " \($0)에서 클릭하려고 해요", "\(say) wants to click in \($0)") },
                                      detail: windowDetail(app), typing: false, risky: asked, resolve: { self.target(app) })
        try Hands.shared.check(session)
        // The button may have changed since the list (or while the card waited): what it says now must not need a card it did not get.
        if !right, asked == nil, currentLabels(element).contains(where: { riskyAlertButton($0, inAlert: alert) != nil }) {
            throw HandError(message: L("#\(number) 요소가 바뀌었어요. mac_ui로 다시 보세요.", "#\(number) has changed. Look again with mac_ui."))
        }
        if session.singlePress {
            guard let box = frame(element) else { throw HandError(message: EyeRecovery.targetChanged) }
            let point = CGPoint(x: box.midX, y: box.midY)
            try await Hands.moveCursor(to: point, session)
            if !right && asked == nil && riskyAt(point) != nil { throw HandError(message: EyeRecovery.targetChanged) }
            if let note = try eyeClick(point, element: element, right: right, twice: twice, count: clicks, flags: flags, session) { return done(note) }
            session.note(action + " · " + target.name)
            return done(action + " · " + target.name)
        }
        // A button's own action needs no mouse and works behind other windows; anything else gets a real click at its center.
        var names: CFArray?
        if !right, clicks == 1, flags.isEmpty, pressRoles.contains(item.role), AXUIElementCopyActionNames(element, &names) == .success,
           (names as? [String])?.contains(kAXPressAction) == true {
            if session.moveDuration > 0, let box = frame(element) {
                try await Hands.moveCursor(to: CGPoint(x: box.midX, y: box.midY), session)
            }
            if session.checkWindows {
                try Hands.shared.check(session)
                guard let box = frame(element) else { throw HandError(message: EyeRecovery.targetChanged) }
                try requireUncovered(CGPoint(x: box.midX, y: box.midY), in: session, expected: element)
            }
            if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
                session.note(action + " · " + target.name)
                return done(action + " · " + target.name)
            }
        }
        let point = try await center(number, element, app, session)
        try await Hands.moveCursor(to: point, session)
        if session.checkWindows { try Hands.shared.check(session) }
        try requireUncovered(point, in: session, expected: element)
        Hands.click(point, right: right, count: clicks, flags: flags)
        session.note(action + " · " + target.name)
        return done(action + " · " + target.name)
    }

    // H10: the pointer on element #N's center, nothing pressed.
    @MainActor static func hoverElement(_ number: Int, _ session: Session) async throws -> [String: Any] {
        let (element, item, app) = try live(number, session)
        let say = session.speaker
        let action = L("마우스 올리기", "Hover") + " " + uiLine(number, UIItem(role: item.role, label: item.label))
        let target = try await permit(session, capability: .input, action: action,
                                      verb: { L(subject(say) + " \($0)에서 마우스를 올리려고 해요", "\(say) wants to hover in \($0)") },
                                      detail: windowDetail(app), typing: false, resolve: { self.target(app) })
        let point = try await center(number, element, app, session)
        try await Hands.moveCursor(to: point, session)
        try Hands.shared.check(session)
        try requireUncovered(point, in: session, expected: element)
        Hands.hover(point)
        session.note(action + " · " + target.name)
        return done(action + " · " + target.name)
    }

    @MainActor static func typeInto(_ number: Int, text: String, clear: Bool, action: String, _ session: Session) async throws -> [String: Any] {
        let (element, item, app) = try live(number, session)
        guard item.role != "password" else {
            throw HandError(message: L("비밀번호 칸에는 입력할 수 없어요. 사용자에게 직접 입력해 달라고 하세요.", "Password fields cannot be typed into. Ask the user to type it themselves."))
        }
        // Only a field: typing "into" a button would click it without card ④.
        guard ["textfield", "textarea", "searchfield", "combobox"].contains(item.role) else {
            throw HandError(message: L("#\(number)은(는) 입력칸이 아니에요. mac_click을 쓰세요.", "#\(number) is not a text field. Use mac_click."))
        }
        let say = session.speaker
        let target = try await permit(session, capability: .input, action: action + " · #\(number)",
                                      verb: { L(subject(say) + " \($0)에 글자를 입력하려고 해요", "\(say) wants to type in \($0)") },
                                      detail: "", typing: false, resolve: { self.target(app) })
        try Hands.shared.check(session)
        // The field gets the focus through Accessibility; if the app refuses, a click on it.
        if let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier {
            app.activate()
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        guard let app, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            throw HandError(message: L("입력할 앱을 앞으로 가져오지 못했어요.", "Could not bring the app forward to type."))
        }
        if AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success {
            let point = try await center(number, element, app, session)
            Hands.click(point, right: false, count: 1)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        try Hands.shared.check(session)
        // Select-all, delete and the keys go only where the focus really is: this field of this app.
        guard focused(element, in: app) else {
            throw HandError(message: L("#\(number)에 커서를 놓지 못했어요. mac_ui로 다시 보세요.", "Could not put the cursor in #\(number). Look again with mac_ui."))
        }
        guard !secureFocus() else {
            throw HandError(message: L("비밀번호 칸에는 입력할 수 없어요. 사용자에게 직접 입력해 달라고 하세요.", "Password fields cannot be typed into. Ask the user to type it themselves."))
        }
        if clear, let all = Hands.combo("cmd+a") {
            Hands.press(all.key, flags: all.flags)
            Hands.press(CGKeyCode(51), flags: [])   // delete
        }
        try await Hands.type(text, session)
        session.note(action + " · #\(number) · " + target.name)
        return done(action + " · #\(number) · " + target.name)
    }

    @MainActor private static func focused(_ element: AXUIElement, in app: NSRunningApplication) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var value: CFTypeRef?, pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID(), AXUIElementGetPid(value as! AXUIElement, &pid) == .success,
              pid == app.processIdentifier else { return false }
        return CFEqual(value, element) || attributes(element)[kAXFocusedAttribute] as? Bool == true
    }

    // MARK: Text in a capture (Vision, on this Mac)

    static func recognizeText(_ image: CGImage) async throws -> [(text: String, box: CGRect)] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            let width = CGFloat(image.width), height = CGFloat(image.height)
            return (request.results ?? []).compactMap { observation -> (text: String, box: CGRect)? in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                let b = observation.boundingBox   // normalized, bottom-left origin
                return (text, CGRect(x: b.minX * width, y: (1 - b.maxY) * height, width: b.width * width, height: b.height * height))
            }
        }.value
    }

    // MARK: mac_run

    // Steps one after another through the same checks and cards as alone; the first failure stops the rest.
    @MainActor static func run(_ arguments: [String: Any], scope: UUID?) async -> [String: Any] {
        guard let session = scope.flatMap(session), !session.stopped else { return failure(L("이 답의 맥 조작이 끝났어요.", "Mac control for this answer has ended.")) }
        guard allowed("mac_run", session.account) else { return failure(L("이 AI는 이 기능이 꺼져 있어요(AI별 설정).", "This AI has this feature off (AI Settings).")) }
        let steps: [(tool: String, arguments: [String: Any])]
        do { steps = try runSteps(arguments["steps"]) } catch { return failure((error as? HandError)?.message ?? "steps") }
        let started = Date()
        // The final changes are counted from before the run, even when a mac_wait step read the screen in between.
        let baseline = (shown: session.ui.shown, place: session.ui.place)
        var lines: [String] = [], failed = false
        for (index, step) in steps.enumerated() {
            let left = steps.count > index + 1 ? L(" \(index + 2)~\(steps.count)단계는 안 했어요.", " Steps \(index + 2)–\(steps.count) were not run.") : ""
            if Task.isCancelled || session.stopped { lines.append("\(index + 1). " + L("멈춤", "stopped")); failed = true; break }
            // A card may still wait its full time: start no step that could outlast the app's wait.
            if Date().timeIntervalSince(started) > runBudget - approvalWait - 40 {
                lines.append(L("시간 한도: \(index + 1)~\(steps.count)단계는 안 했어요. 새 mac_run으로 이어 가세요.",
                               "Time limit: steps \(index + 1)–\(steps.count) were not run. Continue with a new mac_run."))
                failed = true; break
            }
            guard allowed(step.tool, session.account) else {
                lines.append("\(index + 1). \(step.tool): " + L("이 AI는 이 기능이 꺼져 있어요(AI별 설정).", "this AI has this feature off (AI Settings).") + left)
                failed = true; break
            }
            let begun = Date()
            let result = await perform(step.tool, step.arguments, scope: scope)
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            let ok = result["isError"] as? Bool != true
            lines.append("\(index + 1). \(ok ? "ok" : L("실패", "failed")) · \(step.tool) · \(text.split(separator: "\n").first ?? "") (\(seconds(begun)))")
            if !ok { if !left.isEmpty { lines.append(left.trimmingCharacters(in: .whitespaces)) }; failed = true; break }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        lines.append(L("전체 ", "Total ") + seconds(started))
        // What the screen looks like now, as changes since the last list.
        if AICapabilities.rule(session.account, .screen) == .on, AXIsProcessTrusted(), !session.stopped,
           let app = uiTarget(nil), let snapshot = readWindow(app) {
            session.ui.shown = baseline.shown
            session.ui.place = baseline.place
            lines.append("")
            lines.append(record(snapshot, session.ui, full: false))
        }
        let result = done(lines.joined(separator: "\n"))
        return failed ? result.merging(["isError": true]) { $1 } : result
    }
}

/// H11 · Kamil K11: watches Accessibility notifications on the front app while Eye waits for an action or window to
/// settle. Scheduled only on the main run loop; always `stop()` before releasing.
@MainActor final class MacAXObserver {
    nonisolated static let notifications: [String] = [
        kAXValueChangedNotification,
        kAXFocusedUIElementChangedNotification,
        kAXLayoutChangedNotification,
        kAXCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXTitleChangedNotification,
    ]

    private var observer: AXObserver?
    private(set) var watchedPID: pid_t = 0
    private(set) var eventTimes: [TimeInterval] = []

    @discardableResult
    func watch(pid: pid_t) -> Bool {
        if pid == watchedPID, observer != nil { return true }
        stop()
        guard pid > 0, AXIsProcessTrusted() else { return false }
        var created: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, refcon in
            guard let refcon else { return }
            let box = Unmanaged<MacAXObserver>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { box.record(ProcessInfo.processInfo.systemUptime) }
        }, &created)
        guard status == .success, let created else { return false }
        let root = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var added = false
        for name in Self.notifications {
            if AXObserverAddNotification(created, root, name as CFString, refcon) == .success { added = true }
        }
        guard added else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        observer = created
        watchedPID = pid
        return true
    }

    func record(_ at: TimeInterval) {
        eventTimes.append(at)
    }

    func stop() {
        guard let observer else { watchedPID = 0; return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
        watchedPID = 0
    }

    deinit {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
}
