import AppKit
import ApplicationServices
import Foundation
import ImageIO
import AILocalization

// Eye of Providence's numbered screen targets (W4): reads interactive Accessibility elements from the front window off
// the main thread (0.4 s budget, so the UI never stalls), falls back to Vision OCR only when AX exposes almost nothing,
// ranks and trims to at most 25 numbered marks (#1..#25), and formats them as text lines with 0..1000 display boxes.
// No badges are drawn onto screenshots so W11's vision KV cache remains reusable.
public struct EyeMark: Equatable {
    public enum Source: Equatable { case ax, ocr }
    public let number: Int
    public let role: String
    public let label: String
    public let value: String?
    public let box: CGRect             // display-global points
    public let source: Source
    public let dateRank: Double?       // higher = newer, parsed from row/mail date strings when present
    let element: AXUIElement?

    public static func == (lhs: EyeMark, rhs: EyeMark) -> Bool {
        lhs.number == rhs.number && lhs.role == rhs.role && lhs.label == rhs.label
            && lhs.value == rhs.value && lhs.box == rhs.box && lhs.source == rhs.source && lhs.dateRank == rhs.dateRank
    }

    public init(number: Int, role: String, label: String, value: String? = nil, box: CGRect,
                source: Source = .ax, dateRank: Double? = nil) {
        self.number = number; self.role = role; self.label = label; self.value = value
        self.box = box; self.source = source; self.dateRank = dateRank; self.element = nil
    }

    init(number: Int, role: String, label: String, value: String? = nil, box: CGRect,
         source: Source, dateRank: Double? = nil, element: AXUIElement?) {
        self.number = number; self.role = role; self.label = label; self.value = value
        self.box = box; self.source = source; self.dateRank = dateRank; self.element = element
    }
}

public struct EyeMarkSnapshot: Equatable {
    public let appBundle: String
    public let appPID: pid_t
    public let display: CGRect
    public let marks: [EyeMark]

    public init(appBundle: String, appPID: pid_t, display: CGRect, marks: [EyeMark]) {
        self.appBundle = appBundle; self.appPID = appPID; self.display = display; self.marks = marks
    }

    public func mark(_ number: Int) -> EyeMark? { marks.first { $0.number == number } }
}

public enum EyeMarks {
    public static let maxCount = 25
    public static let readBudget: TimeInterval = 0.4

    static let interactiveRoles: Set<String> = [
        "button", "checkbox", "radio", "popup", "menubutton", "menuitem", "menu", "link",
        "disclosure", "switch", "toggle", "tab", "textfield", "textarea", "searchfield", "combobox", "slider", "row", "cell"
    ]

    // MARK: Live collection (off main thread, 0.4 s cap)

    public static func collect(display: CGRect, goal: String = "", png: Data? = nil) async -> EyeMarkSnapshot? {
        let info: (pid: pid_t, bundle: String)? = await MainActor.run {
            guard AXIsProcessTrusted(),
                  let front = NSWorkspace.shared.frontmostApplication,
                  EyeHands.allowedApp(front.bundleIdentifier) else { return nil }
            return (front.processIdentifier, front.bundleIdentifier ?? "")
        }
        guard let info else { return nil }
        var raw = await Task.detached(priority: .userInitiated) {
            Self.readAX(pid: info.pid, display: display, budget: Self.readBudget)
        }.value
        // Fall back to Vision OCR only when AX exposes almost no interactive elements (e.g. canvas/game/Electron).
        if raw.count < 3, let png,
           let src = CGImageSourceCreateWithData(png as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let ocrLines = try? await MacControl.recognizeText(cg) {
            let sx = display.width / max(1, CGFloat(cg.width))
            let sy = display.height / max(1, CGFloat(cg.height))
            for line in ocrLines {
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let globalBox = CGRect(x: display.minX + line.box.minX * sx, y: display.minY + line.box.minY * sy,
                                       width: line.box.width * sx, height: line.box.height * sy)
                guard display.intersects(globalBox) else { continue }
                let dup = raw.contains { $0.label.lowercased() == text.lowercased() && $0.box.intersects(globalBox.insetBy(dx: -8, dy: -8)) }
                if !dup {
                    raw.append(EyeMark(number: 0, role: "text", label: text, value: nil, box: globalBox,
                                       source: .ocr, dateRank: Self.parseDateRank(text), element: nil))
                }
            }
        }
        let chosen = select(raw, goal: goal, display: display, limit: maxCount)
        return EyeMarkSnapshot(appBundle: info.bundle, appPID: info.pid, display: display, marks: chosen)
    }

    private static let axAttrs = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        "AXPlaceholderValue", kAXHelpAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute
    ] as [String]

