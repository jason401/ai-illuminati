import Foundation
import ApplicationServices
import AIAccounts
@testable import AIEye

// Mac control as text (docs/MAC_CONTROL_PLAN.md): mac_ui numbers that last the answer, changes only after the first list,
// what an element line shows (never a password), card ④ for actions hard to undo (one card when the app's card is due too),
// mac_run's steps, OCR lines and the waits. Reading real windows and clicking need Accessibility: checked by hand.
func testMacElements() {
    // V6 uses window pixels, including a Retina window on a display left of the primary.
    let ocrBox = CGRect(x: 40, y: 20, width: 120, height: 40)
    func choose(_ lines: [String]) -> MacOCRClick.Match {
        MacOCRClick.choose("열기", lines: lines.map { ($0, ocrBox) }, pixels: CGSize(width: 800, height: 400),
                           window: CGRect(x: -400, y: 100, width: 400, height: 200))
    }
    expect(choose(["다시 열기"]) == .none && choose([" 열기 ", "닫기"]) == .one(CGPoint(x: -350, y: 120)),
           "V6 exact line in native pixels maps to global screen points")
    expect(choose(["열기", "열기"]) == .several(2) && choose([]) == .none, "V6 no first-match click for duplicates or missing text")
    // V1 and V2. Simulated AX setting and monotonic time, no running app needed.
    expect(WebAXSetting.attribute(bundle: "com.google.Chrome", electron: false) == "AXEnhancedUserInterface"
           && WebAXSetting.attribute(bundle: "app", electron: true) == "AXManualAccessibility"
           && WebAXSetting.attribute(bundle: "app", electron: false) == nil, "V1 choose the web AX flag")
    var setting = WebAXSetting(attribute: "AXManualAccessibility")
    var writes: [Bool] = []
    func write(_ flag: Bool) -> Bool { writes.append(flag); return true }
    setting.enable(previous: true, set: write)
    setting.restore(set: write)
    setting.enable(previous: false, set: { _ in false })
    setting.restore(set: write)
    expect(writes.isEmpty, "V1 leave existing and failed states alone")
    setting.enable(previous: false, set: write)
    setting.enable(previous: false, set: write)
    setting.restore(set: write)
    setting.restore(set: write)
    expect(writes == [true, false], "V1 enable and restore exactly once")
    var cache = AXListCache<String>()
    cache.save("quiet", for: 2, at: 0)
    cache.save("one", for: 1, at: 0)
    cache.invalidate(1, at: 0.5)
    let evicted = cache.load(1, at: 1), retained = cache.load(2, at: 1.99), expired = cache.load(2, at: 2)
    expect(evicted == nil && retained == "quiet" && expired == nil, "V2 invalidate per app and expire silent data at 2s")
    cache.save("active", for: 1, at: 1)
    let warm = cache.load(1, at: 10.99), cold = cache.load(1, at: 11)
    expect(warm == "active" && cold == nil, "V2 active TTL 10s, reads do not extend it")
    typealias Request = MacControl.SwitchRequest
    let enable = Request.parse("야간 모드를 켜 줘"), disable = Request.parse("turn Night Shift off")
    expect(enable == Request(label: "야간모드", on: true) && disable == Request(label: "nightshift", on: false),
           "H7 explicit switch requests in Korean and English")
    expect(enable?.decision(1) == .already && enable?.decision(0) == .press && disable?.decision("off") == .already
           && disable?.decision("on") == .press && enable?.decision(2) == .unknown && disable?.decision(nil) == .unknown,
           "H7 press only for a different known state")
    expect(Request.parse("click Night Shift") == nil && Request.parse("don't turn it on") == nil, "H7 ordinary clicks are unchanged")
    // H5. Fake menu nodes only, including a fourth level that must never be read.
    let menu = MacMenus.list([0], withinBudget: { true }) { n -> MacMenus.Item<Int>? in
        if n == 0 { return .init(title: "File", children: Array(1...65)) }
        if n == 1 { return .init(title: "Recent", children: [100]) }
        return .init(title: "Item \(n)", children: n == 100 ? [101] : [], key: "a", modifiers: 3, mark: "x")
    }
    expect(menu.count == 62 && menu[2] == "    ✓ Item 100 ⌥⇧⌘A" && menu.last == "  ✓ Item 60 ⌥⇧⌘A",
           "H5 depth three, 60 items per menu, marks and modifiers")
    // H6. A fake menu tree: exact names by path, a short path only when one command has the name.
    typealias Entry = MacMenus.Entry<Int>
    let bar: [Entry] = [
        Entry(title: "File", children: [Entry(title: "New", ref: 1), Entry(title: "Export…", ref: 2),
                                       Entry(title: "Open Recent", children: [Entry(title: "a.txt", ref: 3)], ref: 4),
                                       Entry(title: "Print...", enabled: false, ref: 5), Entry(title: "Close", ref: 6)], ref: 0),
        Entry(title: "Format", children: [Entry(title: "Font", children: [Entry(title: "Bold", ref: 7)], ref: 8)], ref: 9),
        Entry(title: "Window", children: [Entry(title: "Close", ref: 10)], ref: 11)]
    expect(MacMenus.locate(["File", "Export..."], in: bar) == .item(titles: ["File", "Export…"], at: [0, 1])
           && MacMenus.element([0, 1], in: bar) == 2, "H6 a path to its item, … and ... alike")
    expect(MacMenus.locate(["Format", "Bold"], in: bar) == .item(titles: ["Format", "Font", "Bold"], at: [1, 0, 0])
           && MacMenus.locate([" export… "], in: bar) == .item(titles: ["File", "Export…"], at: [0, 1]), "H6 a short path finds the one command")
    expect(MacMenus.locate(["Close"], in: bar) == .several(["File", "Close"]) && MacMenus.locate(["Window", "Close"], in: bar) == .item(titles: ["Window", "Close"], at: [2, 0]),
           "H6 a name two menus have needs its whole path")
    expect(MacMenus.locate(["File", "Open Recent"], in: bar) == .submenu(["File", "Open Recent"])
           && MacMenus.locate(["File", "Print"], in: bar) == .disabled(["File", "Print..."]), "H6 no submenu or greyed item is pressed")
    if case .missing(let near) = MacMenus.locate(["File", "Save"], in: bar) { expect(near.contains("Export…"), "H6 a missing item lists what is there") }
    else { expect(false, "H6 a missing item is missing") }
    expect(MacMenus.path(["File", " Export… "]) == ["File", "Export…"] && MacMenus.path("File › Export… > PDF") == ["File", "Export…", "PDF"]
           && MacMenus.path([String]()) == nil && MacMenus.path(3) == nil, "H6 path as a list or one text")
    expect(MacMenus.risky(["Edit", "Delete"]) == "Delete" && MacMenus.risky(["Safari", "Quit Safari"]) == "Quit Safari"
           && MacMenus.risky(["Finder", "Empty Trash…"]) != nil && MacMenus.risky(["Finder", "휴지통 비우기"]) != nil
           && MacMenus.risky(["Safari", "Safari 종료"]) != nil && MacMenus.risky(["Disk Utility", "Erase…"]) != nil
           && MacMenus.risky(["File", "Export…"]) == nil && MacMenus.risky(["File", "내보내기…"]) == nil && MacMenus.risky(["View", "Quick Look"]) == nil,
           "H6 risky menu items go through the card, ordinary ones do not")
    // H14. Dialog words, the buttons that agree, and where Return sends.
    let erase = "Are you sure you want to permanently erase the items in the Trash? You can’t undo this action."
    expect(MacControl.irreversibleDialog(erase) && MacControl.irreversibleDialog("이 작업은 되돌릴 수 없습니다.") && MacControl.irreversibleDialog("This cannot be undone")
           && !MacControl.irreversibleDialog("Do you want to save the changes?") && !MacControl.irreversibleDialog(nil), "H14 dialogs that cannot be undone")
    expect(MacControl.riskyDialogButton("OK", dialog: erase) == "OK" && MacControl.riskyDialogButton("Continue", dialog: erase) == "Continue"
           && MacControl.riskyDialogButton("확인", dialog: "영구적으로 삭제됩니다") == "확인" && MacControl.riskyDialogButton("Don’t Save", dialog: "Your changes will be lost.") != nil,
           "H14 the agreeing button is risky, even plain OK, and Don't Save loses work")
    expect(MacControl.riskyDialogButton("Cancel", dialog: erase) == nil && MacControl.riskyDialogButton("취소", dialog: erase) == nil
           && MacControl.riskyDialogButton("Keep", dialog: erase) == nil && MacControl.riskyDialogButton("나중에", dialog: erase) == nil
           && MacControl.riskyDialogButton("OK", dialog: "Saved.") == nil && MacControl.riskyDialogButton("", dialog: erase) == nil,
           "H14 backing out, or an ordinary dialog, needs no card")
    expect(MacControl.returnSends(bundle: "com.tinyspeck.slackmacgap", name: "Slack", searchField: false)
           && MacControl.returnSends(bundle: "com.apple.Terminal", name: "터미널", searchField: false)
           && MacControl.returnSends(bundle: "x.y", name: "카카오톡", searchField: false)
           && !MacControl.returnSends(bundle: "com.tinyspeck.slackmacgap", name: "Slack", searchField: true)
           && !MacControl.returnSends(bundle: "com.apple.TextEdit", name: "TextEdit", searchField: false), "H14 Return asks in chat, mail and terminals")
    // H9. Made-up paths, the site's front page and tabs by title.
    let deep = URL(string: "https://www.youtube.com/watch?v=abc")!, made = URL(string: "https://example.com/pricing/enterprise")!
    expect(MacWindow.given(deep, known: ["open youtube.com/watch?v=abc please"]) && !MacWindow.given(made, known: ["open example.com", "Pricing"])
           && MacWindow.given(made, known: ["example.com slash pricing slash enterprise"]) && MacWindow.given(URL(string: "https://example.com/")!, known: []),
           "H9 a path from the request or the screen is given; one from nowhere is made up")
    expect(MacWindow.frontPage(made)?.absoluteString == "https://example.com/" && MacWindow.frontPage(URL(string: "http://localhost:8080/a")!)?.absoluteString == "http://localhost:8080/"
           && MacWindow.isFrontPage(URL(string: "https://example.com")!) && !MacWindow.isFrontPage(deep), "H9 the site's front page")
    expect(MacWindow.isOn("www.youtube.com", "How to build a shed - YouTube") && MacWindow.isOn("bbc.co.uk", "Home | BBC")
           && !MacWindow.isOn("youtube.com", "YouTube Music fans") && !MacWindow.isOn("docs.google.com", "Doc - Google Docs"), "H9 a tab is on a site by its title")
    expect(MacWindow.isSame("A very long title…", "A very long title that goes on") && !MacWindow.isSame("Inbox", "Calendar"), "H9 shortened tab titles")
    expect(MacWindow.samePage("https://m.youtube.com/watch?v=abc", deep) && !MacWindow.samePage("https://www.youtube.com/", deep)
           && MacWindow.site("www.example.com") == "example.com" && MacWindow.known("x") == ["x"] && MacWindow.known(3) == nil, "H9 the very page")
    expect(MacMenus.list([0], withinBudget: { false }, read: { _ in fatalError("past budget") }).isEmpty,
           "H5 budget checked before every read")
    expect(MacMenus.Item<Int>(title: "Help", key: "h", modifiers: 12).line == "Help ⌃H", "H5 no implicit command when suppressed")
    typealias Item = MacControl.UIItem
    // Numbers: the same element keeps its number; a new one gets the next; two of the same name are told apart by order.
    var numbers: [String: Int] = [:], next = 1
    let first = [Item(role: "textfield", label: "To"), Item(role: "button", label: "Send"), Item(role: "text", label: "Hello"), Item(role: "text", label: "Hello")]
    expect(MacControl.number(first, numbers: &numbers, next: &next) == [1, 2, 3, 4], "a first list is numbered in reading order")
    let second = [Item(role: "button", label: "Cancel"), Item(role: "textfield", label: "To", value: "kim"), Item(role: "button", label: "Send"), Item(role: "text", label: "Hello")]
    expect(MacControl.number(second, numbers: &numbers, next: &next) == [5, 1, 2, 3], "known elements keep their numbers, a new one gets the next")

    // Lines.
    expect(MacControl.uiLine(7, Item(role: "button", label: "Send")) == "#7 button \"Send\"", "a button line")
    expect(MacControl.uiLine(3, Item(role: "textfield", label: "To", value: "kim@x.org", state: ["focused"])) == "#3 textfield \"To\" = \"kim@x.org\" (focused)",
           "a field line with its value and state")
    expect(MacControl.clip("a\n  \"b\"\tc") == "a 'b' c" && MacControl.clip(String(repeating: "x", count: 200)).count == 80, "one line, at most 80 characters")

    // Element attributes → a line, or nothing for containers and nameless things; a password never shows its value.
    func item(_ role: String, subrole: String? = nil, title: String? = nil, description: String? = nil, value: Any? = nil,
              placeholder: String? = nil, help: String? = nil, enabled: Bool? = nil, focused: Bool? = nil) -> Item? {
        MacControl.uiItem(role: role, subrole: subrole, title: title, description: description, value: value, placeholder: placeholder,
                          help: help, enabled: enabled, focused: focused, selected: nil)
    }
    expect(item("AXGroup", title: "Toolbar") == nil && item("AXButton") == nil && item("AXStaticText", value: "") == nil,
           "containers, nameless buttons and empty texts are left out")
    expect(item("AXButton", description: "Send", enabled: false) == Item(role: "button", label: "Send", state: ["disabled"]), "a button named by its description")
    expect(item("AXButton", help: "Reply") == Item(role: "button", label: "Reply"), "an icon button named by its tooltip")
    expect(item("AXStaticText", value: "Inbox") == Item(role: "text", label: "Inbox"), "a text is its value")
    expect(item("AXTextField", value: "draft", placeholder: "Subject", focused: true) == Item(role: "textfield", label: "Subject", value: "draft", state: ["focused"]),
           "a field named by its placeholder, with its value")
    expect(item("AXTextField", subrole: "AXSecureTextField", title: "Password", value: "hunter2") == Item(role: "password", label: "Password"),
           "a password field never shows its value")
    expect(item("AXCheckBox", subrole: "AXSwitch", title: "Night Shift", value: NSNumber(value: 1)) == Item(role: "switch", label: "Night Shift", state: ["on"]),
           "a switch says on or off")
    expect(item("AXTextField", subrole: "AXSearchField", description: "Search")?.role == "searchfield", "a search field")

    // Reports: the whole list first; then only changes, numbers kept; another window or mostly changed: the whole list again.
    let place = "Mail (com.apple.mail) · window \"New Message\""
    let list: [(Int, Item)] = [(1, Item(role: "textfield", label: "To")), (2, Item(role: "textfield", label: "Subject")), (3, Item(role: "textarea", label: "")),
                               (4, Item(role: "button", label: "Send")), (5, Item(role: "button", label: "Attach"))]
    let whole = MacControl.uiReport(place: place, previous: nil, old: [:], new: list, more: 0, full: false)
    expect(whole.contains("#1 textfield \"To\"") && whole.contains("#5 button \"Attach\""), "the first report lists everything")
    let old = Dictionary(list, uniquingKeysWith: { a, _ in a })
    var edited = list
    edited[0].1.value = "kim@x.org"
    edited.remove(at: 4)
    let changes = MacControl.uiReport(place: place, previous: place, old: old, new: edited, more: 0, full: false)
    expect(changes.contains("~ #1 textfield \"To\" = \"kim@x.org\"") && changes.contains("- #5 button \"Attach\"") && !changes.contains("#4 button"),
           "then only what changed, with the same numbers")
    expect(MacControl.uiReport(place: place, previous: place, old: old, new: list, more: 0, full: false).contains("no change")
           || MacControl.uiReport(place: place, previous: place, old: old, new: list, more: 0, full: false).contains("바뀐 것 없음"), "nothing changed says so")
    expect(MacControl.uiReport(place: "Safari (com.apple.Safari)", previous: place, old: old, new: list, more: 0, full: false).contains("#4 button \"Send\""),
           "another app or window: the whole list")
    expect(MacControl.uiReport(place: place, previous: place, old: old, new: list, more: 0, full: true).contains("#2 textfield"), "full: the whole list")
    let renamed = list.map { ($0.0 + 10, Item(role: $0.1.role, label: $0.1.label + "!")) }
    expect(MacControl.uiReport(place: place, previous: place, old: old, new: renamed, more: 0, full: false).contains("#11 textfield"),
           "mostly changed: the whole list instead of a long diff")
    expect(MacControl.uiReport(place: place, previous: nil, old: [:], new: list, more: 12, full: false).contains("12"), "a cut list says how many were left out")
    expect(MacControl.uiReport(place: place, previous: nil, old: [:], new: [], more: 0, full: false).contains("mac_screenshot"), "an empty list points to screenshots")
    expect(MacControl.matches(Item(role: "text", label: "Message Sent"), "sent") && MacControl.matches(Item(role: "textfield", label: "To", value: "kim"), "KIM")
           && !MacControl.matches(Item(role: "button", label: "Send"), "sent"), "mac_wait matches a name or value, any case")

    // Card ④: buttons and keys that are hard to undo.
    for label in ["Send", "보내기", "보내기 예약", "Delete Account", "Move to Trash", "삭제", "결제하기", "Place Order", "Submit", "송금", "Empty Trash…"] {
        expect(MacControl.risky(label) == label, "\(label) asks every time")
    }
    for label in ["Unsend", "내보내기", "Sign in", "Reply", "Save", "Open", "Cancel", "받은 편지함", ""] {
        expect(MacControl.risky(label) == nil, "\(label) is not asked about")
    }
    expect(MacControl.riskyKeys("cmd+return") && MacControl.riskyKeys("Cmd+Enter") && MacControl.riskyKeys("cmd+shift+d") && MacControl.riskyKeys("cmd+delete"),
           "send and delete shortcuts ask")
    expect(!MacControl.riskyKeys("return") && !MacControl.riskyKeys("cmd+s") && !MacControl.riskyKeys("shift+d") && !MacControl.riskyKeys("cmd+d"),
           "other keys do not")

    // mac_run's steps.
    func steps(_ value: Any?) -> String {
        do { return try MacControl.runSteps(value).map(\.tool).joined(separator: ",") } catch { return "error: " + ((error as? MacControl.HandError)?.message ?? "") }
    }
    let parsed = try? MacControl.runSteps([["tool": "mac_click", "element": 3], ["tool": "mac_type", "text": "hi", "element": 4]])
    expect(parsed?.map(\.tool) == ["mac_click", "mac_type"] && parsed?[0].arguments["tool"] == nil && parsed?[1].arguments["text"] as? String == "hi",
           "steps keep their order and their own arguments")
    expect(steps([]).hasPrefix("error") && steps(Array(repeating: ["tool": "mac_key", "keys": "down"], count: 21)).hasPrefix("error") && steps("x").hasPrefix("error"),
           "1 to 20 steps")
    expect(steps([["tool": "mac_run"]]).hasPrefix("error") && steps([["tool": "mac_screenshot"]]).hasPrefix("error") && steps([["element": 1]]).hasPrefix("error"),
           "no nested runs, screenshots or nameless steps")

    // element numbers: whole and positive; a huge or broken number is refused, not a crash or another element.
    func element(_ value: Any?) -> String {
        do { return (try MacControl.elementNumber(value.map { ["element": $0] } ?? [:])).map(String.init) ?? "none" } catch { return "error" }
    }
    expect(element(3) == "3" && element(nil) == "none" && element(1e100) == "error" && element(2.5) == "error" && element(0) == "error"
           && element(-1) == "error" && element(true) == "error" && element("4") == "error", "element numbers")

    // OCR lines: top to bottom, left to right, with boxes.
    let ocr = MacControl.ocrReport([(text: "World", box: CGRect(x: 200, y: 12, width: 50, height: 20)), (text: "Below", box: CGRect(x: 5, y: 80, width: 40, height: 20)),
                                    (text: "Hello", box: CGRect(x: 10, y: 10, width: 50, height: 20))], limit: 2)
    expect(ocr.hasPrefix("\"Hello\" (10, 10, 50×20)\n\"World\"") && ocr.contains("1"), "OCR lines in reading order, cut at the limit")

    // Which tools each setting offers, and how long the app and the bridge wait.
    let account = Account(id: "mac-elements-\(UUID())", provider: .claude, name: "Claude (개인)")
    func names() -> Set<String> { Set(MacControl.tools(account).compactMap { $0["name"] as? String }) }
    for capability in [AICapability.screen, .input, .apps] { AICapabilities.set(.off, for: account, capability) }
    AICapabilities.set(.on, for: account, .screen)
    expect(names() == ["mac_screenshot", "mac_windows", "mac_ui", "mac_wait"], "viewing on: the list, the wait and screenshots")
    AICapabilities.set(.off, for: account, .screen)
    AICapabilities.set(.ask, for: account, .input)
    expect(names().contains("mac_run") && !names().contains("mac_ui"), "mouse and keyboard: mac_run; no list without viewing")
    expect(MacControl.callWait("mac_run") > MacControl.callWait("mac_click") && MacControl.callWait("mac_click") > MacControl.callWait("mac_wait")
           && MacControl.callWait("mac_wait") > 30 && MacControl.callWait("mac_ui") == 12, "waits: runs longest, then hands, then mac_wait over its 30 s")
    expect(MacControl.slowNames.isSuperset(of: ["mac_run", "mac_wait", "mac_click", "mac_open"]) && !MacControl.slowNames.contains("mac_ui"), "slow names for the bridge")

    func main(_ work: @escaping @MainActor () async -> Void) {
        var finished = false
        Task { @MainActor in await work(); finished = true }
        let until = Date().addingTimeInterval(15)
        while !finished && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        expect(finished, "the call finished in time")
    }
    func text(_ result: [String: Any]) -> String { ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }

    // mac_run: an ended answer runs nothing; bad steps run nothing; the first failure stops the rest.
    let scope = UUID()
    let session = MacControl.Session(account: account, room: UUID(), speaker: "Claude (개인)")
    MacControl.begin(scope, session)
    main {
        let bad = await MacControl.perform("mac_run", ["steps": [["tool": "mac_open"], ["tool": "mac_shell"]]], scope: scope)
        expect(bad["isError"] as? Bool == true && text(bad).contains("2"), "an unknown step stops the run before anything happens")
        let none = await MacControl.perform("mac_run", ["steps": [["tool": "mac_key", "keys": "down"]]], scope: nil)
        expect(none["isError"] as? Bool == true, "no answer, no run")
        if !AXIsProcessTrusted() {
            let failed = await MacControl.perform("mac_run", ["steps": [["tool": "mac_click", "element": 9], ["tool": "mac_key", "keys": "return"]]], scope: scope)
            expect(failed["isError"] as? Bool == true && text(failed).hasPrefix("1. ") && !text(failed).contains("2. ok"), "the first failed step stops the rest")
        }
        let off = await MacControl.perform("mac_ui", [:], scope: scope)
        expect(off["isError"] as? Bool == true && (text(off).contains("꺼져") || text(off).contains("off")), "viewing off: mac_ui is refused even when called")
        if !AXIsProcessTrusted() {
            AICapabilities.set(.on, for: account, .screen)
            let look = await MacControl.perform("mac_ui", [:], scope: scope)
            expect(look["isError"] as? Bool == true && (text(look).contains("손쉬운 사용") || text(look).contains("Accessibility")), "mac_ui needs Accessibility")
            AICapabilities.set(.off, for: account, .screen)
        }
    }
    MacControl.end(scope)

    // One card for an action hard to undo, even in an allowed app; one card when the app's card is due too; a refused
    // risky action leaves the app allowed.
    let saved = MacControl.approve
    defer { MacControl.approve = saved }
    let titles = NSLock()
    var asked: [String] = [], answer = true
    MacControl.approve = { card in titles.withLock { asked.append(card.title); return answer } }
    let target = MacControl.Target(app: nil, bundle: "com.apple.mail", name: "Mail", own: false)
    let cardSession = MacControl.Session(account: account, room: UUID(), speaker: "Claude (개인)")
    func permit(_ risky: String?) async -> Bool {
        do {
            _ = try await MacControl.permit(cardSession, capability: .input, action: "Click #4 button \"Send\"", verb: { "click in \($0)" }, detail: "",
                                            typing: false, risky: risky, resolve: { target })
            return true
        } catch { return false }
    }
    main {
        _ = Hands.shared.lock.claim(cardSession)
        AICapabilities.set(.on, for: account, .input)
        var ok = await permit(nil)
        expect(ok && asked.isEmpty, "on, nothing risky: no card")
        ok = await permit("Send")
        expect(ok && asked.count == 1 && asked[0].contains("Send") && cardSession.allowedApps.isEmpty, "on, risky: card ④ every time")
        ok = await permit("Send")
        expect(ok && asked.count == 2, "asked again for the next send")
        AICapabilities.set(.ask, for: account, .input)
        ok = await permit("Send")
        expect(ok && asked.count == 3 && asked[2].contains("Send") && cardSession.allowedApps.contains("com.apple.mail"), "ask and risky: one card for both")
        answer = false
        ok = await permit("Send")
        expect(!ok && asked.count == 4 && !cardSession.refusedApps.contains("com.apple.mail"), "a refused risky action leaves the app allowed")
        ok = await permit(nil)
        expect(ok && asked.count == 4, "the allowed app goes on without a card")
        Hands.shared.lock.release(cardSession)
    }
    print("PASS: Mac elements (numbers, changes, lines, card ④, mac_run steps, OCR lines, waits)")
}
