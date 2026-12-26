import AppKit
import ApplicationServices
import Foundation
import ImageIO
import AILocalization

// Eye of Providence's numbered screen targets (W4): reads interactive Accessibility elements from the front window off
// the main thread (0.4 s budget, so the UI never stalls), adds Vision OCR text when AX exposes almost nothing or nothing
// the goal names (web pages and Electron apps often hide their controls from AX), ranks them by the goal's words and
// their Korean/English UI synonyms, trims to at most `limit` numbered marks (25 for the local model, whose prompt grows
// every step; 60 for a cloud model, which picks numbers far better than it points), and formats them as text lines with
// 0..1000 display boxes.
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
    static let maxOverflowBatches = 3
    static let maxRawAX = 240

    static let interactiveRoles: Set<String> = [
        "button", "checkbox", "radio", "popup", "menubutton", "menuitem", "menu", "link",
        "disclosure", "switch", "toggle", "tab", "textfield", "textarea", "searchfield", "combobox", "slider", "row", "cell"
    ]
    static let textFieldRoles: Set<String> = [
        "textfield", "textarea", "searchfield", "combobox",
        "axtextfield", "axtextarea", "axsearchfield", "axcombobox",
        "input", "email", "tel", "url", "search"
    ]

    // MARK: Live collection (off main thread, 0.4 s cap)

    /// `unnamed`: read the text too when no AX label has the goal's words (the cloud model's steps take seconds anyway;
    /// the local model's take a quarter of one, so it reads text only when AX shows almost nothing).
    public static func collect(display: CGRect, goal: String = "", png: Data? = nil, limit: Int = maxCount, unnamed: Bool = false) async -> EyeMarkSnapshot? {
        await collectBatches(display: display, goal: goal, png: png, limit: limit, unnamed: unnamed, maxOverflow: 0).first
    }

    /// V4: collects ranked mark batches (batch 0 + up to `maxOverflow` extra batches of `limit` each).
    static func collectBatches(display: CGRect, goal: String = "", png: Data? = nil, limit: Int = maxCount,
                               unnamed: Bool = false, maxOverflow: Int = maxOverflowBatches) async -> [EyeMarkSnapshot] {
        guard let rawResult = await collectRawAX(display: display) else { return [] }
        let raw = await supplementOCR(rawResult.raw, display: display, goal: goal, png: png, unnamed: unnamed)
        return makeSnapshots(raw: raw, bundle: rawResult.bundle, pid: rawResult.pid, display: display,
                             goal: goal, limit: limit, maxOverflow: maxOverflow)
    }

    /// V3: AX-only collection (can run concurrently with settle and screen capture before `png` exists).
    static func collectRawAX(display: CGRect) async -> (pid: pid_t, bundle: String, raw: [EyeMark])? {
        let info: (pid: pid_t, bundle: String)? = await MainActor.run {
            guard AXIsProcessTrusted(),
                  let front = NSWorkspace.shared.frontmostApplication,
                  EyeHands.allowedApp(front.bundleIdentifier) else { return nil }
            return (front.processIdentifier, front.bundleIdentifier ?? "")
        }
        guard let info else { return nil }
        let raw = await Task.detached(priority: .userInitiated) {
            Self.readAX(pid: info.pid, display: display, budget: Self.readBudget)
        }.value
        return (info.pid, info.bundle, raw)
    }

    /// V3: optional OCR pass once the settled PNG is ready (only when AX exposed almost nothing or missed the goal words).
    static func supplementOCR(_ initial: [EyeMark], display: CGRect, goal: String, png: Data?, unnamed: Bool) async -> [EyeMark] {
        var raw = initial
        if needsOCR(raw, goal: unnamed ? goal : ""), let png,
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
        return raw
    }

    static func makeSnapshots(raw: [EyeMark], bundle: String, pid: pid_t, display: CGRect,
                              goal: String, limit: Int, maxOverflow: Int = maxOverflowBatches) -> [EyeMarkSnapshot] {
        let grouped = batches(raw, goal: goal, display: display, limit: limit, maxOverflow: maxOverflow)
        if grouped.isEmpty {
            return [EyeMarkSnapshot(appBundle: bundle, appPID: pid, display: display, marks: [])]
        }
        return grouped.map { EyeMarkSnapshot(appBundle: bundle, appPID: pid, display: display, marks: $0) }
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
            guard visited < 1500, out.count < Self.maxRawAX, Date() < deadline, depth <= 24 else { return }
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

    // MARK: Pure selection, V4 request-word ranking, overflow batches, formatting, direct match and newest-row ranking (tested)

    /// V4 · Kamil ScreenCandidates: ranks candidates by request words (exact +10, similar +6, stem +3, text field +2,
    /// on-screen first) and splits them into the first batch of `limit` plus up to `maxOverflow` (3) overflow batches.
    static func batches(_ candidates: [EyeMark], goal: String, display: CGRect, limit: Int = maxCount,
                        maxOverflow: Int = maxOverflowBatches) -> [[EyeMark]] {
        guard limit > 0 else { return [] }
        let usable = candidates.filter { !$0.label.isEmpty && $0.box.width > 1 && $0.box.height > 1 }
        guard !usable.isEmpty else { return [] }
        let taskWords = Set(rankTokens(goal))
        let taskSynonymGroups = synonymGroupIndices(for: goal, tokens: taskWords)
        let wantsNewest = ["최신", "최근", "방금", "latest", "newest", "most recent"].contains { goal.lowercased().contains($0) }
        let ranked = usable.enumerated().map { idx, mark -> (index: Int, score: Double, onScreen: Bool, ax: Bool, mark: EyeMark) in
            let onScreen = display.isEmpty || display.intersects(mark.box)
            var s = Double(rankScore(mark, taskWords: taskWords, taskSynonymGroups: taskSynonymGroups))
            if wantsNewest, let rank = mark.dateRank { s += 15 + rank / 1e12 }
            return (idx, s, onScreen, mark.source == .ax, mark)
        }.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.onScreen != b.onScreen { return a.onScreen && !b.onScreen }
            if a.ax != b.ax { return a.ax && !b.ax }
            return a.index < b.index
        }.map(\.mark)

        let totalBatches = max(1, 1 + max(0, maxOverflow))
        var out: [[EyeMark]] = []
        var offset = 0
        while offset < ranked.count && out.count < totalBatches {
            let end = min(ranked.count, offset + limit)
            let slice = ranked[offset..<end].enumerated().map { i, m in
                EyeMark(number: i + 1, role: m.role, label: m.label, value: m.value, box: m.box,
                        source: m.source, dateRank: m.dateRank, element: m.element)
            }
            out.append(slice)
            offset = end
        }
        return out
    }

    /// Filters to valid items, ranks by V4 request-word relevance (on-screen first), caps at `limit` (25),
    /// and assigns #1..#N.
    public static func select(_ candidates: [EyeMark], goal: String, display: CGRect, limit: Int = maxCount) -> [EyeMark] {
        batches(candidates, goal: goal, display: display, limit: limit, maxOverflow: 0).first ?? []
    }

    /// V4 · Kamil ScreenCandidates scoring: exact word overlap +10, similar word +6, stem +3, text field +2.
    static func rankScore(_ mark: EyeMark, taskWords: Set<String>, taskSynonymGroups: Set<Int>) -> Int {
        var s = 0
        if !taskWords.isEmpty {
            let labelWords = Set(rankTokens(mark.label + (mark.value.map { " " + $0 } ?? "")))
            for word in labelWords {
                if taskWords.contains(word) {
                    s += 10
                } else if !wordSynonymGroups(word).isDisjoint(with: taskSynonymGroups) {
                    s += 6
                } else if hasStemOverlap(word, in: taskWords) {
                    s += 3
                }
            }
        }
        if isTextField(mark.role) { s += 2 }
        return s
    }

    static func isTextField(_ role: String) -> Bool {
        textFieldRoles.contains(role.lowercased())
    }

    // Words that carry no target: fillers and verbs of a spoken/typed request (Kamil rankingStopWords + Korean).
    static let fillers: Set<String> = [
        "눌러", "눌러줘", "클릭", "클릭해", "클릭해줘", "선택", "선택해", "선택해줘", "열어", "열어줘", "해줘", "해",
        "버튼", "버튼을", "칸을", "항목을", "좀", "그거", "저거", "이거", "관련", "현재", "있는", "하는", "입력할", "고르는",
        "click", "press", "tap", "open", "select", "focus", "jump", "go", "run", "using", "the", "a", "an", "to", "of",
        "in", "on", "for", "and", "it", "me", "this", "that", "with", "is", "at", "about", "from", "into", "than", "who",
        "rather", "button", "field", "pane", "section", "please"
    ]
    static func words(_ goal: String) -> [String] {
        goal.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 2 && !fillers.contains($0) }
    }

    /// Tokenizes into lowercase words and separates letter/number runs ("1042번의" -> ["1042", "번의"]), dropping stop words.
    static func rankTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var cur = ""
        var curIsDigit: Bool? = nil
        func flush() {
            if !cur.isEmpty {
                let keep = (curIsDigit == true) ? cur.count >= 1 : cur.count >= 2
                if keep && !fillers.contains(cur) { tokens.append(cur) }
                cur = ""
            }
            curIsDigit = nil
        }
        for ch in text.lowercased() {
            if ch.isNumber {
                if curIsDigit == false { flush() }
                curIsDigit = true
                cur.append(ch)
            } else if ch.isLetter {
                if curIsDigit == true { flush() }
                curIsDigit = false
                cur.append(ch)
            } else {
                flush()
            }
        }
        flush()
        return tokens
    }

    private static func hasStemOverlap(_ word: String, in taskWords: Set<String>) -> Bool {
        let minLen = word.unicodeScalars.allSatisfy(\.isASCII) ? 4 : 2
        guard word.count >= minLen else { return false }
        return taskWords.contains { tw in
            let twMin = tw.unicodeScalars.allSatisfy(\.isASCII) ? 4 : 2
            guard tw.count >= twMin else { return false }
            return tw.hasPrefix(word) || word.hasPrefix(tw)
        }
    }

    // Common UI words in Korean and English (Kamil ScreenCandidates.swift controlSynonyms + existing bilingual UI pairs).
    static let synonymGroups: [[String]] = [
        ["보내기", "전송", "send", "submit"], ["검색", "찾기", "search", "find", "lookup"], ["저장", "save", "download", "downloads", "다운로드"],
        ["닫기", "close", "dismiss"], ["열기", "open"], ["새로고침", "refresh", "reload"],
        ["설정", "환경설정", "settings", "preferences", "options", "configuration"],
        ["취소", "cancel", "decline", "reject", "deny", "거부"],
        ["확인", "ok", "confirm", "accept", "agree", "allow", "동의", "허용", "예"],
        ["삭제", "지우기", "제거", "delete", "remove", "trash", "discard", "erase", "bin"],
        ["다음", "next", "continue", "proceed", "forward", "계속", "앞으로"],
        ["이전", "previous", "prev", "back", "뒤로"],
        ["복사", "copy"], ["붙여넣기", "paste"], ["잘라내기", "cut"],
        ["로그인", "sign in", "log in", "login", "signin"], ["로그아웃", "sign out", "log out", "logout", "signout"],
        ["공유", "share", "export"], ["답장", "reply"], ["전달", "forward"],
        ["새로 만들기", "새로만들기", "new", "create", "add", "compose", "추가", "작성"],
        ["편집", "수정", "edit", "modify", "change", "rename"],
        ["업로드", "upload"], ["재생", "play", "resume"], ["일시정지", "pause", "stop"], ["메뉴", "menu"], ["홈", "home"],
        ["파일", "file"], ["보기", "view"], ["도움말", "help", "support"], ["창", "window"], ["탭", "tab"], ["주소", "address", "url"],
        ["받은편지함", "받은 편지함", "inbox", "mail", "email", "message", "messages", "메일", "이메일", "메시지"],
        ["보낸편지함", "sent"], ["첨부", "attach"], ["완료", "done"], ["아니요", "no"],
        ["알림", "notifications"], ["프로필", "profile", "account", "계정"], ["목록", "list"], ["더보기", "more"], ["필터", "filter"],
        ["정렬", "sort"], ["인쇄", "print"], ["실행 취소", "undo"], ["다시 실행", "redo"],
        ["즐겨찾기", "favorites", "favorite", "favourite", "bookmark", "star", "like"],
        ["구매", "결제", "주문", "buy", "purchase", "checkout", "order"],
        ["장바구니", "cart", "basket", "bag"],
        ["사진", "이미지", "photo", "picture", "image"],
    ]

    private static let synonymIndex: [String: Set<Int>] = {
        var map: [String: Set<Int>] = [:]
        for (idx, group) in synonymGroups.enumerated() {
            for term in group {
                for tok in term.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) where !tok.isEmpty {
                    map[tok, default: []].insert(idx)
                }
            }
        }
        return map
    }()

    private static func wordSynonymGroups(_ word: String) -> Set<Int> {
        if let exact = synonymIndex[word] { return exact }
        guard !word.unicodeScalars.allSatisfy(\.isASCII), word.count >= 2 else { return [] }
        var out: Set<Int> = []
        for (term, groups) in synonymIndex where !term.unicodeScalars.allSatisfy(\.isASCII) && term.count >= 2 {
            if word.hasPrefix(term) || term.hasPrefix(word) { out.formUnion(groups) }
        }
        return out
    }

    private static func synonymGroupIndices(for goal: String, tokens: Set<String>) -> Set<Int> {
        var groups: Set<Int> = []
        for tok in tokens { groups.formUnion(wordSynonymGroups(tok)) }
        let lower = goal.lowercased()
        for (idx, group) in synonymGroups.enumerated() where group.contains(where: { $0.contains(" ") && lower.contains($0) }) {
            groups.insert(idx)
        }
        return groups
    }

    /// The other-language words for the UI words the goal says (lowercased); empty when it says none.
    static func synonyms(_ goal: String) -> [String] {
        let lower = goal.lowercased()
        let said = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        var out: [String] = []
        for group in synonymGroups where group.contains(where: { word in
            // English words whole ("tab" is not in "table"); Korean inside a word ("검색창에"), but one letter ("창", "예") whole.
            word.contains(" ") ? lower.contains(word) : word.unicodeScalars.allSatisfy(\.isASCII) || word.count < 2 ? said.contains(word) : lower.contains(word)
        }) {
            out += group.filter { !lower.contains($0) }
        }
        return out
    }

    /// Whether to read the screen's text too: AX shows almost nothing, or the goal names a control and no AX label has
    /// its words or their synonyms (a web page or an Electron app that hides it from AX).
    static func needsOCR(_ raw: [EyeMark], goal: String) -> Bool {
        if raw.count < 3 { return true }
        let wanted = words(goal) + synonyms(goal)
        guard !wanted.isEmpty else { return false }
        return !raw.contains { mark in
            let lower = (mark.label + " " + (mark.value ?? "")).lowercased()
            return wanted.contains { lower.contains($0) }
        }
    }

    /// Text lines for the model prompt: `#7 button "Send" [x1,y1,x2,y2]` (0..1000 of display).
    public static func promptLines(_ snapshot: EyeMarkSnapshot) -> String {
        promptLines(snapshot, frame: nil, batch: 0, totalBatches: 1, moreCount: 0)
    }

    /// V4/V5: formats marks normalized to `frame` (cropped window or full display) with optional overflow-batch hint.
    static func promptLines(_ snapshot: EyeMarkSnapshot, frame: CGRect?, batch: Int = 0, totalBatches: Int = 1, moreCount: Int = 0) -> String {
        let d = frame ?? snapshot.display
        guard !snapshot.marks.isEmpty, d.width > 0, d.height > 0 else { return "" }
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
        var out = "Numbered controls on screen (prefer {\"action\": \"click\", \"mark\": N}):\n" + lines.joined(separator: "\n")
        if batch + 1 < totalBatches {
            out += "\n(Batch \(batch + 1)/\(totalBatches), +\(moreCount) more controls not listed. If the target is not among them, reply {\"action\": \"more_marks\"} to see the next batch.)"
        }
        return out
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

    /// 4/9: a cloud answer names a mark of the look seconds ago; `old` in a snapshot read just before acting: the same
    /// label and role (case and spacing aside), the nearest box center when several. nil: it is gone.
    public static func relocate(_ old: EyeMark, in snapshot: EyeMarkSnapshot) -> EyeMark? {
        let label = EyeApps.compact(old.label)
        guard !label.isEmpty else { return nil }
        func gap(_ m: EyeMark) -> CGFloat { hypot(m.box.midX - old.box.midX, m.box.midY - old.box.midY) }
        return snapshot.marks.filter { $0.role == old.role && EyeApps.compact($0.label) == label }
            .min { gap($0) < gap($1) }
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

/// V4: holds the initial batch of ranked marks plus up to 3 overflow batches; advances when the model says
/// the target is not among the current batch.
struct EyeMarkPager {
    static let maxOverflow = EyeMarks.maxOverflowBatches
    private(set) var batches: [EyeMarkSnapshot] = []
    private(set) var index = 0

    var current: EyeMarkSnapshot? { batches.indices.contains(index) ? batches[index] : nil }
    var totalBatches: Int { batches.count }
    var hasMore: Bool { index + 1 < batches.count }
    var remainingCount: Int { batches.dropFirst(index + 1).reduce(0) { $0 + $1.marks.count } }

    mutating func reset(_ snapshots: [EyeMarkSnapshot]) {
        batches = Array(snapshots.prefix(1 + Self.maxOverflow))
        index = 0
    }

    mutating func advance() -> EyeMarkSnapshot? {
        guard hasMore else { return nil }
        index += 1
        return batches[index]
    }

    mutating func clear() {
        batches = []
        index = 0
    }
}