    private static func readAX(pid: pid_t, display: CGRect, budget: TimeInterval) -> [EyeMark] {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.15)
        var win: AXUIElement?
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, attr as CFString, &ref) == .success, let ref,
               CFGetTypeID(ref) == AXUIElementGetTypeID() { win = (ref as! AXUIElement); break }
        }
        if win == nil {
            var refs: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &refs) == .success,
               let first = (refs as? [AXUIElement])?.first { win = first }
        }
        guard let window = win else { return [] }
        let deadline = Date().addingTimeInterval(budget)
        var out: [EyeMark] = []
        var visited = 0

        func attrs(_ el: AXUIElement) -> [String: Any] {
            AXUIElementSetMessagingTimeout(el, 0.12)
            var arr: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, axAttrs as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &arr) == .success,
                  let list = arr as? [Any], list.count == axAttrs.count else { return [:] }
            var map: [String: Any] = [:]
            for (k, v) in zip(axAttrs, list) {
                let ref = v as CFTypeRef
                if CFGetTypeID(ref) == AXValueGetTypeID() && AXValueGetType(ref as! AXValue) == .axError { continue }
                map[k] = v
            }
            return map
        }

        func boxOf(_ map: [String: Any]) -> CGRect? {
            guard let pRef = map[kAXPositionAttribute], let sRef = map[kAXSizeAttribute] else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            guard AXValueGetValue(pRef as! AXValue, .cgPoint, &p), AXValueGetValue(sRef as! AXValue, .cgSize, &s) else { return nil }
            return CGRect(origin: p, size: s)
        }

        func rowSummary(_ children: [AXUIElement], depth: Int) -> String {
            guard depth < 3 else { return "" }
            var pieces: [String] = []
            for child in children.prefix(8) {
                if Date() >= deadline { break }
                let m = attrs(child)
                for k in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                    if let s = m[k] as? String {
                        let c = MacControl.clip(s)
                        if !c.isEmpty && !pieces.contains(c) { pieces.append(c) }
                    }
                }
                if pieces.count < 4, let kids = m[kAXChildrenAttribute] as? [AXUIElement], !kids.isEmpty {
                    let sub = rowSummary(kids, depth: depth + 1)
                    if !sub.isEmpty { pieces.append(sub) }
                }
            }
            return MacControl.clip(pieces.joined(separator: " · "))
        }

        func walk(_ el: AXUIElement, depth: Int) {
            guard visited < 1500, out.count < 160, Date() < deadline, depth <= 24 else { return }
            visited += 1
            let m = attrs(el)
            let role = m[kAXRoleAttribute] as? String ?? ""
            let enabled = m[kAXEnabledAttribute] as? Bool
            if enabled == false { return }
            let kids = m[kAXChildrenAttribute] as? [AXUIElement] ?? []

            if role == "AXRow" || role == "AXOutlineRow" || role == "AXCell" {
                if let b = boxOf(m), b.width > 4, b.height > 4, display.intersects(b) {
                    let direct = [m[kAXTitleAttribute], m[kAXDescriptionAttribute], m[kAXValueAttribute]]
                        .compactMap { $0 as? String }.map(MacControl.clip).first { !$0.isEmpty }
                    let label = direct ?? rowSummary(kids, depth: 0)
                    if !label.isEmpty {
                        out.append(EyeMark(number: 0, role: role == "AXCell" ? "cell" : "row", label: label, value: nil,
                                           box: b, source: .ax, dateRank: Self.parseDateRank(label), element: el))
                    }
                }
            } else if let item = MacControl.uiItem(role: role, subrole: m[kAXSubroleAttribute] as? String,
                                                   title: m[kAXTitleAttribute] as? String,
                                                   description: m[kAXDescriptionAttribute] as? String,
                                                   value: m[kAXValueAttribute],
                                                   placeholder: m["AXPlaceholderValue"] as? String,
                                                   help: m[kAXHelpAttribute] as? String,
                                                   enabled: enabled, focused: m[kAXFocusedAttribute] as? Bool,
                                                   selected: m[kAXSelectedAttribute] as? Bool),
                      interactiveRoles.contains(item.role),
                      let b = boxOf(m), b.width > 2, b.height > 2, display.intersects(b) {
                let label = item.label.isEmpty ? (item.value ?? item.role) : item.label
                out.append(EyeMark(number: 0, role: item.role, label: label, value: item.value, box: b,
                                   source: .ax, dateRank: Self.parseDateRank(label + " " + (item.value ?? "")), element: el))
            }

            for child in kids {
                guard Date() < deadline, visited < 1500 else { return }
                walk(child, depth: depth + 1)
            }
        }
        walk(window, depth: 0)
        return out
    }

    // MARK: Pure selection, formatting, direct match and newest-row ranking (tested)

    /// Filters to visible display items, scores by relevance to `goal`, caps at `limit` (25), sorts in reading order,
    /// and assigns #1..#N.
    public static func select(_ candidates: [EyeMark], goal: String, display: CGRect, limit: Int = maxCount) -> [EyeMark] {
        let visible = candidates.filter { !$0.label.isEmpty && $0.box.width > 1 && $0.box.height > 1 && display.intersects($0.box) }
        let tokens = goal.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 }
        let wantsNewest = ["최신", "최근", "방금", "latest", "newest", "most recent"].contains { goal.lowercased().contains($0) }
        let ranked = visible.enumerated().sorted { a, b in
            let sa = score(a.element, tokens: tokens, wantsNewest: wantsNewest)
            let sb = score(b.element, tokens: tokens, wantsNewest: wantsNewest)
            if sa != sb { return sa > sb }
            return a.offset < b.offset
        }
        let kept = Array(ranked.prefix(limit).map(\.element)).sorted { a, b in
            if abs(a.box.minY - b.box.minY) > 8 { return a.box.minY < b.box.minY }
            return a.box.minX < b.box.minX
        }
        return kept.enumerated().map { i, m in
            EyeMark(number: i + 1, role: m.role, label: m.label, value: m.value, box: m.box,
                    source: m.source, dateRank: m.dateRank, element: m.element)
        }
    }

    private static func score(_ mark: EyeMark, tokens: [String], wantsNewest: Bool) -> Double {
        var s: Double = mark.source == .ax ? 10 : 4
        if MacControl.pressRoles.contains(mark.role) { s += 5 }
        else if ["textfield", "textarea", "searchfield", "combobox"].contains(mark.role) { s += 4 }
        else if mark.role == "row" || mark.role == "cell" { s += 3 }
        let lower = mark.label.lowercased()
        for t in tokens where lower.contains(t) { s += 20 }
        if wantsNewest, let rank = mark.dateRank { s += 15 + rank / 1e12 }
        return s
    }

    /// Text lines for the model prompt: `#7 button "Send" [x1,y1,x2,y2]` (0..1000 of display).
    public static func promptLines(_ snapshot: EyeMarkSnapshot) -> String {
        guard !snapshot.marks.isEmpty, snapshot.display.width > 0, snapshot.display.height > 0 else { return "" }
        let d = snapshot.display
        func norm(_ v: CGFloat, _ minV: CGFloat, _ span: CGFloat) -> Int {
            max(0, min(1000, Int(((v - minV) / span * 1000).rounded())))
        }
        let newest = newestRow(in: snapshot.marks)?.number
        let lines = snapshot.marks.map { m -> String in
            let x1 = norm(m.box.minX, d.minX, d.width)
            let y1 = norm(m.box.minY, d.minY, d.height)
            let x2 = norm(m.box.maxX, d.minX, d.width)
            let y2 = norm(m.box.maxY, d.minY, d.height)
            let tag = m.number == newest ? " (newest)" : ""
            return "#\(m.number) \(m.role) \"\(MacControl.clip(m.label))\" [\(x1),\(y1),\(x2),\(y2)]\(tag)"
        }
        return "Numbered controls on screen (prefer {\"action\": \"click\", \"mark\": N}):\n" + lines.joined(separator: "\n")
    }

    /// Direct rule match for a spoken click label: exact match first (must be unique), then loose match (contains /
    /// Jamo distance <= 1) ONLY when not risky and strictly unique.
    public static func directMatch(label: String, in marks: [EyeMark]) -> EyeMark? {
        let key = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let compactKey = EyeApps.compact(key)
        guard !compactKey.isEmpty else { return nil }
        let clickable = marks.filter { $0.source == .ax }

        // 1. Exact match (case & spacing insensitive).
        let exacts = clickable.filter { EyeApps.compact($0.label) == compactKey || $0.label.lowercased() == key }
        if exacts.count == 1 { return exacts[0] }
        if exacts.count > 1 { return nil }

        // 2. Loose match: forbidden on risky buttons or 1-char labels, and must have strictly one candidate.
        guard compactKey.count >= 2, MacControl.risky(label) == nil else { return nil }
        let safe = clickable.filter { MacControl.risky($0.label) == nil }

        let contains = safe.filter {
            let c = EyeApps.compact($0.label)
            return c.contains(compactKey) || (c.count >= 2 && compactKey.contains(c))
        }
        if contains.count == 1 { return contains[0] }
        if contains.count > 1 { return nil }

        let needle = EyeApps.decompose(compactKey)
        guard needle.count >= 3 else { return nil }
        let near = safe.filter { m in
            let hay = EyeApps.decompose(EyeApps.compact(m.label))
            return abs(hay.count - needle.count) <= 1 && EyeApps.editDistance(needle, hay) <= 1
        }
        return near.count == 1 ? near[0] : nil
    }

    /// Picks the newest row/cell using parsed dates rather than visual top-to-bottom order.
    public static func newestRow(in marks: [EyeMark]) -> EyeMark? {
        let dated = marks.filter { ($0.role == "row" || $0.role == "cell") && $0.dateRank != nil }
        return dated.max { ($0.dateRank ?? -.infinity) < ($1.dateRank ?? -.infinity) }
    }

    /// Extracts a comparable recency rank from Korean/English date or time strings in a list item; nil when none found.
    /// Higher rank = more recent (YYYYMMDDHHMM scale, with relative keywords "방금/오늘/어제" anchored above calendar dates
    /// or to `now`).
    public static func parseDateRank(_ text: String, now: Date = Date()) -> Double? {
        let lower = text.lowercased()
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let curY = comps.year ?? 2026, curM = comps.month ?? 12, curD = comps.day ?? 22
        func pack(_ y: Int, _ m: Int, _ d: Int, _ hh: Int, _ mm: Int) -> Double {
            Double(y) * 1e8 + Double(m) * 1e6 + Double(d) * 1e4 + Double(hh) * 100 + Double(mm)
        }
        // Explicit YYYY-MM-DD or YYYY.MM.DD or YYYY/MM/DD (with optional HH:MM)
        if let r = text.range(of: #"(20\d{2})[-./](\d{1,2})[-./](\d{1,2})"#, options: .regularExpression) {
            let parts = text[r].split { "-./".contains($0) }.compactMap { Int($0) }
            if parts.count == 3 {
                let hm = extractTime(text) ?? (0, 0)
                return pack(parts[0], parts[1], parts[2], hm.0, hm.1)
            }
        }
        // Relative: 방금 / just now
        if lower.contains("방금") || lower.contains("just now") {
            return pack(curY, curM, curD, comps.hour ?? 23, comps.minute ?? 59) + 0.5
        }
        // Relative: 오늘 / today
        if lower.contains("오늘") || lower.contains("today") {
            let hm = extractTime(text) ?? (comps.hour ?? 12, comps.minute ?? 0)
            return pack(curY, curM, curD, hm.0, hm.1)
        }
        // Relative: 어제 / yesterday
        if lower.contains("어제") || lower.contains("yesterday") {
            let yest = cal.date(byAdding: .day, value: -1, to: now) ?? now
            let yc = cal.dateComponents([.year, .month, .day], from: yest)
            let hm = extractTime(text) ?? (12, 0)
            return pack(yc.year ?? curY, yc.month ?? curM, yc.day ?? curD, hm.0, hm.1)
        }
        // Korean M월 D일
        if let r = text.range(of: #"(\d{1,2})\s*월\s*(\d{1,2})\s*일"#, options: .regularExpression) {
            let nums = text[r].split { !$0.isNumber }.compactMap { Int($0) }
            if nums.count == 2 {
                let hm = extractTime(text) ?? (0, 0)
                return pack(curY, nums[0], nums[1], hm.0, hm.1)
            }
        }
        // Short MM/DD (not part of YYYY/MM/DD)
        if let r = text.range(of: #"\b(\d{1,2})/(\d{1,2})\b"#, options: .regularExpression) {
            let nums = text[r].split(separator: "/").compactMap { Int($0) }
            if nums.count == 2, (1...12).contains(nums[0]), (1...31).contains(nums[1]) {
                let hm = extractTime(text) ?? (0, 0)
                return pack(curY, nums[0], nums[1], hm.0, hm.1)
            }
        }
        // Time only (HH:MM, 오전/오후, AM/PM) → today
        if let hm = extractTime(text) {
            return pack(curY, curM, curD, hm.0, hm.1)
        }
        return nil
    }

    private static func extractTime(_ text: String) -> (Int, Int)? {
        guard let r = text.range(of: #"(\d{1,2}):(\d{2})"#, options: .regularExpression) else { return nil }
        let nums = text[r].split(separator: ":").compactMap { Int($0) }
        guard nums.count == 2, (0...23).contains(nums[0]), (0...59).contains(nums[1]) else { return nil }
        var h = nums[0]
        let lower = text.lowercased()
        let pm = lower.contains("오후") || lower.contains("pm")
        let am = lower.contains("오전") || lower.contains("am")
        if pm && h < 12 { h += 12 }
        if am && h == 12 { h = 0 }
        return (h, nums[1])
    }
}
